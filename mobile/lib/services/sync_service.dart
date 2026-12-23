import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';

import '../core/database/database_helper.dart';
import '../sync/historical_migration.dart';
import '../sync/sync_checksum.dart';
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

/// Accurate Phase 14 synchronisation lifecycle states.
enum SyncPhase {
  pending,
  synchronising,
  partiallySynchronised,
  failed,
  verificationRequired,
  fullySynchronised,
}

/// Detailed outcome returned by [SyncService.flushPendingDetailed] so the UI can
/// explain the exact reason sync paused (offline vs waking server vs expired session)
/// instead of misleadingly saying "Offline" for every failure.
class SyncPushOutcome {
  final bool ok;
  final bool isOffline;
  final bool sessionExpired;
  final bool serverWakingUp;
  final bool cloudSyncDisabled;
  final int remainingCount;
  final int failedCount;
  final String message;

  const SyncPushOutcome({
    required this.ok,
    this.isOffline = false,
    this.sessionExpired = false,
    this.serverWakingUp = false,
    this.cloudSyncDisabled = false,
    this.remainingCount = 0,
    this.failedCount = 0,
    required this.message,
  });
}

class SyncStatusInfo {
  final int pendingCount;
  final int failedCount;
  final int deadLetterCount;
  final int quarantinedCount;
  final int conflictCount;
  final int verifiedCount;
  final int totalLocalRecords;
  final int totalCloudRecords;
  final int missingCount;
  final int duplicateCount;
  final bool isSyncing;
  final bool waitingForNetwork;
  final bool sessionExpired;

  /// The server is starting up: nothing went wrong.
  final bool serverWakingUp;

  /// Everything in the account's cloud copy has been fetched to this phone once.
  final bool restored;
  final SyncPhase phase;
  final DateTime? lastSyncAt;
  final DateTime? lastVerifiedAt;
  final DateTime? lastReconciledAt;
  final String? migrationStatus;
  final int migrationTotalIdentified;
  final int migrationMigratedCount;
  final int migrationVerifiedCount;
  final String? lastError;

  const SyncStatusInfo({
    this.pendingCount = 0,
    this.failedCount = 0,
    this.deadLetterCount = 0,
    this.quarantinedCount = 0,
    this.conflictCount = 0,
    this.verifiedCount = 0,
    this.totalLocalRecords = 0,
    this.totalCloudRecords = 0,
    this.missingCount = 0,
    this.duplicateCount = 0,
    this.isSyncing = false,
    this.waitingForNetwork = false,
    this.sessionExpired = false,
    this.serverWakingUp = false,
    this.restored = true,
    this.phase = SyncPhase.pending,
    this.lastSyncAt,
    this.lastVerifiedAt,
    this.lastReconciledAt,
    this.migrationStatus,
    this.migrationTotalIdentified = 0,
    this.migrationMigratedCount = 0,
    this.migrationVerifiedCount = 0,
    this.lastError,
  });

  /// The last attempt ended in an error that waiting for a connection does not explain.
  bool get _lastAttemptFailed => lastError != null && lastError!.isNotEmpty && !waitingForNetwork && !serverWakingUp;

  /// Synced, Syncing, Pending or Failed. "Synced" is shown only once the server has
  /// confirmed that it holds every record on this phone.
  String get statusText {
    if (isSyncing || phase == SyncPhase.synchronising) return 'Syncing';
    if (sessionExpired || failedCount > 0 || deadLetterCount > 0 || quarantinedCount > 0 || conflictCount > 0) return 'Failed';
    if ((pendingCount > 0 || !restored) && _lastAttemptFailed) return 'Failed';
    return phase == SyncPhase.fullySynchronised && restored ? 'Synced' : 'Pending';
  }

  /// Never reports 100% unless all verification checks pass cleanly.
  double get completionPercent {
    if (totalLocalRecords == 0) {
      return phase == SyncPhase.fullySynchronised ? 100.0 : 0.0;
    }
    final is100 = phase == SyncPhase.fullySynchronised &&
        pendingCount == 0 &&
        failedCount == 0 &&
        deadLetterCount == 0 &&
        quarantinedCount == 0 &&
        conflictCount == 0 &&
        missingCount == 0 &&
        duplicateCount == 0 &&
        verifiedCount >= totalLocalRecords;
    if (is100) return 100.0;
    final ratio = (verifiedCount / totalLocalRecords * 100.0).clamp(0.0, 99.9);
    return double.parse(ratio.toStringAsFixed(1));
  }

  /// One-line state for settings & banners.
  String get label {
    if (sessionExpired) return 'Sign in again to resume sync';
    String records(int n) => '$n change${n == 1 ? '' : 's'}';
    final detail = switch (statusText) {
      'Syncing' => restored ? null : 'restoring your data',
      'Failed' when failedCount > 0 => '${records(failedCount)} need attention',
      'Failed' when conflictCount > 0 => '${records(conflictCount)} also edited elsewhere, choose which to keep',
      'Failed' when !restored => "your data isn't restored yet. $lastError",
      'Failed' when pendingCount > 0 => '${records(pendingCount)} saved on this phone. $lastError',
      'Failed' => 'some records need attention',
      'Pending' when !restored => waitingForNetwork ? 'your data is restored when there is a connection' : 'restoring your data',
      'Pending' when pendingCount > 0 =>
        '${records(pendingCount)} saved on this phone · ${waitingForNetwork ? 'waiting for connection' : (serverWakingUp ? 'server is starting' : 'waiting to sync')}',
      'Pending' => lastSyncAt == null ? 'not synced yet' : 'checking the cloud copy',
      _ => null,
    };
    return detail == null ? statusText : '$statusText · $detail';
  }

  SyncStatusInfo copyWith({
    int? pendingCount,
    int? failedCount,
    int? deadLetterCount,
    int? quarantinedCount,
    int? conflictCount,
    int? verifiedCount,
    int? totalLocalRecords,
    int? totalCloudRecords,
    int? missingCount,
    int? duplicateCount,
    bool? isSyncing,
    bool? waitingForNetwork,
    bool? sessionExpired,
    bool? serverWakingUp,
    bool? restored,
    SyncPhase? phase,
    DateTime? lastSyncAt,
    DateTime? lastVerifiedAt,
    DateTime? lastReconciledAt,
    String? migrationStatus,
    int? migrationTotalIdentified,
    int? migrationMigratedCount,
    int? migrationVerifiedCount,
    String? lastError,
    bool clearError = false,
  }) {
    return SyncStatusInfo(
      pendingCount: pendingCount ?? this.pendingCount,
      failedCount: failedCount ?? this.failedCount,
      deadLetterCount: deadLetterCount ?? this.deadLetterCount,
      quarantinedCount: quarantinedCount ?? this.quarantinedCount,
      conflictCount: conflictCount ?? this.conflictCount,
      verifiedCount: verifiedCount ?? this.verifiedCount,
      totalLocalRecords: totalLocalRecords ?? this.totalLocalRecords,
      totalCloudRecords: totalCloudRecords ?? this.totalCloudRecords,
      missingCount: missingCount ?? this.missingCount,
      duplicateCount: duplicateCount ?? this.duplicateCount,
      isSyncing: isSyncing ?? this.isSyncing,
      waitingForNetwork: waitingForNetwork ?? this.waitingForNetwork,
      sessionExpired: sessionExpired ?? this.sessionExpired,
      serverWakingUp: serverWakingUp ?? this.serverWakingUp,
      restored: restored ?? this.restored,
      phase: phase ?? this.phase,
      lastSyncAt: lastSyncAt ?? this.lastSyncAt,
      lastVerifiedAt: lastVerifiedAt ?? this.lastVerifiedAt,
      lastReconciledAt: lastReconciledAt ?? this.lastReconciledAt,
      migrationStatus: migrationStatus ?? this.migrationStatus,
      migrationTotalIdentified: migrationTotalIdentified ?? this.migrationTotalIdentified,
      migrationMigratedCount: migrationMigratedCount ?? this.migrationMigratedCount,
      migrationVerifiedCount: migrationVerifiedCount ?? this.migrationVerifiedCount,
      lastError: clearError ? null : (lastError ?? this.lastError),
    );
  }
}

/// Result of verifying every local record against MongoDB by permanent UUID v7,
/// optimistic version, canonical SHA-256 checksum, and relationship integrity.
class IntegrityReport {
  final int localRecords;
  final int serverRecords;
  final int pending;
  final int failed;
  final int deadLettered;
  final int quarantinedLocal;
  final int verified;
  final int openConflicts;
  final List<String> missingOnServer; // entity:uid
  final List<String> serverOnly; // entity:uid
  final List<String> versionMismatch; // entity:uid
  final List<String> checksumMismatch; // entity:uid
  final List<String> relationshipErrors; // entity:uid
  final int duplicateUids;
  final bool v1ClearAllPending;
  final SyncPhase phase;
  final DateTime? lastSyncAt;
  final DateTime? lastVerifiedAt;
  final DateTime? lastReconciledAt;
  final String? migrationStatus;
  final int migrationTotalIdentified;
  final int migrationMigratedCount;
  final int migrationVerifiedCount;
  final DateTime generatedAt;

  const IntegrityReport({
    required this.localRecords,
    required this.serverRecords,
    required this.pending,
    required this.failed,
    this.deadLettered = 0,
    this.quarantinedLocal = 0,
    required this.verified,
    this.openConflicts = 0,
    required this.missingOnServer,
    required this.serverOnly,
    required this.versionMismatch,
    this.checksumMismatch = const [],
    this.relationshipErrors = const [],
    required this.duplicateUids,
    required this.v1ClearAllPending,
    this.phase = SyncPhase.verificationRequired,
    this.lastSyncAt,
    this.lastVerifiedAt,
    this.lastReconciledAt,
    this.migrationStatus,
    this.migrationTotalIdentified = 0,
    this.migrationMigratedCount = 0,
    this.migrationVerifiedCount = 0,
    required this.generatedAt,
  });

  bool get healthy =>
      missingOnServer.isEmpty &&
      versionMismatch.isEmpty &&
      checksumMismatch.isEmpty &&
      relationshipErrors.isEmpty &&
      duplicateUids == 0 &&
      failed == 0 &&
      deadLettered == 0 &&
      quarantinedLocal == 0 &&
      openConflicts == 0 &&
      verified == localRecords;

  double get completionPercent {
    if (localRecords == 0) return healthy ? 100.0 : 0.0;
    if (healthy && pending == 0) return 100.0;
    final ratio = (verified / localRecords * 100.0).clamp(0.0, 99.9);
    return double.parse(ratio.toStringAsFixed(1));
  }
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

/// Zero-data-loss bidirectional sync & verification engine (protocol v2).
class SyncService with ChangeNotifier {
  static final SyncService instance = SyncService._internal();
  SyncService._internal();

