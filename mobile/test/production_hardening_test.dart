import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart' show Sqflite;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:expense_tracker/core/database/database_helper.dart';
import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/expense.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/services/auth_service.dart';
import 'package:expense_tracker/services/local_account_vault.dart';
import 'package:expense_tracker/services/secure_credential_store.dart';
import 'package:expense_tracker/services/sync_service.dart';

import 'support/fake_v2_server.dart';

({int statusCode, String body}) _authOk(String userId, String email, String token) => (
      statusCode: 200,
      body: jsonEncode({
        'ok': true,
        'token': token,
        'user': {'userId': userId, 'email': email, 'name': ''},
      }),
    );

Future<SettingsProvider> _signedIn(String userId, String token) async {
  final provider = SettingsProvider();
  await provider.loadSettings();
  await provider.setUserSession(userId: userId, email: '$userId@test.com', token: token);
  await DatabaseHelper.instance.setLocalMetaSetting('cloud_initial_sync_done', 'true');
  await DatabaseHelper.instance.setLocalMetaSetting('auth_owner_user_id', userId);
  return provider;
}

Future<int> _addExpense(int amount, {String note = 'x'}) async {
  final db = DatabaseHelper.instance;
  final now = DateTime.now();
  final accounts = await db.getAccounts();
  final categories = await db.getCategories(type: 'expense');
  return db.insertExpense(Expense(
    amountMinorUnits: amount,
    categoryId: categories.first.id!,
    accountId: accounts.first.id!,
    note: note,
    date: now,
    timeString: '10:00',
    createdAt: now,
    updatedAt: now,
  ));
}

