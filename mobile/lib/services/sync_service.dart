import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../core/database/database_helper.dart';
import 'auth_service.dart';

typedef SyncHttpPost = Future<({int statusCode, String body})> Function(
  Uri uri,
  Map<String, String> headers,
  String body,
);

class SyncStatusInfo {
  final int pendingCount;
  final bool isSyncing;
  final DateTime? lastSyncAt;
  final String? lastError;

  const SyncStatusInfo({
    this.pendingCount = 0,
    this.isSyncing = false,
    this.lastSyncAt,
    this.lastError,
  });

  SyncStatusInfo copyWith({
    int? pendingCount,
    bool? isSyncing,
    DateTime? lastSyncAt,
    String? lastError,
    bool clearError = false,
  }) {
    return SyncStatusInfo(
      pendingCount: pendingCount ?? this.pendingCount,
      isSyncing: isSyncing ?? this.isSyncing,
      lastSyncAt: lastSyncAt ?? this.lastSyncAt,
      lastError: clearError ? null : (lastError ?? this.lastError),
    );
  }
}

class SyncService with ChangeNotifier {
  static final SyncService instance = SyncService._internal();

  SyncService._internal();

  static const Duration _defaultDebounce = Duration(seconds: 2);
  static const Duration _periodicInterval = Duration(seconds: 45);
  static const Duration _batchPacingDelay = Duration(milliseconds: 250);
  static const int _batchSize = 15;
  static const int _snapshotChunkSize = 30;

  @visibleForTesting
  bool allowInTests = false;

  @visibleForTesting
  SyncHttpPost? customHttpPost;

  Timer? _debounceTimer;
  Timer? _periodicTimer;
  bool _isStarted = false;
  bool _isSyncing = false;
  int _consecutiveFailures = 0;
  DateTime? _nextRetryAt;
  // Token the server rejected with 401; sync pauses until the user signs in again.
  String? _rejectedAuthToken;
  SyncStatusInfo _status = const SyncStatusInfo();

  static const String sessionExpiredMessage =
      'Your session has expired. Sign out and sign in again to resume cloud sync.';

  /// True when the server rejected the stored session (expired, reset or deleted account).
  bool get sessionExpired => _rejectedAuthToken != null;

  SyncStatusInfo get status => _status;
  int get pendingCount => _status.pendingCount;
  bool get isSyncing => _isSyncing;
  DateTime? get lastSyncAt => _status.lastSyncAt;
  String? get lastError => _status.lastError;

  bool get _isBlockedInTestEnv =>
      !kIsWeb && !allowInTests && Platform.environment.containsKey('FLUTTER_TEST');

  void start() {
    if (_isBlockedInTestEnv) return;
    if (_isStarted) return;
    _isStarted = true;

    DatabaseHelper.instance.onSyncQueueChanged = () {
      scheduleBackgroundPush();
    };

    refreshStatus();

    _periodicTimer?.cancel();
    _periodicTimer = Timer.periodic(_periodicInterval, (_) {
      unawaited(flushPending());
    });

    // Gentle startup push after UI renders so local UI remains instant
    scheduleBackgroundPush(delay: const Duration(milliseconds: 1500));
  }

  void stop() {
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _periodicTimer?.cancel();
    _periodicTimer = null;
    _isStarted = false;
  }

  @visibleForTesting
  void resetForTesting() {
    stop();
    allowInTests = false;
    customHttpPost = null;
    _isSyncing = false;
    _consecutiveFailures = 0;
    _nextRetryAt = null;
    _rejectedAuthToken = null;
    _status = const SyncStatusInfo();
    DatabaseHelper.instance.onSyncQueueChanged = null;
  }

  Future<void> refreshStatus() async {
    try {
      final db = DatabaseHelper.instance;
      final pending = await db.getPendingSyncCount();
      final lastSyncRaw = await db.getSettingValue('cloud_last_sync_at');
      final lastSyncParsed = lastSyncRaw != null ? DateTime.tryParse(lastSyncRaw) : null;
      _status = _status.copyWith(
        pendingCount: pending,
        lastSyncAt: lastSyncParsed ?? _status.lastSyncAt,
      );
      notifyListeners();
    } catch (_) {}
  }

  void scheduleBackgroundPush({Duration delay = _defaultDebounce}) {
    if (_isBlockedInTestEnv) return;

    unawaited(refreshStatus());
    _debounceTimer?.cancel();
    _debounceTimer = Timer(delay, () {
      unawaited(flushPending());
    });
  }

