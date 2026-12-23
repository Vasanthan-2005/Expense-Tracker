// End-to-end: the real app database + SyncService against the REAL Expense
// Tracker backend (started locally on an in-memory MongoDB). Exercises the
// zero-data-loss guarantees: upgrade from v9, offline, lost responses, edits
// during a push, restarts, a second device, native raw inserts, rejections.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart' show Sqflite;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:expense_tracker/core/database/database_helper.dart';
import 'package:expense_tracker/models/category.dart';
import 'package:expense_tracker/models/expense.dart';
import 'package:expense_tracker/models/income.dart';
import 'package:expense_tracker/models/transfer.dart';
import 'package:expense_tracker/services/sync_service.dart';
import 'package:expense_tracker/sync/sync_ids.dart';

late Process backend;
late String baseUrl;
late Directory tmp;

Future<({int status, dynamic body})> rest(String method, String path, {String? token, Object? body}) async {
  final client = HttpClient();
  try {
    final req = await client.openUrl(method, Uri.parse('$baseUrl/api$path'));
    req.headers.contentType = ContentType.json;
    if (token != null) req.headers.set('Authorization', 'Bearer $token');
    if (body != null) req.add(utf8.encode(jsonEncode(body)));
    final res = await req.close();
    final text = await res.transform(utf8.decoder).join();
    return (status: res.statusCode, body: text.isEmpty ? null : jsonDecode(text));
  } finally {
    client.close(force: true);
  }
}

Future<({String token, String userId})> register(String email) async {
  final r = await rest('POST', '/auth/register', body: {'email': email, 'password': 'Secret123', 'name': 'T', 'hasExistingData': true});
  expect(r.status, 201, reason: '${r.body}');
  return (token: r.body['token'] as String, userId: r.body['user']['userId'] as String);
}

Future<void> signIn(({String token, String userId}) u, String email) async {
  final h = DatabaseHelper.instance;
  for (final e in {
    'backend_api_url': baseUrl,
    'cloud_sync_enabled': 'true',
    'auth_token': u.token,
    'auth_user_id': u.userId,
    'auth_email': email,
    'auth_owner_user_id': u.userId,
  }.entries) {
    await h.setLocalMetaSetting(e.key, e.value);
  }
}

Future<void> openDevice(String name) async {
  // Let a background sync finish before its database is closed.
  await SyncService.instance.whilePaused(() async {
    await DatabaseHelper.instance.closeDatabase();
    DatabaseHelper.testDatabasePath = '${tmp.path}${Platform.pathSeparator}$name.db';
    await DatabaseHelper.instance.database;
  });
}

Future<int> count(String sql, [List<Object?>? args]) async =>
    Sqflite.firstIntValue(await (await DatabaseHelper.instance.database).rawQuery(sql, args)) ?? 0;

Expense exp(int amount, int categoryId, int? accountId, String note) {
  final now = DateTime.now();
  return Expense(amountMinorUnits: amount, categoryId: categoryId, accountId: accountId, note: note, date: now, timeString: '12:30', createdAt: now, updatedAt: now);
}

/// Converts the current v11 database file back into a v9 (pre-sync-v2) database.
Future<void> downgradeToV9(String path, List<Map<String, Object?>> legacyQueue) async {
  final db = await databaseFactoryFfi.openDatabase(path);
  for (final t in ['accounts', 'categories', 'expenses', 'incomes', 'transfers']) {
    for (final s in ['ai', 'au', 'ad']) {
      await db.execute('DROP TRIGGER IF EXISTS sync_${t}_$s');
    }
    await db.execute('DROP INDEX IF EXISTS idx_${t}_uid');
    await db.execute('ALTER TABLE $t DROP COLUMN uid');
    await db.execute('ALTER TABLE $t DROP COLUMN server_version');
    await db.execute('ALTER TABLE $t DROP COLUMN checksum');
    await db.execute('ALTER TABLE $t DROP COLUMN last_synced_checksum');
    await db.execute('ALTER TABLE $t DROP COLUMN is_deleted');
    await db.execute('ALTER TABLE $t DROP COLUMN deleted_at');
  }
  await db.execute('DROP TRIGGER IF EXISTS sync_settings_ai');
  await db.execute('DROP TRIGGER IF EXISTS sync_settings_au');
  await db.execute('ALTER TABLE categories DROP COLUMN updated_at');
  await db.execute('DROP TABLE IF EXISTS sync_changes');
  await db.execute('DROP TABLE IF EXISTS sync_runtime');
  await db.execute('DROP TABLE IF EXISTS sync_conflicts');
  await db.execute('DROP TABLE IF EXISTS local_tombstones');
  await db.execute('DROP TABLE IF EXISTS quarantined_records');
  await db.execute('DROP TABLE IF EXISTS migration_runs');
  await db.execute('DROP TABLE IF EXISTS migration_items');
  await db.execute('DROP TABLE IF EXISTS reconciliation_history');
  await db.delete('sync_queue');
  for (final row in legacyQueue) {
    await db.insert('sync_queue', row);
  }
  await db.execute('PRAGMA user_version = 9');
  await db.close();
}

