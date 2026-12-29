import 'package:app_updater/app_updater.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../core/utils/currency_formatter.dart';
import '../../models/app_settings.dart';
import '../../providers/settings_provider.dart';
import '../../services/app_updates.dart';
import '../../services/sync_service.dart';
import 'settings_category_screens.dart';
import 'settings_widgets.dart';

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  String _themeLabel(AppThemeOption option) {
    switch (option) {
      case AppThemeOption.dark:
        return 'Dark';
      case AppThemeOption.pitchBlack:
        return 'AMOLED';
      case AppThemeOption.light:
        return 'Light';
      case AppThemeOption.emerald:
        return 'Emerald';
    }
  }

  void _open(BuildContext context, Widget page) {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => page),
    );
  }

  Future<void> _quickPush(BuildContext context) async {
    final outcome = await SyncService.instance.flushPendingDetailed(ignoreBackoff: true);
    if (!context.mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger.clearSnackBars();
    if (outcome.sessionExpired) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(outcome.message),
          duration: const Duration(seconds: 6),
          action: SnackBarAction(
            label: 'Open Sync',
            onPressed: () => _open(context, const AccountSyncSettingsScreen()),
          ),
        ),
      );
      return;
    }
    messenger.showSnackBar(
      SnackBar(
        content: Text(outcome.message),
        duration: const Duration(seconds: 4),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final sp = context.watch<SettingsProvider>();

    final budgetSummary = sp.isOverallBudgetSet
        ? 'Budget ${CurrencyFormatter.formatPaise(sp.overallMonthlyBudgetPaise!, symbol: sp.currencySymbol)}'
        : 'No budget limit';
    final accountsSummary = sp.isAccountsSectionEnabled ? 'Accounts enabled' : 'Accounts off';
    final appearanceSummary =
        '${_themeLabel(sp.themeOption)} · ${sp.currencySymbol} · Bubble ${sp.isFloatingBubbleEnabled ? 'on' : 'off'}';

    return Scaffold(
      appBar: AppBar(
        title: const Text('Settings'),
      ),
      body: ListenableBuilder(
        listenable: SyncService.instance,
        builder: (context, _) {
          final s = SyncService.instance.status;
          final pct = s.completionPercent;
          final isFull = s.statusText == 'Synced';
          final hasProblem = s.statusText == 'Failed';
          final syncColor = hasProblem
              ? theme.colorScheme.error
              : (isFull ? const Color(0xFF10B981) : const Color(0xFFF59E0B));

          final badgeText = s.sessionExpired
              ? 'Sign in'
              : (s.failedCount > 0
                  ? '${s.failedCount} failed'
                  : (s.pendingCount > 0
                      ? '${s.pendingCount} pending'
                      : '${pct.toStringAsFixed(pct == 100.0 || pct == 0.0 ? 0 : 1)}%'));

          return SingleChildScrollView(
            physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 90),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Top Profile & Cloud Sync Summary Card
                SettingsCard(
                  borderColor: syncColor.withValues(alpha: 0.3),
                  children: [
                    InkWell(
                      onTap: () {
                        HapticFeedback.selectionClick();
                        _open(context, const AccountSyncSettingsScreen());
                      },
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                CircleAvatar(
                                  radius: 22,
                                  backgroundColor: theme.colorScheme.primary.withValues(alpha: 0.16),
                                  child: Icon(
                                    Icons.person_rounded,
                                    color: theme.colorScheme.primary,
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        sp.authUserName?.isNotEmpty == true
                                            ? sp.authUserName!
                                            : (sp.authEmail ?? 'Not signed in'),
                                        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15.5),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                      if (sp.authEmail != null && sp.authEmail!.isNotEmpty)
                                        Text(
                                          sp.authEmail!,
                                          style: theme.textTheme.bodySmall?.copyWith(fontSize: 12),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                    ],
                                  ),
                                ),
                                SettingsStatusPill(text: badgeText, color: syncColor),
                                const SizedBox(width: 4),
                                Icon(
                                  Icons.chevron_right_rounded,
                                  color: theme.textTheme.bodySmall?.color?.withValues(alpha: 0.55),
                                ),
                              ],
                            ),
                            const SizedBox(height: 12),
                            Row(
                              children: [
                                Icon(
                                  isFull
                                      ? Icons.cloud_done_rounded
                                      : (s.sessionExpired ? Icons.lock_clock_rounded : Icons.cloud_sync_rounded),
                                  size: 15,
                                  color: syncColor,
                                ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    s.label,
                                    style: TextStyle(fontSize: 12, color: syncColor, fontWeight: FontWeight.w600),
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                if (s.pendingCount > 0 || s.sessionExpired) ...[
                                  const SizedBox(width: 8),
                                  FilledButton.tonal(
                                    onPressed: s.isSyncing
                                        ? null
                                        : () {
                                            if (s.sessionExpired) {
                                              _open(context, const AccountSyncSettingsScreen());
                                            } else {
                                              _quickPush(context);
                                            }
                                          },
                                    style: FilledButton.styleFrom(
                                      visualDensity: VisualDensity.compact,
                                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                                    ),
                                    child: Text(
                                      s.isSyncing
                                          ? 'Syncing…'
                                          : (s.sessionExpired ? 'Fix Sign-In' : 'Sync Now'),
                                      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 18),

                // Category Group 1: Account & Cloud Sync
                const SettingsSectionHeader(title: 'Account & Cloud', icon: Icons.cloud_done_outlined),
                SettingsCard(
                  children: [
                    SettingsCategoryHubTile(
                      icon: Icons.cloud_sync_rounded,
                      iconColor: const Color(0xFF6366F1),
                      title: 'Account & Cloud Sync',
                      subtitle: '${s.statusText} · ${s.verifiedCount}/${s.totalLocalRecords} verified',
                      badge: SettingsStatusPill(text: badgeText, color: syncColor),
                      onTap: () => _open(context, const AccountSyncSettingsScreen()),
                    ),
                  ],
                ),
                const SizedBox(height: 18),

                // Category Group 2: Preferences & Finances
                const SettingsSectionHeader(title: 'Preferences & Finances', icon: Icons.tune_rounded),
                SettingsCard(
                  children: [
                    SettingsCategoryHubTile(
                      icon: Icons.palette_outlined,
                      iconColor: const Color(0xFFEC4899),
                      title: 'Appearance & Quick Input',
                      subtitle: appearanceSummary,
                      onTap: () => _open(context, const AppearanceSettingsScreen()),
                    ),
                    const Divider(height: 1),
                    SettingsCategoryHubTile(
                      icon: Icons.account_balance_wallet_outlined,
                      iconColor: const Color(0xFF10B981),
                      title: 'Budgets, Accounts & Goals',
                      subtitle: '$budgetSummary · $accountsSummary',
                      onTap: () => _open(context, const BudgetsAccountsSettingsScreen()),
                    ),
                    const Divider(height: 1),
                    SettingsCategoryHubTile(
                      icon: Icons.category_outlined,
                      iconColor: const Color(0xFFF59E0B),
                      title: 'Categories & Ordering',
                      subtitle: 'Expense categories, income categories & sort order',
                      onTap: () => _open(context, const CategoriesSettingsScreen()),
                    ),
                  ],
                ),
                const SizedBox(height: 18),

                // Category Group 3: Data & App
                const SettingsSectionHeader(title: 'Data & Application', icon: Icons.folder_shared_outlined),
                SettingsCard(
                  children: [
                    SettingsCategoryHubTile(
                      icon: Icons.backup_outlined,
                      iconColor: const Color(0xFF0EA5E9),
                      title: 'Backup, Export & Data',
                      subtitle: 'Excel/PDF reports, CSV import, folder & clear data',
                      onTap: () => _open(context, const DataBackupSettingsScreen()),
                    ),
                    const Divider(height: 1),
                    InstalledVersion(
                      appUpdater,
                      builder: (context, version) => SettingsCategoryHubTile(
                        icon: Icons.system_update_rounded,
                        iconColor: const Color(0xFF8B5CF6),
                        title: 'Updates & About',
                        subtitle: 'Version $version · App updates & details',
                        onTap: () => _open(context, const AboutUpdatesSettingsScreen()),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}
