import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';

import '../core/database/database_helper.dart';
import '../sync/sync_ids.dart';
import '../sync/sync_v2_schema.dart';
import 'auth_service.dart';

/// Transport hook for tests: (method, uri, headers, body) -> (status, body).
typedef SyncHttp = Future<({int statusCode, String body})> Function(
  String method,
  Uri uri,
  Map<String, String> headers,
  String? body,
);

class SyncStatusInfo {
  /// Records with local changes not yet acknowledged by the server.
  final int pendingCount;

  /// Records the server rejected as invalid; kept locally and shown to the user.
  final int failedCount;

  /// Edits superseded by a newer version from another device (kept for review).
  final int conflictCount;
  final bool isSyncing;
  final bool waitingForNetwork;
  final bool sessionExpired;
  final DateTime? lastSyncAt;
  final String? lastError;

  const SyncStatusInfo({
    this.pendingCount = 0,
    this.failedCount = 0,
    this.conflictCount = 0,
    this.isSyncing = false,
    this.waitingForNetwork = false,
    this.sessionExpired = false,
    this.lastSyncAt,
    this.lastError,
  });

  /// One-line state for the UI.
  String get label {
    if (sessionExpired) return 'Sign in again to resume sync';
    if (isSyncing) return 'Syncing…';
    if (failedCount > 0) return '$failedCount change${failedCount == 1 ? '' : 's'} need attention';
    if (pendingCount > 0) {
      return waitingForNetwork
          ? '$pendingCount saved on this phone · waiting for connection'
          : '$pendingCount saved on this phone · waiting to sync';
    }
    return lastSyncAt == null ? 'Not synced yet' : 'All changes synced';
  }

  SyncStatusInfo copyWith({
    int? pendingCount,
    int? failedCount,
    int? conflictCount,
    bool? isSyncing,
    bool? waitingForNetwork,
    bool? sessionExpired,
    DateTime? lastSyncAt,
    String? lastError,
    bool clearError = false,
  }) {
    return SyncStatusInfo(
      pendingCount: pendingCount ?? this.pendingCount,
      failedCount: failedCount ?? this.failedCount,
      conflictCount: conflictCount ?? this.conflictCount,
      isSyncing: isSyncing ?? this.isSyncing,
      waitingForNetwork: waitingForNetwork ?? this.waitingForNetwork,
      sessionExpired: sessionExpired ?? this.sessionExpired,
      lastSyncAt: lastSyncAt ?? this.lastSyncAt,
      lastError: clearError ? null : (lastError ?? this.lastError),
    );
  }
}

/// Result of comparing this device with the server, record by record.
class IntegrityReport {
  final int localRecords;
  final int serverRecords;
  final int pending;
  final int failed;
  final int verified;
  final List<String> missingOnServer; // entity:uid
  final List<String> serverOnly; // entity:uid
  final List<String> versionMismatch; // entity:uid
  final int duplicateUids;
  final bool v1ClearAllPending;
  final DateTime generatedAt;

  const IntegrityReport({
    required this.localRecords,
    required this.serverRecords,
    required this.pending,
    required this.failed,
    required this.verified,
    required this.missingOnServer,
    required this.serverOnly,
    required this.versionMismatch,
    required this.duplicateUids,
    required this.v1ClearAllPending,
    required this.generatedAt,
  });

  bool get healthy => missingOnServer.isEmpty && duplicateUids == 0 && failed == 0;
}

class _Group {
  final String entity;
  final String uid;
  final List<Map<String, Object?>> rows = [];
  _Group(this.entity, this.uid);
  Map<String, Object?> get latest => rows.last;
  int get firstId => rows.first['id'] as int;
  List<int> get ids => rows.map((r) => r['id'] as int).toList();
  bool get legacy => rows.any((r) => r['legacy'] == 1);
}

class _HttpFailure implements Exception {
  final int? status;
  final String message;
  _HttpFailure(this.status, this.message);
}

/// Zero-data-loss sync (protocol v2).
///
/// * Every local write is captured by SQLite triggers into `sync_changes` in the
///   same statement as the data, so nothing can be written without being queued.
/// * Pushed records carry a stable UID and a mutation id reused on every retry;
///   the server applies each mutation exactly once.
/// * Outbox rows are deleted only after the server acknowledges *those exact*
///   rows. Edits made while a push is in flight stay queued.
/// * Network errors, timeouts, 5xx and 429 are retried forever with exponential
///   backoff and jitter — they never cause data to be abandoned. Only records the
///   server rejects as invalid are set aside (kept locally, shown to the user).
/// * A new install pulls before it pushes; an upgraded install pushes its legacy
///   records first so the server adopts them instead of duplicating.
class SyncService with ChangeNotifier {
  static final SyncService instance = SyncService._internal();
  SyncService._internal();

