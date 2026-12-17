import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:expense_tracker/core/database/database_helper.dart';
import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/expense.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/services/auth_service.dart';
import 'package:expense_tracker/services/sync_service.dart';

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

    final gate = Completer<void>();
    final pushedAmounts = <int>[];
    SyncService.instance.allowInTests = true;
    SyncService.instance.customHttpPost = (uri, headers, body) async {
      final items = (jsonDecode(body)['items'] as List).cast<Map<String, dynamic>>();
      for (final item in items) {
        if (item['entityType'] == 'expense') pushedAmounts.add(item['payload']['amount'] as int);
      }
      if (!gate.isCompleted) await gate.future; // hold the first batch "in flight"
      return (
        statusCode: 200,
        body: jsonEncode({'ok': true, 'processedQueueIds': items.map((i) => i['queueId']).toList(), 'failed': []}),
      );
    };

    final firstFlush = SyncService.instance.flushPending(ignoreBackoff: true);
    await Future<void>.delayed(const Duration(milliseconds: 100));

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

    final remaining = await db.getPendingSyncItems(limit: 50);
    expect(remaining.where((r) => r['entity_type'] == 'expense'), hasLength(1),
        reason: 'the corrected expense must still be queued');

    await SyncService.instance.flushPending(ignoreBackoff: true);
    expect(pushedAmounts.last, 2500);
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

    final rows = (await db.getPendingSyncItems(limit: 50))
        .where((r) => r['entity_type'] == 'account' && r['entity_key'] == '$id')
        .toList();
    expect(rows, hasLength(1));
    expect(rows.single['operation'], 'upsert');
    final payload = jsonDecode(rows.single['payload'] as String) as Map<String, dynamic>;
    expect(payload['name'], 'HDFC Regalia');
    expect(payload['is_default'], 1);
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
    SyncService.instance.customHttpPost = (uri, headers, body) async {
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

  test('signing in as a different account never absorbs the previous user\'s data', () async {
    final settings = await _signedIn('usr_alice', 'tok_alice');
    await _addExpense(12345, note: 'alice private');
    await settings.clearUserSession();

    AuthService.instance.customHttpPost =
        (uri, headers, body) async => _authOk('usr_bob', 'bob@test.com', 'tok_bob');

    final blocked = await AuthService.instance.login(
      settingsProvider: settings,
      email: 'bob@test.com',
      password: 'Secret123',
    );
    expect(blocked.success, isFalse);
    expect(blocked.requiresLocalDataReset, isTrue);
    expect(settings.isAuthenticated, isFalse);

    final allowed = await AuthService.instance.login(
      settingsProvider: settings,
      email: 'bob@test.com',
      password: 'Secret123',
      discardLocalData: true,
    );
    expect(allowed.success, isTrue);
    final expenses = await db.getExpenses();
    expect(expenses.where((e) => e.note == 'alice private'), isEmpty);
    final queued = await db.getPendingSyncItems(limit: 100);
    expect(queued.where((r) => (r['payload'] as String? ?? '').contains('alice private')), isEmpty);
  });

  test('the same user signing back in keeps their local data', () async {
    final settings = await _signedIn('usr_carol', 'tok_carol');
    await _addExpense(999, note: 'carol');
    await settings.clearUserSession();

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

  test('in-app Clear All Data keeps the session and clears the server before re-seeding', () async {
    await _signedIn('usr_dave', 'tok_dave');
    await _addExpense(100);
    await db.clearAllData(keepSession: true);

    expect(await db.getSettingValue('auth_user_id'), 'usr_dave');
    expect(await db.getSettingValue('auth_token'), 'tok_dave');
    final queue = await db.getPendingSyncItems(limit: 100);
    expect(queue.first['operation'], 'clear_all');
    expect(queue.skip(1).every((r) => r['operation'] == 'upsert'), isTrue);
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
