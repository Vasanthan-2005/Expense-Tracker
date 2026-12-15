import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:expense_tracker/core/database/database_helper.dart';
import 'package:expense_tracker/models/expense.dart';
import 'package:expense_tracker/services/sync_service.dart';

void main() {
  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  group('Offline-First Background Sync Tests', () {
    final dbHelper = DatabaseHelper.instance;

    setUp(() async {
      SyncService.instance.resetForTesting();
      await dbHelper.clearAllData();
      await dbHelper.syncDefaultCategories();
    });

    tearDown(() {
      SyncService.instance.resetForTesting();
    });

    test('1. Local CRUD saves immediately offline and coalesces sync_queue entries', () async {
      final now = DateTime.now();
      final accounts = await dbHelper.getAccounts();
      final categories = await dbHelper.getCategories(type: 'expense');

      // Insert single expense offline
      final expId = await dbHelper.insertExpense(Expense(
        amountMinorUnits: 15000,
        categoryId: categories.first.id!,
        accountId: accounts.first.id!,
        note: 'Offline lunch',
        date: now,
        timeString: '12:30',
        createdAt: now,
        updatedAt: now,
      ));

      // Update the same expense offline twice -> coalesces into one upsert row
      await dbHelper.updateExpense(Expense(
        id: expId,
        amountMinorUnits: 22500,
        categoryId: categories.first.id!,
        accountId: accounts.first.id!,
        note: 'Updated lunch',
        date: now,
        timeString: '12:30',
        createdAt: now,
        updatedAt: now.add(const Duration(seconds: 10)),
      ));

      final pendingItems = await dbHelper.getPendingSyncItems(limit: 50);
      final expenseQueueRows = pendingItems
          .where((row) => row['entity_type'] == 'expense' && row['entity_key'] == expId.toString())
          .toList();

      expect(expenseQueueRows.length, equals(1));
      expect(expenseQueueRows.first['operation'], equals('upsert'));
      final payload = jsonDecode(expenseQueueRows.first['payload'] as String) as Map<String, dynamic>;
      expect(payload['amount'], equals(22500));
      expect(payload['note'], equals('Updated lunch'));

      // Local SQLite data is readable immediately offline
      final expenses = await dbHelper.getExpenses();
      expect(expenses.single.amountMinorUnits, equals(22500));
    });

    test('2. SyncService pushes initial snapshot and drains batch queue slowly in background', () async {
      final now = DateTime.now();
      final accounts = await dbHelper.getAccounts();
      final categories = await dbHelper.getCategories(type: 'expense');

      await dbHelper.insertExpenses([
        Expense(
          amountMinorUnits: 5000,
          categoryId: categories[0].id!,
          accountId: accounts.first.id!,
          note: 'Coffee',
          date: now,
          timeString: '09:00',
          createdAt: now,
          updatedAt: now,
        ),
        Expense(
          amountMinorUnits: 12000,
          categoryId: categories[1].id!,
          accountId: accounts.first.id!,
          note: 'Bus pass',
          date: now,
          timeString: '09:30',
          createdAt: now,
          updatedAt: now,
        ),
      ]);

      await dbHelper.setLocalMetaSetting('auth_user_id', 'usr_test_1');
      await dbHelper.setLocalMetaSetting('auth_email', 'test@example.com');
      await dbHelper.setLocalMetaSetting('auth_token', 'test_token_123');

      final postedEndpoints = <String>[];
      final syncedExpenseIds = <int>[];

      SyncService.instance.allowInTests = true;
      SyncService.instance.customHttpPost = (uri, headers, body) async {
        postedEndpoints.add(uri.path);
        final decoded = jsonDecode(body) as Map<String, dynamic>;
        if (uri.path.endsWith('/api/sync/snapshot')) {
          final expenses = decoded['expenses'] as List<dynamic>? ?? const [];
          for (final item in expenses) {
            syncedExpenseIds.add(((item as Map)['id'] as num).toInt());
          }
          return (statusCode: 200, body: jsonEncode({'ok': true}));
        }
        if (uri.path.endsWith('/api/sync/batch')) {
          final items = decoded['items'] as List<dynamic>? ?? const [];
          final processedQueueIds = items.map((e) => (e as Map)['queueId']).toList();
          return (
            statusCode: 200,
            body: jsonEncode({
              'ok': true,
              'processedQueueIds': processedQueueIds,
              'failed': <dynamic>[],
            }),
          );
        }
        return (statusCode: 404, body: '{}');
      };

      final ok = await SyncService.instance.flushPending(ignoreBackoff: true);
      expect(ok, isTrue);
      expect(postedEndpoints, contains('/api/sync/snapshot'));
      expect(postedEndpoints, contains('/api/sync/batch'));
      expect(syncedExpenseIds.length, equals(2));
      expect(await dbHelper.getPendingSyncCount(), equals(0));
      expect(await dbHelper.getSettingValue('cloud_initial_sync_done'), equals('true'));
    });

    test('3. SyncService preserves offline queue on network failure and recovers later', () async {
      await dbHelper.setLocalMetaSetting('auth_user_id', 'usr_test_1');
      await dbHelper.setLocalMetaSetting('auth_email', 'test@example.com');
      await dbHelper.setLocalMetaSetting('auth_token', 'test_token_123');
      await dbHelper.setLocalMetaSetting('cloud_initial_sync_done', 'true');
      await dbHelper.markSyncItemsProcessed(
        (await dbHelper.getPendingSyncItems(limit: 100)).map((r) => r['id'] as int).toList(),
      );

      final now = DateTime.now();
      final accounts = await dbHelper.getAccounts();
      final categories = await dbHelper.getCategories(type: 'expense');

      await dbHelper.insertExpense(Expense(
        amountMinorUnits: 9900,
        categoryId: categories.first.id!,
        accountId: accounts.first.id!,
        note: 'Offline train ticket',
        date: now,
        timeString: '18:00',
        createdAt: now,
        updatedAt: now,
      ));

      bool isServerOnline = false;
      SyncService.instance.allowInTests = true;
      SyncService.instance.customHttpPost = (uri, headers, body) async {
        if (!isServerOnline) {
          throw const SocketException('No internet connection');
        }
        final decoded = jsonDecode(body) as Map<String, dynamic>;
        final items = decoded['items'] as List<dynamic>? ?? const [];
        return (
          statusCode: 200,
          body: jsonEncode({
            'ok': true,
            'processedQueueIds': items.map((e) => (e as Map)['queueId']).toList(),
            'failed': <dynamic>[],
          }),
        );
      };

      // Attempt while offline -> fails gracefully, local expense and queue stay intact
      final offlineAttempt = await SyncService.instance.flushPending(ignoreBackoff: true);
      expect(offlineAttempt, isFalse);
      expect((await dbHelper.getExpenses()).length, equals(1));
      expect(await dbHelper.getPendingSyncCount(), equals(1));
      expect(SyncService.instance.lastError, isNotNull);

      // Network recovers -> queue drains cleanly
      isServerOnline = true;
      final onlineAttempt = await SyncService.instance.flushPending(ignoreBackoff: true);
      expect(onlineAttempt, isTrue);
      expect(await dbHelper.getPendingSyncCount(), equals(0));
      expect(SyncService.instance.lastError, isNull);
    });
  });
}