  static const Duration _defaultDebounce = Duration(seconds: 2);
  static const Duration _periodicInterval = Duration(seconds: 60);
  static const int _pushBatch = 100;
  static const Duration _requestTimeout = Duration(seconds: 70); // Render free tier can take ~50 s to wake

  @visibleForTesting
  bool allowInTests = false;
  @visibleForTesting
  SyncHttp? customHttp;
  @visibleForTesting
  int Function() clock = () => DateTime.now().millisecondsSinceEpoch;

  final Random _jitter = Random();
  Timer? _debounceTimer;
  Timer? _periodicTimer;
  bool _isStarted = false;
  bool _isSyncing = false;
  String? _rejectedAuthToken;
  SyncStatusInfo _status = const SyncStatusInfo();

  static const String sessionExpiredMessage =
      'Your session has expired. Sign in again to resume cloud sync. Your data is safe on this phone.';

  bool get sessionExpired => _rejectedAuthToken != null;
  SyncStatusInfo get status => _status;
  int get pendingCount => _status.pendingCount;
  bool get isSyncing => _isSyncing;
  DateTime? get lastSyncAt => _status.lastSyncAt;
  String? get lastError => _status.lastError;

  bool get _isBlockedInTestEnv => !kIsWeb && !allowInTests && Platform.environment.containsKey('FLUTTER_TEST');

  void start() {
    if (_isBlockedInTestEnv || _isStarted) return;
    _isStarted = true;
    DatabaseHelper.instance.onSyncQueueChanged = () => scheduleBackgroundPush();
    unawaited(refreshStatus());
    _periodicTimer?.cancel();
    _periodicTimer = Timer.periodic(_periodicInterval, (_) => unawaited(flushPending()));
    scheduleBackgroundPush(delay: const Duration(milliseconds: 1500));
  }

  void stop() {
    _debounceTimer?.cancel();
    _periodicTimer?.cancel();
    _debounceTimer = null;
    _periodicTimer = null;
    _isStarted = false;
  }

  @visibleForTesting
  void resetForTesting() {
    stop();
    allowInTests = false;
    customHttp = null;
    clock = () => DateTime.now().millisecondsSinceEpoch;
    _isSyncing = false;
    _inflight = null;
    _rejectedAuthToken = null;
    _status = const SyncStatusInfo();
    DatabaseHelper.instance.onSyncQueueChanged = null;
  }

  Future<void> refreshStatus() async {
    try {
      final db = await DatabaseHelper.instance.database;
      final pending = await DatabaseHelper.instance.getPendingSyncCount();
      final failed = Sqflite.firstIntValue(await db.rawQuery(
              "SELECT COUNT(DISTINCT entity || ':' || uid) FROM sync_changes WHERE status = 'quarantined'")) ??
          0;
      final conflicts = Sqflite.firstIntValue(await db.rawQuery('SELECT COUNT(*) FROM sync_conflicts WHERE reviewed = 0')) ?? 0;
      final last = await DatabaseHelper.instance.getSettingValue('sync_last_success_at');
      _status = _status.copyWith(
        pendingCount: pending,
        failedCount: failed,
        conflictCount: conflicts,
        sessionExpired: sessionExpired,
        lastSyncAt: last != null ? DateTime.tryParse(last) : null,
      );
      notifyListeners();
    } catch (_) {}
  }

  void scheduleBackgroundPush({Duration delay = _defaultDebounce}) {
    if (_isBlockedInTestEnv) return;
    unawaited(refreshStatus());
    _debounceTimer?.cancel();
    _debounceTimer = Timer(delay, () => unawaited(flushPending()));
  }

  Future<bool>? _inflight;
  bool _lastResult = false;

  /// Runs one full sync cycle. Never throws; returns true when everything that
  /// was due has been acknowledged and the pull completed. A caller arriving
  /// while a cycle is running waits for it (and a manual sync then runs its own
  /// pass) instead of being told "failed".
  Future<bool> flushPending({bool ignoreBackoff = false}) async {
    if (kIsWeb || _isBlockedInTestEnv) return false;
    while (_inflight != null) {
      await _inflight;
      if (!ignoreBackoff) return _lastResult;
    }
    final run = _flush(ignoreBackoff);
    _inflight = run;
    try {
      return _lastResult = await run;
    } finally {
      _inflight = null;
    }
  }