  static const Duration _defaultDebounce = Duration(milliseconds: 800);
  static const Duration _periodicInterval = Duration(seconds: 60);
  static const int _pushBatch = 100;
  static const int _maxNonNetworkAttempts = 8;
  static const int _staleLockMs = 5 * 60 * 1000;
  static const Duration _requestTimeout = Duration(seconds: 70);

  @visibleForTesting
  bool allowInTests = false;
  @visibleForTesting
  SyncHttp? customHttp;
  @visibleForTesting
  int Function() clock = () => DateTime.now().millisecondsSinceEpoch;

  final Random _jitter = Random();
  Timer? _debounceTimer;
  Timer? _periodicTimer;
  Timer? _retryTimer;
  HttpClient? _client;
  bool _changedInCycle = false;
  int? _lastVerifyAttemptMs;
  bool _lastVerifyOk = false;
  bool _isStarted = false;
  bool _isSyncing = false;
  String? _rejectedAuthToken;
  bool _missingToken = false;
  bool _cloudSyncDisabled = false;
  bool _serverWakingUp = false;
  SyncStatusInfo _status = const SyncStatusInfo();

  static const String sessionExpiredMessage =
      'Your session has expired or needs sign-in. Sign in again to resume cloud sync (local data is safe).';

  bool get sessionExpired => _rejectedAuthToken != null || _missingToken;

  void onSessionUpdated() {
    _rejectedAuthToken = null;
    _missingToken = false;
    _serverWakingUp = false;
    _status = _status.copyWith(sessionExpired: false, clearError: true);
    notifyListeners();
    scheduleBackgroundPush(delay: const Duration(milliseconds: 400));
  }
  SyncStatusInfo get status => _status;
  int get pendingCount => _status.pendingCount;
  bool get isSyncing => _isSyncing;
  DateTime? get lastSyncAt => _status.lastSyncAt;
  String? get lastError => _status.lastError;

  bool get _isBlockedInTestEnv => !kIsWeb && !allowInTests && Platform.environment.containsKey('FLUTTER_TEST');

  /// Goes up whenever records arrive from the cloud, so open screens can reload.
  final ValueNotifier<int> dataRevision = ValueNotifier(0);
  bool _paused = false;

  /// Runs [change] while no sync is running or can start: the data on this phone
  /// changes hands. Afterwards the status starts afresh for whoever is signed in.
  Future<T> whilePaused<T>(Future<T> Function() change) async {
    _paused = true;
    _debounceTimer?.cancel();
    _retryTimer?.cancel();
    try {
      while (_inflight != null) {
        try {
          await _inflight;
        } catch (_) {}
      }
      return await change();
    } finally {
      _paused = false;
      _rejectedAuthToken = null;
      _missingToken = false;
      _serverWakingUp = false;
      _lastVerifyAttemptMs = null;
      _status = const SyncStatusInfo();
      await refreshStatus();
      dataRevision.value++;
    }
  }

  /// Uploads everything and has the server confirm it holds every record.
  Future<SyncPushOutcome> uploadAndVerify() async {
    final helper = DatabaseHelper.instance;
    SyncPushOutcome notYet(String message, {int missing = 0}) {
      final s = _status;
      return SyncPushOutcome(
        ok: false,
        isOffline: s.waitingForNetwork,
        remainingCount: max(1, s.pendingCount + s.failedCount + s.conflictCount + missing),
        failedCount: s.failedCount,
        message: message,
      );
    }

    if (!await helper.hasExistingLocalUserData() && await helper.getOpenChangeCount() == 0) {
      return const SyncPushOutcome(ok: true, message: 'Nothing to upload.');
    }
    var sent = await flushPendingDetailed(ignoreBackoff: true);
    for (var attempt = 0; attempt < 2; attempt++) {
      if (!sent.ok || await helper.getOpenChangeCount() > 0) return notYet(sent.ok ? _status.label : sent.message);
      final IntegrityReport report;
      try {
        report = await integrityReport();
      } catch (e) {
        return notYet(e is _HttpFailure ? e.message : 'The cloud copy could not be checked. Try again.');
      }
      if (report.healthy) return const SyncPushOutcome(ok: true, message: 'Everything is in the cloud.');
      if (report.missingOnServer.isEmpty || attempt > 0) {
        return notYet('Some records do not match the cloud copy yet.', missing: report.localRecords - report.verified);
      }
      await _requeue(report.missingOnServer);
      sent = await flushPendingDetailed(ignoreBackoff: true);
    }
    return notYet(sent.message);
  }

  void start() {
    if (_isBlockedInTestEnv || _isStarted) return;
    _isStarted = true;
    DatabaseHelper.instance.onSyncQueueChanged = () => scheduleBackgroundPush();
    unawaited(refreshStatus());
    unawaited(_retryConnectionFailuresNow());
    _periodicTimer?.cancel();
    _periodicTimer = Timer.periodic(_periodicInterval, (_) => unawaited(flushPending()));
    scheduleBackgroundPush(delay: const Duration(milliseconds: 1500));
  }

  void stop() {
    _debounceTimer?.cancel();
    _periodicTimer?.cancel();
    _retryTimer?.cancel();
    _retryTimer = null;
    _dropClient();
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
    _paused = false;
    _inflight = null;
    _changedInCycle = false;
    _lastVerifyAttemptMs = null;
    _lastVerifyOk = false;
    _rejectedAuthToken = null;
    _missingToken = false;
    _cloudSyncDisabled = false;
    _serverWakingUp = false;
    _status = const SyncStatusInfo();
    DatabaseHelper.instance.onSyncQueueChanged = null;
  }

  SyncPhase _computePhase({
    required bool isSyncing,
    required int pending,
    required int failed,
    required int deadLetter,
    required int quarantinedLocal,
    required int conflicts,
    required int verifiedCount,
    required int totalLocal,
    required int missing,
    required int duplicates,
    required DateTime? lastSyncAt,
    required DateTime? lastVerifiedAt,
  }) {
    if (isSyncing) return SyncPhase.synchronising;
    if (failed > 0 || deadLetter > 0 || quarantinedLocal > 0) return SyncPhase.failed;
    if (conflicts > 0 || missing > 0 || duplicates > 0) return SyncPhase.partiallySynchronised;
    if (pending > 0) {
      return (verifiedCount > 0 || lastVerifiedAt != null)
          ? SyncPhase.partiallySynchronised
          : SyncPhase.pending;
    }
    if (lastVerifiedAt != null && verifiedCount >= totalLocal && (totalLocal > 0 || lastSyncAt != null)) {
      return SyncPhase.fullySynchronised;
    }
    if (lastSyncAt != null) return SyncPhase.verificationRequired;
    return SyncPhase.pending;
  }

  Future<void> refreshStatus() async {
    try {
      final helper = DatabaseHelper.instance;
      final db = await helper.database;
      final pending = await helper.getPendingSyncCount();
      final rejected = Sqflite.firstIntValue(
            await db.rawQuery("SELECT COUNT(DISTINCT entity || ':' || uid) FROM sync_changes WHERE status = 'quarantined'"),
          ) ??
          0;
      final deadLetter = await helper.getDeadLetterCount();
      final quarantinedLocal = await helper.getQuarantinedCount();
      final conflicts = await helper.getOpenConflictCount();
      final counts = await helper.getLocalRecordCounts();
      final totalLocal = counts['total'] ?? 0;

      // Count local records confirmed persisted (version > 0 & canonical checksum matches last_synced_checksum)
      var verifiedCount = 0;
      for (final t in kSyncedTables) {
        final v = Sqflite.firstIntValue(
              await db.rawQuery(
                "SELECT COUNT(*) FROM ${t.table} WHERE COALESCE(is_deleted, 0) = 0 AND server_version > 0 AND (last_synced_checksum IS NULL OR last_synced_checksum = checksum)",
              ),
            ) ??
            0;
        verifiedCount += v;
      }

      final lastSyncRaw = await helper.getSettingValue('sync_last_success_at');
      final lastVerRaw = await helper.getSettingValue('sync_last_verified_at');
      final lastRecRaw = await helper.getSettingValue('sync_last_reconciliation_at');
      final lastSyncAt = lastSyncRaw != null ? DateTime.tryParse(lastSyncRaw) : null;
      final lastVerifiedAt = lastVerRaw != null ? DateTime.tryParse(lastVerRaw) : null;
      final lastReconciledAt = lastRecRaw != null ? DateTime.tryParse(lastRecRaw) : null;

      final mig = await HistoricalMigrationService.getLatestMigrationRun(db);
      final migStatus = mig?['status'] as String?;
      final migTotal = (mig?['total_identified'] as int?) ?? 0;
      final migMigrated = (mig?['migrated_count'] as int?) ?? verifiedCount;
      final migVerified = (mig?['verified_count'] as int?) ?? verifiedCount;

      final signedIn = ((await helper.getSettingValue('auth_user_id')) ?? '').isNotEmpty;
      final restored = !signedIn || await helper.getSettingValue('sync_v2_bootstrapped') == 'true';

      final phase = _computePhase(
        isSyncing: _isSyncing,
        pending: pending,
        failed: rejected,
        deadLetter: deadLetter,
        quarantinedLocal: quarantinedLocal,
        conflicts: conflicts,
        verifiedCount: verifiedCount,
        totalLocal: totalLocal,
        missing: _status.missingCount,
        duplicates: _status.duplicateCount,
        lastSyncAt: lastSyncAt,
        lastVerifiedAt: lastVerifiedAt,
      );

      _status = _status.copyWith(
        pendingCount: pending,
        failedCount: rejected + deadLetter,
        deadLetterCount: deadLetter,
        quarantinedCount: quarantinedLocal,
        conflictCount: conflicts,
        verifiedCount: verifiedCount,
        totalLocalRecords: totalLocal,
        phase: phase,
        restored: restored,
        serverWakingUp: _serverWakingUp,
        sessionExpired: sessionExpired,
        lastSyncAt: lastSyncAt,
        lastVerifiedAt: lastVerifiedAt,
        lastReconciledAt: lastReconciledAt,
        migrationStatus: migStatus,
        migrationTotalIdentified: migTotal,
        migrationMigratedCount: migMigrated,
        migrationVerifiedCount: migVerified,
      );
      notifyListeners();
    } catch (_) {}
  }

  void scheduleBackgroundPush({Duration delay = _defaultDebounce}) {
    if (_isBlockedInTestEnv) return;
    unawaited(refreshStatus());
    _debounceTimer?.cancel();
    _debounceTimer = Timer(delay, () async {
      // An edit made while a sync is running gets its own run right after it,
      // instead of waiting for the next periodic one.
      try {
        await _inflight;
      } catch (_) {}
      unawaited(flushPending());
    });
  }

