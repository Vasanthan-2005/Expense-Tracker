import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:expense_tracker/core/database/database_helper.dart';
import 'package:expense_tracker/models/app_settings.dart';
import 'package:expense_tracker/models/expense.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/screens/auth/auth_screen.dart';
import 'package:expense_tracker/services/auth_service.dart';
import 'package:expense_tracker/services/sync_service.dart';

import 'support/fake_v2_server.dart';

void main() {
  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  group('Auth Onboarding, Existing-User Migration & Master Reset Tests', () {
    final dbHelper = DatabaseHelper.instance;

    setUp(() async {
      AuthService.instance.resetForTesting();
      SyncService.instance.resetForTesting();
      await dbHelper.clearAllData();
      await dbHelper.syncDefaultCategories();
    });

    tearDown(() {
      AuthService.instance.resetForTesting();
      SyncService.instance.resetForTesting();
    });

    test('1. Existing user creates email & password -> maps & pushes all local data', () async {
      final now = DateTime.now();
      final accounts = await dbHelper.getAccounts();
      final categories = await dbHelper.getCategories(type: 'expense');

      // Seed existing pre-update local expense
      await dbHelper.insertExpense(Expense(
        amountMinorUnits: 45000,
        categoryId: categories.first.id!,
        accountId: accounts.first.id!,
        note: 'Pre-update grocery run',
        date: now,
        timeString: '11:00',
        createdAt: now,
        updatedAt: now,
      ));

      expect(await dbHelper.hasExistingLocalUserData(), isTrue);

      final settingsProvider = SettingsProvider();
      await settingsProvider.loadSettings();

      bool sawHasExistingData = false;
      AuthService.instance.customHttpPost = (uri, headers, body) async {
        final decoded = jsonDecode(body) as Map<String, dynamic>;
        sawHasExistingData = decoded['hasExistingData'] == true;
        return (
          statusCode: 201,
          body: jsonEncode({
            'ok': true,
            'token': 'jwt_migrated_user_1',
            'user': {
              'userId': 'usr_migrated_1',
              'email': 'legacy@user.com',
              'name': 'Legacy User',
            },
          }),
        );
      };

      final res = await AuthService.instance.register(
        settingsProvider: settingsProvider,
        email: 'legacy@user.com',
        password: 'password123',
        name: 'Legacy User',
      );

      expect(res.success, isTrue);
      expect(sawHasExistingData, isTrue);
      expect(settingsProvider.isAuthenticated, isTrue);
      expect(settingsProvider.authUserId, equals('usr_migrated_1'));

      // Push via SyncService: all existing local data goes up under the new account.
      final server = FakeV2Server();
      SyncService.instance.allowInTests = true;
      SyncService.instance.customHttp = server.handle;

      final syncOk = await SyncService.instance.flushPending(ignoreBackoff: true);
      expect(syncOk, isTrue);
      expect(server.authHeaders.toSet(), {'Bearer jwt_migrated_user_1'});
      expect(server.pushed('expense').length, equals(1));
    });

    test('2. Offline existing user registration defers server signup and completes in SyncService', () async {
      final now = DateTime.now();
      final accounts = await dbHelper.getAccounts();
      final categories = await dbHelper.getCategories(type: 'expense');
      await dbHelper.insertExpense(Expense(
        amountMinorUnits: 19900,
        categoryId: categories.first.id!,
        accountId: accounts.first.id!,
        note: 'Offline existing item',
        date: now,
        timeString: '12:00',
        createdAt: now,
        updatedAt: now,
      ));

      final settingsProvider = SettingsProvider();
      await settingsProvider.loadSettings();

      AuthService.instance.customHttpPost = (uri, headers, body) async {
        if (uri.path.endsWith('/api/auth/register') && headers['X-Test'] != 'online') {
          throw const SocketException('Offline');
        }
        return (statusCode: 500, body: '{}');
      };

      // Step 1: Offline signup still lets existing user enter the app immediately
      final offlineRes = await AuthService.instance.register(
        settingsProvider: settingsProvider,
        email: 'offline@user.com',
        password: 'password123',
      );
      expect(offlineRes.success, isTrue);
      expect(offlineRes.queuedOffline, isTrue);
      expect(settingsProvider.isAuthenticated, isTrue);

      // Step 2: Once back online, SyncService completes registration then pushes snapshot
      AuthService.instance.customHttpPost = (uri, headers, body) async {
        return (
          statusCode: 201,
          body: jsonEncode({
            'ok': true,
            'token': 'jwt_deferred_user',
            'user': {'userId': 'usr_deferred_99', 'email': 'offline@user.com', 'name': ''},
          }),
        );
      };

      final server = FakeV2Server();
      SyncService.instance.allowInTests = true;
      SyncService.instance.customHttp = server.handle;

      final ok = await SyncService.instance.flushPending(ignoreBackoff: true);
      expect(ok, isTrue);
      final token = await dbHelper.getSettingValue('auth_token');
      expect(server.authHeaders.last, equals('Bearer $token'), reason: 'synced as the newly registered user');
      expect(await dbHelper.getSettingValue('auth_user_id'), equals('usr_deferred_99'));
      expect(await dbHelper.getSettingValue('auth_pending_secret'), anyOf(isNull, isEmpty));

      // Secrets must never live in plaintext SQLite `settings` table
      final rawDb = await dbHelper.database;
      final leaked = await rawDb.query(
        'settings',
        where: "key IN ('auth_token', 'auth_local_pass_hash', 'auth_pending_secret')",
      );
      expect(leaked, isEmpty);
    });

    test('3. Forgot password reset using Master ID and Master Password updates credentials', () async {
      final settingsProvider = SettingsProvider();
      await settingsProvider.loadSettings();

      AuthService.instance.customHttpPost = (uri, headers, body) async {
        expect(uri.path, endsWith('/api/auth/reset-with-master'));
        final decoded = jsonDecode(body) as Map<String, dynamic>;
        expect(decoded['masterId'], equals('admin@expensetracker.com'));
        expect(decoded['masterPassword'], equals('Master@1234'));
        return (
          statusCode: 200,
          body: jsonEncode({
            'ok': true,
            'message': 'Credentials updated successfully.',
            'token': 'jwt_reset_token',
            'user': {'userId': 'usr_77', 'email': 'updated@user.com', 'name': 'Alice'},
          }),
        );
      };

      final res = await AuthService.instance.resetWithMaster(
        settingsProvider: settingsProvider,
        masterId: 'admin@expensetracker.com',
        masterPassword: 'Master@1234',
        currentEmail: 'old@user.com',
        newEmail: 'updated@user.com',
        newPassword: 'newpassword99',
      );

      expect(res.success, isTrue);
      expect(settingsProvider.authEmail, equals('updated@user.com'));
      expect(settingsProvider.authToken, equals('jwt_reset_token'));
    });

    testWidgets('4. AuthScreen shows existing-data upgrade notice and Master reset dialog', (tester) async {
      await tester.binding.setSurfaceSize(const Size(412, 915));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.runAsync(() async {
        final now = DateTime.now();
        final accounts = await dbHelper.getAccounts();
        final categories = await dbHelper.getCategories(type: 'expense');
        await dbHelper.insertExpense(Expense(
          amountMinorUnits: 12500,
          categoryId: categories.first.id!,
          accountId: accounts.first.id!,
          note: 'Existing chai',
          date: now,
          timeString: '17:00',
          createdAt: now,
          updatedAt: now,
        ));

        final settingsProvider = SettingsProvider();
        await settingsProvider.loadSettings();

        await tester.pumpWidget(
          ChangeNotifierProvider.value(
            value: settingsProvider,
            child: MaterialApp(
              theme: ThemeData.dark(useMaterial3: true),
              home: const AuthScreen(),
            ),
          ),
        );
        await Future.delayed(const Duration(milliseconds: 200));
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }

        expect(find.textContaining('Existing local data detected'), findsOneWidget);
        expect(find.text('Create Account & Sync Data'), findsOneWidget);

        await tester.tap(find.text('Forgot Password / Reset ID & Password'));
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(find.text('Reset ID & Password'), findsOneWidget);
        expect(find.widgetWithText(TextField, 'Master ID'), findsOneWidget);
        expect(find.widgetWithText(TextField, 'Master Password'), findsOneWidget);
      });
    });

    test('5. Default backend URL points to live Render backend and migrates legacy 10.0.2.2 URL', () async {
      expect(
        AppSettings.defaultBackendUrl,
        equals('https://expense-tracker-n7nj.onrender.com'),
      );

      // Simulate an older app version that persisted 10.0.2.2:5000 before v9 migration
      await dbHelper.setLocalMetaSetting('backend_api_url', 'http://10.0.2.2:5000');
      await dbHelper.setLocalMetaSetting('backend_url_migrated_v9', 'false');
      await dbHelper.setLocalMetaSetting('cloud_initial_sync_done', 'true');

      // Re-run backend URL migration check (runs automatically on DB v9 upgrade / open)
      await dbHelper.runBackendUrlMigrationCheck();
      final migratedSettings = await dbHelper.getSettings();
      expect(
        migratedSettings.backendUrl,
        equals('https://expense-tracker-n7nj.onrender.com'),
      );
      expect(await dbHelper.getSettingValue('cloud_initial_sync_done'), equals('false'));
    });
  });
}