  Future<bool> _flush(bool ignoreBackoff) async {
    _isSyncing = true;
    _status = _status.copyWith(isSyncing: true);
    notifyListeners();
    var ok = false;
    try {
      ok = await _runCycle(ignoreBackoff: ignoreBackoff);
    } catch (e) {
      _status = _status.copyWith(lastError: 'Sync paused: $e');
    } finally {
      _isSyncing = false;
      _status = _status.copyWith(isSyncing: false);
      await refreshStatus();
    }
    return ok;
  }

  Future<bool> _runCycle({required bool ignoreBackoff}) async {
    final helper = DatabaseHelper.instance;
    var settings = await helper.getSettings();
    if (!settings.isCloudSyncEnabled || settings.backendUrl.trim().isEmpty || !settings.isAuthenticated) {
      return false;
    }
    final baseUrl = settings.backendUrl.trim().replaceAll(RegExp(r'/+$'), '').replaceFirst(RegExp(r'/api$'), '');

    if (await helper.getSettingValue('auth_pending_sync') == 'register') {
      final regOk = await AuthService.instance.completePendingRegistration(baseUrl);
      if (!regOk) {
        _status = _status.copyWith(lastError: 'Waiting to finish creating your account on the server');
        return false;
      }
      settings = await helper.getSettings();
    }

    final token = settings.authToken;
    if (token == null || token.isEmpty) return false;
    if (token == _rejectedAuthToken) return false;
    _rejectedAuthToken = null;

    try {
      final bootstrapped = await helper.getSettingValue('sync_v2_bootstrapped') == 'true';
      if (!bootstrapped) {
        final db = await helper.database;
        final legacy = Sqflite.firstIntValue(
                await db.rawQuery("SELECT COUNT(*) FROM sync_changes WHERE legacy = 1 AND status = 'pending'")) ??
            0;
        // Upgraded phone: upload (and let the server adopt) existing records first.
        if (legacy > 0 && !await _pushAll(baseUrl, token, ignoreBackoff: true)) return false;
        // Fresh install: take the server's copy before pushing anything.
        if (!await _pullAll(baseUrl, token)) return false;
        await helper.setLocalMetaSetting('sync_v2_bootstrapped', 'true');
      }
      final pushed = await _pushAll(baseUrl, token, ignoreBackoff: ignoreBackoff);
      final pulled = await _pullAll(baseUrl, token);
      if (pushed && pulled) {
        await helper.setLocalMetaSetting('sync_last_success_at', DateTime.fromMillisecondsSinceEpoch(clock()).toIso8601String());
        _status = _status.copyWith(clearError: true, waitingForNetwork: false);
      }
      return pushed && pulled;
    } on _HttpFailure catch (f) {
      if (f.status == 401) {
        _rejectedAuthToken = token;
        _status = _status.copyWith(lastError: sessionExpiredMessage, sessionExpired: true);
      } else {
        _status = _status.copyWith(lastError: f.message, waitingForNetwork: f.status == null);
      }
      return false;
    }
  }

  /* ---------------------------------------------------------------- push */

  Future<bool> _pushAll(String baseUrl, String token, {required bool ignoreBackoff}) async {
    final db = await DatabaseHelper.instance.database;
    for (var round = 0; round < 200; round++) {
      final now = clock();
      final rows = await db.query(
        'sync_changes',
        where: ignoreBackoff ? "status = 'pending'" : "status = 'pending' AND next_attempt_at <= ?",
        whereArgs: ignoreBackoff ? null : [now],
        orderBy: 'id ASC',
        limit: 1000,
      );
      if (rows.isEmpty) return true;

      // Coalesce per record; send its newest change, ordered by first change (FIFO),
      // so referenced records (accounts, categories) go before what references them.
      final groups = <String, _Group>{};
      for (final r in rows) {
        groups.putIfAbsent('${r['entity']}|${r['uid']}', () => _Group(r['entity'] as String, r['uid'] as String)).rows.add(r);
      }
      final ordered = groups.values.toList()..sort((a, b) => a.firstId.compareTo(b.firstId));
      final batch = ordered.take(_pushBatch).toList();

      final mutations = <Map<String, Object?>>[];
      final byMutation = <String, _Group>{};
      for (final g in batch) {
        final m = await _buildMutation(db, g);
        mutations.add(m);
        byMutation[m['mutationId'] as String] = g;
      }

      final res = await _request('POST', '$baseUrl/api/sync/v2/push', token, {'mutations': mutations}, onTransportFailure: () => _backoff(db, batch));
      final results = (res['results'] as List?) ?? const [];
      final seen = <String>{};
      var resolved = 0;
      for (final raw in results) {
        if (raw is! Map) continue;
        final r = raw.cast<String, Object?>();
        final g = byMutation[r['mutationId']];
        if (g == null) continue;
        seen.add(r['mutationId'] as String);
        if (r['status'] == 'applied' || r['status'] == 'conflict' || r['status'] == 'rejected') resolved++;
        await _applyResult(db, g, r);
      }
      // Anything the server did not answer for stays queued, with backoff.
      await _backoff(db, batch.where((g) => !seen.contains(g.latest['mutation_id'])).toList());
      // Everything in this round was deferred (e.g. waiting for a reference):
      // stop instead of spinning; the backoff schedules the next attempt.
      if (resolved == 0) return false;
    }
    return false;
  }

