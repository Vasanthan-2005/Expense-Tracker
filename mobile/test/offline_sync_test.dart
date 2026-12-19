import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart' show Sqflite;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:expense_tracker/core/database/database_helper.dart';
import 'package:expense_tracker/models/expense.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/services/sync_service.dart';
import 'package:expense_tracker/sync/sync_ids.dart';

import 'support/fake_v2_server.dart';

void main() {
  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  group('Offline-first sync (v2)', () {
    final dbHelper = DatabaseHelper.instance;

    setUp(() async {
      SyncService.instance.resetForTesting();
      await dbHelper.clearAllData();
      final provider = SettingsProvider();
      await provider.loadSettings();
      await provider.setUserSession(userId: 'usr_sync', email: 'sync@test.com', token: 'tok_sync');
    });

    tearDown(() => SyncService.instance.resetForTesting());

    Future<int> addExpense(int amount, String note) async {
      final now = DateTime.now();
      final accounts = await dbHelper.getAccounts();
      final categories = await dbHelper.getCategories(type: 'expense');
      return dbHelper.insertExpense(Expense(
        amountMinorUnits: amount,
        categoryId: categories.first.id!,
        accountId: accounts.first.id!,
        note: note,
        date: now,
        timeString: '12:30',
        createdAt: now,
        updatedAt: now,
      ));
    }

    test('1. every local write is captured in the outbox immediately, with a stable UID', () async {
      final id = await addExpense(15000, 'Offline lunch');
      final db = await dbHelper.database;
      final row = (await db.query('expenses', where: 'id = ?', whereArgs: [id])).first;
      expect(isUuid(row['uid'] as String?), isTrue);
      final changes = await db.query('sync_changes', where: 'uid = ?', whereArgs: [row['uid']]);
      expect(changes, hasLength(1));
      expect(isUuid(changes.single['mutation_id'] as String?), isTrue);
      expect(await dbHelper.getPendingSyncCount(), 1);
    });

    test('2. several edits push as one mutation with the latest values, then the outbox empties', () async {
      final id = await addExpense(15000, 'Offline lunch');
      final now = DateTime.now();
      final accounts = await dbHelper.getAccounts();
      final categories = await dbHelper.getCategories(type: 'expense');
      for (final amount in [20000, 22500]) {
        await dbHelper.updateExpense(Expense(
          id: id, amountMinorUnits: amount, categoryId: categories.first.id!, accountId: accounts.first.id!,
          note: 'Updated lunch', date: now, timeString: '12:30', createdAt: now, updatedAt: now,
        ));
      }
      final server = FakeV2Server();
      SyncService.instance.allowInTests = true;
      SyncService.instance.customHttp = server.handle;
      expect(await SyncService.instance.flushPending(ignoreBackoff: true), isTrue);
      final pushed = server.pushed('expense').toList();
      expect(pushed, hasLength(1));
      expect((pushed.single['data'] as Map)['amount'], 22500);
      expect(server.authHeaders.toSet(), {'Bearer tok_sync'});
      expect(await dbHelper.getPendingSyncCount(), 0);
    });

    test('3. a network failure keeps every change queued (never abandoned) and recovers later', () async {
      await addExpense(9900, 'Offline coffee');
      SyncService.instance.allowInTests = true;
      SyncService.instance.customHttp = (m, u, h, b) async => throw const SocketException('no network');
      for (var i = 0; i < 40; i++) {
        expect(await SyncService.instance.flushPending(ignoreBackoff: true), isFalse);
      }
      final db = await dbHelper.database;
      expect(Sqflite.firstIntValue(await db.rawQuery("SELECT COUNT(*) FROM sync_changes WHERE status = 'quarantined'")), 0);
      expect(await dbHelper.getPendingSyncCount(), greaterThan(0));

      final server = FakeV2Server();
      SyncService.instance.customHttp = server.handle;
      expect(await SyncService.instance.flushPending(ignoreBackoff: true), isTrue);
      expect(server.pushed('expense').map((m) => (m['data'] as Map)['note']), contains('Offline coffee'));
      expect(await dbHelper.getPendingSyncCount(), 0);
    });
  });
}