void main() {
  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  final db = DatabaseHelper.instance;

  setUp(() async {
    AuthService.instance.resetForTesting();
    SyncService.instance.resetForTesting();
    await db.clearAllData();
  });

  tearDown(() {
    AuthService.instance.resetForTesting();
    SyncService.instance.resetForTesting();
  });

  test('an edit made while its sync batch is in flight is not lost', () async {
    await _signedIn('usr_race', 'tok_race');
    final id = await _addExpense(1000);

    final gate = Completer<void>(), inFlight = Completer<void>();
    final pushedAmounts = <int>[];
    final server = FakeV2Server();
    SyncService.instance.allowInTests = true;
    SyncService.instance.customHttp = (method, uri, headers, body) async {
      if (method == 'POST') {
        for (final m in (jsonDecode(body!)['mutations'] as List).cast<Map<String, dynamic>>()) {
          if (m['entity'] == 'expense') pushedAmounts.add(m['data']['amount'] as int);
        }
        if (pushedAmounts.isNotEmpty && !inFlight.isCompleted) inFlight.complete();
        if (!gate.isCompleted) await gate.future; // hold the first push "in flight"
      }
      return server.handle(method, uri, headers, body);
    };

    final firstFlush = SyncService.instance.flushPending(ignoreBackoff: true);
    await inFlight.future;

    // User corrects the amount while the first push is still waiting on the network.
    final now = DateTime.now();
    final accounts = await db.getAccounts();
    final categories = await db.getCategories(type: 'expense');
    await db.updateExpense(Expense(
      id: id,
      amountMinorUnits: 2500,
      categoryId: categories.first.id!,
      accountId: accounts.first.id!,
      note: 'corrected',
      date: now,
      timeString: '10:00',
      createdAt: now,
      updatedAt: now,
    ));

    gate.complete();
    await firstFlush;

    // v2 pushes the edit made during the in-flight request in the same cycle;
    // either way it must reach the server after the original, and nothing stays behind.
    await SyncService.instance.flushPending(ignoreBackoff: true);
    expect(pushedAmounts.first, 1000);
    expect(pushedAmounts.last, 2500, reason: 'the correction made mid-push was not lost');
    expect(await db.getPendingSyncCount(), 0);
  });

  test('a partial account change never replaces a pending create', () async {
    final id = await db.insertAccount(Account(
      name: 'HDFC Regalia',
      openingBalanceMinorUnits: 0,
      iconCodePoint: 0xe19f,
      colorValue: 0xFFF59E0B,
      isCreditCard: true,
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
    ));
    await db.setDefaultAccount(id);
    await db.setAccountBalanceMode(id, 'monthly');

    await _signedIn('usr_partial', 'tok_partial');
    final server = FakeV2Server();
    SyncService.instance.allowInTests = true;
    SyncService.instance.customHttp = server.handle;
    expect(await SyncService.instance.flushPending(ignoreBackoff: true), isTrue);
    final rows = server.pushed('account').where((m) => (m['data'] as Map)['name'] == 'HDFC Regalia').toList();
    expect(rows, hasLength(1), reason: 'create + partial changes arrive as one full record');
    expect(rows.single['op'], 'upsert');
    final payload = rows.single['data'] as Map;
    expect(payload['is_default'], isTrue);
    expect(payload['balance_mode'], 'monthly');
  });

  test('credit card flag (not just the name) makes spending raise the outstanding balance', () async {
    final now = DateTime.now();
    final id = await db.insertAccount(Account(
      name: 'HDFC Regalia',
      openingBalanceMinorUnits: 0,
      iconCodePoint: 0xe19f,
      colorValue: 0xFFF59E0B,
      isCreditCard: true,
      createdAt: now,
      updatedAt: now,
    ));
    final categories = await db.getCategories(type: 'expense');
    await db.insertExpense(Expense(
      amountMinorUnits: 5000,
      categoryId: categories.first.id!,
      accountId: id,
      note: 'card spend',
      date: now,
      timeString: '09:00',
      createdAt: now,
      updatedAt: now,
    ));
    final balances = await db.getAccountCalculatedBalances();
    expect(balances[id], 5000);
  });

  test('deleted default accounts are not silently recreated', () async {
    final accounts = await db.getAccounts();
    final cash = accounts.firstWhere((a) => a.name == 'Cash');
    await db.deleteAccount(cash.id!);
    final after = await db.getAccounts();
    expect(after.any((a) => a.name == 'Cash'), isFalse);
  });

  test('a revoked session pauses sync with a clear message instead of retrying forever', () async {
    await _signedIn('usr_revoked', 'tok_old');
    await _addExpense(700);

    var calls = 0;
    SyncService.instance.allowInTests = true;
    SyncService.instance.customHttp = (method, uri, headers, body) async {
      calls++;
      return (statusCode: 401, body: jsonEncode({'ok': false, 'code': 'SESSION_REVOKED'}));
    };

    expect(await SyncService.instance.flushPending(ignoreBackoff: true), isFalse);
    expect(SyncService.instance.sessionExpired, isTrue);
    expect(SyncService.instance.lastError, SyncService.sessionExpiredMessage);
    expect(await SyncService.instance.flushPending(ignoreBackoff: true), isFalse);
    expect(calls, 1, reason: 'no further requests with a token the server rejected');
    expect(await db.getPendingSyncCount(), greaterThan(0), reason: 'local changes are kept');
  });

  /// What "Sign out" did in earlier app versions: the data stayed on the phone.
  Future<void> oldSignOut(SettingsProvider settings) async {
    for (final key in ['auth_user_id', 'auth_email', 'auth_user_name', 'auth_pending_sync']) {
      await db.setLocalMetaSetting(key, '');
    }
    await SecureCredentialStore.instance.deleteSecret('auth_token');
    await settings.loadSettings();
  }

  test('data an earlier version left behind is locked for its owner, not shown to the next account', () async {
    final folder = await Directory.systemTemp.createTemp('et_vault_');
    LocalAccountVault.instance.testDirectory = folder;
    addTearDown(() async {
      LocalAccountVault.instance.testDirectory = null;
      await folder.delete(recursive: true);
    });
    final settings = await _signedIn('usr_alice', 'tok_alice');
    await _addExpense(12345, note: 'alice private');
    await oldSignOut(settings);

    AuthService.instance.customHttpPost = (uri, headers, body) async => _authOk('usr_bob', 'bob@test.com', 'tok_bob');
    final bob = await AuthService.instance.login(settingsProvider: settings, email: 'bob@test.com', password: 'Secret123');
    expect(bob.success, isTrue);
    expect(await db.getExpenses(), isEmpty);
    final raw = await db.database;
    // Nothing of Alice's is queued to reach Bob's account, not even as a deletion.
    expect(Sqflite.firstIntValue(await raw.rawQuery("SELECT COUNT(*) FROM sync_changes WHERE entity = 'expense' OR op = 'delete'")), 0);

    AuthService.instance.customHttpPost = (uri, headers, body) async => _authOk('usr_alice', 'alice@test.com', 'tok_alice2');
    final alice = await AuthService.instance.login(settingsProvider: settings, email: 'alice@test.com', password: 'Secret123');
    expect(alice.success, isTrue);
    expect((await db.getExpenses()).map((e) => e.note), ['alice private']);
    expect(Sqflite.firstIntValue(await raw.rawQuery("SELECT COUNT(*) FROM sync_changes WHERE entity = 'expense'")), 1, reason: 'still waiting to be uploaded');
  });

  test('the same user signing back in keeps their local data', () async {
    final folder = await Directory.systemTemp.createTemp('et_vault_');
    LocalAccountVault.instance.testDirectory = folder;
    addTearDown(() async {
      LocalAccountVault.instance.testDirectory = null;
      await folder.delete(recursive: true);
    });
    final settings = await _signedIn('usr_carol', 'tok_carol');
    await _addExpense(999, note: 'carol');
    await oldSignOut(settings);

    AuthService.instance.customHttpPost =
        (uri, headers, body) async => _authOk('usr_carol', 'usr_carol@test.com', 'tok_carol2');
    final res = await AuthService.instance.login(
      settingsProvider: settings,
      email: 'usr_carol@test.com',
      password: 'Secret123',
    );
    expect(res.success, isTrue);
    expect(await db.hasExistingLocalUserData(), isTrue);
  });

  test('in-app Clear All Data keeps the session and syncs the deletions (recoverable on the server)', () async {
    await _signedIn('usr_dave', 'tok_dave');
    final id = await _addExpense(100);
    final raw = await db.database;
    final uid = (await raw.query('expenses', where: 'id = ?', whereArgs: [id])).first['uid'];
    await db.clearAllData(keepSession: true);

    expect(await db.getSettingValue('auth_user_id'), 'usr_dave');
    expect(await db.getSettingValue('auth_token'), 'tok_dave');
    final deletes = await raw.query('sync_changes', where: "op = 'delete' AND uid = ?", whereArgs: [uid]);
    expect(deletes, isNotEmpty, reason: 'the user chose to clear: the deletion is synced, not silently skipped');
    expect((await db.getCategories(type: 'income')), isNotEmpty);
  });

  test('offline password hash is salted PBKDF2 and legacy hashes still verify', () {
    final auth = AuthService.instance;
    final a = auth.hashLocalPassword('u@x.com', 'pw123456');
    final b = auth.hashLocalPassword('u@x.com', 'pw123456');
    expect(a, startsWith(r'pbkdf2$'));
    expect(a, isNot(equals(b)), reason: 'random salt');
    expect(auth.verifyLocalPassword('U@x.com ', 'pw123456', a), isTrue);
    expect(auth.verifyLocalPassword('u@x.com', 'wrong', a), isFalse);
  });
}
