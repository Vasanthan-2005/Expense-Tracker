import 'dart:async';

import 'package:app_updater/app_updater.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import 'dashboard/dashboard_screen.dart';
import 'history/expense_history_screen.dart';
import 'reports/reports_screen.dart';
import 'settings/settings_screen.dart';
import 'expense/add_edit_expense_modal.dart';
import '../services/app_updates.dart';
import '../services/native_bubble_service.dart';
import '../services/sync_service.dart';
import '../providers/account_provider.dart';
import '../providers/category_provider.dart';
import '../providers/expense_provider.dart';
import '../providers/reports_provider.dart';

import 'accounts/accounts_screen.dart';
import '../providers/settings_provider.dart';

enum NavTab { dashboard, accounts, history, reports, settings }

class MainNavigationScreen extends StatefulWidget {
  const MainNavigationScreen({super.key});

  @override
  State<MainNavigationScreen> createState() => _MainNavigationScreenState();
}

class _MainNavigationScreenState extends State<MainNavigationScreen> with WidgetsBindingObserver {
  NavTab _currentTab = NavTab.dashboard;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    SyncService.instance.start();
    SyncService.instance.dataRevision.addListener(_reload);
    // Restored between signing in and this screen opening.
    if (SyncService.instance.dataRevision.value > 0) WidgetsBinding.instance.addPostFrameCallback((_) => _reload());
    NativeBubbleService.initializeListener(() {
      if (mounted) {
        context.read<ExpenseProvider>().refreshAll();
        context.read<ReportsProvider>().loadReportSummary();
        SyncService.instance.scheduleBackgroundPush();
      }
    });
  }

  @override
  void dispose() {
    SyncService.instance.dataRevision.removeListener(_reload);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  bool _reloading = false;
  bool _reloadAgain = false;

  /// Shows records that arrived from the cloud, or the next account's after a switch.
  Future<void> _reload() async {
    if (_reloading) {
      _reloadAgain = true;
      return;
    }
    _reloading = true;
    try {
      do {
        _reloadAgain = false;
        if (!mounted) return;
        final expenses = context.read<ExpenseProvider>(), accounts = context.read<AccountProvider>();
        final categories = context.read<CategoryProvider>(), reports = context.read<ReportsProvider>();
        await context.read<SettingsProvider>().applySyncedSettings();
        await categories.loadCategories();
        await accounts.refreshAccounts();
        await expenses.refreshAll();
        await reports.loadReportSummary();
      } while (_reloadAgain);
    } finally {
      _reloading = false;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(SyncService.instance.flushPending());
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsProvider>();
    final isAccountsEnabled = settings.isAccountsSectionEnabled;

    if (!isAccountsEnabled && _currentTab == NavTab.accounts) {
      _currentTab = NavTab.dashboard;
    }

    final List<NavTab> availableTabs = [
      NavTab.dashboard,
      if (isAccountsEnabled) NavTab.accounts,
      NavTab.history,
      NavTab.reports,
      NavTab.settings,
    ];

    int currentIndex = availableTabs.indexOf(_currentTab);
    if (currentIndex == -1) {
      currentIndex = 0;
      _currentTab = NavTab.dashboard;
    }

    final List<Widget> screens = [
      DashboardScreen(
        onViewAllHistory: () {
          setState(() {
            _currentTab = NavTab.history;
          });
        },
      ),
      if (isAccountsEnabled) const AccountsScreen(),
      const ExpenseHistoryScreen(),
      const ReportsScreen(),
      const SettingsScreen(),
    ];

    final List<NavigationDestination> destinations = [
      const NavigationDestination(
        icon: Icon(Icons.dashboard_outlined),
        selectedIcon: Icon(Icons.dashboard),
        label: 'Dashboard',
      ),
      if (isAccountsEnabled)
        const NavigationDestination(
          icon: Icon(Icons.account_balance_wallet_outlined),
          selectedIcon: Icon(Icons.account_balance_wallet),
          label: 'Accounts',
        ),
      const NavigationDestination(
        icon: Icon(Icons.history_outlined),
        selectedIcon: Icon(Icons.history),
        label: 'History',
      ),
      const NavigationDestination(
        icon: Icon(Icons.bar_chart_outlined),
        selectedIcon: Icon(Icons.bar_chart),
        label: 'Reports',
      ),
      const NavigationDestination(
        icon: Icon(Icons.settings_outlined),
        selectedIcon: Icon(Icons.settings),
        label: 'Settings',
      ),
    ];

    return Scaffold(
      body: Column(
        children: [
          const _SyncAttentionBanner(),
          Expanded(
            child: IndexedStack(
              index: currentIndex,
              children: screens,
            ),
          ),
        ],
      ),
      floatingActionButton: _currentTab == NavTab.dashboard
          ? FloatingActionButton.extended(
              onPressed: () => AddEditExpenseModal.show(context),
              icon: const Icon(Icons.add_rounded, size: 24),
              label: const Text(
                'Add Expense',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
              ),
              elevation: 4,
            )
          : null,
      floatingActionButtonLocation: FloatingActionButtonLocation.endFloat,
      bottomNavigationBar: NavigationBar(
        selectedIndex: currentIndex,
        onDestinationSelected: (index) {
          HapticFeedback.selectionClick();
          setState(() {
            _currentTab = availableTabs[index];
          });
        },
        destinations: destinations,
      ),
    );
  }
}


/// Appears only when the user must know or do something about sync, or else when there is a new
/// version of the app.
class _SyncAttentionBanner extends StatelessWidget {
  const _SyncAttentionBanner();

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: SyncService.instance,
      builder: (context, _) {
        final s = SyncService.instance.status;
        final critical = s.statusText == 'Failed';
        final needsAttention = critical || !s.restored || (s.pendingCount > 0 && s.waitingForNetwork);
        if (!needsAttention) return UpdateBanner(appUpdater, belowStatusBar: true);
        final scheme = Theme.of(context).colorScheme;
        return SafeArea(
          bottom: false,
          child: Material(
            color: critical ? scheme.errorContainer : scheme.secondaryContainer,
            child: InkWell(
              onTap: () => unawaited(SyncService.instance.flushPending(ignoreBackoff: true)),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                child: Row(
                  children: [
                    Icon(
                      s.sessionExpired ? Icons.lock_clock_rounded : (critical ? Icons.report_problem_rounded : (s.waitingForNetwork ? Icons.cloud_off_rounded : Icons.cloud_sync_rounded)),
                      size: 18,
                      color: critical ? scheme.onErrorContainer : scheme.onSecondaryContainer,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        s.label,
                        style: TextStyle(fontSize: 13, color: critical ? scheme.onErrorContainer : scheme.onSecondaryContainer),
                      ),
                    ),
                    if (!s.sessionExpired && !s.isSyncing)
                      Text('Retry', style: TextStyle(fontWeight: FontWeight.w700, color: critical ? scheme.onErrorContainer : scheme.onSecondaryContainer)),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
