import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:expense_tracker/models/app_settings.dart';
import 'package:expense_tracker/models/expense.dart';
import 'package:expense_tracker/models/income.dart';
import 'package:expense_tracker/models/transfer.dart';
import 'package:expense_tracker/models/report_summary.dart';
import 'package:expense_tracker/core/database/database_helper.dart';
import 'package:expense_tracker/providers/account_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/screens/accounts/accounts_screen.dart';
import 'package:expense_tracker/widgets/custom_chart.dart';

void main() {
  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  group('Improvements V3 Tests: Settings, Account Spendings & Stats, Report Charts', () {
    final dbHelper = DatabaseHelper.instance;

    setUp(() async {
      await dbHelper.clearAllData();
      await dbHelper.syncDefaultCategories();
    });

    test('1. AppSettings supports accountDisplayMode balance and spendings', () {
      const defaultSettings = AppSettings();
      expect(defaultSettings.accountDisplayMode, equals('balance'));
      expect(defaultSettings.isAccountSpendingsMode, isFalse);

      final spendingsSettings = defaultSettings.copyWith(accountDisplayMode: 'spendings');
      expect(spendingsSettings.accountDisplayMode, equals('spendings'));
      expect(spendingsSettings.isAccountSpendingsMode, isTrue);

      final map = spendingsSettings.toMap();
      expect(map['account_display_mode'], equals('spendings'));

      final restored = AppSettings.fromMap(map);
      expect(restored.accountDisplayMode, equals('spendings'));
      expect(restored.isAccountSpendingsMode, isTrue);
    });

    test('2. DatabaseHelper computes total spendings and transaction stats per account', () async {
      final accounts = await dbHelper.getAccounts();
      expect(accounts.length, greaterThanOrEqualTo(2));
      final acc1 = accounts[0];
      final acc2 = accounts[1];

      final now = DateTime.now();

      // Add expense to acc1
      await dbHelper.insertExpense(Expense(
        amountMinorUnits: 25000, // 250.00
        categoryId: 1,
        date: now,
        timeString: '12:00',
        createdAt: now,
        updatedAt: now,
        accountId: acc1.id,
      ));

      // Add income to acc1
      await dbHelper.insertIncome(Income(
        amountMinorUnits: 50000,
        accountId: acc1.id!,
        categoryId: 1,
        date: now,
        timeString: '12:00',
        createdAt: now,
        updatedAt: now,
      ));

      // Add transfer from acc1 to acc2
      await dbHelper.insertTransfer(Transfer(
        amountMinorUnits: 15000,
        fromAccountId: acc1.id!,
        toAccountId: acc2.id!,
        date: now,
        timeString: '12:00',
        createdAt: now,
        updatedAt: now,
      ));

      // Query spendings
      final spendingsMap = await dbHelper.getAccountTotalSpendings();
      expect(spendingsMap[acc1.id], equals(25000));
      expect(spendingsMap[acc2.id], equals(0));

      // Query transaction stats
      final statsMap = await dbHelper.getAccountTransactionStats();
      final acc1Stats = statsMap[acc1.id];
      expect(acc1Stats, isNotNull);
      // acc1 has 1 expense + 1 income + 1 transfer = 3 total transactions
      expect(acc1Stats!['totalCount'], equals(3));
      expect(acc1Stats['expenseCount'], equals(1));
      expect(acc1Stats['incomeCount'], equals(1));
      expect(acc1Stats['transferCount'], equals(1));
      expect(acc1Stats['totalVolumePaise'], equals(25000 + 50000 + 15000));

      // acc2 has 0 expense + 0 income + 1 transfer = 1 total transaction
      final acc2Stats = statsMap[acc2.id];
      expect(acc2Stats, isNotNull);
      expect(acc2Stats!['totalCount'], equals(1));
      expect(acc2Stats['transferCount'], equals(1));
      expect(acc2Stats['totalVolumePaise'], equals(15000));
    });

    test('3. AccountProvider exposes spending & transaction stats helpers', () async {
      final provider = AccountProvider();
      await provider.refreshAccounts();

      final accounts = provider.accounts;
      expect(accounts.isNotEmpty, isTrue);
      final acc1 = accounts.first;

      expect(provider.getAccountSpendingPaise(acc1.id!), isA<int>());
      expect(provider.totalSpendingsPaise, isA<int>());
      expect(provider.getAccountTransactionCount(acc1.id!), isA<int>());
      expect(provider.getAccountTransactionVolumePaise(acc1.id!), isA<int>());
      expect(provider.getAccountTransactionStats(acc1.id!), isA<Map<String, int>>());
    });

    testWidgets('4. CategoryBarChart and CategoryRankBarChart render smoothly', (tester) async {
      const categories = [
        CategorySpend(
          categoryId: 1,
          categoryName: 'Food & Dining',
          colorValue: 0xFFEF4444,
          iconCodePoint: 0xe532,
          totalMinorUnits: 450000,
          percentage: 60.0,
          expenseCount: 10,
        ),
        CategorySpend(
          categoryId: 2,
          categoryName: 'Transport',
          colorValue: 0xFF3B82F6,
          iconCodePoint: 0xe530,
          totalMinorUnits: 300000,
          percentage: 40.0,
          expenseCount: 5,
        ),
      ];

      // Test CategoryBarChart
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: CategoryBarChart(
              categories: categories,
              currencySymbol: '₹',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Food & Dining'), findsOneWidget);
      expect(find.text('Transport'), findsOneWidget);

      // Test CategoryRankBarChart
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: CategoryRankBarChart(
              categories: categories,
              currencySymbol: '₹',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('#1'), findsOneWidget);
      expect(find.text('#2'), findsOneWidget);
      expect(find.text('Food & Dining'), findsOneWidget);
      expect(find.text('Transport'), findsOneWidget);

      // Test CategoryLineGraph
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: CategoryLineGraph(
              categories: categories,
              currencySymbol: '₹',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(CategoryLineGraph), findsOneWidget);

      // Test Category3DBarChart
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Category3DBarChart(
              categories: categories,
              currencySymbol: '₹',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Food & Dining'), findsOneWidget);

      // Test CategoryPyramidChart
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: CategoryPyramidChart(
              categories: categories,
              currencySymbol: '₹',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Food & Dining'), findsOneWidget);

      // Test CategoryStackedCubeChart
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: CategoryStackedCubeChart(
              categories: categories,
              currencySymbol: '₹',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Food & Dining'), findsOneWidget);

      // Test SpendingLineChart
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SpendingLineChart(
              trends: [
                TrendDataPoint(date: DateTime.now().subtract(const Duration(days: 2)), label: '1 Nov', totalMinorUnits: 20000),
                TrendDataPoint(date: DateTime.now().subtract(const Duration(days: 1)), label: '2 Nov', totalMinorUnits: 50000),
                TrendDataPoint(date: DateTime.now(), label: '3 Nov', totalMinorUnits: 15000),
              ],
              currencySymbol: '₹',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(SpendingLineChart), findsOneWidget);
    });

    testWidgets('5. AccountsScreen strictly obeys spendings mode and hides all balance info', (WidgetTester tester) async {
      await tester.runAsync(() async {
        final settingsProvider = SettingsProvider();
        await settingsProvider.loadSettings();
        await settingsProvider.setAccountDisplayMode('spendings');

        final accountProvider = AccountProvider();
        await accountProvider.refreshAccounts();

        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider<SettingsProvider>.value(value: settingsProvider),
              ChangeNotifierProvider<AccountProvider>.value(value: accountProvider),
            ],
            child: const MaterialApp(
              home: AccountsScreen(),
            ),
          ),
        );
        await Future.delayed(const Duration(milliseconds: 300));
        await tester.pump();

        // In spendings mode:
        // 1. Hero card title shows spendings, NOT net balance
        expect(find.text('Total Spendings Across Accounts'), findsOneWidget);
        expect(find.text('Total Net Balance'), findsNothing);

        // 2. Section header shows spendings, NOT live balances
        expect(find.text('Accounts & Spendings'), findsOneWidget);
        expect(find.text('Accounts & Live Balances'), findsNothing);

        // 3. Account card shows Total Spendings / This Month's Spendings, NOT Live Balance or Outstanding Credit
        expect(find.text('Live Balance'), findsNothing);
        expect(find.text('Outstanding Credit'), findsNothing);
        expect(find.text('Credit to Settle'), findsNothing);
        expect(find.text('Credit Settled'), findsNothing);

        // 4. Now switch to balance mode
        await settingsProvider.setAccountDisplayMode('balance');
        await Future.delayed(const Duration(milliseconds: 300));
        await tester.pump();

        expect(find.text('Total Net Balance'), findsOneWidget);
        expect(find.text('Accounts & Live Balances'), findsOneWidget);
        expect(find.text('Live Balance'), findsWidgets);
      });
    });
  });
}