  Future<Map<String, Object?>> _buildMutation(Database db, _Group g) async {
    final latest = g.latest;
    final localId = latest['local_id'] as int?;
    final mutation = <String, Object?>{
      'mutationId': latest['mutation_id'],
      'entity': g.entity,
      'uid': g.uid,
      'clientUpdatedAtMs': latest['changed_at'],
    };
    if (g.entity == 'setting') {
      final rows = await db.query('settings', where: 'key = ?', whereArgs: [g.uid], limit: 1);
      mutation['op'] = 'upsert';
      mutation['baseVersion'] = await _settingVersion(db, g.uid);
      mutation['data'] = {'value': rows.isEmpty ? '' : '${rows.first['value']}', 'updated_at': latest['changed_at']};
      return mutation;
    }
    final table = kSyncedTables.firstWhere((t) => t.entity == g.entity).table;
    final rows = await db.query(table, where: 'uid = ?', whereArgs: [g.uid], limit: 1);
    if (latest['op'] == 'delete' || rows.isEmpty) {
      mutation['op'] = 'delete';
      mutation['baseVersion'] = 0; // the server resolves by time; deletes never lose data (tombstone snapshot)
      mutation['data'] = {if (g.legacy && localId != null) 'legacy_local_id': localId};
      return mutation;
    }
    final row = rows.first;
    mutation['op'] = 'upsert';
    mutation['baseVersion'] = row['server_version'] ?? 0;
    final data = await _toWire(db, g.entity, row, latest['changed_at'] as int);
    if (g.legacy) data['legacy_local_id'] = row['id'];
    mutation['data'] = data;
    return mutation;
  }

  Future<String?> _uidOf(Database db, String table, Object? localId) async {
    if (localId == null) return null;
    final r = await db.query(table, columns: ['uid'], where: 'id = ?', whereArgs: [localId], limit: 1);
    return r.isEmpty ? null : r.first['uid'] as String?;
  }

  bool _bool(Object? v) => v == true || v == 1 || v == '1';

  Future<Map<String, Object?>> _toWire(Database db, String entity, Map<String, Object?> r, int changedAt) async {
    final created = r['created_at'] as int? ?? changedAt;
    final updated = r['updated_at'] as int? ?? changedAt;
    switch (entity) {
      case 'account':
        return {
          'name': r['name'],
          'opening_balance': r['opening_balance'],
          'icon_code': r['icon_code'],
          'icon_font_family': r['icon_font_family'],
          'color_value': r['color_value'],
          'is_default': _bool(r['is_default']),
          'balance_mode': r['balance_mode'] ?? 'overall',
          'is_credit_card': _bool(r['is_credit_card']),
          'created_at': created,
          'updated_at': max(updated, changedAt),
        };
      case 'category':
        return {
          'name': r['name'],
          'icon_code': r['icon_code'],
          'icon_font_family': r['icon_font_family'],
          'color_value': r['color_value'],
          'is_default': _bool(r['is_default']),
          'monthly_budget': r['monthly_budget'],
          'sort_order': r['sort_order'] ?? 0,
          'type': r['type'] ?? 'expense',
          'created_at': created,
          'updated_at': max(updated, changedAt),
        };
      case 'expense':
        return {
          'amount': r['amount'],
          'category_uid': await _uidOf(db, 'categories', r['category_id']),
          'account_uid': await _uidOf(db, 'accounts', r['account_id']),
          'note': r['note'] ?? '',
          'date': r['date'],
          'time': r['time'],
          'created_at': created,
          'updated_at': updated,
        };
      case 'income':
        return {
          'amount': r['amount'],
          'account_uid': await _uidOf(db, 'accounts', r['account_id']),
          'category_uid': await _uidOf(db, 'categories', r['category_id']),
          'source_or_note': r['source_or_note'] ?? '',
          'date': r['date'],
          'time': r['time'],
          'created_at': created,
          'updated_at': updated,
        };
      case 'transfer':
        return {
          'amount': r['amount'],
          'from_account_uid': await _uidOf(db, 'accounts', r['from_account_id']),
          'to_account_uid': await _uidOf(db, 'accounts', r['to_account_id']),
          'note': r['note'] ?? '',
          'date': r['date'],
          'time': r['time'],
          'created_at': created,
          'updated_at': updated,
        };
    }
    throw StateError('unknown entity $entity');
  }