  /// Changes that only ever failed to reach the server are due again as soon as the
  /// app opens (rows with a server-side error keep their own schedule).
  Future<void> _retryConnectionFailuresNow() async {
    try {
      final db = await DatabaseHelper.instance.database;
      await db.rawUpdate("UPDATE sync_changes SET next_attempt_at = 0 WHERE status = 'pending' AND last_error IS NULL");
    } catch (_) {}
  }

  /// After a failed run, tries again as soon as the first change is due.
  Future<void> _scheduleRetry() async {
    _retryTimer?.cancel();
    if (!_isStarted || _paused || sessionExpired || _cloudSyncDisabled || (_status.pendingCount == 0 && _status.restored)) return;
    final db = await DatabaseHelper.instance.database;
    final due = Sqflite.firstIntValue(
      await db.rawQuery("SELECT MIN(next_attempt_at) FROM sync_changes WHERE status IN ('pending', 'retry')"),
    );
    if (!_isStarted) return;
    _retryTimer = Timer(Duration(milliseconds: ((due ?? clock() + 15000) - clock()).clamp(3000, 60000)), () => unawaited(flushPending()));
  }

  Future<bool>? _inflight;
  bool _lastResult = false;

  Future<bool> flushPending({bool ignoreBackoff = false}) async {
    if (kIsWeb || _isBlockedInTestEnv || _paused) return false;
    while (_inflight != null) {
      await _inflight;
      if (!ignoreBackoff) return _lastResult;
    }
    if (_paused) return false;
    final run = _flush(ignoreBackoff);
    _inflight = run;
    try {
      return _lastResult = await run;
    } finally {
      _inflight = null;
    }
  }

  /// Runs a sync cycle and returns a structured, truthful outcome describing why sync
  /// succeeded or paused (network offline vs waking server vs expired session vs disabled).
  Future<SyncPushOutcome> flushPendingDetailed({bool ignoreBackoff = false}) async {
    final ok = await flushPending(ignoreBackoff: ignoreBackoff);
    final s = _status;
    if (ok) {
      return SyncPushOutcome(
        ok: true,
        remainingCount: s.pendingCount,
        failedCount: s.failedCount,
        message: s.pendingCount == 0
            ? 'Cloud sync complete (${s.verifiedCount}/${s.totalLocalRecords} verified).'
            : 'Uploaded batch (${s.pendingCount} item${s.pendingCount == 1 ? '' : 's'} remaining).',
      );
    }
    if (_cloudSyncDisabled) {
      return SyncPushOutcome(
        ok: false,
        cloudSyncDisabled: true,
        remainingCount: s.pendingCount,
        failedCount: s.failedCount,
        message: 'Auto Background Sync is turned off. Turn it on to sync with the cloud.',
      );
    }
    if (s.sessionExpired || _missingToken || _rejectedAuthToken != null) {
      return SyncPushOutcome(
        ok: false,
        sessionExpired: true,
        remainingCount: s.pendingCount,
        failedCount: s.failedCount,
        message: sessionExpiredMessage,
      );
    }
    if (_serverWakingUp) {
      return SyncPushOutcome(
        ok: false,
        serverWakingUp: true,
        remainingCount: s.pendingCount,
        failedCount: s.failedCount,
        message: s.lastError ?? 'Server is waking up or connecting to database. Please retry in a few seconds.',
      );
    }
    if (s.waitingForNetwork) {
      return SyncPushOutcome(
        ok: false,
        isOffline: true,
        remainingCount: s.pendingCount,
        failedCount: s.failedCount,
        message: s.lastError ?? 'Offline or server unreachable. Saved locally and will retry automatically.',
      );
    }
    return SyncPushOutcome(
      ok: false,
      remainingCount: s.pendingCount,
      failedCount: s.failedCount,
      message: s.lastError ?? 'Sync paused with ${s.pendingCount} queued item${s.pendingCount == 1 ? '' : 's'}. Check Cloud Verification.',
    );
  }

  /// Directly checks `/api/health` on [overrideUrl] or configured backend URL.
  Future<({bool reachable, bool dbConnected, int? statusCode, String message})> checkServerConnection([
    String? overrideUrl,
  ]) async {
    final settings = await DatabaseHelper.instance.getSettings();
    final baseUrl = _cleanBaseUrl(overrideUrl ?? settings.backendUrl);
    if (baseUrl.isEmpty) {
      return (reachable: false, dbConnected: false, statusCode: null, message: 'Server URL is empty.');
    }
    final uri = Uri.parse('$baseUrl/api/health');
    try {
      final client = HttpClient()..connectionTimeout = const Duration(seconds: 25);
      try {
        final req = await client.getUrl(uri);
        req.headers.set('Accept', 'application/json');
        final resp = await req.close().timeout(const Duration(seconds: 45));
        final body = await resp.transform(utf8.decoder).join();
        Map<String, dynamic> decoded = const {};
        try {
          final parsed = jsonDecode(body);
          if (parsed is Map<String, dynamic>) decoded = parsed;
        } catch (_) {}
        final db = decoded['database'];
        final dbConnected = db is Map && db['connected'] == true;
        final dbStatus = db is Map ? '${db['status'] ?? 'unknown'}' : 'unknown';
        if (resp.statusCode == 200 && dbConnected) {
          return (
            reachable: true,
            dbConnected: true,
            statusCode: 200,
            message: 'Connected! Server & MongoDB database are online and ready.',
          );
        }
        return (
          reachable: true,
          dbConnected: false,
          statusCode: resp.statusCode,
          message: resp.statusCode == 200
              ? 'Server is awake, database is $dbStatus (waiting to finish connecting).'
              : 'Server answered HTTP ${resp.statusCode}.',
        );
      } finally {
        client.close(force: true);
      }
    } on TimeoutException {
      return (
        reachable: false,
        dbConnected: false,
        statusCode: null,
        message: 'Server timed out waking up. Wait a moment and tap Test again.',
      );
    } on HandshakeException catch (e) {
      return (
        reachable: false,
        dbConnected: false,
        statusCode: null,
        message: 'HTTPS/TLS handshake failed: ${e.message}',
      );
    } on SocketException catch (e) {
      return (
        reachable: false,
        dbConnected: false,
        statusCode: null,
        message: 'Cannot reach server: ${e.message}',
      );
    } catch (e) {
      return (
        reachable: false,
        dbConnected: false,
        statusCode: null,
        message: 'Connection error: $e',
      );
    }
  }

  Future<bool> _waitForDatabaseReady(String baseUrl, {Duration maxWait = const Duration(seconds: 35)}) async {
    if (customHttp != null) return false;
    final deadline = DateTime.now().add(maxWait);
    while (DateTime.now().isBefore(deadline)) {
      try {
        final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
        try {
          final req = await client.getUrl(Uri.parse('$baseUrl/api/health'));
          req.headers.set('Accept', 'application/json');
          final resp = await req.close().timeout(const Duration(seconds: 20));
          final body = await resp.transform(utf8.decoder).join();
          if (resp.statusCode == 200) {
            final parsed = jsonDecode(body);
            if (parsed is Map && parsed['database'] is Map && parsed['database']['connected'] == true) {
              return true;
            }
          }
        } finally {
          client.close(force: true);
        }
      } catch (_) {}
      await Future.delayed(const Duration(seconds: 3));
    }
    return false;
  }

  Future<bool> _flush(bool ignoreBackoff) async {
    // The periodic check for changes from other devices has nothing to upload:
    // it runs quietly instead of announcing "Synchronising" every minute.
    if (ignoreBackoff || await DatabaseHelper.instance.getPendingSyncCount() > 0) {
      _isSyncing = true;
      _status = _status.copyWith(isSyncing: true, phase: SyncPhase.synchronising);
      notifyListeners();
    }
    _changedInCycle = false;
    var ok = false;
    try {
      ok = await _runCycle(ignoreBackoff: ignoreBackoff);
    } catch (e) {
      _status = _status.copyWith(lastError: 'Sync paused: $e', waitingForNetwork: false);
    } finally {
      _isSyncing = false;
      _status = _status.copyWith(isSyncing: false);
      await refreshStatus();
      if (!ok) await _scheduleRetry();
    }
    return ok;
  }

  /// Verification compares the full inventory, so it runs when something changed
  /// or on request, and otherwise only as an occasional safety check.
  bool _verificationDue(bool requested) {
    final last = _lastVerifyAttemptMs;
    if (requested || _changedInCycle || last == null) return true;
    return clock() - last > (_lastVerifyOk ? const Duration(hours: 6) : const Duration(minutes: 10)).inMilliseconds;
  }

  String _cleanBaseUrl(String raw) =>
      raw.trim().replaceAll(RegExp(r'/+$'), '').replaceFirst(RegExp(r'/api$'), '');

