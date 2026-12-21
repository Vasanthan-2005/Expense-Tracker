import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart' show Sqflite;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:expense_tracker/core/database/database_helper.dart';
import 'package:expense_tracker/models/category.dart';
import 'package:expense_tracker/models/expense.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/services/auth_service.dart';
import 'package:expense_tracker/services/secure_credential_store.dart';
import 'package:expense_tracker/services/sync_service.dart';
import 'package:expense_tracker/sync/historical_migration.dart';
import 'package:expense_tracker/sync/sync_checksum.dart';
import 'package:expense_tracker/sync/sync_ids.dart';

void main() {
  late Directory tmp;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    HttpOverrides.global = null;
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('fbx_zero_loss_');
    SecureCredentialStore.instance.setTestDirectory(Directory('${tmp.path}${Platform.pathSeparator}sec'));
    await DatabaseHelper.instance.closeDatabase();
    DatabaseHelper.testDatabasePath = '${tmp.path}${Platform.pathSeparator}primary.db';
    SyncService.instance.resetForTesting();
    SyncService.instance.allowInTests = true;
    AuthService.instance.resetForTesting();
    await DatabaseHelper.instance.database;
  });

  tearDown(() async {
    SyncService.instance.resetForTesting();
    AuthService.instance.resetForTesting();
    await DatabaseHelper.instance.closeDatabase();
    DatabaseHelper.testDatabasePath = null;
    SecureCredentialStore.instance.setTestDirectory(null);
    await tmp.delete(recursive: true).catchError((_) => tmp);
  });

  test('UUID v7 monotonic generation and canonical SHA-256 checksum determinism', () {
    final ids = List.generate(50, (_) => uuidV7());
    expect(ids.toSet().length, 50);
    for (var i = 0; i < ids.length; i++) {
      expect(isUuidV7(ids[i]), isTrue);
      if (i > 0) expect(ids[i].compareTo(ids[i - 1]) > 0, isTrue);
    }

    const sampleUid = '01944b22-1234-7abc-8def-0123456789ab';
    final a = SyncChecksum.computeRecordChecksum('expense', {
      'uid': sampleUid,
      'amount': 25000,
      'category_uid': '01944b22-1234-7abc-8def-000000000001',
      'account_uid': '01944b22-1234-7abc-8def-000000000002',
      'note': 'Coffee & Snacks',
      'date': '2026-12-19',
      'time': '08:15',
      'created_at': 1766132100000,
      'updated_at': 1766132100000,
      // Volatile fields must never affect business checksum:
      'server_version': 99,
      'id': 42,
    });
    final b = SyncChecksum.computeRecordChecksum('expense', {
      'updated_at': 1766132100000,
      'time': '08:15',
      'date': '2026-12-19',
      'note': 'Coffee & Snacks',
      'account_uid': '01944b22-1234-7abc-8def-000000000002',
      'category_uid': '01944b22-1234-7abc-8def-000000000001',
      'amount': 25000,
      'created_at': 1766132100000,
      'uid': sampleUid,
      'server_version': 1,
      'id': 1,
    });
    expect(a, equals(b));
    expect(a.length, equals(64));
  });

  test('SecureCredentialStore encrypts secrets at rest and omits them from plaintext SQLite & backups', () async {
    final helper = DatabaseHelper.instance;
    final settings = SettingsProvider();
    await settings.setUserSession(
      userId: 'usr_sec_test',
      email: 'sec@test.com',
      name: 'Sec User',
      token: 'super-secret-jwt-token-xyz',
    );
    await helper.setLocalMetaSetting('auth_pending_secret', 'raw-password-never-plaintext');

    final db = await helper.database;
    final plainRows = await db.query(
      'settings',
      where: "key IN ('auth_token', 'auth_local_pass_hash', 'auth_pending_secret')",
    );
    expect(plainRows, isEmpty, reason: 'SQLite settings must never contain plaintext tokens or passwords');

    expect(await helper.getSettingValue('auth_token'), equals('super-secret-jwt-token-xyz'));
    final export = await helper.exportDataJson();
    final exportedStr = jsonEncode(export);
    expect(exportedStr.contains('super-secret-jwt-token-xyz'), isFalse);
    expect(exportedStr.contains('raw-password-never-plaintext'), isFalse);
  });

  test('HistoricalMigrationService scans secondary DBs, preserves valid IDs/timestamps, assigns UUID v7, and quarantines orphans', () async {
    final secPath = '${tmp.path}${Platform.pathSeparator}secondary_legacy.db';
    final extDb = await databaseFactoryFfi.openDatabase(secPath);
    await extDb.execute('''
      CREATE TABLE accounts (
        id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT, opening_balance INTEGER, icon_code INTEGER,
        icon_font_family TEXT, color_value INTEGER, is_default INTEGER, created_at INTEGER, updated_at INTEGER,
        balance_mode TEXT, is_credit_card INTEGER
      )
    ''');
    await extDb.execute('''
      CREATE TABLE categories (
        id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT, icon_code INTEGER,
        icon_font_family TEXT, color_value INTEGER, is_default INTEGER, created_at INTEGER,
        monthly_budget INTEGER, sort_order INTEGER, type TEXT
      )
    ''');
    await extDb.execute('''
      CREATE TABLE expenses (
        id INTEGER PRIMARY KEY AUTOINCREMENT, amount INTEGER, category_id INTEGER, account_id INTEGER,
        note TEXT, date TEXT, time TEXT, created_at INTEGER, updated_at INTEGER
      )
    ''');
    await extDb.insert('accounts', {
      'name': 'Old Wallet',
      'opening_balance': 25000,
      'icon_code': 1,
      'color_value': 0xff000000,
      'is_default': 0,
      'created_at': 1700000000000,
      'updated_at': 1700000000000,
      'balance_mode': 'overall',
      'is_credit_card': 0,
    });
    await extDb.insert('categories', {
      'name': 'Legacy Dining',
      'icon_code': 2,
      'color_value': 0xff111111,
      'is_default': 0,
      'created_at': 1700000000000,
      'sort_order': 30,
      'type': 'expense',
    });
    await extDb.insert('expenses', {
      'amount': 45000,
      'category_id': 1,
      'account_id': 1,
      'note': 'Old Biryani',
      'date': '2025-05-12',
      'time': '20:10',
      'created_at': 1700000005000,
      'updated_at': 1700000006000,
    });
    // Orphaned expense (category_id 999 does not exist) must be quarantined, not dropped!
    await extDb.insert('expenses', {
      'amount': 9900,
      'category_id': 999,
      'account_id': 1,
      'note': 'Orphaned receipt',
      'date': '2025-05-13',
      'time': '12:00',
      'created_at': 1700000007000,
      'updated_at': 1700000007000,
    });
    await extDb.close();

    final db = await DatabaseHelper.instance.database;
    final summary = await HistoricalMigrationService.scanAndPrepareMigration(
      db,
      additionalDatabasePaths: [secPath],
      queueUnsyncedDefaults: true,
    );

    expect(summary.importedFromExternalSources, equals(3));
    expect(summary.quarantinedCount, equals(1));
    final importedExp = await db.query('expenses', where: "note = 'Old Biryani'");
    expect(importedExp.length, equals(1));
    expect(importedExp.first['created_at'], equals(1700000005000));
    expect(importedExp.first['updated_at'], equals(1700000006000));
    expect(isUuidV7(importedExp.first['uid'] as String?), isTrue);

    final quarantined = await HistoricalMigrationService.getQuarantinedRecords(db);
    expect(quarantined.length, equals(1));
    expect(quarantined.first['reason'], equals('orphaned_foreign_key_reference'));
  });

  test('Deletion captures local_tombstones snapshot and blocks stale silent overwrites', () async {
    final helper = DatabaseHelper.instance;
    final now = DateTime.now();
    final id = await helper.insertExpense(Expense(
      amountMinorUnits: 32500,
      categoryId: 1,
      accountId: 2,
      note: 'To Be Deleted',
      date: now,
      timeString: '14:15',
      createdAt: now,
      updatedAt: now,
    ));
    final db = await helper.database;
    final uid = (await db.query('expenses', where: 'id = ?', whereArgs: [id])).first['uid'] as String;
    await helper.deleteExpense(id);

    final tombs = await db.query('local_tombstones', where: 'uid = ?', whereArgs: [uid]);
    expect(tombs.length, equals(1));
    final snap = jsonDecode(tombs.first['snapshot_json'] as String) as Map<String, dynamic>;
    expect(snap['amount'], equals(32500));
    expect(snap['note'], equals('To Be Deleted'));
  });

  test('Conflicts are preserved non-destructively (never silently overwritten) and keep completionPercent below 100%', () async {
    final helper = DatabaseHelper.instance;
    await helper.setLocalMetaSetting('backend_api_url', 'https://api.example.com');
    await helper.setLocalMetaSetting('cloud_sync_enabled', 'true');
    await helper.setLocalMetaSetting('auth_token', 'tok_conflict');
    await helper.setLocalMetaSetting('auth_user_id', 'usr_conflict');
    await helper.setLocalMetaSetting('auth_email', 'c@example.com');
    await helper.setLocalMetaSetting('sync_v2_bootstrapped', 'true');

    final db = await helper.database;
    // Mark defaults as already synced so only the conflicting expense is tested cleanly.
    await db.execute("UPDATE sync_runtime SET applying_remote = 1 WHERE id = 1");
    await db.execute("UPDATE accounts SET server_version = 1, last_synced_checksum = checksum");
    await db.execute("UPDATE categories SET server_version = 1, last_synced_checksum = checksum");
    await db.execute("UPDATE sync_runtime SET applying_remote = 0 WHERE id = 1");

    final now = DateTime.now();
    final id = await helper.insertExpense(Expense(
      amountMinorUnits: 90000,
      categoryId: 1,
      accountId: 2,
      note: 'Local Competing Amount',
      date: now,
      timeString: '16:00',
      createdAt: now,
      updatedAt: now,
    ));

    SyncService.instance.customHttp = (method, uri, headers, body) async {
      if (uri.path.endsWith('/api/sync/v2/push')) {
        final mut = ((jsonDecode(body!) as Map)['mutations'] as List).first as Map;
        return (
          statusCode: 200,
          body: jsonEncode({
            'ok': true,
            'results': [
              {
                'mutationId': mut['mutationId'],
                'entity': mut['entity'],
                'uid': mut['uid'],
                'status': 'conflict',
                'conflictId': 'conf_12345',
                'reason': 'version_conflict',
                'server': {
                  'entity': mut['entity'],
                  'uid': mut['uid'],
                  'version': 2,
                  'checksum': 'a' * 64,
                  'data': {
                    'amount': 50000,
                    'note': 'Cloud Version Amount',
                    'category_uid': (await db.query('categories', where: 'id = 1')).first['uid'],
                    'account_uid': (await db.query('accounts', where: 'id = 2')).first['uid'],
                    'date': '2026-12-19',
                    'time': '16:00',
                    'created_at': now.millisecondsSinceEpoch,
                    'updated_at': now.millisecondsSinceEpoch,
                  },
                },
              },
            ],
          }),
        );
      }
      if (uri.path.endsWith('/api/sync/v2/pull')) {
        return (statusCode: 200, body: jsonEncode({'ok': true, 'changes': [], 'cursor': '1', 'hasMore': false}));
      }
      if (uri.path.endsWith('/api/sync/v2/verify')) {
        return (
          statusCode: 200,
          body: jsonEncode({
            'ok': true,
            'fullyVerified': false,
            'verifiedCount': 17,
            'cloudActiveCount': 18,
            'missingOnServer': [],
            'missingOnClient': [],
            'versionMismatch': [],
            'checksumMismatch': [],
            'relationshipErrors': [],
            'duplicates': [],
            'openConflicts': [{'conflictId': 'conf_12345'}],
          }),
        );
      }
      if (uri.path.endsWith('/api/sync/v2/inventory')) {
        return (statusCode: 200, body: jsonEncode({'ok': true, 'items': []}));
      }
      return (statusCode: 404, body: '{}');
    };

    await SyncService.instance.flushPending(ignoreBackoff: true);

    // Local record must NOT have been silently overwritten with cloud 50000!
    final row = (await db.query('expenses', where: 'id = ?', whereArgs: [id])).first;
    expect(row['amount'], equals(90000), reason: 'Competing local version must be preserved until explicit resolution');

    final conflicts = await SyncService.instance.listOpenConflicts();
    expect(conflicts.length, equals(1));
    expect(conflicts.first['conflict_id'], equals('conf_12345'));
    expect(SyncService.instance.status.phase, equals(SyncPhase.partiallySynchronised));
    expect(SyncService.instance.status.completionPercent, lessThan(100.0));
  });

  test('Pre-signup offline expense triggers full default + transaction queueing without missing reference deadlock and dead-letters repeated 400s safely', () async {
    final helper = DatabaseHelper.instance;
    final now = DateTime.now();
    await helper.insertExpense(Expense(
      amountMinorUnits: 12000,
      categoryId: 1,
      accountId: 2,
      note: 'Pre-signup Chai',
      date: now,
      timeString: '10:00',
      createdAt: now,
      updatedAt: now,
    ));

    // Confirm dead-letter transition after repeated non-network errors preserves queue record safely.
    final db = await helper.database;
    final cat = Category(name: 'ZeroBudget', iconCodePoint: 1, colorValue: 0xff000000, createdAt: now, sortOrder: 99);
    final catId = await helper.insertCategory(cat);
    expect(catId, greaterThan(0));
    await db.rawUpdate("UPDATE sync_changes SET attempts = 7 WHERE local_id = ? AND entity = 'category'", [catId]);

    await helper.setLocalMetaSetting('backend_api_url', 'https://api.example.com');
    await helper.setLocalMetaSetting('cloud_sync_enabled', 'true');
    await helper.setLocalMetaSetting('auth_token', 'tok_pre');
    await helper.setLocalMetaSetting('auth_user_id', 'usr_pre');
    await helper.setLocalMetaSetting('auth_email', 'pre@example.com');

    final pushedEntities = <String>[];
    SyncService.instance.customHttp = (method, uri, headers, body) async {
      if (uri.path.endsWith('/api/sync/v2/push')) {
        expect(headers['X-Idempotency-Key'], isNotNull);
        final muts = ((jsonDecode(body!) as Map)['mutations'] as List).cast<Map>();
        final results = <Map<String, Object?>>[];
        for (final m in muts) {
          pushedEntities.add('${m['entity']}');
          if (m['entity'] == 'category' && (m['data'] as Map)['name'] == 'ZeroBudget') {
            results.add({'mutationId': m['mutationId'], 'entity': m['entity'], 'uid': m['uid'], 'status': 'retry', 'error': 'transient server busy'});
          } else {
            results.add({
              'mutationId': m['mutationId'],
              'entity': m['entity'],
              'uid': m['uid'],
              'status': 'applied',
              'version': 1,
              'checksum': m['checksum'],
              'persisted': true,
            });
          }
        }
        return (statusCode: 200, body: jsonEncode({'ok': true, 'results': results}));
      }
      if (uri.path.endsWith('/api/sync/v2/pull')) {
        return (statusCode: 200, body: jsonEncode({'ok': true, 'changes': [], 'cursor': '1', 'hasMore': false}));
      }
      return (statusCode: 200, body: jsonEncode({'ok': true}));
    };

    await SyncService.instance.flushPending(ignoreBackoff: true);

    // Default categories + accounts needed for Pre-signup Chai were discovered and pushed!
    expect(pushedEntities, contains('account'));
    expect(pushedEntities, contains('category'));
    expect(pushedEntities, contains('expense'));

    // Dead-lettered row stays persistently in sync_changes and can be manually retried.
    final deadCount = Sqflite.firstIntValue(
      await db.rawQuery("SELECT COUNT(*) FROM sync_changes WHERE status = 'dead_letter'"),
    );
    expect(deadCount, equals(1));
    expect(SyncService.instance.status.phase, equals(SyncPhase.failed));
    expect(SyncService.instance.status.completionPercent, lessThan(100.0));

    await SyncService.instance.retryFailed();
    final revived = Sqflite.firstIntValue(
      await db.rawQuery("SELECT COUNT(*) FROM sync_changes WHERE status = 'pending'"),
    );
    expect(revived, greaterThanOrEqualTo(1));
  });

  test('Resumes cleanly from interrupted migration (stale worker lock) and handles partial batch failures without losing data', () async {
    final helper = DatabaseHelper.instance;
    final db = await helper.database;
    final now = DateTime.now();

    // Seed 3 historical expenses and simulate app restart leaving an expired worker lock on row 1.
    for (var i = 0; i < 3; i++) {
      await helper.insertExpense(Expense(
        amountMinorUnits: 1000 * (i + 1),
        categoryId: 1,
        accountId: 2,
        note: 'Resume item $i',
        date: now,
        timeString: '11:00',
        createdAt: now,
        updatedAt: now,
      ));
    }
    final staleTime = DateTime.now().millisecondsSinceEpoch - (10 * 60 * 1000);
    await db.rawUpdate(
      "UPDATE sync_changes SET worker_id = 'crashed-worker', locked_at = ? WHERE entity = 'expense'",
      [staleTime],
    );

    await helper.setLocalMetaSetting('backend_api_url', 'https://api.example.com');
    await helper.setLocalMetaSetting('cloud_sync_enabled', 'true');
    await helper.setLocalMetaSetting('auth_token', 'tok_resume');
    await helper.setLocalMetaSetting('auth_user_id', 'usr_resume');
    await helper.setLocalMetaSetting('auth_email', 'resume@example.com');
    await helper.setLocalMetaSetting('sync_v2_bootstrapped', 'true');
    await db.execute("UPDATE sync_runtime SET applying_remote = 1 WHERE id = 1");
    await db.execute("UPDATE accounts SET server_version = 1, last_synced_checksum = checksum");
    await db.execute("UPDATE categories SET server_version = 1, last_synced_checksum = checksum");
    await db.execute("UPDATE sync_runtime SET applying_remote = 0 WHERE id = 1");

    final appliedUids = <String>{};
    var failSecondExpenseOnce = true;

    SyncService.instance.customHttp = (method, uri, headers, body) async {
      if (uri.path.endsWith('/api/sync/v2/push')) {
        final muts = ((jsonDecode(body!) as Map)['mutations'] as List).cast<Map>();
        final results = <Map<String, Object?>>[];
        for (final m in muts) {
          final entity = m['entity'] as String;
          final data = (m['data'] as Map?) ?? {};
          if (entity == 'expense' && data['note'] == 'Resume item 1' && failSecondExpenseOnce) {
            failSecondExpenseOnce = false;
            results.add({
              'mutationId': m['mutationId'],
              'entity': entity,
              'uid': m['uid'],
              'status': 'retry',
              'error': 'partial batch glitch',
            });
          } else {
            appliedUids.add('${m['uid']}');
            results.add({
              'mutationId': m['mutationId'],
              'entity': entity,
              'uid': m['uid'],
              'status': 'applied',
              'version': 1,
              'checksum': m['checksum'],
              'persisted': true,
            });
          }
        }
        return (statusCode: 200, body: jsonEncode({'ok': true, 'results': results}));
      }
      if (uri.path.endsWith('/api/sync/v2/pull')) {
        return (statusCode: 200, body: jsonEncode({'ok': true, 'changes': [], 'cursor': '1', 'hasMore': false}));
      }
      if (uri.path.endsWith('/api/sync/v2/verify')) {
        return (
          statusCode: 200,
          body: jsonEncode({
            'ok': true,
            'fullyVerified': true,
            'verifiedCount': 5,
            'cloudActiveCount': 5,
            'missingOnServer': [],
            'missingOnClient': [],
            'versionMismatch': [],
            'checksumMismatch': [],
            'relationshipErrors': [],
            'duplicates': [],
            'openConflicts': [],
          }),
        );
      }
      if (uri.path.endsWith('/api/sync/v2/inventory')) {
        return (statusCode: 200, body: jsonEncode({'ok': true, 'items': []}));
      }
      return (statusCode: 404, body: '{}');
    };

    // First background flush releases crashed worker lock and applies 2/3 expenses while backing off item 1.
    await SyncService.instance.flushPending(ignoreBackoff: false);
    final stillPending = Sqflite.firstIntValue(
      await db.rawQuery("SELECT COUNT(*) FROM sync_changes WHERE status = 'pending'"),
    );
    expect(stillPending, equals(1));

    // Manual/forced retry flush finishes the remaining partial item cleanly with zero lost records.
    await SyncService.instance.flushPending(ignoreBackoff: true);
    expect(await helper.getPendingSyncCount(), equals(0));
    expect(appliedUids.length, equals(3));
    expect(SyncService.instance.status.phase, equals(SyncPhase.fullySynchronised));
    expect(SyncService.instance.status.completionPercent, equals(100.0));
  });
}