  Future<int> _settingVersion(Database db, String key) async {
    final v = await DatabaseHelper.instance.getSettingValue('sync_v2_setting_version:$key');
    return int.tryParse(v ?? '') ?? 0;
  }

  Future<void> _applyResult(Database db, _Group g, Map<String, Object?> r) async {
    final status = r['status'];
    final ids = g.ids;
    final ph = List.filled(ids.length, '?').join(',');
    if (status == 'applied' || status == 'conflict') {
      await db.transaction((txn) async {
        await txn.execute('UPDATE sync_runtime SET applying_remote = 1 WHERE id = 1');
        try {
          if (status == 'conflict' && r['server'] is Map) {
            await _logConflict(txn, g, (r['server'] as Map).cast<String, Object?>());
            await _applyRemote(txn, (r['server'] as Map).cast<String, Object?>());
          } else if (status == 'applied') {
            await _setVersion(txn, g.entity, g.uid, (r['version'] as num?)?.toInt() ?? 0);
          }
          // Remove exactly the acknowledged rows; later edits stay queued.
          await txn.delete('sync_changes', where: 'id IN ($ph)', whereArgs: ids);
        } finally {
          await txn.execute('UPDATE sync_runtime SET applying_remote = 0 WHERE id = 1');
        }
      });
    } else if (status == 'rejected') {
      await db.rawUpdate(
        "UPDATE sync_changes SET status = 'quarantined', last_error = ? WHERE id IN ($ph)",
        ['${r['error'] ?? 'rejected by server'}', ...ids],
      );
    } else {
      await _backoff(db, [g], error: '${r['error'] ?? status}');
    }
  }

  Future<void> _setVersion(DatabaseExecutor txn, String entity, String uid, int version) async {
    if (entity == 'setting') {
      await txn.insert('settings', {'key': 'sync_v2_setting_version:$uid', 'value': '$version'},
          conflictAlgorithm: ConflictAlgorithm.replace);
      return;
    }
    final table = kSyncedTables.firstWhere((t) => t.entity == entity).table;
    await txn.update(table, {'server_version': version}, where: 'uid = ?', whereArgs: [uid]);
  }

  Future<void> _logConflict(DatabaseExecutor txn, _Group g, Map<String, Object?> server) async {
    Map<String, Object?>? local;
    if (g.entity == 'setting') {
      final rows = await txn.query('settings', where: 'key = ?', whereArgs: [g.uid], limit: 1);
      if (rows.isNotEmpty) local = rows.first;
    } else {
      final table = kSyncedTables.firstWhere((t) => t.entity == g.entity).table;
      final rows = await txn.query(table, where: 'uid = ?', whereArgs: [g.uid], limit: 1);
      if (rows.isNotEmpty) local = rows.first;
    }
    await txn.insert('sync_conflicts', {
      'entity': g.entity,
      'uid': g.uid,
      'local_json': local == null ? null : jsonEncode(local),
      'server_json': jsonEncode(server),
      'created_at': clock(),
    });
  }

  Future<void> _backoff(Database db, List<_Group> groups, {String? error}) async {
    for (final g in groups) {
      final ids = g.ids;
      final attempts = ((g.latest['attempts'] as int?) ?? 0) + 1;
      final baseMs = min(15 * 60 * 1000, 5000 * pow(2, min(attempts - 1, 10)).toInt());
      final delay = (baseMs * (0.7 + _jitter.nextDouble() * 0.6)).round();
      await db.rawUpdate(
        'UPDATE sync_changes SET attempts = attempts + 1, next_attempt_at = ?, last_error = COALESCE(?, last_error) '
        'WHERE id IN (${List.filled(ids.length, '?').join(',')})',
        [clock() + delay, error, ...ids],
      );
    }
  }

  /* ---------------------------------------------------------------- pull */

  static const List<String> _applyOrder = ['account', 'category', 'expense', 'income', 'transfer', 'setting'];