  Future<bool> _runCycle({required bool ignoreBackoff}) async {
    final helper = DatabaseHelper.instance;
    var settings = await helper.getSettings();
    if (!settings.isCloudSyncEnabled) {
      _cloudSyncDisabled = true;
      _serverWakingUp = false;
      _status = _status.copyWith(
        lastError: 'Auto Background Sync is turned off.',
        waitingForNetwork: false,
      );
      return false;
    }
    _cloudSyncDisabled = false;
    _serverWakingUp = false;

    if (settings.backendUrl.trim().isEmpty) {
      _status = _status.copyWith(
        lastError: 'Backend API Server URL is empty.',
        waitingForNetwork: false,
      );
      return false;
    }
    if (!settings.isAuthenticated) {
      _missingToken = true;
      _status = _status.copyWith(
        sessionExpired: true,
        waitingForNetwork: false,
        lastError: sessionExpiredMessage,
      );
      return false;
    }
    final baseUrl = _cleanBaseUrl(settings.backendUrl);

    // Last line of defence: one account's data is never sent with another's sign-in.
    final owner = await helper.getSettingValue('auth_owner_user_id') ?? '';
    final signedInAs = settings.authUserId ?? '';
    if (owner.isNotEmpty && signedInAs.isNotEmpty && owner != signedInAs) {
      _status = _status.copyWith(lastError: 'The data on this phone belongs to another account.', waitingForNetwork: false);
      return false;
    }

    if (await helper.getSettingValue('auth_pending_sync') == 'register') {
      var reg = await AuthService.instance.completePendingRegistrationDetailed(baseUrl);
      if (!reg.done && ignoreBackoff && reg.statusCode != null && reg.statusCode! >= 500) {
        if (await _waitForDatabaseReady(baseUrl)) {
          reg = await AuthService.instance.completePendingRegistrationDetailed(baseUrl);
        }
      }
      if (!reg.done) {
        final waking = reg.statusCode != null && reg.statusCode! >= 500;
        _serverWakingUp = waking;
        if (reg.authRejected) _missingToken = true;
        _status = _status.copyWith(
          sessionExpired: reg.authRejected,
          waitingForNetwork: reg.statusCode == null,
          lastError: reg.message ?? 'Waiting to finish setting up your cloud account.',
        );
        return false;
      }
      settings = await helper.getSettings();
    }

    final token = settings.authToken;
    if (token == null || token.isEmpty) {
      _missingToken = true;
      _status = _status.copyWith(
        sessionExpired: true,
        waitingForNetwork: false,
        lastError: sessionExpiredMessage,
      );
      return false;
    }
    _missingToken = false;
    if (token == _rejectedAuthToken) {
      _status = _status.copyWith(
        sessionExpired: true,
        waitingForNetwork: false,
        lastError: sessionExpiredMessage,
      );
      return false;
    }
    _rejectedAuthToken = null;

    final db = await helper.database;
    // Recover from any interrupted push by releasing expired worker locks.
    await db.rawUpdate(
      "UPDATE sync_changes SET worker_id = NULL, locked_at = NULL WHERE locked_at IS NOT NULL AND locked_at < ?",
      [clock() - _staleLockMs],
    );

    var waitedForWarmup = false;
    while (true) {
      try {
        await HistoricalMigrationService.ensureReferencedEntitiesQueued(db);
        final bootstrapped = await helper.getSettingValue('sync_v2_bootstrapped') == 'true';
        if (!bootstrapped) {
          final legacyCount = Sqflite.firstIntValue(
                await db.rawQuery("SELECT COUNT(*) FROM sync_changes WHERE legacy = 1 AND status = 'pending'"),
              ) ??
              0;
          if (legacyCount > 0 && !await _pushAll(baseUrl, token, ignoreBackoff: true)) return false;
          if (!await _pullAll(baseUrl, token)) return false;
          await helper.setLocalMetaSetting('sync_v2_bootstrapped', 'true');
        }

        final pushed = await _pushAll(baseUrl, token, ignoreBackoff: ignoreBackoff);
        final pulled = await _pullAll(baseUrl, token);

        if (pushed && pulled) {
          // Every change is stored and acknowledged at this point: say so now.
          // The full comparison below continues without holding "Synchronising".
          await helper.setLocalMetaSetting(
            'sync_last_success_at',
            DateTime.fromMillisecondsSinceEpoch(clock()).toIso8601String(),
          );
          _serverWakingUp = false;
          _isSyncing = false;
          _status = _status.copyWith(clearError: true, waitingForNetwork: false, isSyncing: false);
          await refreshStatus();
          if (_verificationDue(ignoreBackoff)) {
            _lastVerifyAttemptMs = clock();
            try {
              _lastVerifyOk = await _verifyAndRepair(baseUrl, token);
            } on _HttpFailure {
              _lastVerifyOk = false; // the sync itself succeeded; compare again later
            }
            if (_lastVerifyOk) {
              await helper.setLocalMetaSetting(
                'sync_last_verified_at',
                DateTime.fromMillisecondsSinceEpoch(clock()).toIso8601String(),
              );
            }
          }
        }
        return pushed && pulled;
      } on _HttpFailure catch (f) {
        final isWaking = f.status == 502 || f.status == 503 || f.status == 504;
        if (isWaking && ignoreBackoff && !waitedForWarmup && customHttp == null) {
          waitedForWarmup = true;
          if (await _waitForDatabaseReady(baseUrl)) {
            continue;
          }
        }
        if (f.status == 401) {
          _rejectedAuthToken = token;
          _status = _status.copyWith(
            lastError: sessionExpiredMessage,
            sessionExpired: true,
            waitingForNetwork: false,
          );
        } else {
          _serverWakingUp = isWaking;
          _status = _status.copyWith(
            lastError: f.message,
            waitingForNetwork: f.status == null,
          );
        }
        return false;
      }
    }
  }

  /// Explicitly triggers a multi-source historical scan, queues any un-synced records, pushes, pulls, and verifies.
  Future<HistoricalMigrationSummary> runHistoricalMigration({
    List<String> additionalDatabasePaths = const [],
  }) async {
    final db = await DatabaseHelper.instance.database;
    final discovered = additionalDatabasePaths.isNotEmpty
        ? additionalDatabasePaths
        : await HistoricalMigrationService.discoverSecondaryDatabasePaths(db.path);
    final summary = await HistoricalMigrationService.scanAndPrepareMigration(
      db,
      additionalDatabasePaths: discovered,
      queueUnsyncedDefaults: true,
    );
    await refreshStatus();
    await flushPending(ignoreBackoff: true);

    final settings = await DatabaseHelper.instance.getSettings();
    final token = settings.authToken;
    if (token != null && token.isNotEmpty && settings.backendUrl.trim().isNotEmpty) {
      final baseUrl = _cleanBaseUrl(settings.backendUrl);
      final postVerify = await _loadLatestVerifiedCount(db);
      final finalStatus = _status.pendingCount == 0 && _status.failedCount == 0 && summary.quarantinedCount == 0
          ? 'completed'
          : 'partial';
      await db.update(
        'migration_runs',
        {
          'status': finalStatus,
          'migrated_count': postVerify,
          'verified_count': postVerify,
          'completed_at': clock(),
        },
        where: 'run_id = ?',
        whereArgs: [summary.runId],
      );
      try {
        await _request('POST', '$baseUrl/api/sync/v2/migration-report', token, {
          'status': finalStatus,
          'totalIdentified': summary.totalIdentified,
          'migratedCount': postVerify,
          'verifiedCount': postVerify,
        });
      } catch (_) {}
      await refreshStatus();
    }
    return summary;
  }

  Future<int> _loadLatestVerifiedCount(Database db) async {
    var count = 0;
    for (final t in kSyncedTables) {
      count += Sqflite.firstIntValue(
            await db.rawQuery(
              'SELECT COUNT(*) FROM ${t.table} WHERE COALESCE(is_deleted, 0) = 0 AND server_version > 0 AND checksum = last_synced_checksum',
            ),
          ) ??
          0;
    }
    return count;
  }

  /* ---------------------------------------------------------------- push */

  static const Map<String, int> _entityPushOrder = {
    'account': 0,
    'category': 1,
    'expense': 2,
    'income': 3,
    'transfer': 4,
    'setting': 5,
  };

  static final RegExp _missingRefRe = RegExp(
    r'(category_uid|account_uid|from_account_uid|to_account_uid)\s+([0-9a-fA-F-]{36})\s+has not been synced yet',
  );

  Future<bool> _tryEnqueueMissingParentRef(Database db, String errorMsg) async {
    final m = _missingRefRe.firstMatch(errorMsg);
    if (m == null) return false;
    final field = m.group(1)!;
    final uid = m.group(2)!;
    final entity = field == 'category_uid' ? 'category' : 'account';
    final table = entity == 'category' ? 'categories' : 'accounts';
    final rows = await db.query(table, columns: ['id', 'updated_at', 'created_at', 'server_version'], where: 'uid = ? AND COALESCE(is_deleted, 0) = 0', whereArgs: [uid], limit: 1);
    if (rows.isEmpty) return false;

    final existing = Sqflite.firstIntValue(
          await db.rawQuery(
            "SELECT COUNT(*) FROM sync_changes WHERE entity = ? AND uid = ? AND op = 'upsert' AND status IN ('pending', 'retry')",
            [entity, uid],
          ),
        ) ??
        0;
    if (existing > 0) {
      await db.rawUpdate(
        "UPDATE sync_changes SET status = 'pending', next_attempt_at = 0 WHERE entity = ? AND uid = ? AND op = 'upsert'",
        [entity, uid],
      );
      return true;
    }

    await db.transaction((txn) async {
      await txn.execute('UPDATE sync_runtime SET applying_remote = 1 WHERE id = 1');
      try {
        await txn.update(table, {'server_version': 0, 'last_synced_checksum': null}, where: 'uid = ?', whereArgs: [uid]);
      } finally {
        await txn.execute('UPDATE sync_runtime SET applying_remote = 0 WHERE id = 1');
      }
      await txn.insert('sync_changes', {
        'entity': entity,
        'uid': uid,
        'op': 'upsert',
        'local_id': rows.first['id'],
        'mutation_id': uuidV7(),
        'changed_at': (rows.first['updated_at'] as int?) ?? (rows.first['created_at'] as int?) ?? clock(),
        'legacy': 1,
      });
    });
    return true;
  }