final bool _backendAvailable = File('../backend/node_modules/mongodb-memory-server/package.json').existsSync();

void main() {
  if (!_backendAvailable) {
    test('sync v2 end-to-end (skipped: run `npm install` in ../backend to enable)', () {}, skip: true);
    return;
  }
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    HttpOverrides.global = null; // allow real HTTP to the local test backend
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    tmp = await Directory.systemTemp.createTemp('et_sync_v2_');
    backend = await Process.start('node', ['test/support/start-test-server.mjs'], workingDirectory: '../backend');
    final line = await backend.stdout.transform(utf8.decoder).transform(const LineSplitter()).firstWhere((l) => l.startsWith('{')).timeout(const Duration(minutes: 2));
    baseUrl = jsonDecode(line)['baseUrl'] as String;
    SyncService.instance.resetForTesting();
    SyncService.instance.allowInTests = true;
  });

  tearDownAll(() async {
    SyncService.instance.resetForTesting();
    await DatabaseHelper.instance.closeDatabase();
    DatabaseHelper.testDatabasePath = null;
    backend.stdin.close();
    backend.kill();
    try {
      await tmp.delete(recursive: true);
    } catch (_) {}
  });

  late ({String token, String userId}) user;
  const email = 'phone-owner@example.com';
  late String upgradedExpenseUid;

  test('1. upgrade from v9: uploads everything (incl. rows the old sync abandoned), adopts v1 copies, applies queued deletes', () async {
    user = await register(email);
    await openDevice('phoneA');
    final h = DatabaseHelper.instance;
    final now = DateTime.now();
    final coffee = await h.insertCategory(Category(name: 'Coffee', iconCodePoint: 1, colorValue: 0xff000000, createdAt: now, sortOrder: 20));
    final e1 = await h.insertExpense(exp(45000, 2, 2, 'groceries'));
    await h.insertExpense(exp(12000, coffee, 1, 'latte'));
    await h.insertIncome(Income(amountMinorUnits: 9900000, accountId: 3, categoryId: 11, sourceOrNote: 'salary', date: now, timeString: '09:00', createdAt: now, updatedAt: now));
    await h.insertTransfer(Transfer(amountMinorUnits: 500000, fromAccountId: 3, toAccountId: 2, note: 'move', date: now, timeString: '10:00', createdAt: now, updatedAt: now));
    final path = DatabaseHelper.testDatabasePath!;
    await h.closeDatabase();

    // The old app had already pushed an outdated copy of e1 and an expense it later deleted.
    final v1 = await rest('POST', '/sync/batch', token: user.token, body: {
      'items': [
        {'queueId': 1, 'entityType': 'expense', 'entityKey': '$e1', 'operation': 'upsert', 'payload': {'id': e1, 'amount': 1, 'category_id': 2, 'account_id': 2, 'note': 'stale', 'date': '2026-12-01', 'time': '08:00', 'created_at': 1, 'updated_at': 1}},
        {'queueId': 2, 'entityType': 'expense', 'entityKey': '999', 'operation': 'upsert', 'payload': {'id': 999, 'amount': 700, 'category_id': 2, 'account_id': 2, 'note': 'deleted later', 'date': '2026-12-01', 'time': '08:00', 'created_at': 1, 'updated_at': 1}},
      ],
    });
    expect(v1.status, 200);
    final ms = now.millisecondsSinceEpoch;
    await downgradeToV9(path, [
      // Gave up after 25 failures: the old app would never send this again.
      {'entity_type': 'expense', 'entity_key': '$e1', 'operation': 'upsert', 'payload': '{}', 'status': 'failed', 'attempts': 25, 'created_at': ms, 'updated_at': ms},
      {'entity_type': 'expense', 'entity_key': '999', 'operation': 'delete', 'payload': null, 'status': 'pending', 'attempts': 0, 'created_at': ms, 'updated_at': ms},
    ]);

    await DatabaseHelper.instance.database; // onUpgrade 9 -> 10
    await signIn(user, email);
    expect(await count("SELECT COUNT(*) FROM sync_changes WHERE legacy = 1"), greaterThan(20));
    expect(await count('SELECT COUNT(*) FROM expenses WHERE uid IS NULL'), 0);

    expect(await SyncService.instance.flushPending(ignoreBackoff: true), isTrue, reason: SyncService.instance.lastError);
    expect(await count('SELECT COUNT(*) FROM sync_changes'), 0);

    final expenses = (await rest('GET', '/expenses', token: user.token)).body['data'] as List;
    expect(expenses.length, 2, reason: 'adopted v1 copy, no duplicate; queued delete applied');
    final adopted = expenses.firstWhere((x) => x['note'] == 'groceries');
    expect(adopted['amount'], 45000, reason: 'phone data replaced the stale server copy');
    expect(adopted['localId'], e1, reason: 'kept its existing server id');
    upgradedExpenseUid = adopted['uid'] as String;
    expect(expenses.any((x) => x['localId'] == 999), isFalse);
    final cats = (await rest('GET', '/categories', token: user.token)).body['data'] as List;
    expect(cats.length, 14, reason: '13 defaults + Coffee, no duplicates');
    expect(((await rest('GET', '/incomes', token: user.token)).body['data'] as List).length, 1);
    expect(((await rest('GET', '/transfers', token: user.token)).body['data'] as List).length, 1);

    final report = await SyncService.instance.integrityReport();
    expect(report.missingOnServer, isEmpty);
    expect(report.duplicateUids, 0);
    expect(report.verified, report.localRecords);
  });

  test('2. offline: changes stay saved, are retried with backoff (never abandoned), survive a restart, then sync', () async {
    SyncService.instance.customHttp = (m, u, h, b) async => throw const SocketException('offline');
    final id = await DatabaseHelper.instance.insertExpense(exp(3300, 2, 2, 'offline tea'));
    for (var i = 0; i < 30; i++) {
      expect(await SyncService.instance.flushPending(ignoreBackoff: true), isFalse);
    }
    expect(await count("SELECT COUNT(*) FROM sync_changes WHERE status = 'pending'"), greaterThan(0));
    expect(await count("SELECT COUNT(*) FROM sync_changes WHERE status = 'quarantined'"), 0, reason: 'network errors never abandon data');
    expect(SyncService.instance.status.waitingForNetwork, isTrue);

    await openDevice('phoneA'); // app restart while offline
    expect(await count('SELECT COUNT(*) FROM expenses WHERE id = ?', [id]), 1);
    expect(await count("SELECT COUNT(*) FROM sync_changes WHERE status = 'pending'"), greaterThan(0));

    SyncService.instance.customHttp = null; // connection restored
    expect(await SyncService.instance.flushPending(ignoreBackoff: true), isTrue, reason: SyncService.instance.lastError);
    final notes = ((await rest('GET', '/expenses', token: user.token)).body['data'] as List).map((x) => x['note']).toList();
    expect(notes, contains('offline tea'));
  });

  test('3. a lost response is retried without creating a duplicate', () async {
    final real = HttpClient();
    SyncService.instance.customHttp = (m, u, h, b) async {
      final req = await real.openUrl(m, u);
      h.forEach(req.headers.set);
      if (b != null) req.add(utf8.encode(b));
      await (await req.close()).drain<void>();
      throw const SocketException('connection reset after the server committed');
    };
    await DatabaseHelper.instance.insertExpense(exp(2100, 2, 2, 'only once'));
    expect(await SyncService.instance.flushPending(ignoreBackoff: true), isFalse);
    SyncService.instance.customHttp = null;
    real.close(force: true);
    expect(await SyncService.instance.flushPending(ignoreBackoff: true), isTrue);
    final list = (await rest('GET', '/expenses', token: user.token)).body['data'] as List;
    expect(list.where((x) => x['note'] == 'only once').length, 1);
  });

  test('4. an edit made while a push is in flight is not lost', () async {
    final id = await DatabaseHelper.instance.insertExpense(exp(1000, 2, 2, 'edited mid-push'));
    final real = HttpClient();
    var edited = false;
    SyncService.instance.customHttp = (m, u, h, b) async {
      final req = await real.openUrl(m, u);
      h.forEach(req.headers.set);
      if (b != null) req.add(utf8.encode(b));
      final res = await req.close();
      final body = await res.transform(utf8.decoder).join();
      if (!edited && m == 'POST') {
        edited = true;
        await DatabaseHelper.instance.updateExpense(Expense(
            id: id, amountMinorUnits: 77700, categoryId: 2, accountId: 2, note: 'edited mid-push', date: DateTime.now(), timeString: '12:30', createdAt: DateTime.now(), updatedAt: DateTime.now()));
      }
      return (statusCode: res.statusCode, body: body);
    };
    await SyncService.instance.flushPending(ignoreBackoff: true);
    SyncService.instance.customHttp = null;
    real.close(force: true);
    await SyncService.instance.flushPending(ignoreBackoff: true);
    final row = ((await rest('GET', '/expenses', token: user.token)).body['data'] as List).firstWhere((x) => x['note'] == 'edited mid-push');
    expect(row['amount'], 77700);
  });

  test('5. native raw inserts (quick-add bubble path) are captured by triggers', () async {
    final db = await DatabaseHelper.instance.database;
    final id = await db.rawInsert(
        "INSERT INTO expenses (amount, category_id, account_id, note, date, time, created_at, updated_at) VALUES (4200, 2, 2, 'bubble', '2026-12-19', '18:00', 1, 1)");
    final row = (await db.query('expenses', where: 'id = ?', whereArgs: [id])).first;
    expect(isUuid(row['uid'] as String?), isTrue);
    expect(await count('SELECT COUNT(*) FROM sync_changes WHERE uid = ?', [row['uid']]), 1);
    expect(await SyncService.instance.flushPending(ignoreBackoff: true), isTrue);
  });

  test('6. invalid data is set aside (kept locally, visible), never silently dropped', () async {
    final db = await DatabaseHelper.instance.database;
    await db.rawInsert(
        "INSERT INTO expenses (amount, category_id, account_id, note, date, time, created_at, updated_at) VALUES (0, 2, 2, 'zero', '2026-12-19', '18:00', 1, 1)");
    await SyncService.instance.flushPending(ignoreBackoff: true);
    expect(await count("SELECT COUNT(*) FROM sync_changes WHERE status = 'quarantined'"), 1);
    expect(await count("SELECT COUNT(*) FROM expenses WHERE note = 'zero'"), 1);
    expect(SyncService.instance.status.failedCount, 1);
    await db.delete('expenses', where: "note = 'zero'"); // user deletes it; the delete supersedes
    await SyncService.instance.retryFailed();
    await SyncService.instance.flushPending(ignoreBackoff: true);
  });

  test('7. a second phone restores everything before pushing, then both stay in step', () async {
    final serverCount = ((await rest('GET', '/expenses', token: user.token)).body['data'] as List).length;
    await openDevice('phoneB'); // fresh install
    await signIn(user, email);
    expect(await SyncService.instance.flushPending(ignoreBackoff: true), isTrue, reason: SyncService.instance.lastError);
    expect(await count('SELECT COUNT(*) FROM expenses'), serverCount);
    expect(await count('SELECT COUNT(*) FROM categories'), 14, reason: 'defaults merged, not duplicated');
    final rb = await SyncService.instance.integrityReport();
    expect(rb.healthy, isTrue,
        reason: 'missing=${rb.missingOnServer} failed=${rb.failed} dupes=${rb.duplicateUids} serverOnly=${rb.serverOnly} mismatch=${rb.versionMismatch}');

    final idOnB = Sqflite.firstIntValue(await (await DatabaseHelper.instance.database)
        .rawQuery('SELECT id FROM expenses WHERE uid = ?', [upgradedExpenseUid]))!;
    await DatabaseHelper.instance.updateExpense(Expense(
        id: idOnB, amountMinorUnits: 46000, categoryId: 2, accountId: 2, note: 'groceries', date: DateTime.now(), timeString: '12:30', createdAt: DateTime.now(), updatedAt: DateTime.now()));
    expect(await SyncService.instance.flushPending(ignoreBackoff: true), isTrue);

    await openDevice('phoneA');
    expect(await SyncService.instance.flushPending(ignoreBackoff: true), isTrue);
    final onA = (await (await DatabaseHelper.instance.database).query('expenses', where: 'uid = ?', whereArgs: [upgradedExpenseUid])).first;
    expect(onA['amount'], 46000, reason: 'edit from phone B reached phone A');
    final report = await SyncService.instance.integrityReport();
    expect(report.missingOnServer, isEmpty);
    expect(
      report.healthy,
      isTrue,
      reason: 'local=${report.localRecords} srv=${report.serverRecords} ver=${report.verified} '
          'pending=${report.pending} failed=${report.failed} dead=${report.deadLettered} quar=${report.quarantinedLocal} '
          'conflicts=${report.openConflicts} missing=${report.missingOnServer} srvOnly=${report.serverOnly} '
          'verMismatch=${report.versionMismatch} csumMismatch=${report.checksumMismatch} '
          'relErr=${report.relationshipErrors} dupes=${report.duplicateUids}',
    );
  });

  test('8. an account switch wipes only this phone, never the server', () async {
    final before = ((await rest('GET', '/expenses', token: user.token)).body['data'] as List).length;
    await DatabaseHelper.instance.clearAllData();
    expect(await count('SELECT COUNT(*) FROM sync_changes'), 0);
    expect(await count('SELECT COUNT(*) FROM categories WHERE uid IS NULL'), 0);
    final after = ((await rest('GET', '/expenses', token: user.token)).body['data'] as List).length;
    expect(after, before);
  });
}