  Future<bool> _pullAll(String baseUrl, String token) async {
    final helper = DatabaseHelper.instance;
    final db = await helper.database;
    var cursor = await helper.getSettingValue('sync_v2_cursor');
    var first = true;
    for (var page = 0; page < 500; page++) {
      final q = <String>['limit=500'];
      if (cursor != null && cursor.isNotEmpty) q.add('cursor=${Uri.encodeQueryComponent(cursor)}');
      if (first && cursor != null) q.add('resume=1');
      first = false;
      final res = await _request('GET', '$baseUrl/api/sync/v2/pull?${q.join('&')}', token, null);
      final changes = ((res['changes'] as List?) ?? const []).whereType<Map>().map((m) => m.cast<String, Object?>()).toList();

      await db.transaction((txn) async {
        await txn.execute('UPDATE sync_runtime SET applying_remote = 1 WHERE id = 1');
        try {
          final upserts = changes.where((c) => c['deleted'] != true).toList()
            ..sort((a, b) => _applyOrder.indexOf('${a['entity']}').compareTo(_applyOrder.indexOf('${b['entity']}')));
          final deletes = changes.where((c) => c['deleted'] == true).toList()
            ..sort((a, b) => _applyOrder.indexOf('${b['entity']}').compareTo(_applyOrder.indexOf('${a['entity']}')));
          for (final c in [...upserts, ...deletes]) {
            await _applyRemote(txn, c, skipIfPending: true);
          }
          final next = res['cursor'];
          if (next is String && next.isNotEmpty) {
            await txn.insert('settings', {'key': 'sync_v2_cursor', 'value': next}, conflictAlgorithm: ConflictAlgorithm.replace);
          }
        } finally {
          await txn.execute('UPDATE sync_runtime SET applying_remote = 0 WHERE id = 1');
        }
      });
      cursor = res['cursor'] as String? ?? cursor;
      if (res['hasMore'] != true) return true;
    }
    return true;
  }

  Future<int?> _localIdOf(DatabaseExecutor txn, String table, Object? uid) async {
    if (uid == null) return null;
    final r = await txn.query(table, columns: ['id'], where: 'uid = ?', whereArgs: [uid], limit: 1);
    return r.isEmpty ? null : r.first['id'] as int;
  }

  /// Applies one server record locally. Local unsynced edits take precedence
  /// (they are pushed next and the server arbitrates by version and time).
  Future<void> _applyRemote(DatabaseExecutor txn, Map<String, Object?> c, {bool skipIfPending = false}) async {
    final entity = '${c['entity']}';
    final uid = '${c['uid']}';
    final version = (c['version'] as num?)?.toInt() ?? 0;
    if (skipIfPending) {
      final pending = Sqflite.firstIntValue(await txn.rawQuery(
              'SELECT COUNT(*) FROM sync_changes WHERE entity = ? AND uid = ?', [entity, uid])) ??
          0;
      if (pending > 0) return;
    }
    final data = (c['data'] is Map) ? (c['data'] as Map).cast<String, Object?>() : <String, Object?>{};

    if (entity == 'setting') {
      if (c['deleted'] == true || !kSyncedSettingKeys.contains(uid)) return;
      await txn.insert('settings', {'key': uid, 'value': '${data['value'] ?? ''}'}, conflictAlgorithm: ConflictAlgorithm.replace);
      await _setVersion(txn, entity, uid, version);
      return;
    }
    final spec = kSyncedTables.where((t) => t.entity == entity);
    if (spec.isEmpty) return;
    final table = spec.first.table;
    final existing = await txn.query(table, columns: ['id', 'server_version'], where: 'uid = ?', whereArgs: [uid], limit: 1);

    if (c['deleted'] == true) {
      if (existing.isEmpty) return;
      try {
        await txn.delete(table, where: 'uid = ?', whereArgs: [uid]);
      } on DatabaseException {
        // Still referenced locally (e.g. a category with expenses): keep it.
      }
      return;
    }
    if (existing.isNotEmpty && ((existing.first['server_version'] as int?) ?? 0) >= version && version > 0) return;

    Map<String, Object?> row;
    switch (entity) {
      case 'account':
        row = {
          'name': data['name'],
          'opening_balance': data['opening_balance'],
          'icon_code': data['icon_code'],
          'icon_font_family': data['icon_font_family'],
          'color_value': data['color_value'],
          'is_default': data['is_default'] == true ? 1 : 0,
          'balance_mode': data['balance_mode'],
          'is_credit_card': data['is_credit_card'] == true ? 1 : 0,
          'created_at': data['created_at'],
          'updated_at': data['updated_at'],
        };
      case 'category':
        row = {
          'name': data['name'],
          'icon_code': data['icon_code'],
          'icon_font_family': data['icon_font_family'],
          'color_value': data['color_value'],
          'is_default': data['is_default'] == true ? 1 : 0,
          'monthly_budget': data['monthly_budget'],
          'sort_order': data['sort_order'],
          'type': data['type'],
          'created_at': data['created_at'],
          'updated_at': data['updated_at'],
        };
      case 'expense':
        final cat = await _localIdOf(txn, 'categories', data['category_uid']);
        if (cat == null) return _unapplied(txn, c, 'category not on this device');
        row = {
          'amount': data['amount'],
          'category_id': cat,
          'account_id': await _localIdOf(txn, 'accounts', data['account_uid']),
          'note': data['note'],
          'date': data['date'],
          'time': data['time'],
          'created_at': data['created_at'],
          'updated_at': data['updated_at'],
        };
      case 'income':
        final acct = await _localIdOf(txn, 'accounts', data['account_uid']);
        if (acct == null) return _unapplied(txn, c, 'account not on this device');
        row = {
          'amount': data['amount'],
          'account_id': acct,
          'category_id': await _localIdOf(txn, 'categories', data['category_uid']),
          'source_or_note': data['source_or_note'],
          'date': data['date'],
          'time': data['time'],
          'created_at': data['created_at'],
          'updated_at': data['updated_at'],
        };
      case 'transfer':
        final from = await _localIdOf(txn, 'accounts', data['from_account_uid']);
        final to = await _localIdOf(txn, 'accounts', data['to_account_uid']);
        if (from == null || to == null) return _unapplied(txn, c, 'account not on this device');
        row = {
          'amount': data['amount'],
          'from_account_id': from,
          'to_account_id': to,
          'note': data['note'],
          'date': data['date'],
          'time': data['time'],
          'created_at': data['created_at'],
          'updated_at': data['updated_at'],
        };
      default:
        return;
    }
    row['server_version'] = version;
    if (existing.isNotEmpty) {
      await txn.update(table, row, where: 'uid = ?', whereArgs: [uid]);
    } else {
      await txn.insert(table, {...row, 'uid': uid});
    }
  }

