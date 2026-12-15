import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:expense_tracker/core/database/database_helper.dart';
import 'package:expense_tracker/core/theme/app_theme.dart';
import 'package:expense_tracker/models/expense.dart';
import 'package:expense_tracker/providers/account_provider.dart';
import 'package:expense_tracker/providers/category_provider.dart';
import 'package:expense_tracker/providers/expense_provider.dart';
import 'package:expense_tracker/providers/reports_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/screens/accounts/accounts_screen.dart';
import 'package:expense_tracker/screens/dashboard/dashboard_screen.dart';
import 'package:expense_tracker/screens/expense/add_edit_expense_modal.dart';
import 'package:expense_tracker/screens/reports/reports_screen.dart';
import 'package:expense_tracker/screens/settings/settings_screen.dart';

Future<void> _pumpFrames(WidgetTester tester, {int count = 12, int ms = 50}) async {
  for (var i = 0; i < count; i++) {
    await tester.pump(Duration(milliseconds: ms));
  }
}

Future<({
  SettingsProvider settings,
  CategoryProvider categories,
  AccountProvider accounts,
  ExpenseProvider expenses,
  ReportsProvider reports,
})> _createLoadedProviders() async {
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

  return (
    settings: settings,
    categories: categories,
    accounts: accounts,
    expenses: expenses,
    reports: reports,
  );
}

Widget _wrapWithProviders(
  ({
    SettingsProvider settings,
    CategoryProvider categories,
    AccountProvider accounts,
    ExpenseProvider expenses,
    ReportsProvider reports,
  }) p,
  Widget child, {
  ThemeData? theme,
}) {
  return MultiProvider(
    providers: [
      ChangeNotifierProvider.value(value: p.settings),
      ChangeNotifierProvider.value(value: p.categories),
      ChangeNotifierProvider.value(value: p.accounts),
      ChangeNotifierProvider.value(value: p.expenses),
      ChangeNotifierProvider.value(value: p.reports),
    ],
    child: MaterialApp(
      theme: theme ?? ThemeData.light(useMaterial3: true),
      home: Scaffold(body: child),
    ),
  );
}

