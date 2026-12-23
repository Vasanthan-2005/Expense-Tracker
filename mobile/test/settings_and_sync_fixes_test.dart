import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:expense_tracker/core/database/database_helper.dart';
import 'package:expense_tracker/models/expense.dart';
import 'package:expense_tracker/providers/account_provider.dart';
import 'package:expense_tracker/providers/category_provider.dart';
import 'package:expense_tracker/providers/expense_provider.dart';
import 'package:expense_tracker/providers/reports_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/screens/settings/settings_category_screens.dart';
import 'package:expense_tracker/screens/settings/settings_screen.dart';
import 'package:expense_tracker/services/auth_service.dart';
import 'package:expense_tracker/services/secure_credential_store.dart';
import 'package:expense_tracker/services/sync_service.dart';

void main() {
  late Directory tmp;

  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    GoogleFonts.config.allowRuntimeFetching = false;
    HttpOverrides.global = null;
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('fbx_fix_test_');
    SecureCredentialStore.instance.setTestDirectory(Directory('${tmp.path}${Platform.pathSeparator}sec'));
    await DatabaseHelper.instance.closeDatabase();
    DatabaseHelper.testDatabasePath = '${tmp.path}${Platform.pathSeparator}fix_test.db';
    SyncService.instance.resetForTesting();
    SyncService.instance.allowInTests = true;
    AuthService.instance.resetForTesting();
    await DatabaseHelper.instance.database;
  });

  tearDown(() async {
    // Let a background sync finish before its database is closed.
    await SyncService.instance.whilePaused(DatabaseHelper.instance.closeDatabase);
    SyncService.instance.resetForTesting();
    AuthService.instance.resetForTesting();
    await DatabaseHelper.instance.closeDatabase();
    DatabaseHelper.testDatabasePath = null;
    SecureCredentialStore.instance.setTestDirectory(null);
    await tmp.delete(recursive: true).catchError((_) => tmp);
  });

  group('sync status tells the truth', () {
    late List<String> calls;
    late List<bool> syncingDuring;
    Future<void> Function(String path)? onCall;
    var pushStatus = 200;

    Future<void> addExpense(String note) => DatabaseHelper.instance.insertExpense(
          Expense(
            amountMinorUnits: 1500,
            categoryId: 2,
            accountId: 2,
            note: note,
            date: DateTime(2026, 12, 20),
            timeString: '10:00',
            createdAt: DateTime(2026, 12, 20, 10),
            updatedAt: DateTime(2026, 12, 20, 10),
          ),
        );

    setUp(() async {
      calls = [];
      syncingDuring = [];
      onCall = null;
      pushStatus = 200;
      await SettingsProvider().setUserSession(userId: 'usr_t', email: 't@test.com', name: 'T', token: 'tok');
      SyncService.instance.stop(); // these tests start each sync themselves
      SyncService.instance.customHttp = (m, u, h, body) async {
        final path = u.path.split('/').last;
        calls.add(path);
        syncingDuring.add(SyncService.instance.status.isSyncing);
        await onCall?.call(path);
        if (path == 'push') {
          if (pushStatus != 200) return (statusCode: pushStatus, body: '{}');
          final muts = (jsonDecode(body!)['mutations'] as List).cast<Map>();
          return (
            statusCode: 200,
            body: jsonEncode({
              'ok': true,
              'results': [
                for (final x in muts)
                  {'mutationId': x['mutationId'], 'status': 'applied', 'version': 1, 'checksum': x['checksum'], 'persisted': true},
              ],
            }),
          );
        }
        if (path == 'pull') return (statusCode: 200, body: jsonEncode({'ok': true, 'changes': [], 'hasMore': false}));
        return (statusCode: 200, body: jsonEncode({'ok': true, 'fullyVerified': true}));
      };
    });

    test('"Synchronising" ends when the data is stored, not after the full comparison', () async {
      await addExpense('a');
      expect(await SyncService.instance.flushPending(), isTrue);
      expect(calls.last, 'verify');
      expect(syncingDuring[calls.indexOf('push')], isTrue);
      expect(syncingDuring.last, isFalse);
      expect(SyncService.instance.status.pendingCount, 0);
      expect(SyncService.instance.status.phase, SyncPhase.fullySynchronised);
    });

    test('a record of the user that is not on the server still counts as unverified', () async {
      await addExpense('a');
      await SyncService.instance.flushPending();
      final db = await DatabaseHelper.instance.database;
      await db.rawUpdate('UPDATE expenses SET server_version = 0');
      await db.delete('sync_changes');
      await SyncService.instance.refreshStatus();
      final s = SyncService.instance.status;
      expect(s.totalLocalRecords - s.verifiedCount, 1);
      expect(s.phase, SyncPhase.verificationRequired);
    });

    test('the periodic check with nothing to upload is silent and skips the full comparison', () async {
      await addExpense('a');
      await SyncService.instance.flushPending();
      calls.clear();
      syncingDuring.clear();
      final announced = <bool>[];
      void listen() => announced.add(SyncService.instance.status.isSyncing);
      SyncService.instance.addListener(listen);
      addTearDown(() => SyncService.instance.removeListener(listen));
      expect(await SyncService.instance.flushPending(), isTrue);
      expect(calls, ['pull']);
      expect([...announced, ...syncingDuring], everyElement(isFalse));
    });

    test('a failed comparison does not turn a completed upload into a failure', () async {
      await addExpense('a');
      onCall = (path) async {
        if (path == 'verify') throw const SocketException('gone');
      };
      expect(await SyncService.instance.flushPending(), isTrue);
      expect(SyncService.instance.status.pendingCount, 0);
      expect(SyncService.instance.status.waitingForNetwork, isFalse);
    });

    test('an edit made during a sync is uploaded right after it', () async {
      await addExpense('a');
      var edited = false;
      onCall = (path) async {
        if (path != 'pull' || edited) return;
        edited = true;
        await addExpense('b');
        SyncService.instance.scheduleBackgroundPush(delay: Duration.zero);
        await Future<void>.delayed(const Duration(milliseconds: 50));
      };
      await SyncService.instance.flushPending();
      await Future<void>.delayed(const Duration(milliseconds: 600));
      expect(await DatabaseHelper.instance.getPendingSyncCount(), 0);
    });

    test('a waking server is retried within about a minute, however often it failed', () async {
      await addExpense('a');
      pushStatus = 503;
      for (var i = 0; i < 10; i++) {
        await SyncService.instance.flushPending(ignoreBackoff: true);
      }
      final db = await DatabaseHelper.instance.database;
      final next = (await db.rawQuery('SELECT MAX(next_attempt_at) AS n FROM sync_changes')).first['n'] as int;
      expect(next - DateTime.now().millisecondsSinceEpoch, lessThanOrEqualTo(80 * 1000));
    });
  });

  test('missing authToken sets sessionExpired instead of claiming Offline', () async {
    final sp = SettingsProvider();
    await sp.setUserSession(
      userId: 'usr_missing_tok',
      email: 'missing@test.com',
      name: 'Missing Tok',
      token: '',
    );

    final outcome = await SyncService.instance.flushPendingDetailed(ignoreBackoff: true);
    expect(outcome.ok, isFalse);
    expect(outcome.sessionExpired, isTrue);
    expect(outcome.isOffline, isFalse);
    expect(outcome.message, equals(SyncService.sessionExpiredMessage));
    expect(SyncService.instance.status.sessionExpired, isTrue);
  });

  test('HTTP 503 reports serverWakingUp (never Offline) and HTTP 401 reports sessionExpired', () async {
    final sp = SettingsProvider();
    await sp.setUserSession(
      userId: 'usr_status_test',
      email: 'status@test.com',
      name: 'Status',
      token: 'valid-jwt-123',
    );
    await DatabaseHelper.instance.insertExpense(
      Expense(
        amountMinorUnits: 1500,
        categoryId: 2,
        accountId: 2,
        note: 'coffee',
        date: DateTime(2026, 12, 20),
        timeString: '10:00',
        createdAt: DateTime(2026, 12, 20, 10),
        updatedAt: DateTime(2026, 12, 20, 10),
      ),
    );

    SyncService.instance.customHttp = (m, u, h, b) async =>
        (statusCode: 503, body: jsonEncode({'ok': false, 'error': 'Database is temporarily unavailable.'}));

    final waking = await SyncService.instance.flushPendingDetailed(ignoreBackoff: true);
    expect(waking.ok, isFalse);
    expect(waking.serverWakingUp, isTrue);
    expect(waking.isOffline, isFalse);

    SyncService.instance.customHttp = (m, u, h, b) async =>
        (statusCode: 401, body: jsonEncode({'ok': false, 'error': 'Unauthorized'}));

    final expired = await SyncService.instance.flushPendingDetailed(ignoreBackoff: true);
    expect(expired.ok, isFalse);
    expect(expired.sessionExpired, isTrue);
    expect(expired.isOffline, isFalse);
  });

  test('pending offline registration falling back to login on 409 recovers token cleanly', () async {
    final h = DatabaseHelper.instance;
    await SecureCredentialStore.instance.writeSecret('auth_pending_secret', 'Secret123!');
    await h.setLocalMetaSetting('auth_pending_sync', 'register');
    await h.setLocalMetaSetting('auth_email', 'recover@test.com');
    await h.setLocalMetaSetting('auth_user_name', 'Recover User');
    await h.setLocalMetaSetting('auth_user_id', 'pending_123');

    final seenPaths = <String>[];
    AuthService.instance.customHttpPost = (uri, headers, body) async {
      seenPaths.add(uri.path);
      if (uri.path.endsWith('/auth/register')) {
        return (statusCode: 409, body: jsonEncode({'ok': false, 'error': 'Already exists'}));
      }
      if (uri.path.endsWith('/auth/login')) {
        return (
          statusCode: 200,
          body: jsonEncode({
            'ok': true,
            'token': 'recovered-jwt-token',
            'user': {'userId': 'usr_real_409', 'email': 'recover@test.com', 'name': 'Recover User'},
          }),
        );
      }
      return (statusCode: 404, body: '{}');
    };

    final pushedActions = <String>[];
    SyncService.instance.customHttp = (m, u, hdrs, body) async {
      if (u.path.endsWith('/sync/v2/push')) {
        final muts = (jsonDecode(body!)['mutations'] as List).cast<Map>();
        pushedActions.addAll(muts.map((e) => '${e['entity']}'));
        return (
          statusCode: 200,
          body: jsonEncode({
            'ok': true,
            'results': muts
                .map((x) => {
                      'mutationId': x['mutationId'],
                      'status': 'applied',
                      'version': 1,
                      'checksum': x['checksum'],
                      'persisted': true,
                    })
                .toList(),
          }),
        );
      }
      if (u.path.endsWith('/sync/v2/pull')) {
        return (statusCode: 200, body: jsonEncode({'ok': true, 'changes': [], 'hasMore': false}));
      }
      if (u.path.endsWith('/sync/v2/verify')) {
        return (statusCode: 200, body: jsonEncode({'ok': true, 'fullyVerified': true, 'verifiedCount': 0}));
      }
      return (statusCode: 200, body: jsonEncode({'ok': true}));
    };

    final outcome = await SyncService.instance.flushPendingDetailed(ignoreBackoff: true);
    expect(outcome.ok, isTrue, reason: outcome.message);
    expect(seenPaths, containsAllInOrder(['/api/auth/register', '/api/auth/login']));
    expect(await h.getSettingValue('auth_token'), equals('recovered-jwt-token'));
    expect(await h.getSettingValue('auth_pending_sync'), equals(''));
  });

  test('_pushAll uploads parent accounts and categories before child expenses regardless of queue id order', () async {
    final sp = SettingsProvider();
    await sp.setUserSession(
      userId: 'usr_order',
      email: 'order@test.com',
      name: 'Order',
      token: 'tok-order',
    );
    final db = await DatabaseHelper.instance.database;

    // Insert expense first, THEN update a category & account so child has a lower sync_changes.id than parents.
    await DatabaseHelper.instance.insertExpense(
      Expense(
        amountMinorUnits: 5000,
        categoryId: 2,
        accountId: 2,
        note: 'ordered check',
        date: DateTime(2026, 12, 20),
        timeString: '12:00',
        createdAt: DateTime(2026, 12, 20, 12),
        updatedAt: DateTime(2026, 12, 20, 12),
      ),
    );
    await db.update('categories', {'name': 'Updated Cat'}, where: 'id = ?', whereArgs: [2]);
    await db.update('accounts', {'name': 'Updated Acct'}, where: 'id = ?', whereArgs: [2]);

    final pushedOrder = <String>[];
    SyncService.instance.customHttp = (m, u, h, body) async {
      if (u.path.endsWith('/sync/v2/push')) {
        final muts = (jsonDecode(body!)['mutations'] as List).cast<Map>();
        pushedOrder.addAll(muts.map((x) => '${x['entity']}'));
        return (
          statusCode: 200,
          body: jsonEncode({
            'ok': true,
            'results': muts
                .map((x) => {
                      'mutationId': x['mutationId'],
                      'status': 'applied',
                      'version': 1,
                      'checksum': x['checksum'],
                      'persisted': true,
                    })
                .toList(),
          }),
        );
      }
      if (u.path.endsWith('/sync/v2/pull')) {
        return (statusCode: 200, body: jsonEncode({'ok': true, 'changes': [], 'hasMore': false}));
      }
      if (u.path.endsWith('/sync/v2/verify')) {
        return (statusCode: 200, body: jsonEncode({'ok': true, 'fullyVerified': true, 'verifiedCount': 0}));
      }
      return (statusCode: 200, body: jsonEncode({'ok': true}));
    };

    final ok = await SyncService.instance.flushPending(ignoreBackoff: true);
    expect(ok, isTrue);
    final accIdx = pushedOrder.indexOf('account');
    final catIdx = pushedOrder.indexOf('category');
    final expIdx = pushedOrder.indexOf('expense');
    expect(accIdx, lessThan(expIdx));
    expect(catIdx, lessThan(expIdx));
  });

  testWidgets('Category-wise Settings hub and all subpages render without overflow or errors', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.runAsync(() async {
      final settings = SettingsProvider();
      final categories = CategoryProvider();
      final accounts = AccountProvider();
      final expenses = ExpenseProvider();
      final reports = ReportsProvider();
      await settings.loadSettings();
      await categories.loadCategories();
      await accounts.refreshAccounts();
      await expenses.refreshAll();
      await reports.loadReportSummary();

      Widget wrap(Widget home) => MultiProvider(
            providers: [
              ChangeNotifierProvider.value(value: settings),
              ChangeNotifierProvider.value(value: categories),
              ChangeNotifierProvider.value(value: accounts),
              ChangeNotifierProvider.value(value: expenses),
              ChangeNotifierProvider.value(value: reports),
            ],
            child: MaterialApp(theme: ThemeData.dark(useMaterial3: true), home: home),
          );

      await tester.pumpWidget(wrap(const SettingsScreen()));
      await tester.pump(const Duration(milliseconds: 100));
      for (final categoryTitle in [
        'Account & Cloud Sync',
        'Appearance & Quick Input',
        'Budgets, Accounts & Goals',
        'Categories & Ordering',
        'Backup, Export & Data',
        'Updates & About',
      ]) {
        expect(find.text(categoryTitle), findsOneWidget);
      }
      expect(tester.takeException(), isNull);

      for (final subScreen in const [
        AccountSyncSettingsScreen(),
        AppearanceSettingsScreen(),
        BudgetsAccountsSettingsScreen(),
        CategoriesSettingsScreen(),
        DataBackupSettingsScreen(),
        AboutUpdatesSettingsScreen(),
      ]) {
        await tester.pumpWidget(wrap(subScreen));
        await tester.pump(const Duration(milliseconds: 100));
        expect(tester.takeException(), isNull, reason: '${subScreen.runtimeType} overflowed or threw');
      }
    });
  });
}