  /// A server record that can't be stored yet is kept, never dropped.
  Future<void> _unapplied(DatabaseExecutor txn, Map<String, Object?> c, String reason) async {
    await txn.insert('sync_conflicts', {
      'entity': '${c['entity']}',
      'uid': '${c['uid']}',
      'local_json': jsonEncode({'unapplied': reason}),
      'server_json': jsonEncode(c),
      'created_at': clock(),
    });
  }

  /* ---------------------------------------------------------------- integrity */

  /// Compares every record on this phone with the server, by UID and version.
  Future<IntegrityReport> integrityReport() async {
    final helper = DatabaseHelper.instance;
    final settings = await helper.getSettings();
    final token = settings.authToken;
    if (token == null || token.isEmpty) throw StateError('Sign in to verify sync.');
    final baseUrl = settings.backendUrl.trim().replaceAll(RegExp(r'/+$'), '').replaceFirst(RegExp(r'/api$'), '');
    final res = await _request('GET', '$baseUrl/api/sync/v2/inventory', token, null);
    final server = <String, ({int version, bool deleted})>{};
    var serverDupes = 0;
    for (final raw in (res['items'] as List? ?? const [])) {
      if (raw is! Map) continue;
      final key = '${raw['entity']}:${raw['uid']}';
      final deleted = raw['deleted'] == true;
      if (!deleted && server.containsKey(key) && !server[key]!.deleted) serverDupes++;
      if (!deleted || !server.containsKey(key)) {
        server[key] = (version: (raw['version'] as num?)?.toInt() ?? 0, deleted: deleted);
      }
    }

    final db = await helper.database;
    final local = <String, int>{};
    var localDupes = 0;
    for (final t in kSyncedTables) {
      for (final r in await db.query(t.table, columns: ['uid', 'server_version'])) {
        final key = '${t.entity}:${r['uid']}';
        if (local.containsKey(key)) localDupes++;
        local[key] = (r['server_version'] as int?) ?? 0;
      }
    }
    final pendingKeys = <String>{};
    final failedKeys = <String>{};
    for (final r in await db.query('sync_changes', columns: ['entity', 'uid', 'status'])) {
      final key = '${r['entity']}:${r['uid']}';
      (r['status'] == 'quarantined' ? failedKeys : pendingKeys).add(key);
    }

    final missing = <String>[];
    final mismatch = <String>[];
    var verified = 0;
    for (final e in local.entries) {
      if (pendingKeys.contains(e.key) || failedKeys.contains(e.key)) continue;
      final s = server[e.key];
      if (s == null || s.deleted) {
        missing.add(e.key);
      } else if (s.version != e.value) {
        mismatch.add(e.key);
      } else {
        verified++;
      }
    }
    final serverOnly = server.entries
        .where((e) => !e.value.deleted && !e.key.startsWith('setting:') && !local.containsKey(e.key) && !pendingKeys.contains(e.key))
        .map((e) => e.key)
        .toList();

    return IntegrityReport(
      localRecords: local.length,
      serverRecords: server.values.where((v) => !v.deleted).length,
      pending: pendingKeys.length,
      failed: failedKeys.length,
      verified: verified,
      missingOnServer: missing,
      serverOnly: serverOnly,
      versionMismatch: mismatch,
      duplicateUids: localDupes + serverDupes,
      v1ClearAllPending: await helper.getSettingValue('sync_v1_pending_clear_all') == 'true',
      generatedAt: DateTime.fromMillisecondsSinceEpoch(clock()),
    );
  }