  /// Drains the offline SQLite sync_queue slowly in background batches.
  /// Never throws onto caller or blocks offline UI flows.
  Future<bool> flushPending({bool ignoreBackoff = false}) async {
    if (kIsWeb || _isBlockedInTestEnv) return false;
    if (_isSyncing) return false;

    if (!ignoreBackoff && _nextRetryAt != null && DateTime.now().isBefore(_nextRetryAt!)) {
      return false;
    }

    _isSyncing = true;
    _status = _status.copyWith(isSyncing: true);
    notifyListeners();

    bool allSucceeded = true;

    try {
      final db = DatabaseHelper.instance;
      var settings = await db.getSettings();
      if (!settings.isCloudSyncEnabled || settings.backendUrl.trim().isEmpty) {
        return false;
      }

      if (!settings.isAuthenticated) {
        return false;
      }

      final baseUrl = settings.backendUrl
          .trim()
          .replaceAll(RegExp(r'/+$'), '')
          .replaceFirst(RegExp(r'/api$'), '');

      // Complete deferred offline registration first if user registered offline
      final pendingReg = await db.getSettingValue('auth_pending_sync');
      if (pendingReg == 'register') {
        final regOk = await AuthService.instance.completePendingRegistration(baseUrl);
        if (!regOk) {
          allSucceeded = false;
          await _handleSyncFailure('Waiting to register user profile with server', const []);
          return false;
        }
        settings = await db.getSettings();
      }

      final authToken = settings.authToken;
      final workspaceId = settings.authUserId;
      if (authToken == null || authToken.isEmpty || workspaceId == null || workspaceId.isEmpty) {
        return false;
      }
      if (authToken == _rejectedAuthToken) {
        // Retrying with a revoked token can never succeed; wait for a fresh sign-in.
        allSucceeded = false;
        return false;
      }
      _rejectedAuthToken = null;

      // Ensure existing offline records prior to sync support are uploaded once
      final initialDone = await db.getSettingValue('cloud_initial_sync_done');
      if (initialDone != 'true') {
        final snapshotOk = await _pushInitialSnapshot(db, baseUrl, workspaceId, authToken);
        if (!snapshotOk) {
          allSucceeded = false;
          return false;
        }
      }

      while (true) {
        final batch = await db.getPendingSyncItems(limit: _batchSize);
        if (batch.isEmpty) break;

        final payloadItems = batch.map((row) {
          dynamic decodedPayload;
          final rawPayload = row['payload'] as String?;
          if (rawPayload != null && rawPayload.isNotEmpty) {
            try {
              decodedPayload = jsonDecode(rawPayload);
            } catch (_) {
              decodedPayload = {};
            }
          }
          return {
            'queueId': row['id'],
            'entityType': row['entity_type'],
            'entityKey': row['entity_key'],
            'operation': row['operation'],
            'payload': decodedPayload ?? const <String, dynamic>{},
          };
        }).toList();

        final sentVersions = <int, int>{
          for (final row in batch)
            if (row['id'] is int && row['updated_at'] is int) row['id'] as int: row['updated_at'] as int,
        };

        final res = await _postJson(
          Uri.parse('$baseUrl/api/sync/batch'),
          {'workspaceId': workspaceId, 'items': payloadItems},
          authToken: authToken,
        );

        if (res.statusCode == 401) {
          allSucceeded = false;
          _markSessionExpired(authToken);
          break;
        }
        if (res.statusCode < 200 || res.statusCode >= 300) {
          allSucceeded = false;
          await _handleSyncFailure('Server returned HTTP ${res.statusCode}', batch);
          break;
        }

        final decoded = jsonDecode(res.body) as Map<String, dynamic>;
        final processedRaw = decoded['processedQueueIds'] as List<dynamic>? ?? const [];
        final processedIds = processedRaw.map((e) => (e as num).toInt()).toList();
        if (processedIds.isNotEmpty) {
          await db.markSyncItemsProcessed(processedIds, sentVersions: sentVersions);
        }

        final failedList = decoded['failed'] as List<dynamic>? ?? const [];
        for (final f in failedList) {
          if (f is Map<String, dynamic> && f['queueId'] != null) {
            await db.markSyncItemFailed(
              (f['queueId'] as num).toInt(),
              (f['error'] ?? 'Remote sync rejected item').toString(),
            );
          }
        }

        _consecutiveFailures = 0;
        _nextRetryAt = null;
        final now = DateTime.now();
        await db.setLocalMetaSetting('cloud_last_sync_at', now.toIso8601String());
        _status = _status.copyWith(lastSyncAt: now, clearError: true);

        if (batch.length < _batchSize || failedList.isNotEmpty) {
          if (failedList.isNotEmpty) allSucceeded = false;
          break;
        }

        // Gentle pause between batches so UI & radio stay smooth
        await Future<void>.delayed(_batchPacingDelay);
      }
    } catch (e) {
      allSucceeded = false;
      await _handleSyncFailure(e.toString(), const []);
    } finally {
      _isSyncing = false;
      final remaining = await DatabaseHelper.instance.getPendingSyncCount().catchError((_) => 0);
      _status = _status.copyWith(
        isSyncing: false,
        pendingCount: remaining,
      );
      notifyListeners();
    }

    return allSucceeded;
  }

