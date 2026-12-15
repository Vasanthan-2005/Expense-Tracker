import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:expense_tracker/main.dart';
import 'package:expense_tracker/providers/account_provider.dart';
import 'package:expense_tracker/providers/category_provider.dart';
import 'package:expense_tracker/providers/expense_provider.dart';
import 'package:expense_tracker/providers/reports_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/core/database/database_helper.dart';

void main() {
  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    await DatabaseHelper.instance.closeDatabase();
    await DatabaseHelper.instance.clearAllData();
  });

  testWidgets('Full UI Flow: Unauthenticated shows Login -> Authenticated shows Dashboard and FAB', (WidgetTester tester) async {
    await tester.runAsync(() async {
      final settingsProvider = SettingsProvider();
      await settingsProvider.loadSettings();

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: settingsProvider),
            ChangeNotifierProvider(create: (_) => AccountProvider()),
            ChangeNotifierProvider(create: (_) => CategoryProvider()),
            ChangeNotifierProvider(create: (_) => ExpenseProvider()),
            ChangeNotifierProvider(create: (_) => ReportsProvider()),
          ],
          child: ExpenseTrackerApp(theme: ThemeData.dark()),
        ),
      );

      await Future.delayed(const Duration(milliseconds: 400));
      await tester.pump();

      // Fresh launch without auth requires Sign In / Create Account
      expect(find.text('Expense Tracker'), findsOneWidget);
      expect(find.text('Sign In'), findsWidgets);

      // Simulate completed user authentication -> MainNavigationScreen opens
      await settingsProvider.setUserSession(
        userId: 'usr_widget_test',
        email: 'user@example.com',
        name: 'Test User',
        token: 'tok_widget_test',
      );
      await Future.delayed(const Duration(milliseconds: 500));
      await tester.pump();

      // Verify NavigationBar Destinations
      expect(find.text('Dashboard'), findsOneWidget);
      expect(find.text('History'), findsOneWidget);
      expect(find.text('Reports'), findsOneWidget);
      expect(find.text('Settings'), findsOneWidget);

      // Verify Floating Action Button for Add Expense exists
      final fabFinder = find.widgetWithText(FloatingActionButton, 'Add Expense');
      expect(fabFinder, findsOneWidget);
    });
  });
}