  /// Re-queues records the server is missing. Never deletes anything.
  Future<int> recoverMissing(IntegrityReport report) async {
    final db = await DatabaseHelper.instance.database;
    var n = 0;
    for (final key in report.missingOnServer) {
      final i = key.indexOf(':');
      final entity = key.substring(0, i);
      final uid = key.substring(i + 1);
      final table = kSyncedTables.firstWhere((t) => t.entity == entity).table;
      final rows = await db.query(table, columns: ['id'], where: 'uid = ?', whereArgs: [uid], limit: 1);
      if (rows.isEmpty) continue;
      // A missing record must be re-created: base it on version 0 again.
      await db.transaction((txn) async {
        await txn.execute('UPDATE sync_runtime SET applying_remote = 1 WHERE id = 1');
        await txn.update(table, {'server_version': 0}, where: 'uid = ?', whereArgs: [uid]);
        await txn.execute('UPDATE sync_runtime SET applying_remote = 0 WHERE id = 1');
        await txn.insert('sync_changes', {
          'entity': entity,
          'uid': uid,
          'op': 'upsert',
          'local_id': rows.first['id'],
          'mutation_id': uuidV4(),
          'changed_at': clock(),
        });
      });
      n++;
    }
    scheduleBackgroundPush(delay: const Duration(milliseconds: 300));
    return n;
  }

  /// Puts records the server rejected back in the queue (after the user fixed them).
  Future<void> retryFailed() async {
    final db = await DatabaseHelper.instance.database;
    await db.rawUpdate("UPDATE sync_changes SET status = 'pending', attempts = 0, next_attempt_at = 0 WHERE status = 'quarantined'");
    scheduleBackgroundPush(delay: const Duration(milliseconds: 300));
  }

  /* ---------------------------------------------------------------- http */

  Future<Map<String, Object?>> _request(
    String method,
    String url,
    String token,
    Object? body, {
    Future<void> Function()? onTransportFailure,
  }) async {
    final uri = Uri.parse(url);
    final headers = {
      'Content-Type': 'application/json; charset=utf-8',
      'Accept': 'application/json',
      'Authorization': 'Bearer $token',
    };
    final encoded = body == null ? null : jsonEncode(body);
    ({int statusCode, String body}) res;
    try {
      if (customHttp != null) {
        res = await customHttp!(method, uri, headers, encoded);
      } else {
        final client = HttpClient()..connectionTimeout = const Duration(seconds: 30);
        try {
          final req = method == 'GET' ? await client.getUrl(uri) : await client.postUrl(uri);
          headers.forEach(req.headers.set);
          if (encoded != null) req.add(utf8.encode(encoded));
          final resp = await req.close().timeout(_requestTimeout);
          res = (statusCode: resp.statusCode, body: await resp.transform(utf8.decoder).join());
        } finally {
          client.close(force: true);
        }
      }
    } catch (e) {
      await onTransportFailure?.call();
      throw _HttpFailure(null, 'No connection to the server. Your changes are saved on this phone.');
    }
    if (res.statusCode == 401 || res.statusCode == 403) {
      throw _HttpFailure(401, sessionExpiredMessage);
    }
    if (res.statusCode < 200 || res.statusCode >= 300) {
      await onTransportFailure?.call();
      throw _HttpFailure(res.statusCode,
          res.statusCode >= 500 ? 'The server is waking up or unavailable. Will retry automatically.' : 'Server returned ${res.statusCode}. Will retry.');
    }
    try {
      final decoded = jsonDecode(res.body);
      if (decoded is Map) return decoded.cast<String, Object?>();
    } catch (_) {}
    await onTransportFailure?.call();
    throw _HttpFailure(res.statusCode, 'Unexpected server response. Will retry.');
  }
}