  Future<bool> _pushInitialSnapshot(
    DatabaseHelper db,
    String baseUrl,
    String workspaceId,
    String authToken,
  ) async {
    final snapshot = await db.buildSyncSnapshot();
    final accounts = snapshot['accounts'] as List<dynamic>;
    final categories = snapshot['categories'] as List<dynamic>;
    final settings = snapshot['settings'] as List<dynamic>;
    final expenses = snapshot['expenses'] as List<dynamic>;
    final incomes = snapshot['incomes'] as List<dynamic>;
    final transfers = snapshot['transfers'] as List<dynamic>;

    // 1. Metadata first (accounts, categories, settings)
    final metaRes = await _postJson(
      Uri.parse('$baseUrl/api/sync/snapshot'),
      {
        'workspaceId': workspaceId,
        'accounts': accounts,
        'categories': categories,
        'settings': settings,
      },
      authToken: authToken,
    );
    if (metaRes.statusCode == 401) {
      _markSessionExpired(authToken);
      return false;
    }
    if (metaRes.statusCode < 200 || metaRes.statusCode >= 300) {
      await _handleSyncFailure('Initial metadata sync HTTP ${metaRes.statusCode}', const []);
      return false;
    }

    // 2. Push existing transactions slowly in chunks
    Future<bool> pushChunked(String key, List<dynamic> records) async {
      for (int i = 0; i < records.length; i += _snapshotChunkSize) {
        final end = (i + _snapshotChunkSize < records.length) ? i + _snapshotChunkSize : records.length;
        final chunk = records.sublist(i, end);
        final res = await _postJson(
          Uri.parse('$baseUrl/api/sync/snapshot'),
          {'workspaceId': workspaceId, key: chunk},
          authToken: authToken,
        );
        if (res.statusCode == 401) {
          _markSessionExpired(authToken);
          return false;
        }
        if (res.statusCode < 200 || res.statusCode >= 300) {
          await _handleSyncFailure('Initial $key sync HTTP ${res.statusCode}', const []);
          return false;
        }
        await Future<void>.delayed(_batchPacingDelay);
      }
      return true;
    }

    if (!await pushChunked('expenses', expenses)) return false;
    if (!await pushChunked('incomes', incomes)) return false;
    if (!await pushChunked('transfers', transfers)) return false;

    final now = DateTime.now();
    await db.setLocalMetaSetting('cloud_initial_sync_done', 'true');
    await db.setLocalMetaSetting('cloud_last_sync_at', now.toIso8601String());
    _consecutiveFailures = 0;
    _nextRetryAt = null;
    _status = _status.copyWith(lastSyncAt: now, clearError: true);
    return true;
  }

  void _markSessionExpired(String authToken) {
    _rejectedAuthToken = authToken;
    _status = _status.copyWith(lastError: sessionExpiredMessage);
  }

  Future<void> _handleSyncFailure(String message, List<Map<String, dynamic>> batch) async {
    _consecutiveFailures++;
    final backoffSeconds = (5 * (1 << (_consecutiveFailures - 1))).clamp(5, 120);
    _nextRetryAt = DateTime.now().add(Duration(seconds: backoffSeconds));
    _status = _status.copyWith(lastError: message);

    final db = DatabaseHelper.instance;
    for (final row in batch) {
      final qId = row['id'] as int?;
      if (qId != null) {
        await db.markSyncItemFailed(qId, message);
      }
    }
  }

  Future<({int statusCode, String body})> _postJson(
    Uri uri,
    Map<String, dynamic> payload, {
    required String authToken,
  }) async {
    final headers = {
      'Content-Type': 'application/json',
      'Authorization': 'Bearer $authToken',
    };
    final encoded = jsonEncode(payload);

    if (customHttpPost != null) {
      return await customHttpPost!(uri, headers, encoded);
    }

    final client = HttpClient();
    client.connectionTimeout = const Duration(seconds: 20);
    try {
      final req = await client.postUrl(uri);
      req.headers.set(HttpHeaders.contentTypeHeader, 'application/json; charset=utf-8');
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $authToken');
      req.add(utf8.encode(encoded));
      final res = await req.close().timeout(const Duration(seconds: 45));
      final body = await res.transform(utf8.decoder).join();
      return (statusCode: res.statusCode, body: body);
    } finally {
      client.close(force: true);
    }
  }
}