  Future<bool> _pushAll(String baseUrl, String token, {required bool ignoreBackoff}) async {
    final db = await DatabaseHelper.instance.database;
    final workerId = uuidV7();
    for (var round = 0; round < 500; round++) {
      final now = clock();
      final rows = await db.query(
        'sync_changes',
        where: ignoreBackoff
            ? "status IN ('pending', 'retry') AND (worker_id IS NULL OR locked_at < ?)"
            : "status IN ('pending', 'retry') AND next_attempt_at <= ? AND (worker_id IS NULL OR locked_at < ?)",
        whereArgs: ignoreBackoff ? [now - _staleLockMs] : [now, now - _staleLockMs],
        orderBy: 'id ASC',
        limit: 1000,
      );
      if (rows.isEmpty) {
        // Double-check no remaining rows are held with future backoff when caller asked ignoreBackoff=false
        final remaining = Sqflite.firstIntValue(
              await db.rawQuery("SELECT COUNT(*) FROM sync_changes WHERE status IN ('pending', 'retry')"),
            ) ??
            0;
        return remaining == 0 || !ignoreBackoff;
      }

      final groups = <String, _Group>{};
      for (final r in rows) {
        groups.putIfAbsent('${r['entity']}|${r['uid']}', () => _Group(r['entity'] as String, r['uid'] as String)).rows.add(r);
      }
      final ordered = groups.values.toList()
        ..sort((a, b) {
          final eo = (_entityPushOrder[a.entity] ?? 99).compareTo(_entityPushOrder[b.entity] ?? 99);
          if (eo != 0) return eo;
          final ad = a.latest['op'] == 'delete' ? 1 : 0;
          final bd = b.latest['op'] == 'delete' ? 1 : 0;
          if (ad != bd) return ad.compareTo(bd);
          return a.firstId.compareTo(b.firstId);
        });
      final batch = ordered.take(_pushBatch).toList();

      final claimIds = batch.expand((g) => g.ids).toList();
      final claimPh = List.filled(claimIds.length, '?').join(',');
      await db.rawUpdate(
        "UPDATE sync_changes SET worker_id = ?, locked_at = ? WHERE id IN ($claimPh)",
        [workerId, now, ...claimIds],
      );

      final mutations = <Map<String, Object?>>[];
      final byMutation = <String, _Group>{};
      final sentChecksums = <String, String>{};
      for (final g in batch) {
        final m = await _buildMutation(db, g);
        mutations.add(m);
        final mId = m['mutationId'] as String;
        byMutation[mId] = g;
        if (m['checksum'] is String) sentChecksums[mId] = m['checksum'] as String;
      }

      final batchIdempotencyKey = uuidV7(now);
      try {
        final res = await _request(
          'POST',
          '$baseUrl/api/sync/v2/push',
          token,
          {'mutations': mutations, 'idempotencyKey': batchIdempotencyKey},
          extraHeaders: {'X-Idempotency-Key': batchIdempotencyKey},
          onTransportFailure: () => _backoff(db, batch, isTransportError: true),
        );
        final results = (res['results'] as List?) ?? const [];
        final seen = <String>{};
        var resolved = 0;
        var enqueuedParent = false;
        String? firstRetryError;
        for (final raw in results) {
          if (raw is! Map) continue;
          final r = raw.cast<String, Object?>();
          final mutId = r['mutationId'] as String?;
          if (mutId == null) continue;
          final g = byMutation[mutId];
          if (g == null) continue;
          seen.add(mutId);
          final st = r['status'];
          if (st == 'applied' || st == 'conflict' || st == 'rejected') {
            resolved++;
            _changedInCycle = true;
          } else if (st == 'retry') {
            final err = '${r['error'] ?? ''}';
            firstRetryError ??= err.isNotEmpty ? err : null;
            if (err.isNotEmpty && await _tryEnqueueMissingParentRef(db, err)) {
              enqueuedParent = true;
            }
          }
          await _applyResult(db, g, r, sentChecksum: sentChecksums[mutId]);
        }
        await _backoff(
          db,
          batch.where((g) => !seen.contains(g.latest['mutation_id'])).toList(),
          isTransportError: false,
        );
        if (resolved == 0 && !enqueuedParent) {
          _status = _status.copyWith(
            lastError: firstRetryError ?? 'Waiting on dependent records or server response.',
            waitingForNetwork: false,
          );
          return false;
        }
      } finally {
        await db.rawUpdate(
          "UPDATE sync_changes SET worker_id = NULL, locked_at = NULL WHERE worker_id = ?",
          [workerId],
        );
      }
      await refreshStatus(); // the waiting count goes down batch by batch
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
      final data = {'value': rows.isEmpty ? '' : '${rows.first['value']}', 'updated_at': latest['changed_at']};
      mutation['op'] = 'upsert';
      mutation['baseVersion'] = await _settingVersion(db, g.uid);
      mutation['data'] = data;
      mutation['checksum'] = SyncChecksum.computeRecordChecksum('setting', {'uid': g.uid, ...data, 'is_deleted': false});
      return mutation;
    }
    final table = kSyncedTables.firstWhere((t) => t.entity == g.entity).table;
    final rows = await db.query(table, where: 'uid = ?', whereArgs: [g.uid], limit: 1);
    if (latest['op'] == 'delete' || rows.isEmpty || (rows.first['is_deleted'] as int? ?? 0) == 1) {
      mutation['op'] = 'delete';
      // Send baseVersion from local tombstone or existing row so server validates optimistic concurrency.
      var baseVer = rows.isNotEmpty ? ((rows.first['server_version'] as int?) ?? 0) : 0;
      if (baseVer == 0) {
        final tomb = await db.query('local_tombstones', columns: ['version'], where: 'entity = ? AND uid = ?', whereArgs: [g.entity, g.uid], limit: 1);
        if (tomb.isNotEmpty) baseVer = (tomb.first['version'] as int?) ?? 0;
      }
      mutation['baseVersion'] = baseVer;
      mutation['data'] = {if (g.legacy && localId != null) 'legacy_local_id': localId};
      return mutation;
    }
    final row = rows.first;
    mutation['op'] = 'upsert';
    mutation['baseVersion'] = row['server_version'] ?? 0;
    final data = await _toWire(db, g.entity, row, latest['changed_at'] as int);
    final checksum = SyncChecksum.computeRecordChecksum(g.entity, {...data, 'uid': g.uid, 'is_deleted': false});
    mutation['checksum'] = checksum;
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
    final updated = r['updated_at'] as int? ?? created;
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
          'updated_at': updated,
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
          'updated_at': updated,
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

  Future<void> _applyResult(
    Database db,
    _Group g,
    Map<String, Object?> r, {
    String? sentChecksum,
  }) async {
    final status = r['status'];
    final ids = g.ids;
    final ph = List.filled(ids.length, '?').join(',');

    // Never accept an applied ack if backend explicitly reported persisted == false.
    if (status == 'applied' && r.containsKey('persisted') && r['persisted'] != true) {
      await _backoff(db, [g], error: 'Server did not verify persistence', isTransportError: false);
      return;
    }

    if (status == 'applied' || status == 'conflict') {
      await db.transaction((txn) async {
        await txn.execute('UPDATE sync_runtime SET applying_remote = 1 WHERE id = 1');
        try {
          if (status == 'conflict') {
            // Phase 5: NEVER silently overwrite local record with cloud data; preserve both in sync_conflicts.
            await _logConflict(txn, g, r);
          } else if (status == 'applied') {
            final serverChecksum = (r['checksum'] as String?) ?? sentChecksum;
            await _setVersionAndChecksum(
              txn,
              g.entity,
              g.uid,
              (r['version'] as num?)?.toInt() ?? 0,
              checksum: serverChecksum,
              createdAtMs: (r['createdAtMs'] as num?)?.toInt(),
            );
            if (r['deleted'] == true) {
              await txn.update(
                'local_tombstones',
                {'synced': 1, 'version': (r['version'] as num?)?.toInt() ?? 1},
                where: 'entity = ? AND uid = ?',
                whereArgs: [g.entity, g.uid],
              );
            }
          }
          // Delete ONLY the exact acknowledged mutation rows; concurrent in-flight edits stay queued.
          await txn.delete('sync_changes', where: 'id IN ($ph)', whereArgs: ids);
        } finally {
          await txn.execute('UPDATE sync_runtime SET applying_remote = 0 WHERE id = 1');
        }
      });
    } else if (status == 'rejected') {
      await db.rawUpdate(
        "UPDATE sync_changes SET status = 'quarantined', last_error = ?, last_error_code = 'REJECTED', worker_id = NULL, locked_at = NULL WHERE id IN ($ph)",
        ['${r['error'] ?? 'rejected by server'}', ...ids],
      );
    } else {
      await _backoff(db, [g], error: '${r['error'] ?? status}', isTransportError: false);
    }
  }

  Future<void> _setVersionAndChecksum(
    DatabaseExecutor txn,
    String entity,
    String uid,
    int version, {
    String? checksum,
    int? createdAtMs,
  }) async {
    if (entity == 'setting') {
      await txn.insert(
        'settings',
        {'key': 'sync_v2_setting_version:$uid', 'value': '$version'},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      return;
    }
    final table = kSyncedTables.firstWhere((t) => t.entity == entity).table;
    final updates = <String, Object?>{'server_version': version};
    if (createdAtMs != null && createdAtMs > 0) {
      updates['created_at'] = createdAtMs;
    }
    if (checksum != null && checksum.isNotEmpty) {
      updates['checksum'] = checksum;
      updates['last_synced_checksum'] = checksum;
    }
    await txn.update(table, updates, where: 'uid = ?', whereArgs: [uid]);
  }

  Future<void> _logConflict(DatabaseExecutor txn, _Group g, Map<String, Object?> res) async {
    final server = (res['server'] is Map) ? (res['server'] as Map).cast<String, Object?>() : <String, Object?>{};
    Map<String, Object?>? local;
    int? localVersion;
    String? localChecksum;
    if (g.entity == 'setting') {
      final rows = await txn.query('settings', where: 'key = ?', whereArgs: [g.uid], limit: 1);
      if (rows.isNotEmpty) local = rows.first;
    } else {
      final table = kSyncedTables.firstWhere((t) => t.entity == g.entity).table;
      final rows = await txn.query(table, where: 'uid = ?', whereArgs: [g.uid], limit: 1);
      if (rows.isNotEmpty) {
        local = rows.first;
        localVersion = local['server_version'] as int?;
        localChecksum = local['checksum'] as String?;
      }
    }
    final conflictId = res['conflictId'] as String?;
    if (conflictId != null && conflictId.isNotEmpty) {
      final existing = await txn.query('sync_conflicts', where: 'conflict_id = ?', whereArgs: [conflictId], limit: 1);
      if (existing.isNotEmpty) return;
    }
    await txn.insert('sync_conflicts', {
      'conflict_id': conflictId ?? uuidV7(),
      'reason': res['reason'] as String? ?? 'version_conflict',
      'status': 'open',
      'entity': g.entity,
      'uid': g.uid,
      'local_version': localVersion ?? 0,
      'server_version': (server['version'] as num?)?.toInt() ?? 0,
      'local_checksum': localChecksum ?? '',
      'server_checksum': server['checksum'] as String? ?? '',
      'local_json': local == null ? null : jsonEncode(local),
      'server_json': jsonEncode(server),
      'created_at': clock(),
      'reviewed': 0,
    });
  }

  Future<void> _backoff(
    Database db,
    List<_Group> groups, {
    String? error,
    required bool isTransportError,
  }) async {
    for (final g in groups) {
      final ids = g.ids;
      final ph = List.filled(ids.length, '?').join(',');
      final attempts = ((g.latest['attempts'] as int?) ?? 0) + 1;
      if (!isTransportError && attempts >= _maxNonNetworkAttempts) {
        await db.rawUpdate(
          "UPDATE sync_changes SET status = 'dead_letter', attempts = ?, dead_lettered_at = ?, last_error = COALESCE(?, last_error), worker_id = NULL, locked_at = NULL WHERE id IN ($ph)",
          [attempts, clock(), error, ...ids],
        );
        continue;
      }
      // An unreachable or waking server says nothing about the data: retry within a minute.
      final maxMs = isTransportError ? 60 * 1000 : 15 * 60 * 1000;
      final baseMs = min(maxMs, 5000 * pow(2, min(attempts - 1, 10)).toInt());
      final delay = (baseMs * (0.7 + _jitter.nextDouble() * 0.6)).round();
      await db.rawUpdate(
        'UPDATE sync_changes SET attempts = ?, next_attempt_at = ?, last_error = COALESCE(?, last_error), worker_id = NULL, locked_at = NULL WHERE id IN ($ph)',
        [attempts, clock() + delay, error, ...ids],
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
      if (first && cursor != null && cursor.isNotEmpty) q.add('resume=1');
      first = false;
      final res = await _request('GET', '$baseUrl/api/sync/v2/pull?${q.join('&')}', token, null);
      final changes = ((res['changes'] as List?) ?? const []).whereType<Map>().map((m) => m.cast<String, Object?>()).toList();
      if (changes.isNotEmpty) _changedInCycle = true;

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
      if (changes.isNotEmpty) dataRevision.value++;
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

  /// Adopts a server default category/account UID onto an unmodified local default
  /// during second-device bootstrap so defaults share permanent UUID v7 instead of duplicating.
  Future<List<Map<String, Object?>>> _findAdoptableLocalDefault(
    DatabaseExecutor txn,
    String entity,
    String table,
    Map<String, Object?> data,
  ) async {
    if (entity != 'account' && entity != 'category') return const [];
    final name = (data['name'] as String?)?.trim() ?? '';
    if (name.isEmpty) return const [];
    if (entity == 'category') {
      final type = (data['type'] as String?) ?? 'expense';
      final match = await txn.query(
        table,
        columns: ['id', 'server_version', 'uid'],
        where: 'LOWER(name) = ? AND type = ? AND is_default = 1 AND server_version = 0 AND last_synced_checksum IS NULL',
        whereArgs: [name.toLowerCase(), type],
        limit: 1,
      );
      if (match.isNotEmpty) {
        final pending = Sqflite.firstIntValue(
              await txn.rawQuery("SELECT COUNT(*) FROM sync_changes WHERE entity = ? AND uid = ?", [entity, match.first['uid']]),
            ) ??
            0;
        if (pending == 0) return match;
      }
      if (data['is_default'] == true) {
        final sortOrder = (data['sort_order'] as num?)?.toInt();
        if (sortOrder != null) {
          final byOrder = await txn.query(
            table,
            columns: ['id', 'server_version', 'uid'],
            where: 'type = ? AND sort_order = ? AND is_default = 1 AND server_version = 0 AND last_synced_checksum IS NULL',
            whereArgs: [type, sortOrder],
            limit: 1,
          );
          if (byOrder.isNotEmpty) {
            final pending = Sqflite.firstIntValue(
                  await txn.rawQuery("SELECT COUNT(*) FROM sync_changes WHERE entity = ? AND uid = ?", [entity, byOrder.first['uid']]),
                ) ??
                0;
            if (pending == 0) return byOrder;
          }
        }
      }
    } else if (entity == 'account') {
      final match = await txn.query(
        table,
        columns: ['id', 'server_version', 'uid'],
        where: 'LOWER(name) = ? AND server_version = 0 AND last_synced_checksum IS NULL',
        whereArgs: [name.toLowerCase()],
        limit: 1,
      );
      if (match.isNotEmpty) {
        final pending = Sqflite.firstIntValue(
              await txn.rawQuery("SELECT COUNT(*) FROM sync_changes WHERE entity = ? AND uid = ?", [entity, match.first['uid']]),
            ) ??
            0;
        if (pending == 0) return match;
      }
    }
    return const [];
  }

  Future<void> _applyRemote(DatabaseExecutor txn, Map<String, Object?> c, {bool skipIfPending = false}) async {
    final entity = '${c['entity']}';
    final uid = '${c['uid']}';
    final version = (c['version'] as num?)?.toInt() ?? 0;
    final remoteChecksum = c['checksum'] as String?;
    if (skipIfPending) {
      final pending = Sqflite.firstIntValue(
            await txn.rawQuery('SELECT COUNT(*) FROM sync_changes WHERE entity = ? AND uid = ?', [entity, uid]),
          ) ??
          0;
      if (pending > 0) return;
    }
    final data = (c['data'] is Map) ? (c['data'] as Map).cast<String, Object?>() : <String, Object?>{};

    if (entity == 'setting') {
      if (c['deleted'] == true || !kSyncedSettingKeys.contains(uid)) return;
      await txn.insert('settings', {'key': uid, 'value': '${data['value'] ?? ''}'}, conflictAlgorithm: ConflictAlgorithm.replace);
      await _setVersionAndChecksum(txn, entity, uid, version);
      return;
    }
    final spec = kSyncedTables.where((t) => t.entity == entity);
    if (spec.isEmpty) return;
    final table = spec.first.table;
    var existing = await txn.query(table, columns: ['id', 'server_version', 'checksum'], where: 'uid = ?', whereArgs: [uid], limit: 1);

    if (c['deleted'] == true) {
      if (existing.isEmpty) return;
      final rowFull = await txn.query(table, where: 'uid = ?', whereArgs: [uid], limit: 1);
      if (rowFull.isNotEmpty) {
        await txn.insert(
          'local_tombstones',
          {
            'entity': entity,
            'uid': uid,
            'local_id': rowFull.first['id'],
            'version': version,
            'checksum': remoteChecksum ?? rowFull.first['checksum'],
            'snapshot_json': jsonEncode(rowFull.first),
            'deleted_at': clock(),
            'synced': 1,
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      try {
        await txn.delete(table, where: 'uid = ?', whereArgs: [uid]);
      } on DatabaseException {
        // Still referenced locally: preserve record until local references clear.
      }
      return;
    }

    var adoptedId = existing.isNotEmpty ? existing.first['id'] as int : null;
    if (existing.isEmpty) {
      final adopt = await _findAdoptableLocalDefault(txn, entity, table, data);
      if (adopt.isNotEmpty) {
        adoptedId = adopt.first['id'] as int;
      }
    } else if (((existing.first['server_version'] as int?) ?? 0) >= version && version > 0) {
      return;
    }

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

    final computedSum = remoteChecksum ??
        SyncChecksum.computeRecordChecksum(entity, {...data, 'uid': uid, 'is_deleted': false});
    row['uid'] = uid;
    row['server_version'] = version;
    row['checksum'] = computedSum;
    row['last_synced_checksum'] = computedSum;
    row['is_deleted'] = 0;
    row['deleted_at'] = null;

    if (adoptedId != null) {
      await txn.update(table, row, where: 'id = ?', whereArgs: [adoptedId]);
    } else {
      await txn.insert(table, row);
    }
  }

  Future<void> _unapplied(DatabaseExecutor txn, Map<String, Object?> c, String reason) async {
    await txn.insert('sync_conflicts', {
      'conflict_id': uuidV7(),
      'reason': 'unapplied_remote:$reason',
      'status': 'open',
      'entity': '${c['entity']}',
      'uid': '${c['uid']}',
      'local_json': jsonEncode({'unapplied': reason}),
      'server_json': jsonEncode(c),
      'created_at': clock(),
      'reviewed': 0,
    });
  }

  /* ---------------------------------------------------------------- verification & reconciliation */

  Future<List<Map<String, Object?>>> _collectLocalVerificationPayload(Database db) async {
    final acctMap = <int, String>{};
    for (final a in await db.query('accounts', columns: ['id', 'uid'])) {
      if (a['uid'] is String) acctMap[a['id'] as int] = a['uid'] as String;
    }
    final catMap = <int, String>{};
    for (final c in await db.query('categories', columns: ['id', 'uid'])) {
      if (c['uid'] is String) catMap[c['id'] as int] = c['uid'] as String;
    }

    final pendingKeys = <String>{};
    final failedKeys = <String>{};
    for (final r in await db.query('sync_changes', columns: ['entity', 'uid', 'status'])) {
      final k = '${r['entity']}:${r['uid']}';
      final st = r['status'] as String?;
      if (st == 'quarantined' || st == 'dead_letter') {
        failedKeys.add(k);
      } else {
        pendingKeys.add(k);
      }
    }

    final out = <Map<String, Object?>>[];
    for (final t in kSyncedTables) {
      final where = 'COALESCE(is_deleted, 0) = 0 AND NOT ${DatabaseHelper.untouchedDefaultCondition(t.entity)}';
      for (final r in await db.query(t.table, where: where)) {
        final uid = r['uid'] as String?;
        if (uid == null || uid.isEmpty) continue;
        final checksum = SyncChecksum.computeRecordChecksum(
          t.entity,
          r,
          accountUidById: acctMap,
          categoryUidById: catMap,
        );
        final key = '${t.entity}:$uid';
        out.add({
          'entity': t.entity,
          'uid': uid,
          'version': (r['server_version'] as int?) ?? 0,
          'serverVersion': (r['server_version'] as int?) ?? 0,
          'checksum': checksum,
          'lastSyncedChecksum': r['last_synced_checksum'],
          'updatedAtMs': r['updated_at'] ?? r['created_at'] ?? 0,
          'pending': pendingKeys.contains(key),
          'failed': failedKeys.contains(key),
          'deleted': false,
        });
      }
    }
    return out;
  }

  /// Compares this phone with the server; what is missing on one side is sent or
  /// fetched again once. A failed comparison takes "Synced" back.
  Future<bool> _verifyAndRepair(String baseUrl, String token) async {
    final helper = DatabaseHelper.instance;
    for (var attempt = 0; ; attempt++) {
      final res = await _verifyPersistedState(baseUrl, token);
      if (res == null) return false; // a server without this check
      List<String> keys(String field) => [for (final k in (res[field] as List?) ?? const []) '$k'];
      final notHere = keys('missingOnClient');
      // A record that is waiting or was rejected is missing for a known reason.
      final open = {
        for (final r in await (await helper.database).query('sync_changes', columns: ['entity', 'uid'])) '${r['entity']}:${r['uid']}',
      };
      final missing = keys('missingOnServer').where((k) => !open.contains(k)).toList();
      _status = _status.copyWith(missingCount: missing.length);
      if (res['fullyVerified'] == true) return true;
      final edited = attempt > 0 ? const <String>[] : await _unrecordedEdits(res['checksumMismatch']);
      if (attempt > 0 || (missing.isEmpty && notHere.isEmpty && edited.isEmpty)) {
        await helper.setLocalMetaSetting('sync_last_verified_at', '');
        return false;
      }
      if (missing.isNotEmpty || edited.isNotEmpty) {
        await _requeue(missing);
        await _requeue(edited, onServer: true);
        await _pushAll(baseUrl, token, ignoreBackoff: true);
      }
      if (notHere.isNotEmpty) await helper.setLocalMetaSetting('sync_v2_cursor', '');
      await _pullAll(baseUrl, token);
    }
  }

  /// Records that differ from the cloud because they were edited here without the
  /// edit being recorded for upload (possible in earlier versions).
  Future<List<String>> _unrecordedEdits(Object? mismatches) async {
    final keys = {for (final m in (mismatches as List?) ?? const []) if (m is Map) '${m['key']}'};
    if (keys.isEmpty) return const [];
    final db = await DatabaseHelper.instance.database;
    return [
      for (final r in await _collectLocalVerificationPayload(db))
        if (keys.contains('${r['entity']}:${r['uid']}') &&
            r['pending'] == false &&
            r['failed'] == false &&
            r['lastSyncedChecksum'] != null &&
            r['lastSyncedChecksum'] != r['checksum'])
          '${r['entity']}:${r['uid']}',
    ];
  }

  Future<Map<String, Object?>?> _verifyPersistedState(String baseUrl, String token) async {
    final db = await DatabaseHelper.instance.database;
    final payload = await _collectLocalVerificationPayload(db);
    try {
      return await _request('POST', '$baseUrl/api/sync/v2/verify', token, {'records': payload});
    } on _HttpFailure catch (f) {
      // Allow inventory-only unit fakes (e.g. FakeV2Server without /verify endpoint) to return 404.
      if (f.status == 404) return null;
      rethrow;
    }
  }

  Future<IntegrityReport> integrityReport() async {
    final helper = DatabaseHelper.instance;
    final settings = await helper.getSettings();
    final token = settings.authToken;
    if (token == null || token.isEmpty) throw StateError('Sign in to verify sync.');
    final baseUrl = _cleanBaseUrl(settings.backendUrl);

    final db = await helper.database;
    final payload = await _collectLocalVerificationPayload(db);

    try {
      final verifyRes = await _request('POST', '$baseUrl/api/sync/v2/verify', token, {'records': payload});
      final invRes = await _request('GET', '$baseUrl/api/sync/v2/inventory', token, null);
      final missingOnServer = ((verifyRes['missingOnServer'] as List?) ?? const []).map((e) => '$e').toList();
      final missingOnClient = ((verifyRes['missingOnClient'] as List?) ?? const []).map((e) => '$e').toList();
      final versionMismatch = ((verifyRes['versionMismatch'] as List?) ?? const [])
          .map((e) => e is Map ? '${e['key']}' : '$e')
          .toList();
      final checksumMismatch = ((verifyRes['checksumMismatch'] as List?) ?? const [])
          .map((e) => e is Map ? '${e['key']}' : '$e')
          .toList();
      final relationshipErrors = ((verifyRes['relationshipErrors'] as List?) ?? const [])
          .map((e) => e is Map ? '${e['key']}' : '$e')
          .toList();
      final duplicates = ((verifyRes['duplicates'] as List?) ?? const []).length;
      final openConflicts = ((verifyRes['openConflicts'] as List?) ?? const []).length;

      final pending = await helper.getPendingSyncCount();
      final rejected = Sqflite.firstIntValue(
            await db.rawQuery("SELECT COUNT(DISTINCT entity || ':' || uid) FROM sync_changes WHERE status = 'quarantined'"),
          ) ??
          0;
      final deadLetter = await helper.getDeadLetterCount();
      final quarantinedLocal = await helper.getQuarantinedCount();
      final verified = (verifyRes['verifiedCount'] as num?)?.toInt() ?? 0;
      final cloudActive = (verifyRes['cloudActiveCount'] as num?)?.toInt() ??
          ((invRes['items'] as List?)?.where((i) => i is Map && i['deleted'] != true).length ?? 0);

      final fullyVerified = verifyRes['fullyVerified'] == true &&
          pending == 0 &&
          rejected == 0 &&
          deadLetter == 0 &&
          quarantinedLocal == 0;
      final lastSyncRaw = await helper.getSettingValue('sync_last_success_at');
      final lastRecRaw = await helper.getSettingValue('sync_last_reconciliation_at');
      DateTime? lastVerAt;
      if (fullyVerified) {
        lastVerAt = DateTime.fromMillisecondsSinceEpoch(clock());
        await helper.setLocalMetaSetting('sync_last_verified_at', lastVerAt.toIso8601String());
      } else {
        final rawV = await helper.getSettingValue('sync_last_verified_at');
        lastVerAt = rawV != null ? DateTime.tryParse(rawV) : null;
      }

      final mig = await HistoricalMigrationService.getLatestMigrationRun(db);
      final report = IntegrityReport(
        localRecords: payload.length,
        serverRecords: cloudActive,
        pending: pending,
        failed: rejected,
        deadLettered: deadLetter,
        quarantinedLocal: quarantinedLocal,
        verified: verified,
        openConflicts: openConflicts,
        missingOnServer: missingOnServer,
        serverOnly: missingOnClient,
        versionMismatch: versionMismatch,
        checksumMismatch: checksumMismatch,
        relationshipErrors: relationshipErrors,
        duplicateUids: duplicates,
        v1ClearAllPending: await helper.getSettingValue('sync_v1_pending_clear_all') == 'true',
        phase: _computePhase(
          isSyncing: _isSyncing,
          pending: pending,
          failed: rejected,
          deadLetter: deadLetter,
          quarantinedLocal: quarantinedLocal,
          conflicts: openConflicts,
          verifiedCount: verified,
          totalLocal: payload.length,
          missing: missingOnServer.length,
          duplicates: duplicates,
          lastSyncAt: lastSyncRaw != null ? DateTime.tryParse(lastSyncRaw) : null,
          lastVerifiedAt: lastVerAt,
        ),
        lastSyncAt: lastSyncRaw != null ? DateTime.tryParse(lastSyncRaw) : null,
        lastVerifiedAt: lastVerAt,
        lastReconciledAt: lastRecRaw != null ? DateTime.tryParse(lastRecRaw) : null,
        migrationStatus: mig?['status'] as String?,
        migrationTotalIdentified: (mig?['total_identified'] as int?) ?? 0,
        migrationMigratedCount: (mig?['migrated_count'] as int?) ?? verified,
        migrationVerifiedCount: (mig?['verified_count'] as int?) ?? verified,
        generatedAt: DateTime.fromMillisecondsSinceEpoch(clock()),
      );
      _status = _status.copyWith(
        verifiedCount: verified,
        totalLocalRecords: payload.length,
        totalCloudRecords: cloudActive,
        missingCount: missingOnServer.length,
        duplicateCount: duplicates,
        phase: report.phase,
        lastVerifiedAt: lastVerAt,
      );
      notifyListeners();
      return report;
    } on _HttpFailure catch (f) {
      if (f.status != 404) rethrow;
      // Fallback to /inventory when talking to minimal test servers.
      return _inventoryFallbackReport(baseUrl, token, payload);
    }
  }

  Future<IntegrityReport> _inventoryFallbackReport(
    String baseUrl,
    String token,
    List<Map<String, Object?>> payload,
  ) async {
    final helper = DatabaseHelper.instance;
    final db = await helper.database;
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
    final missing = <String>[];
    final mismatch = <String>[];
    var verified = 0;
    for (final p in payload) {
      if (p['pending'] == true || p['failed'] == true) continue;
      final key = '${p['entity']}:${p['uid']}';
      final s = server[key];
      if (s == null || s.deleted) {
        missing.add(key);
      } else if (s.version != (p['version'] as int)) {
        mismatch.add(key);
      } else {
        verified++;
      }
    }
    final localKeys = payload.map((e) => '${e['entity']}:${e['uid']}').toSet();
    final serverOnly = server.entries
        .where((e) => !e.value.deleted && !e.key.startsWith('setting:') && !localKeys.contains(e.key))
        .map((e) => e.key)
        .toList();
    return IntegrityReport(
      localRecords: payload.length,
      serverRecords: server.values.where((v) => !v.deleted).length,
      pending: await helper.getPendingSyncCount(),
      failed: Sqflite.firstIntValue(
            await db.rawQuery("SELECT COUNT(DISTINCT entity || ':' || uid) FROM sync_changes WHERE status = 'quarantined'"),
          ) ??
          0,
      verified: verified,
      missingOnServer: missing,
      serverOnly: serverOnly,
      versionMismatch: mismatch,
      duplicateUids: serverDupes,
      v1ClearAllPending: await helper.getSettingValue('sync_v1_pending_clear_all') == 'true',
      generatedAt: DateTime.fromMillisecondsSinceEpoch(clock()),
    );
  }

  /// Phase 10: Independent bidirectional reconciliation with safe discrepancy auto-repair.
  Future<Map<String, Object?>> reconcileWithCloud() async {
    final helper = DatabaseHelper.instance;
    final settings = await helper.getSettings();
    final token = settings.authToken;
    if (token == null || token.isEmpty) throw StateError('Sign in to reconcile with cloud.');
    final baseUrl = _cleanBaseUrl(settings.backendUrl);
    final db = await helper.database;

    final records = await _collectLocalVerificationPayload(db);
    // Attach full data for records that might participate in conflict comparison.
    for (final rec in records) {
      final ent = rec['entity'] as String;
      final uid = rec['uid'] as String;
      final table = kSyncedTables.firstWhere((t) => t.entity == ent).table;
      final rows = await db.query(table, where: 'uid = ?', whereArgs: [uid], limit: 1);
      if (rows.isNotEmpty) {
        rec['data'] = await _toWire(db, ent, rows.first, (rec['updatedAtMs'] as int?) ?? clock());
      }
    }

    final res = await _request('POST', '$baseUrl/api/sync/v2/reconcile', token, {'records': records});
    final actions = (res['actions'] as Map?)?.cast<String, Object?>() ?? const {};
    final counts = (res['counts'] as Map?)?.cast<String, Object?>() ?? const {};

    await db.transaction((txn) async {
      await txn.execute('UPDATE sync_runtime SET applying_remote = 1 WHERE id = 1');
      try {
        for (final raw in (actions['metadataRepairs'] as List? ?? const [])) {
          if (raw is! Map) continue;
          await _setVersionAndChecksum(
            txn,
            '${raw['entity']}',
            '${raw['uid']}',
            (raw['version'] as num?)?.toInt() ?? 0,
            checksum: raw['checksum'] as String?,
          );
        }
        for (final raw in (actions['pullUpdates'] as List? ?? const [])) {
          if (raw is! Map) continue;
          await _applyRemote(txn, raw.cast<String, Object?>(), skipIfPending: true);
        }
        for (final raw in (actions['deleteLocally'] as List? ?? const [])) {
          if (raw is! Map) continue;
          await _applyRemote(txn, {...raw.cast<String, Object?>(), 'deleted': true}, skipIfPending: true);
        }
      } finally {
        await txn.execute('UPDATE sync_runtime SET applying_remote = 0 WHERE id = 1');
      }

      for (final raw in (actions['pushRequired'] as List? ?? const [])) {
        if (raw is! Map) continue;
        final ent = '${raw['entity']}';
        final uid = '${raw['uid']}';
        final existing = Sqflite.firstIntValue(
              await txn.rawQuery("SELECT COUNT(*) FROM sync_changes WHERE entity = ? AND uid = ? AND status = 'pending'", [ent, uid]),
            ) ??
            0;
        if (existing == 0) {
          final table = kSyncedTables.firstWhere((t) => t.entity == ent).table;
          final rows = await txn.query(table, columns: ['id'], where: 'uid = ?', whereArgs: [uid], limit: 1);
          await txn.insert('sync_changes', {
            'entity': ent,
            'uid': uid,
            'op': 'upsert',
            'local_id': rows.isNotEmpty ? rows.first['id'] : null,
            'mutation_id': uuidV7(),
            'changed_at': clock(),
          });
        }
      }

      await txn.insert(
        'reconciliation_history',
        {
          'reconciliation_id': '${res['reconciliationId'] ?? uuidV7()}',
          'status': '${res['status'] ?? 'healthy'}',
          'local_count': (counts['localRecords'] as num?)?.toInt() ?? records.length,
          'cloud_count': (counts['cloudRecords'] as num?)?.toInt() ?? 0,
          'verified_count': (counts['verifiedRecords'] as num?)?.toInt() ?? 0,
          'missing_in_cloud_count': (counts['missingInCloud'] as num?)?.toInt() ?? 0,
          'missing_locally_count': (counts['missingLocally'] as num?)?.toInt() ?? 0,
          'version_mismatches_count': (counts['versionMismatches'] as num?)?.toInt() ?? 0,
          'checksum_mismatches_count': (counts['checksumMismatches'] as num?)?.toInt() ?? 0,
          'conflicts_count': (counts['openConflicts'] as num?)?.toInt() ?? 0,
          'repaired_count': (counts['autoRepairedCount'] as num?)?.toInt() ?? 0,
          'report_json': jsonEncode(res),
          'created_at': clock(),
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    });

    await _syncOpenConflictsFromServer(baseUrl, token);
    await helper.setLocalMetaSetting('sync_last_reconciliation_at', DateTime.fromMillisecondsSinceEpoch(clock()).toIso8601String());
    await helper.setLocalMetaSetting('sync_last_reconciliation_status', '${res['status'] ?? 'healthy'}');
    await refreshStatus();
    if (((actions['pushRequired'] as List?) ?? const []).isNotEmpty) {
      unawaited(flushPending(ignoreBackoff: true));
    }
    return res;
  }

  Future<void> _syncOpenConflictsFromServer(String baseUrl, String token) async {
    try {
      final res = await _request('GET', '$baseUrl/api/sync/v2/conflicts?status=open', token, null);
      final list = (res['conflicts'] as List?) ?? const [];
      final db = await DatabaseHelper.instance.database;
      for (final raw in list) {
        if (raw is! Map) continue;
        final c = raw.cast<String, Object?>();
        final cid = c['conflictId'] as String?;
        if (cid == null) continue;
        final existing = await db.query('sync_conflicts', where: 'conflict_id = ?', whereArgs: [cid], limit: 1);
        if (existing.isEmpty) {
          await db.insert('sync_conflicts', {
            'conflict_id': cid,
            'reason': '${c['reason'] ?? 'version_conflict'}',
            'status': 'open',
            'entity': '${c['entity']}',
            'uid': '${c['uid']}',
            'local_version': (c['localVersion'] as num?)?.toInt() ?? 0,
            'server_version': (c['serverVersion'] as num?)?.toInt() ?? 0,
            'local_checksum': '${c['localChecksum'] ?? ''}',
            'server_checksum': '${c['serverChecksum'] ?? ''}',
            'local_json': jsonEncode(c['localData'] ?? const {}),
            'server_json': jsonEncode({'entity': c['entity'], 'uid': c['uid'], 'version': c['serverVersion'], 'checksum': c['serverChecksum'], 'deleted': c['serverDeleted'] == true, 'data': c['serverData'] ?? const {}}),
            'created_at': clock(),
            'reviewed': 0,
          });
        }
      }
    } catch (_) {}
  }

  Future<List<Map<String, dynamic>>> listOpenConflicts() async {
    final db = await DatabaseHelper.instance.database;
    return db.query('sync_conflicts', where: "status = 'open' AND reviewed = 0", orderBy: 'created_at DESC');
  }

  Future<void> resolveConflict(
    String conflictId, {
    required String strategy, // keep_local, keep_cloud, keep_both, merge
    Map<String, Object?>? mergedData,
    String? notes,
  }) async {
    final helper = DatabaseHelper.instance;
    final settings = await helper.getSettings();
    final token = settings.authToken;
    if (token == null || token.isEmpty) throw StateError('Sign in to resolve conflicts.');
    final baseUrl = _cleanBaseUrl(settings.backendUrl);

    final res = await _request(
      'POST',
      '$baseUrl/api/sync/v2/conflicts/$conflictId/resolve',
      token,
      {
        'strategy': strategy,
        if (mergedData != null) 'mergedData': mergedData,
        if (notes != null) 'resolutionNotes': notes,
      },
    );

    final db = await helper.database;
    await db.transaction((txn) async {
      await txn.execute('UPDATE sync_runtime SET applying_remote = 1 WHERE id = 1');
      try {
        if (res['record'] is Map) {
          await _applyRemote(txn, (res['record'] as Map).cast<String, Object?>());
        }
        if (res['duplicatedRecord'] is Map) {
          await _applyRemote(txn, (res['duplicatedRecord'] as Map).cast<String, Object?>());
        }
        await txn.update(
          'sync_conflicts',
          {'status': 'resolved_$strategy', 'reviewed': 1, 'resolved_at': clock()},
          where: 'conflict_id = ?',
          whereArgs: [conflictId],
        );
      } finally {
        await txn.execute('UPDATE sync_runtime SET applying_remote = 0 WHERE id = 1');
      }
    });
    await refreshStatus();
  }

  Future<int> recoverMissing(IntegrityReport report) async {
    final n = await _requeue(report.missingOnServer);
    scheduleBackgroundPush(delay: const Duration(milliseconds: 300));
    return n;
  }

  /// [onServer]: the server has an earlier version, so its version number is kept
  /// and a newer edit made elsewhere is still noticed.
  Future<int> _requeue(List<String> keys, {bool onServer = false}) async {
    final db = await DatabaseHelper.instance.database;
    var n = 0;
    for (final key in keys) {
      final i = key.indexOf(':');
      final entity = key.substring(0, i);
      final uid = key.substring(i + 1);
      final table = kSyncedTables.firstWhere((t) => t.entity == entity).table;
      final rows = await db.query(table, columns: ['id'], where: 'uid = ?', whereArgs: [uid], limit: 1);
      if (rows.isEmpty) continue;
      await db.transaction((txn) async {
        if (!onServer) {
          await txn.execute('UPDATE sync_runtime SET applying_remote = 1 WHERE id = 1');
          await txn.update(table, {'server_version': 0, 'last_synced_checksum': null}, where: 'uid = ?', whereArgs: [uid]);
          await txn.execute('UPDATE sync_runtime SET applying_remote = 0 WHERE id = 1');
        }
        await txn.insert('sync_changes', {
          'entity': entity,
          'uid': uid,
          'op': 'upsert',
          'local_id': rows.first['id'],
          'mutation_id': uuidV7(),
          'changed_at': clock(),
        });
      });
      n++;
    }
    return n;
  }

  Future<void> retryFailed() async {
    final db = await DatabaseHelper.instance.database;
    await db.rawUpdate(
      "UPDATE sync_changes SET status = 'pending', attempts = 0, next_attempt_at = 0, dead_lettered_at = NULL, worker_id = NULL, locked_at = NULL WHERE status IN ('quarantined', 'dead_letter', 'failed', 'retry')",
    );
    await refreshStatus();
    scheduleBackgroundPush(delay: const Duration(milliseconds: 300));
  }

  /* ---------------------------------------------------------------- http */

  void _dropClient() {
    _client?.close(force: true);
    _client = null;
  }

  Future<Map<String, Object?>> _request(
    String method,
    String url,
    String token,
    Object? body, {
    Map<String, String> extraHeaders = const {},
    Future<void> Function()? onTransportFailure,
  }) async {
    final uri = Uri.parse(url);
    final headers = {
      'Content-Type': 'application/json; charset=utf-8',
      'Accept': 'application/json',
      'Authorization': 'Bearer $token',
      ...extraHeaders,
    };
    final encoded = body == null ? null : jsonEncode(body);
    ({int statusCode, String body}) res;
    try {
      if (customHttp != null) {
        res = await customHttp!(method, uri, headers, encoded);
      } else {
        // One connection for push, pull and verify instead of a TLS handshake each.
        final client = _client ??= HttpClient()..connectionTimeout = const Duration(seconds: 30);
        try {
          final req = method == 'GET' ? await client.getUrl(uri) : await client.postUrl(uri);
          headers.forEach(req.headers.set);
          if (encoded != null) req.add(utf8.encode(encoded));
          final resp = await req.close().timeout(_requestTimeout);
          res = (statusCode: resp.statusCode, body: await resp.transform(utf8.decoder).join().timeout(_requestTimeout));
        } catch (_) {
          _dropClient();
          rethrow;
        }
      }
    } on TimeoutException {
      await onTransportFailure?.call();
      throw _HttpFailure(null, 'Server timed out while waking up or responding. Your changes are saved locally.');
    } on HandshakeException catch (e) {
      await onTransportFailure?.call();
      throw _HttpFailure(null, 'Secure HTTPS connection failed (${e.message}). Check date/time or server URL.');
    } on SocketException catch (e) {
      await onTransportFailure?.call();
      throw _HttpFailure(null, 'No connection to the server (${e.message}). Your changes are saved on this phone.');
    } catch (e) {
      await onTransportFailure?.call();
      throw _HttpFailure(null, 'Could not reach the server ($e). Your changes are saved on this phone.');
    }
    if (res.statusCode == 401) {
      throw _HttpFailure(401, sessionExpiredMessage);
    }
    if (res.statusCode == 403) {
      String? msg;
      try {
        final decoded = jsonDecode(res.body);
        if (decoded is Map && decoded['error'] is String) msg = decoded['error'] as String;
      } catch (_) {}
      throw _HttpFailure(403, msg ?? 'Access denied by server (HTTP 403).');
    }
    if (res.statusCode < 200 || res.statusCode >= 300) {
      await onTransportFailure?.call();
      String? serverMsg;
      try {
        final decoded = jsonDecode(res.body);
        if (decoded is Map && decoded['error'] is String) serverMsg = decoded['error'] as String;
      } catch (_) {}
      throw _HttpFailure(
        res.statusCode,
        res.statusCode >= 500
            ? 'The server is waking up or temporarily unavailable (HTTP ${res.statusCode}).'
            : (res.statusCode == 404
                ? 'Sync v2 endpoint not found (HTTP 404). Server needs update.'
                : (serverMsg ?? 'Server returned HTTP ${res.statusCode}. Will retry.')),
      );
    }
    try {
      final decoded = jsonDecode(res.body);
      if (decoded is Map) return decoded.cast<String, Object?>();
    } catch (_) {}
    await onTransportFailure?.call();
    throw _HttpFailure(res.statusCode, 'Unexpected server response. Will retry.');
  }
}