void main() {
  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    GoogleFonts.config.allowRuntimeFetching = false;
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  group('Improvements V4 Tests', () {
    final dbHelper = DatabaseHelper.instance;

    setUp(() async {
      await dbHelper.clearAllData();
      await dbHelper.syncDefaultCategories();
    });

    test('1. Multiple entries batch insert saves separate DB rows', () async {
      final p = await _createLoadedProviders();
      final accounts = await dbHelper.getAccounts();
      final categories = p.categories.categories;
      expect(accounts, isNotEmpty);
      expect(categories.length, greaterThanOrEqualTo(2));

      final now = DateTime.now();
      final accountId = accounts.first.id!;

      await p.expenses.addExpenses([
        Expense(
          amountMinorUnits: 12000,
          categoryId: categories[0].id!,
          accountId: accountId,
          date: now,
          timeString: '10:00',
          note: 'Lunch box',
          createdAt: now,
          updatedAt: now,
        ),
        Expense(
          amountMinorUnits: 8050,
          categoryId: categories[1].id!,
          accountId: accountId,
          date: now,
          timeString: '10:00',
          note: 'Auto fare',
          createdAt: now,
          updatedAt: now,
        ),
        Expense(
          amountMinorUnits: 4950,
          categoryId: categories[0].id!,
          accountId: accountId,
          date: now,
          timeString: '10:00',
          note: 'Snacks',
          createdAt: now,
          updatedAt: now,
        ),
      ]);

      final saved = await dbHelper.getExpenses();
      expect(saved.length, equals(3));
      expect(
        saved.map((e) => e.amountMinorUnits).toSet(),
        equals({12000, 8050, 4950}),
      );
      expect(
        saved.map((e) => e.note).toSet(),
        equals({'Lunch box', 'Auto fare', 'Snacks'}),
      );
    });

    testWidgets('2. AddEditExpenseModal Multiple Entry toggles, reconciles total, and saves separately', (tester) async {
      await tester.binding.setSurfaceSize(const Size(412, 915));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.runAsync(() async {
        final p = await _createLoadedProviders();

        await tester.pumpWidget(
          _wrapWithProviders(
            p,
            Builder(
              builder: (context) => ElevatedButton(
                onPressed: () => AddEditExpenseModal.show(context),
                child: const Text('Open Modal'),
              ),
            ),
          ),
        );
        await _pumpFrames(tester, count: 4);

        await tester.tap(find.text('Open Modal'));
        await _pumpFrames(tester, count: 14);

        // Switch to Multiple Entry mode inside modal
        expect(find.text('Single Entry'), findsOneWidget);
        expect(find.text('Multiple Entry'), findsOneWidget);
        await tester.tap(find.text('Multiple Entry'));
        await _pumpFrames(tester, count: 6);

        // Enter Total Value = 250 (first TextField in modal)
        final totalField = find.byType(TextField).first;
        await tester.enterText(totalField, '250');
        await _pumpFrames(tester, count: 2);

        // Enter Entry 1 = 150 + note
        await tester.enterText(find.widgetWithText(TextField, 'Amount').first, '150');
        await tester.enterText(find.widgetWithText(TextField, 'Description').first, 'Groceries');
        await _pumpFrames(tester, count: 2);

        // Add second entry
        final addAnother = find.text('Add Another Entry');
        await tester.ensureVisible(addAnother);
        await _pumpFrames(tester, count: 2);
        await tester.tap(addAnother);
        await _pumpFrames(tester, count: 6);

        // Fill Entry 2 = 100 + note
        await tester.enterText(find.widgetWithText(TextField, 'Amount').last, '100');
        await tester.enterText(find.widgetWithText(TextField, 'Description').last, 'Cab');
        await _pumpFrames(tester, count: 2);

        expect(find.text('Matched Total ✓'), findsOneWidget);

        final saveBtn = find.text('Save Separate Expenses');
        await tester.ensureVisible(saveBtn);
        await _pumpFrames(tester, count: 2);
        await tester.tap(saveBtn);
        await tester.pump();

        // Wait briefly for real async SQLite batch insert + modal dismiss
        await Future.delayed(const Duration(milliseconds: 500));
        await _pumpFrames(tester, count: 14);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();

        final saved = await dbHelper.getExpenses();
        expect(saved.length, equals(2));
        expect(saved.map((e) => e.amountMinorUnits).toSet(), equals({15000, 10000}));
        expect(saved.map((e) => e.note).toSet(), equals({'Groceries', 'Cab'}));
      });
    });

    testWidgets('3. ReportsScreen tapping category expense opens editable modal', (tester) async {
      await tester.binding.setSurfaceSize(const Size(412, 915));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.runAsync(() async {
        final p = await _createLoadedProviders();
        final accounts = await dbHelper.getAccounts();
        final foodCat = p.categories.categories.first;
        final now = DateTime.now();

        await p.expenses.addExpense(
          Expense(
            amountMinorUnits: 32000,
            categoryId: foodCat.id!,
            accountId: accounts.first.id!,
            date: now,
            timeString: '13:30',
            note: 'Team Dinner',
            createdAt: now,
            updatedAt: now,
          ),
        );
        await p.reports.loadReportSummary();

        await tester.pumpWidget(_wrapWithProviders(p, const ReportsScreen()));
        await Future.delayed(const Duration(milliseconds: 300));
        await _pumpFrames(tester, count: 10);

        // Locate tappable category breakdown InkWell card and tap it
        final catCardFinder = find.ancestor(
          of: find.text(foodCat.name),
          matching: find.byType(InkWell),
        ).first;
        await tester.ensureVisible(catCardFinder);
        await _pumpFrames(tester, count: 4);
        await tester.tap(catCardFinder);
        await Future.delayed(const Duration(milliseconds: 300));
        await _pumpFrames(tester, count: 14);

        // Bottom sheet shows the expense note and edit icon
        final noteFinder = find.text('Team Dinner');
        expect(noteFinder, findsOneWidget);
        expect(find.byIcon(Icons.edit_outlined), findsWidgets);

        // Tap the expense to open Edit Expense modal
        await tester.ensureVisible(noteFinder);
        await _pumpFrames(tester, count: 2);
        await tester.tap(noteFinder);
        await _pumpFrames(tester, count: 14);

        expect(find.text('Edit Expense'), findsOneWidget);
        await tester.enterText(find.byType(TextField).first, '450');
        await _pumpFrames(tester, count: 2);

        final updateBtn = find.text('Update Expense');
        await tester.ensureVisible(updateBtn);
        await _pumpFrames(tester, count: 2);
        await tester.tap(updateBtn);
        await tester.pump();

        await Future.delayed(const Duration(milliseconds: 500));
        await _pumpFrames(tester, count: 14);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();

        final updated = await dbHelper.getExpenses();
        expect(updated.single.amountMinorUnits, equals(45000));
      });
    });

    testWidgets('4. DashboardScreen hides Expense and Cash cards when Show Spendings is enabled', (tester) async {
      await tester.binding.setSurfaceSize(const Size(412, 915));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.runAsync(() async {
        final p = await _createLoadedProviders();
        await tester.pumpWidget(
          _wrapWithProviders(
            p,
            DashboardScreen(onViewAllHistory: () {}),
          ),
        );
        await Future.delayed(const Duration(milliseconds: 300));
        await _pumpFrames(tester, count: 10);

        // Visible in default Live Balances mode
        expect(find.text('Expense Account'), findsOneWidget);
        expect(find.text('Cash'), findsOneWidget);

        // Switch settings to Show Spendings
        await p.settings.setAccountDisplayMode('spendings');
        await Future.delayed(const Duration(milliseconds: 200));
        await _pumpFrames(tester, count: 6);

        expect(find.text('Expense Account'), findsNothing);
        expect(find.text('Cash'), findsNothing);
      });
    });

    test('5. Dark mode cards use darkened surface color', () async {
      expect(AppTheme.darkCard, equals(const Color(0xFF151E30)));

      Object? unexpectedError;
      final done = Completer<void>();
      runZonedGuarded(
        () async {
          final dark = AppTheme.darkTheme;
          expect(dark.cardColor, equals(const Color(0xFF151E30)));
          expect(dark.cardTheme.color, equals(const Color(0xFF151E30)));
          expect(dark.colorScheme.surfaceContainerHighest, equals(const Color(0xFF243146)));
          await Future<void>.delayed(const Duration(milliseconds: 50));
          if (!done.isCompleted) done.complete();
        },
        (error, stack) {
          final msg = error.toString();
          if (msg.contains('allowRuntimeFetching') || msg.contains('Inter-')) {
            return;
          }
          unexpectedError ??= error;
          if (!done.isCompleted) done.complete();
        },
      );
      await done.future;
      if (unexpectedError != null) throw unexpectedError!;
    });

    testWidgets('6. AccountsScreen fits single page and screens render without overflow', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.runAsync(() async {
        final p = await _createLoadedProviders();
        await tester.pumpWidget(_wrapWithProviders(p, const AccountsScreen()));
        await Future.delayed(const Duration(milliseconds: 300));
        await _pumpFrames(tester, count: 10);

        for (final accName in ['Expense Account', 'Cash', 'Salary Account', 'Credit Card']) {
          expect(find.text(accName), findsOneWidget);
          expect(tester.getBottomRight(find.text(accName)).dy, lessThanOrEqualTo(844.0));
        }
        expect(tester.takeException(), isNull);

        // Also verify SettingsScreen renders cleanly at compact width
        await tester.pumpWidget(_wrapWithProviders(p, const SettingsScreen()));
        await Future.delayed(const Duration(milliseconds: 200));
        await _pumpFrames(tester, count: 8);
        expect(tester.takeException(), isNull);
      });
    });
  });
}
