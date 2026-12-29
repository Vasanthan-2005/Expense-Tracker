import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'core/theme/app_theme.dart';
import 'providers/account_provider.dart';
import 'providers/category_provider.dart';
import 'providers/expense_provider.dart';
import 'providers/reports_provider.dart';
import 'providers/settings_provider.dart';
import 'screens/auth/auth_screen.dart';
import 'screens/main_navigation_screen.dart';
import 'services/app_updates.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  runApp(
    MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => SettingsProvider()),
        ChangeNotifierProvider(create: (_) => AccountProvider()),
        ChangeNotifierProvider(create: (_) => CategoryProvider()),
        ChangeNotifierProvider(create: (_) => ExpenseProvider()),
        ChangeNotifierProvider(create: (_) => ReportsProvider()),
      ],
      child: const ExpenseTrackerApp(),
    ),
  );
  WidgetsBinding.instance.addPostFrameCallback((_) => appUpdater.start());
}

class ExpenseTrackerApp extends StatelessWidget {
  final ThemeData? theme;
  const ExpenseTrackerApp({super.key, this.theme});

  @override
  Widget build(BuildContext context) {
    final settingsProvider = context.watch<SettingsProvider>();

    Widget home;
    if (!settingsProvider.hasLoadedOnce) {
      home = const Scaffold(
        body: Center(child: CircularProgressIndicator()),
      );
    } else if (!settingsProvider.isAuthenticated) {
      home = const AuthScreen();
    } else {
      home = const MainNavigationScreen();
    }

    return MaterialApp(
      title: 'Expense Tracker',
      debugShowCheckedModeBanner: false,
      theme: theme ?? AppTheme.getTheme(settingsProvider.themeOption),
      scrollBehavior: const MaterialScrollBehavior().copyWith(
        physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
      ),
      home: home,
    );
  }
}
