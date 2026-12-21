import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:open_filex/open_filex.dart';
import 'package:provider/provider.dart';

import '../../core/database/database_helper.dart';
import '../../core/utils/currency_formatter.dart';
import '../../models/account.dart';
import '../../models/app_settings.dart';
import '../../providers/account_provider.dart';
import '../../providers/category_provider.dart';
import '../../providers/expense_provider.dart';
import '../../providers/settings_provider.dart';
import '../../services/auth_service.dart';
import '../../services/export_import_service.dart';
import '../../services/native_bubble_service.dart';
import '../../services/sync_service.dart';
import '../categories/categories_screen.dart';
import '../celebration/celebrations_screen.dart';
import 'category_order_screen.dart';
import 'settings_widgets.dart';
import 'sync_health_screen.dart';
import 'update_app_screen.dart';

/// Category 1: Account, Cloud Sync, Server Connection, Security
class AccountSyncSettingsScreen extends StatefulWidget {
  const AccountSyncSettingsScreen({super.key});

  @override
  State<AccountSyncSettingsScreen> createState() => _AccountSyncSettingsScreenState();
}

class _AccountSyncSettingsScreenState extends State<AccountSyncSettingsScreen> {
  bool _testingConnection = false;
  ({bool reachable, bool dbConnected, int? statusCode, String message})? _connectionCheck;

  Future<void> _pushNow(BuildContext context) async {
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
            label: 'Sign In',
            onPressed: () => _showReauthDialog(context),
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

  Future<void> _testConnection() async {
    setState(() {
      _testingConnection = true;
      _connectionCheck = null;
    });
    final res = await SyncService.instance.checkServerConnection();
    if (!mounted) return;
    setState(() {
      _testingConnection = false;
      _connectionCheck = res;
    });
  }

  Future<void> _showReauthDialog(BuildContext context) async {
    final settingsProvider = context.read<SettingsProvider>();
    final emailCtrl = TextEditingController(text: settingsProvider.authEmail ?? '');
    final passCtrl = TextEditingController();
    String? dialogError;
    bool busy = false;

    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: const Row(
            children: [
              Icon(Icons.lock_open_rounded, color: Color(0xFF6366F1)),
              SizedBox(width: 10),
              Expanded(
                child: Text('Sign In to Resume Sync', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18)),
              ),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Sign in to refresh your cloud sync token. All pending local records on this device are preserved and will upload right after sign-in.',
                style: TextStyle(fontSize: 12.5, height: 1.4),
              ),
              const SizedBox(height: 12),
              if (dialogError != null) ...[
                Text(dialogError!, style: const TextStyle(color: Colors.red, fontSize: 12.5)),
                const SizedBox(height: 10),
              ],
              TextField(
                controller: emailCtrl,
                keyboardType: TextInputType.emailAddress,
                decoration: InputDecoration(
                  labelText: 'Account Email',
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: passCtrl,
                obscureText: true,
                decoration: InputDecoration(
                  labelText: 'Password',
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: busy ? null : () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(
              onPressed: busy
                  ? null
                  : () async {
                      setDialogState(() {
                        busy = true;
                        dialogError = null;
                      });
                      final res = await AuthService.instance.login(
                        settingsProvider: settingsProvider,
                        email: emailCtrl.text,
                        password: passCtrl.text,
                      );
                      if (!ctx.mounted) return;
                      if (res.success) {
                        Navigator.pop(ctx);
                        if (context.mounted) {
                          unawaitedPush(context);
                        }
                      } else {
                        setDialogState(() {
                          busy = false;
                          dialogError = res.message ?? 'Sign in failed.';
                        });
                      }
                    },
              child: Text(busy ? 'Signing in...' : 'Sign In & Sync'),
            ),
          ],
        ),
      ),
    );
  }

  void unawaitedPush(BuildContext context) {
    _pushNow(context);
  }

  void _showEditBackendUrlDialog(BuildContext context) {
    final settingsProvider = context.read<SettingsProvider>();
    final controller = TextEditingController(text: settingsProvider.backendUrl);

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Row(
          children: [
            Icon(Icons.cloud_sync_rounded, color: Color(0xFF6366F1)),
            SizedBox(width: 10),
            Expanded(
              child: Text('Backend Server URL', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18)),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Expenses save offline immediately and sync in the background when the backend is reachable (default: https://expense-tracker-n7nj.onrender.com).',
              style: TextStyle(fontSize: 12.5, height: 1.4),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: controller,
              keyboardType: TextInputType.url,
              decoration: InputDecoration(
                labelText: 'Server URL',
                hintText: AppSettings.defaultBackendUrl,
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () async {
              final error = await settingsProvider.setBackendUrl(controller.text);
              if (!ctx.mounted) return;
              if (error != null) {
                ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(content: Text(error)));
                return;
              }
              SyncService.instance.scheduleBackgroundPush(delay: const Duration(milliseconds: 300));
              Navigator.pop(ctx);
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }

  Future<void> _showMasterResetInSettingsDialog(BuildContext context) async {
    final settingsProvider = context.read<SettingsProvider>();
    final masterIdCtrl = TextEditingController();
    final masterPassCtrl = TextEditingController();
    final currentEmailCtrl = TextEditingController(text: settingsProvider.authEmail ?? '');
    final newEmailCtrl = TextEditingController();
    final newPassCtrl = TextEditingController();
    String? dialogError;
    bool busy = false;

    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: const Row(
            children: [
              Icon(Icons.lock_reset_rounded, color: Color(0xFF6366F1)),
              SizedBox(width: 10),
              Expanded(
                child: Text('Reset Email / Password', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18)),
              ),
            ],
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (dialogError != null) ...[
                  Text(dialogError!, style: const TextStyle(color: Colors.red, fontSize: 12.5)),
                  const SizedBox(height: 10),
                ],
                TextField(
                  controller: masterIdCtrl,
                  decoration: InputDecoration(
                    labelText: 'Master ID',
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: masterPassCtrl,
                  obscureText: true,
                  decoration: InputDecoration(
                    labelText: 'Master Password',
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: currentEmailCtrl,
                  decoration: InputDecoration(
                    labelText: 'Current Email',
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: newEmailCtrl,
                  decoration: InputDecoration(
                    labelText: 'New Email (Optional)',
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: newPassCtrl,
                  obscureText: true,
                  decoration: InputDecoration(
                    labelText: 'New Password',
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: busy ? null : () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(
              onPressed: busy
                  ? null
                  : () async {
                      setDialogState(() {
                        busy = true;
                        dialogError = null;
                      });
                      final res = await AuthService.instance.resetWithMaster(
                        settingsProvider: settingsProvider,
                        masterId: masterIdCtrl.text,
                        masterPassword: masterPassCtrl.text,
                        currentEmail: currentEmailCtrl.text,
                        newEmail: newEmailCtrl.text,
                        newPassword: newPassCtrl.text,
                      );
                      if (!ctx.mounted) return;
                      if (res.success) {
                        Navigator.pop(ctx);
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text(res.message ?? 'Credentials updated.')),
                          );
                        }
                      } else {
                        setDialogState(() {
                          busy = false;
                          dialogError = res.message;
                        });
                      }
                    },
              child: Text(busy ? 'Updating...' : 'Update'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final settingsProvider = context.watch<SettingsProvider>();

    return Scaffold(
      appBar: AppBar(title: const Text('Account & Cloud Sync')),
      body: ListenableBuilder(
        listenable: SyncService.instance,
        builder: (context, _) {
          final syncStatus = SyncService.instance.status;
          final pending = syncStatus.pendingCount;
          final pct = syncStatus.completionPercent;
          final isFull = syncStatus.phase == SyncPhase.fullySynchronised;
          final hasProblem = syncStatus.sessionExpired || syncStatus.failedCount > 0 || syncStatus.conflictCount > 0;
          final statusColor = hasProblem
              ? theme.colorScheme.error
              : (isFull ? const Color(0xFF10B981) : const Color(0xFFF59E0B));

          final syncText = syncStatus.lastSyncAt != null &&
                  pending == 0 &&
                  syncStatus.failedCount == 0 &&
                  !syncStatus.isSyncing
              ? '${syncStatus.label} (${syncStatus.lastSyncAt!.toLocal().toString().substring(0, 16)})'
              : syncStatus.label;

          return SingleChildScrollView(
            physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 40),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Diagnostic Sync Summary Banner
                SettingsCard(
                  borderColor: statusColor.withValues(alpha: 0.35),
                  children: [
                    Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.all(10),
                                decoration: BoxDecoration(
                                  color: statusColor.withValues(alpha: 0.14),
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                child: Icon(
                                  syncStatus.sessionExpired
                                      ? Icons.lock_clock_rounded
                                      : (isFull ? Icons.verified_rounded : Icons.cloud_sync_rounded),
                                  color: statusColor,
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      syncStatus.statusText,
                                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15.5),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      syncText,
                                      style: theme.textTheme.bodySmall?.copyWith(fontSize: 12),
                                    ),
                                  ],
                                ),
                              ),
                              SettingsStatusPill(
                                text: '${pct.toStringAsFixed(pct == 100.0 || pct == 0.0 ? 0 : 1)}%',
                                color: statusColor,
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          ClipRRect(
                            borderRadius: BorderRadius.circular(6),
                            child: LinearProgressIndicator(
                              value: (pct / 100.0).clamp(0.0, 1.0),
                              color: statusColor,
                              minHeight: 6,
                            ),
                          ),
                          if (syncStatus.lastError != null && syncStatus.lastError!.isNotEmpty) ...[
                            const SizedBox(height: 10),
                            Container(
                              width: double.infinity,
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: statusColor.withValues(alpha: 0.1),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Text(
                                syncStatus.lastError!,
                                style: TextStyle(fontSize: 12, color: statusColor, fontWeight: FontWeight.w500),
                              ),
                            ),
                          ],
                          if (syncStatus.sessionExpired) ...[
                            const SizedBox(height: 10),
                            SizedBox(
                              width: double.infinity,
                              child: FilledButton.icon(
                                onPressed: () => _showReauthDialog(context),
                                icon: const Icon(Icons.login_rounded, size: 18),
                                label: const Text('Sign In Again to Resume Sync'),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 18),

                const SettingsSectionHeader(title: 'Cloud Synchronisation', icon: Icons.sync_rounded),
                SettingsCard(
                  children: [
                    SwitchListTile(
                      secondary: Container(
                        padding: const EdgeInsets.all(9),
                        decoration: BoxDecoration(
                          color: const Color(0xFF6366F1).withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(11),
                        ),
                        child: const Icon(Icons.cloud_sync_rounded, color: Color(0xFF6366F1), size: 20),
                      ),
                      title: const Text('Auto Background Sync', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14.5)),
                      subtitle: Text(
                        settingsProvider.isCloudSyncEnabled ? 'Uploads changes automatically in background' : 'Paused — changes remain saved offline',
                        style: theme.textTheme.bodySmall?.copyWith(fontSize: 12),
                      ),
                      value: settingsProvider.isCloudSyncEnabled,
                      onChanged: (val) async {
                        HapticFeedback.selectionClick();
                        await settingsProvider.setCloudSyncEnabled(val);
                        if (val) {
                          SyncService.instance.scheduleBackgroundPush(delay: const Duration(milliseconds: 400));
                        }
                      },
                    ),
                    const Divider(height: 1),
                    SettingsTile(
                      icon: Icons.upload_rounded,
                      iconColor: const Color(0xFF10B981),
                      title: 'Push Pending Changes Now',
                      subtitle: pending > 0 ? '$pending queued offline item${pending == 1 ? '' : 's'} waiting' : 'No pending local items',
                      trailing: syncStatus.isSyncing
                          ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                          : const Icon(Icons.chevron_right_rounded, size: 20, color: Colors.grey),
                      onTap: syncStatus.isSyncing ? null : () => _pushNow(context),
                    ),
                    const Divider(height: 1),
                    SettingsTile(
                      icon: Icons.fact_check_outlined,
                      iconColor: hasProblem ? theme.colorScheme.error : const Color(0xFF10B981),
                      title: 'Cloud Verification & Reconciliation',
                      subtitle: '${syncStatus.verifiedCount}/${syncStatus.totalLocalRecords} verified · Tap for full audit & conflict resolution',
                      trailing: const Icon(Icons.chevron_right_rounded, size: 20, color: Colors.grey),
                      onTap: () => Navigator.push(
                        context,
                        MaterialPageRoute(builder: (_) => const SyncHealthScreen()),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 18),

                const SettingsSectionHeader(title: 'Server Connection', icon: Icons.dns_outlined),
                SettingsCard(
                  children: [
                    SettingsTile(
                      icon: Icons.dns_outlined,
                      iconColor: const Color(0xFF0EA5E9),
                      title: 'Backend API Server',
                      subtitle: settingsProvider.backendUrl,
                      trailing: const Icon(Icons.edit_outlined, size: 18, color: Colors.grey),
                      onTap: () => _showEditBackendUrlDialog(context),
                    ),
                    const Divider(height: 1),
                    SettingsTile(
                      icon: Icons.network_check_rounded,
                      iconColor: const Color(0xFF6366F1),
                      title: 'Test Server Connection',
                      subtitle: _connectionCheck == null
                          ? 'Verify server reachability & database status'
                          : _connectionCheck!.message,
                      trailing: _testingConnection
                          ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                          : Icon(
                              _connectionCheck == null
                                  ? Icons.play_arrow_rounded
                                  : (_connectionCheck!.dbConnected ? Icons.check_circle_rounded : Icons.info_outline_rounded),
                              size: 20,
                              color: _connectionCheck == null
                                  ? Colors.grey
                                  : (_connectionCheck!.dbConnected ? const Color(0xFF10B981) : const Color(0xFFF59E0B)),
                            ),
                      onTap: _testingConnection ? null : _testConnection,
                    ),
                  ],
                ),
                const SizedBox(height: 18),

                const SettingsSectionHeader(title: 'Profile & Security', icon: Icons.security_rounded),
                SettingsCard(
                  children: [
                    SettingsTile(
                      icon: Icons.person_outline_rounded,
                      iconColor: const Color(0xFF6366F1),
                      title: settingsProvider.authEmail ?? 'Not signed in',
                      subtitle: settingsProvider.authUserName?.isNotEmpty == true
                          ? settingsProvider.authUserName!
                          : 'Synced cloud account',
                    ),
                    const Divider(height: 1),
                    SettingsTile(
                      icon: Icons.key_rounded,
                      iconColor: const Color(0xFFF59E0B),
                      title: 'Reset ID / Password',
                      subtitle: 'Verify with Master ID & Password',
                      trailing: const Icon(Icons.chevron_right_rounded, size: 20, color: Colors.grey),
                      onTap: () => _showMasterResetInSettingsDialog(context),
                    ),
                    const Divider(height: 1),
                    SettingsTile(
                      icon: Icons.logout_rounded,
                      iconColor: theme.colorScheme.error,
                      title: 'Sign Out',
                      subtitle: 'Lock app and require login again',
                      isDestructive: true,
                      onTap: () async {
                        final provider = context.read<SettingsProvider>();
                        if (pending > 0) {
                          final go = await showDialog<bool>(
                            context: context,
                            builder: (ctx) => AlertDialog(
                              title: const Text('Changes not uploaded yet'),
                              content: Text(
                                '$pending change${pending == 1 ? ' is' : 's are'} saved on this phone but not yet in the cloud. '
                                'They stay on this phone and upload when you sign back in to this account.',
                              ),
                              actions: [
                                TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Stay signed in')),
                                TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Sign out')),
                              ],
                            ),
                          );
                          if (go != true) return;
                        }
                        await provider.clearUserSession();
                        if (context.mounted) {
                          Navigator.of(context).popUntil((r) => r.isFirst);
                        }
                      },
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

/// Category 2: Appearance, Theme, Currency & Floating Quick-Add Bubble
class AppearanceSettingsScreen extends StatefulWidget {
  const AppearanceSettingsScreen({super.key});

  @override
  State<AppearanceSettingsScreen> createState() => _AppearanceSettingsScreenState();
}

class _AppearanceSettingsScreenState extends State<AppearanceSettingsScreen> with WidgetsBindingObserver {
  bool _overlayPermissionGranted = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _checkPermissions();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _checkPermissions();
    }
  }

  Future<void> _checkPermissions() async {
    final granted = await NativeBubbleService.checkPermission();
    if (mounted) {
      setState(() => _overlayPermissionGranted = granted);
    }
  }

  void _showCurrencyPickerDialog(BuildContext context) {
    final settingsProvider = context.read<SettingsProvider>();
    final current = settingsProvider.currencySymbol;

    final currencies = [
      {'symbol': '₹', 'name': 'Indian Rupee (INR)'},
      {'symbol': '\$', 'name': 'US Dollar (USD)'},
      {'symbol': '€', 'name': 'Euro (EUR)'},
      {'symbol': '£', 'name': 'British Pound (GBP)'},
      {'symbol': '¥', 'name': 'Japanese Yen (JPY)'},
      {'symbol': 'C\$', 'name': 'Canadian Dollar (CAD)'},
      {'symbol': 'A\$', 'name': 'Australian Dollar (AUD)'},
      {'symbol': '₩', 'name': 'South Korean Won (KRW)'},
      {'symbol': '₺', 'name': 'Turkish Lira (TRY)'},
      {'symbol': '₱', 'name': 'Philippine Peso (PHP)'},
      {'symbol': 'R\$', 'name': 'Brazilian Real (BRL)'},
      {'symbol': 'AED', 'name': 'UAE Dirham (AED)'},
      {'symbol': 'SAR', 'name': 'Saudi Riyal (SAR)'},
    ];

    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => Container(
        padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Text(
                'Select Currency Symbol',
                style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold),
              ),
            ),
            const SizedBox(height: 12),
            Expanded(
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: currencies.length,
                itemBuilder: (ctx, i) {
                  final item = currencies[i];
                  final isSelected = item['symbol'] == current;
                  return ListTile(
                    leading: Container(
                      width: 38,
                      height: 38,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: isSelected
                            ? Theme.of(context).colorScheme.primary.withValues(alpha: 0.15)
                            : Theme.of(context).colorScheme.surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        item['symbol']!,
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 16,
                          color: isSelected ? Theme.of(context).colorScheme.primary : null,
                        ),
                      ),
                    ),
                    title: Text(item['name']!, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
                    trailing: isSelected
                        ? Icon(Icons.check_circle, color: Theme.of(context).colorScheme.primary)
                        : null,
                    onTap: () {
                      settingsProvider.setCurrencySymbol(item['symbol']!);
                      Navigator.pop(ctx);
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final settingsProvider = context.watch<SettingsProvider>();

    return Scaffold(
      appBar: AppBar(title: const Text('Appearance & Quick Input')),
      body: SingleChildScrollView(
        physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 40),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SettingsSectionHeader(title: 'Theme & Currency', icon: Icons.palette_outlined),
            SettingsCard(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'App Theme',
                        style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14.5),
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          SettingsThemeOptionItem(
                            title: 'Dark',
                            option: AppThemeOption.dark,
                            selected: settingsProvider.themeOption == AppThemeOption.dark,
                            bgPreviewColor: const Color(0xFF1E293B),
                            accentPreviewColor: const Color(0xFF38BDF8),
                            onTap: () => settingsProvider.setThemeOption(AppThemeOption.dark),
                          ),
                          const SizedBox(width: 8),
                          SettingsThemeOptionItem(
                            title: 'AMOLED',
                            option: AppThemeOption.pitchBlack,
                            selected: settingsProvider.themeOption == AppThemeOption.pitchBlack,
                            bgPreviewColor: const Color(0xFF000000),
                            accentPreviewColor: const Color(0xFFE2E8F0),
                            onTap: () => settingsProvider.setThemeOption(AppThemeOption.pitchBlack),
                          ),
                          const SizedBox(width: 8),
                          SettingsThemeOptionItem(
                            title: 'Light',
                            option: AppThemeOption.light,
                            selected: settingsProvider.themeOption == AppThemeOption.light,
                            bgPreviewColor: const Color(0xFFF8FAFC),
                            accentPreviewColor: const Color(0xFF2563EB),
                            onTap: () => settingsProvider.setThemeOption(AppThemeOption.light),
                          ),
                          const SizedBox(width: 8),
                          SettingsThemeOptionItem(
                            title: 'Emerald',
                            option: AppThemeOption.emerald,
                            selected: settingsProvider.themeOption == AppThemeOption.emerald,
                            bgPreviewColor: const Color(0xFF064E3B),
                            accentPreviewColor: const Color(0xFF34D399),
                            onTap: () => settingsProvider.setThemeOption(AppThemeOption.emerald),
                          ),
                        ],
                      ),
                      if (settingsProvider.themeOption == AppThemeOption.pitchBlack) ...[
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            const Icon(Icons.battery_saver_rounded, size: 15, color: Color(0xFF10B981)),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                'AMOLED Black turns off display pixels on OLED screens for maximum battery savings.',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: theme.textTheme.bodySmall?.color?.withValues(alpha: 0.75),
                                  fontSize: 11,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
                const Divider(height: 1),
                SettingsTile(
                  icon: Icons.currency_exchange_rounded,
                  iconColor: const Color(0xFF6366F1),
                  title: 'Currency Symbol',
                  subtitle: 'Current currency: ${settingsProvider.currencySymbol}',
                  trailing: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.primary.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      settingsProvider.currencySymbol,
                      style: TextStyle(fontWeight: FontWeight.bold, color: theme.colorScheme.primary, fontSize: 14),
                    ),
                  ),
                  onTap: () => _showCurrencyPickerDialog(context),
                ),
              ],
            ),
            const SizedBox(height: 18),

            const SettingsSectionHeader(title: 'Quick Entry Overlay', icon: Icons.bubble_chart_rounded),
            SettingsCard(
              children: [
                SwitchListTile(
                  secondary: Container(
                    padding: const EdgeInsets.all(9),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF97316).withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(11),
                    ),
                    child: const Icon(Icons.bubble_chart_rounded, color: Color(0xFFF97316), size: 20),
                  ),
                  title: const Text('Floating Quick-Add Bubble', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14.5)),
                  subtitle: Text(
                    _overlayPermissionGranted
                        ? 'Quick logging shortcut over other apps'
                        : 'Tap to grant Android Overlay permission',
                    style: TextStyle(
                      fontSize: 12,
                      color: _overlayPermissionGranted ? const Color(0xFF10B981) : null,
                    ),
                  ),
                  value: settingsProvider.isFloatingBubbleEnabled,
                  onChanged: (enabled) async {
                    await settingsProvider.setFloatingBubbleEnabled(enabled);
                    _checkPermissions();
                  },
                ),
                if (!_overlayPermissionGranted && settingsProvider.isFloatingBubbleEnabled)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                    child: SizedBox(
                      width: double.infinity,
                      child: OutlinedButton.icon(
                        onPressed: () async {
                          await NativeBubbleService.requestPermission();
                          _checkPermissions();
                        },
                        icon: const Icon(Icons.security, size: 16),
                        label: const Text('Grant Overlay Permission'),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Category 3: Budgets, Accounts, Quick Credits & Account Balance Modes
class BudgetsAccountsSettingsScreen extends StatelessWidget {
  const BudgetsAccountsSettingsScreen({super.key});

  void _showOverallBudgetDialog(BuildContext context) {
    final settingsProvider = context.read<SettingsProvider>();
    final currency = settingsProvider.currencySymbol;
    final currentPaise = settingsProvider.overallMonthlyBudgetPaise;
    final currentRupees = currentPaise != null ? (currentPaise / 100.0).toStringAsFixed(0) : '';
    final controller = TextEditingController(text: currentRupees);

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Row(
          children: [
            Icon(Icons.savings_outlined, color: Color(0xFF10B981)),
            SizedBox(width: 10),
            Expanded(
              child: Text('Overall Monthly Budget', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18)),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Set your global monthly spending limit. When your total monthly expenses stay within this limit, you earn a month-end celebration!',
              style: TextStyle(fontSize: 13, height: 1.4),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: controller,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              autofocus: true,
              decoration: InputDecoration(
                labelText: 'Monthly Overall Budget',
                prefixText: '$currency ',
                hintText: 'Enter overall budget',
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
              ),
            ),
          ],
        ),
        actions: [
          if (settingsProvider.isOverallBudgetSet)
            TextButton(
              onPressed: () async {
                await settingsProvider.setOverallMonthlyBudget(null);
                if (ctx.mounted) Navigator.pop(ctx);
              },
              child: const Text('Clear Limit', style: TextStyle(color: Colors.red)),
            ),
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () async {
              final text = controller.text.trim();
              if (text.isEmpty) {
                await settingsProvider.setOverallMonthlyBudget(null);
              } else {
                final doubleVal = parseMoneyInput(text);
                if (doubleVal != null && doubleVal > 0) {
                  await settingsProvider.setOverallMonthlyBudget((doubleVal * 100).round());
                }
              }
              if (ctx.mounted) Navigator.pop(ctx);
            },
            child: const Text('Save Budget'),
          ),
        ],
      ),
    );
  }

  void _showSalaryCreditAmountDialog(BuildContext context) {
    final settingsProvider = context.read<SettingsProvider>();
    final currency = settingsProvider.currencySymbol;
    final currentPaise = settingsProvider.salaryCreditAmountPaise;
    final currentText = currentPaise != null ? (currentPaise / 100.0).toStringAsFixed(0) : '';
    final controller = TextEditingController(text: currentText);

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Row(
          children: [
            Icon(Icons.payments_rounded, color: Color(0xFF3B82F6)),
            SizedBox(width: 10),
            Expanded(
              child: Text('Salary Credit Amount', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18)),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Set your monthly salary amount. Tapping "Salary Credited" on the Salary Account card will instantly add this income.',
              style: TextStyle(fontSize: 13, height: 1.4),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: controller,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              autofocus: true,
              decoration: InputDecoration(
                labelText: 'Salary Amount',
                prefixText: '$currency ',
                hintText: 'Enter salary amount',
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
              ),
            ),
          ],
        ),
        actions: [
          if (settingsProvider.isSalaryCreditAmountSet)
            TextButton(
              onPressed: () async {
                await settingsProvider.setSalaryCreditAmount(null);
                if (ctx.mounted) Navigator.pop(ctx);
              },
              child: const Text('Clear', style: TextStyle(color: Colors.red)),
            ),
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () async {
              final text = controller.text.trim();
              if (text.isEmpty) {
                await settingsProvider.setSalaryCreditAmount(null);
              } else {
                final val = parseMoneyInput(text);
                if (val != null && val > 0) {
                  await settingsProvider.setSalaryCreditAmount((val * 100).round());
                }
              }
              if (ctx.mounted) Navigator.pop(ctx);
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }

  void _showMonthlyExpenseAmountDialog(BuildContext context) {
    final settingsProvider = context.read<SettingsProvider>();
    final currency = settingsProvider.currencySymbol;
    final currentPaise = settingsProvider.monthlyExpenseAmountPaise;
    final currentText = currentPaise != null ? (currentPaise / 100.0).toStringAsFixed(0) : '';
    final controller = TextEditingController(text: currentText);

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Row(
          children: [
            Icon(Icons.account_balance_wallet_rounded, color: Color(0xFF6366F1)),
            SizedBox(width: 10),
            Expanded(
              child: Text('Expense Transfer Amount', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18)),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Set a fixed amount to transfer from your Salary Account to your Expense Account each month for your monthly expense budget.',
              style: TextStyle(fontSize: 13, height: 1.4),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: controller,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              autofocus: true,
              decoration: InputDecoration(
                labelText: 'Expense Amount',
                prefixText: '$currency ',
                hintText: 'Enter expense amount',
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
              ),
            ),
          ],
        ),
        actions: [
          if (settingsProvider.isMonthlyExpenseAmountSet)
            TextButton(
              onPressed: () async {
                await settingsProvider.setMonthlyExpenseAmount(null);
                if (ctx.mounted) Navigator.pop(ctx);
              },
              child: const Text('Clear', style: TextStyle(color: Colors.red)),
            ),
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () async {
              final text = controller.text.trim();
              if (text.isEmpty) {
                await settingsProvider.setMonthlyExpenseAmount(null);
              } else {
                final val = parseMoneyInput(text);
                if (val != null && val > 0) {
                  await settingsProvider.setMonthlyExpenseAmount((val * 100).round());
                }
              }
              if (ctx.mounted) Navigator.pop(ctx);
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final sp = context.watch<SettingsProvider>();
    final isAccountsEnabled = sp.isAccountsSectionEnabled;

    return Scaffold(
      appBar: AppBar(title: const Text('Budgets, Accounts & Goals')),
      body: SingleChildScrollView(
        physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 40),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SettingsSectionHeader(title: 'Budgets & Milestones', icon: Icons.savings_outlined),
            SettingsCard(
              children: [
                InkWell(
                  onTap: () => _showOverallBudgetDialog(context),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.all(9),
                              decoration: BoxDecoration(
                                color: const Color(0xFF10B981).withValues(alpha: 0.15),
                                borderRadius: BorderRadius.circular(11),
                              ),
                              child: const Icon(Icons.track_changes_rounded, color: Color(0xFF10B981), size: 20),
                            ),
                            const SizedBox(width: 14),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Text('Monthly Spending Budget', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14.5)),
                                  const SizedBox(height: 2),
                                  Text(
                                    sp.isOverallBudgetSet
                                        ? 'Global limit: ${CurrencyFormatter.formatPaise(sp.overallMonthlyBudgetPaise!, symbol: sp.currencySymbol)} / month'
                                        : 'Set a global spending limit to track targets',
                                    style: theme.textTheme.bodySmall?.copyWith(fontSize: 12),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            Switch(
                              value: sp.isOverallBudgetSet,
                              onChanged: (val) {
                                if (val) {
                                  _showOverallBudgetDialog(context);
                                } else {
                                  sp.setOverallMonthlyBudget(null);
                                }
                              },
                            ),
                          ],
                        ),
                        if (sp.isOverallBudgetSet) ...[
                          const SizedBox(height: 8),
                          Padding(
                            padding: const EdgeInsets.only(left: 52),
                            child: InkWell(
                              onTap: () => _showOverallBudgetDialog(context),
                              borderRadius: BorderRadius.circular(8),
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                                decoration: BoxDecoration(
                                  color: const Color(0xFF10B981).withValues(alpha: 0.15),
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(color: const Color(0xFF10B981).withValues(alpha: 0.4)),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      CurrencyFormatter.formatPaise(sp.overallMonthlyBudgetPaise!, symbol: sp.currencySymbol),
                                      style: const TextStyle(color: Color(0xFF10B981), fontWeight: FontWeight.bold, fontSize: 12),
                                    ),
                                    const SizedBox(width: 6),
                                    const Icon(Icons.edit, size: 12, color: Color(0xFF10B981)),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                const Divider(height: 1),
                SettingsTile(
                  icon: Icons.emoji_events_rounded,
                  iconColor: const Color(0xFFF59E0B),
                  title: 'Celebrations & Milestones',
                  subtitle: 'Month-end popups, achievement history & streaks',
                  trailing: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF59E0B).withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text('HUB', style: TextStyle(color: Color(0xFFF59E0B), fontSize: 10, fontWeight: FontWeight.bold)),
                        SizedBox(width: 4),
                        Icon(Icons.chevron_right, size: 14, color: Color(0xFFF59E0B)),
                      ],
                    ),
                  ),
                  onTap: () {
                    HapticFeedback.selectionClick();
                    Navigator.push(
                      context,
                      MaterialPageRoute(builder: (ctx) => const CelebrationsScreen()),
                    );
                  },
                ),
              ],
            ),
            const SizedBox(height: 18),

            SettingsSectionHeader(
              title: isAccountsEnabled ? 'Accounts & Quick Credits' : 'Accounts',
              icon: Icons.account_balance_wallet_outlined,
            ),
            SettingsCard(
              children: [
                SwitchListTile(
                  secondary: Container(
                    padding: const EdgeInsets.all(9),
                    decoration: BoxDecoration(
                      color: const Color(0xFF06B6D4).withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(11),
                    ),
                    child: const Icon(Icons.account_balance_wallet_outlined, color: Color(0xFF06B6D4), size: 20),
                  ),
                  title: const Text('Accounts Feature', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14.5)),
                  subtitle: const Text('Enable or disable accounts tab & live balances', style: TextStyle(fontSize: 12)),
                  value: isAccountsEnabled,
                  onChanged: (enabled) => sp.setAccountsSectionEnabled(enabled),
                ),
                if (isAccountsEnabled) ...[
                  const Divider(height: 1),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.all(9),
                              decoration: BoxDecoration(
                                color: const Color(0xFF6366F1).withValues(alpha: 0.15),
                                borderRadius: BorderRadius.circular(11),
                              ),
                              child: const Icon(Icons.display_settings_rounded, color: Color(0xFF6366F1), size: 20),
                            ),
                            const SizedBox(width: 12),
                            const Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text('Account Display Mode', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14.5)),
                                  SizedBox(height: 2),
                                  Text('Show either balance or spendings on account cards', style: TextStyle(fontSize: 12, color: Colors.grey)),
                                ],
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        SizedBox(
                          width: double.infinity,
                          child: SegmentedButton<String>(
                            showSelectedIcon: false,
                            segments: const [
                              ButtonSegment<String>(
                                value: 'balance',
                                icon: Icon(Icons.account_balance_wallet_outlined, size: 16),
                                label: Text('Show Balance', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.bold)),
                              ),
                              ButtonSegment<String>(
                                value: 'spendings',
                                icon: Icon(Icons.shopping_bag_outlined, size: 16),
                                label: Text('Show Spendings', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.bold)),
                              ),
                            ],
                            selected: {sp.accountDisplayMode},
                            onSelectionChanged: (newSelection) => sp.setAccountDisplayMode(newSelection.first),
                            style: SegmentedButton.styleFrom(
                              padding: const EdgeInsets.symmetric(horizontal: 6),
                              visualDensity: VisualDensity.compact,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const Divider(height: 1),
                  InkWell(
                    onTap: sp.isSalaryCreditEnabled ? () => _showSalaryCreditAmountDialog(context) : null,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.all(9),
                                decoration: BoxDecoration(
                                  color: const Color(0xFF10B981).withValues(alpha: 0.15),
                                  borderRadius: BorderRadius.circular(11),
                                ),
                                child: const Icon(Icons.payments_rounded, color: Color(0xFF10B981), size: 20),
                              ),
                              const SizedBox(width: 14),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    const Text('Salary Credited Button', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14.5)),
                                    const SizedBox(height: 2),
                                    Text(
                                      sp.isSalaryCreditEnabled
                                          ? (sp.isSalaryCreditAmountSet
                                              ? 'Quick 1-tap salary credit on Salary Account'
                                              : 'Tap to set salary amount')
                                          : 'Quick 1-tap credit button disabled',
                                      style: theme.textTheme.bodySmall?.copyWith(fontSize: 12),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 8),
                              Switch(
                                value: sp.isSalaryCreditEnabled,
                                onChanged: (val) {
                                  sp.setSalaryCreditEnabled(val);
                                  if (val && !sp.isSalaryCreditAmountSet) {
                                    _showSalaryCreditAmountDialog(context);
                                  }
                                },
                              ),
                            ],
                          ),
                          if (sp.isSalaryCreditEnabled && sp.isSalaryCreditAmountSet) ...[
                            const SizedBox(height: 8),
                            Padding(
                              padding: const EdgeInsets.only(left: 52),
                              child: InkWell(
                                onTap: () => _showSalaryCreditAmountDialog(context),
                                borderRadius: BorderRadius.circular(8),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFF10B981).withValues(alpha: 0.15),
                                    borderRadius: BorderRadius.circular(8),
                                    border: Border.all(color: const Color(0xFF10B981).withValues(alpha: 0.4)),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        CurrencyFormatter.formatPaise(sp.salaryCreditAmountPaise!, symbol: sp.currencySymbol),
                                        style: const TextStyle(color: Color(0xFF10B981), fontWeight: FontWeight.bold, fontSize: 12),
                                      ),
                                      const SizedBox(width: 6),
                                      const Icon(Icons.edit, size: 12, color: Color(0xFF10B981)),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                  const Divider(height: 1),
                  InkWell(
                    onTap: sp.isMonthlyExpenseEnabled ? () => _showMonthlyExpenseAmountDialog(context) : null,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.all(9),
                                decoration: BoxDecoration(
                                  color: const Color(0xFF6366F1).withValues(alpha: 0.15),
                                  borderRadius: BorderRadius.circular(11),
                                ),
                                child: const Icon(Icons.account_balance_wallet_rounded, color: Color(0xFF6366F1), size: 20),
                              ),
                              const SizedBox(width: 14),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    const Text('Monthly Expense Button (Add Expense)', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14.5)),
                                    const SizedBox(height: 2),
                                    Text(
                                      sp.isMonthlyExpenseEnabled
                                          ? (sp.isMonthlyExpenseAmountSet
                                              ? 'Amount: ${CurrencyFormatter.formatPaise(sp.monthlyExpenseAmountPaise!, symbol: sp.currencySymbol)} (tap to edit)'
                                              : 'Tap to set monthly expense budget')
                                          : 'Quick 1-tap transfer button on Expense Account',
                                      style: theme.textTheme.bodySmall?.copyWith(fontSize: 12),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 8),
                              Switch(
                                value: sp.isMonthlyExpenseEnabled,
                                onChanged: (val) {
                                  sp.setMonthlyExpenseEnabled(val);
                                  if (val && !sp.isMonthlyExpenseAmountSet) {
                                    _showMonthlyExpenseAmountDialog(context);
                                  }
                                },
                              ),
                            ],
                          ),
                          if (sp.isMonthlyExpenseEnabled && sp.isMonthlyExpenseAmountSet) ...[
                            const SizedBox(height: 8),
                            Padding(
                              padding: const EdgeInsets.only(left: 52),
                              child: InkWell(
                                onTap: () => _showMonthlyExpenseAmountDialog(context),
                                borderRadius: BorderRadius.circular(8),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFF6366F1).withValues(alpha: 0.15),
                                    borderRadius: BorderRadius.circular(8),
                                    border: Border.all(color: const Color(0xFF6366F1).withValues(alpha: 0.4)),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        CurrencyFormatter.formatPaise(sp.monthlyExpenseAmountPaise!, symbol: sp.currencySymbol),
                                        style: const TextStyle(color: Color(0xFF6366F1), fontWeight: FontWeight.bold, fontSize: 12),
                                      ),
                                      const SizedBox(width: 6),
                                      const Icon(Icons.edit, size: 12, color: Color(0xFF6366F1)),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ],
              ],
            ),
            if (isAccountsEnabled) ...[
              const SizedBox(height: 18),
              const SettingsSectionHeader(title: 'Account Balance Modes', icon: Icons.tune_rounded),
              const _BalanceCalculationSection(),
            ],
          ],
        ),
      ),
    );
  }
}

class _BalanceCalculationSection extends StatelessWidget {
  const _BalanceCalculationSection();

  @override
  Widget build(BuildContext context) {
    final accountProvider = context.watch<AccountProvider>();
    final accounts = accountProvider.accounts;

    if (accounts.isEmpty) {
      return const SettingsCard(
        children: [
          Padding(
            padding: EdgeInsets.all(16),
            child: Text(
              'No accounts found. Add an account to configure balance modes.',
              style: TextStyle(fontSize: 13, color: Colors.grey),
            ),
          ),
        ],
      );
    }

    return SettingsCard(
      children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 14, 16, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Choose how each account calculates its displayed balance.',
                style: TextStyle(fontSize: 12, color: Colors.grey, height: 1.4),
              ),
              SizedBox(height: 4),
              Text(
                '• Overall: Cumulative balance from all transactions\n'
                '• Monthly: Only transactions in the selected month',
                style: TextStyle(fontSize: 11, color: Colors.grey, height: 1.5),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        ...accounts.asMap().entries.map((entry) {
          final index = entry.key;
          final account = entry.value;
          final accColor = Color(account.colorValue);
          final isLast = index == accounts.length - 1;

          return Column(
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(7),
                      decoration: BoxDecoration(
                        color: accColor.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(9),
                      ),
                      child: Icon(account.iconData, color: accColor, size: 18),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        account.name,
                        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5),
                      ),
                    ),
                    const SizedBox(width: 8),
                    _BalanceModeChips(
                      currentMode: account.balanceMode,
                      onModeChanged: (mode) => accountProvider.setAccountBalanceMode(account.id!, mode),
                    ),
                  ],
                ),
              ),
              if (!isLast) const Divider(height: 1),
            ],
          );
        }),
      ],
    );
  }
}

class _BalanceModeChips extends StatelessWidget {
  final AccountBalanceMode currentMode;
  final ValueChanged<AccountBalanceMode> onModeChanged;

  const _BalanceModeChips({
    required this.currentMode,
    required this.onModeChanged,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isMonthly = currentMode == AccountBalanceMode.monthly;

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        GestureDetector(
          onTap: () {
            HapticFeedback.selectionClick();
            onModeChanged(isMonthly ? AccountBalanceMode.overall : AccountBalanceMode.monthly);
          },
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: isMonthly
                  ? theme.colorScheme.primary.withValues(alpha: 0.15)
                  : theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.4),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: isMonthly
                    ? theme.colorScheme.primary.withValues(alpha: 0.5)
                    : theme.dividerColor.withValues(alpha: 0.3),
              ),
            ),
            child: Text(
              isMonthly ? 'Monthly' : 'Overall',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.bold,
                color: isMonthly ? theme.colorScheme.primary : theme.textTheme.bodySmall?.color,
              ),
            ),
          ),
        ),
        const SizedBox(width: 4),
        Switch(
          value: isMonthly,
          activeThumbColor: theme.colorScheme.primary,
          onChanged: (val) {
            HapticFeedback.selectionClick();
            onModeChanged(val ? AccountBalanceMode.monthly : AccountBalanceMode.overall);
          },
        ),
      ],
    );
  }
}

/// Category 4: Categories & Display Ordering
class CategoriesSettingsScreen extends StatelessWidget {
  const CategoriesSettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Categories & Ordering')),
      body: SingleChildScrollView(
        physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 40),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SettingsSectionHeader(title: 'Manage Categories', icon: Icons.category_outlined),
            SettingsCard(
              children: [
                SettingsTile(
                  icon: Icons.shopping_bag_outlined,
                  iconColor: const Color(0xFFEF4444),
                  title: 'Expense Categories',
                  subtitle: 'Spending limits & expense categories',
                  trailing: const Icon(Icons.chevron_right_rounded, size: 20, color: Colors.grey),
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (ctx) => const CategoriesScreen(initialTabIndex: 0)),
                  ),
                ),
                const Divider(height: 1),
                SettingsTile(
                  icon: Icons.account_balance_wallet_outlined,
                  iconColor: const Color(0xFF10B981),
                  title: 'Income Categories',
                  subtitle: 'Salary, reimbursements & custom income categories',
                  trailing: const Icon(Icons.chevron_right_rounded, size: 20, color: Colors.grey),
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (ctx) => const CategoriesScreen(initialTabIndex: 1)),
                  ),
                ),
                const Divider(height: 1),
                SettingsTile(
                  icon: Icons.swap_vert_rounded,
                  iconColor: const Color(0xFF3B82F6),
                  title: 'Category Display Order',
                  subtitle: 'Drag & arrange categories in entry pickers',
                  trailing: const Icon(Icons.chevron_right_rounded, size: 20, color: Colors.grey),
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (ctx) => const CategoryOrderScreen()),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Category 5: Backup, Export, Import & Danger Zone
class DataBackupSettingsScreen extends StatefulWidget {
  const DataBackupSettingsScreen({super.key});

  @override
  State<DataBackupSettingsScreen> createState() => _DataBackupSettingsScreenState();
}

class _DataBackupSettingsScreenState extends State<DataBackupSettingsScreen> {
  bool _isExporting = false;
  bool _isImporting = false;

  Future<void> _showExportFormatDialog() async {
    final theme = Theme.of(context);
    final folderPath = context.read<SettingsProvider>().exportFolderPath;

    final availableYearsMap = await DatabaseHelper.instance.getAvailableExportYearsAndMonths();
    final availableYears = availableYearsMap.keys.toList()..sort((a, b) => b.compareTo(a));

    if (!mounted) return;

    const monthNames = [
      'January', 'February', 'March', 'April', 'May', 'June',
      'July', 'August', 'September', 'October', 'November', 'December'
    ];

    int? selectedYear = availableYears.isNotEmpty ? availableYears.first : null;
    int? selectedMonth;

    final result = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) {
          final availableMonthsForYear = selectedYear != null
              ? (availableYearsMap[selectedYear] ?? <int>[])
              : <int>[];

          String periodSummary = 'All Records (All Time)';
          if (selectedYear != null && selectedMonth != null) {
            periodSummary = '${monthNames[selectedMonth! - 1]} $selectedYear';
          } else if (selectedYear != null) {
            periodSummary = 'Full Year $selectedYear';
          }

          return Container(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(
                      child: Text(
                        'Export Financial Data',
                        style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold),
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close_rounded, size: 20),
                      onPressed: () => Navigator.pop(ctx),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  'Filter by available year & month, then choose export type and format.',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.textTheme.bodySmall?.color?.withValues(alpha: 0.7),
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: theme.dividerColor.withValues(alpha: 0.3)),
                        ),
                        child: DropdownButtonHideUnderline(
                          child: DropdownButton<int?>(
                            value: selectedYear,
                            isExpanded: true,
                            hint: const Text('All Years', style: TextStyle(fontWeight: FontWeight.bold)),
                            style: TextStyle(
                              color: theme.textTheme.bodyLarge?.color,
                              fontWeight: FontWeight.bold,
                              fontSize: 13,
                            ),
                            items: [
                              const DropdownMenuItem<int?>(value: null, child: Text('All Years')),
                              ...availableYears.map((y) => DropdownMenuItem<int?>(value: y, child: Text('Year $y'))),
                            ],
                            onChanged: (val) {
                              setModalState(() {
                                selectedYear = val;
                                selectedMonth = null;
                              });
                            },
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
                        decoration: BoxDecoration(
                          color: selectedYear == null
                              ? theme.disabledColor.withValues(alpha: 0.1)
                              : theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: theme.dividerColor.withValues(alpha: 0.3)),
                        ),
                        child: DropdownButtonHideUnderline(
                          child: DropdownButton<int?>(
                            value: selectedMonth,
                            isExpanded: true,
                            hint: const Text('All Months', style: TextStyle(fontWeight: FontWeight.bold)),
                            style: TextStyle(
                              color: theme.textTheme.bodyLarge?.color,
                              fontWeight: FontWeight.bold,
                              fontSize: 13,
                            ),
                            items: [
                              const DropdownMenuItem<int?>(value: null, child: Text('All Months')),
                              if (selectedYear != null)
                                ...availableMonthsForYear.map(
                                  (m) => DropdownMenuItem<int?>(value: m, child: Text(monthNames[m - 1])),
                                ),
                            ],
                            onChanged: selectedYear == null
                                ? null
                                : (val) => setModalState(() => selectedMonth = val),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 18),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.primary.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.filter_alt_outlined, size: 14, color: theme.colorScheme.primary),
                      const SizedBox(width: 6),
                      Text(
                        'Target Period: $periodSummary',
                        style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: theme.colorScheme.primary),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.35),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: theme.dividerColor.withValues(alpha: 0.25)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Row(
                        children: [
                          Icon(Icons.format_list_bulleted_rounded, size: 18, color: Color(0xFF6366F1)),
                          SizedBox(width: 8),
                          Text('Expense List', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14.5)),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Complete line-by-line itemized transactions (Date, Category, Note, Amount, Account)',
                        style: TextStyle(fontSize: 11.5, color: theme.textTheme.bodySmall?.color?.withValues(alpha: 0.7)),
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: FilledButton.tonalIcon(
                              style: FilledButton.styleFrom(
                                backgroundColor: const Color(0xFF10B981).withValues(alpha: 0.15),
                                foregroundColor: const Color(0xFF059669),
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                                padding: const EdgeInsets.symmetric(vertical: 9),
                              ),
                              icon: const Icon(Icons.table_chart_rounded, size: 18),
                              label: const Text('Excel (.xlsx)', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12.5)),
                              onPressed: () => Navigator.pop(ctx, {
                                'type': 'expense_list',
                                'format': 'excel',
                                'year': selectedYear,
                                'month': selectedMonth,
                              }),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: FilledButton.tonalIcon(
                              style: FilledButton.styleFrom(
                                backgroundColor: const Color(0xFFEF4444).withValues(alpha: 0.15),
                                foregroundColor: const Color(0xFFDC2626),
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                                padding: const EdgeInsets.symmetric(vertical: 9),
                              ),
                              icon: const Icon(Icons.picture_as_pdf_rounded, size: 18),
                              label: const Text('PDF (.pdf)', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12.5)),
                              onPressed: () => Navigator.pop(ctx, {
                                'type': 'expense_list',
                                'format': 'pdf',
                                'year': selectedYear,
                                'month': selectedMonth,
                              }),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.35),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: theme.dividerColor.withValues(alpha: 0.25)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Row(
                        children: [
                          Icon(Icons.analytics_rounded, size: 18, color: Color(0xFF3B82F6)),
                          SizedBox(width: 8),
                          Text('Expense Report', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14.5)),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Financial summary statement with category breakdown, account totals & percentages',
                        style: TextStyle(fontSize: 11.5, color: theme.textTheme.bodySmall?.color?.withValues(alpha: 0.7)),
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: FilledButton.tonalIcon(
                              style: FilledButton.styleFrom(
                                backgroundColor: const Color(0xFF10B981).withValues(alpha: 0.15),
                                foregroundColor: const Color(0xFF059669),
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                                padding: const EdgeInsets.symmetric(vertical: 9),
                              ),
                              icon: const Icon(Icons.table_chart_rounded, size: 18),
                              label: const Text('Excel (.xlsx)', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12.5)),
                              onPressed: () => Navigator.pop(ctx, {
                                'type': 'expense_report',
                                'format': 'excel',
                                'year': selectedYear,
                                'month': selectedMonth,
                              }),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: FilledButton.tonalIcon(
                              style: FilledButton.styleFrom(
                                backgroundColor: const Color(0xFFEF4444).withValues(alpha: 0.15),
                                foregroundColor: const Color(0xFFDC2626),
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                                padding: const EdgeInsets.symmetric(vertical: 9),
                              ),
                              icon: const Icon(Icons.picture_as_pdf_rounded, size: 18),
                              label: const Text('PDF (.pdf)', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12.5)),
                              onPressed: () => Navigator.pop(ctx, {
                                'type': 'expense_report',
                                'format': 'pdf',
                                'year': selectedYear,
                                'month': selectedMonth,
                              }),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
              ],
            ),
          );
        },
      ),
    );

    if (result == null) return;

    final type = result['type'] as String;
    final format = result['format'] as String;
    final targetYear = result['year'] as int?;
    final targetMonth = result['month'] as int?;
    final isReport = type == 'expense_report';

    setState(() => _isExporting = true);
    try {
      String? path;
      if (format == 'excel') {
        path = await ExportImportService.exportToExcel(
          customFolderPath: folderPath,
          targetYear: targetYear,
          targetMonth: targetMonth,
          isReport: isReport,
        );
      } else if (format == 'pdf') {
        path = await ExportImportService.exportToPdf(
          customFolderPath: folderPath,
          targetYear: targetYear,
          targetMonth: targetMonth,
          isReport: isReport,
        );
      }

      if (mounted) {
        ScaffoldMessenger.of(context).clearSnackBars();
        if (path != null) {
          final savedPath = path;
          try {
            await OpenFilex.open(savedPath);
          } catch (_) {}

          final fileName = savedPath.split(RegExp(r'[/\\]')).last;
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Row(
                children: [
                  const Icon(Icons.check_circle_rounded, color: Colors.white, size: 20),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text('Exported & opened: $fileName', style: const TextStyle(fontWeight: FontWeight.w600)),
                  ),
                ],
              ),
              action: SnackBarAction(
                label: 'Open Again',
                textColor: Colors.amberAccent,
                onPressed: () => OpenFilex.open(savedPath),
              ),
              duration: const Duration(seconds: 4),
              behavior: SnackBarBehavior.floating,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            ),
          );
        } else {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Export completed.'), duration: Duration(seconds: 4)),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).clearSnackBars();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Export failed: $e'), duration: const Duration(seconds: 4)),
        );
      }
    } finally {
      if (mounted) setState(() => _isExporting = false);
    }
  }

  Future<void> _handleExcelImport() async {
    final folderPath = context.read<SettingsProvider>().exportFolderPath;
    setState(() => _isImporting = true);
    try {
      final count = await ExportImportService.importExcelOrCsv(initialFolderPath: folderPath);
      if (count > 0 && mounted) {
        await context.read<ExpenseProvider>().refreshAll();
        if (mounted) await context.read<AccountProvider>().refreshAccounts();
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Successfully imported $count transactions!')),
          );
        }
      } else if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('No valid records found in file.')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Excel import failed: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isImporting = false);
    }
  }

  void _showEditExportPathDialog(BuildContext context) {
    final settingsProvider = context.read<SettingsProvider>();
    final controller = TextEditingController(text: settingsProvider.exportFolderPath);

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Row(
          children: [
            Icon(Icons.folder_open_outlined, size: 24),
            SizedBox(width: 10),
            Expanded(
              child: Text('Export Folder Path', style: TextStyle(fontWeight: FontWeight.bold)),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Files are saved inside device Downloads by default. You can edit the folder name or enter an absolute path.',
              style: TextStyle(fontSize: 13, height: 1.4),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: controller,
              decoration: InputDecoration(
                labelText: 'Export Storage Path',
                hintText: 'Download/expense-reports',
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                suffixIcon: IconButton(
                  icon: const Icon(Icons.folder_outlined),
                  tooltip: 'Browse Folder',
                  onPressed: () async {
                    try {
                      final selectedDir = await FilePicker.getDirectoryPath();
                      if (selectedDir != null && selectedDir.isNotEmpty) {
                        controller.text = selectedDir;
                      }
                    } catch (_) {}
                  },
                ),
              ),
            ),
            const SizedBox(height: 12),
            ActionChip(
              avatar: const Icon(Icons.restore, size: 16),
              label: const Text('Reset Default (Download/expense-reports)', style: TextStyle(fontSize: 12)),
              onPressed: () => controller.text = 'Download/expense-reports',
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            onPressed: () async {
              final newPath = controller.text.trim();
              final effectivePath = newPath.isEmpty ? 'Download/expense-reports' : newPath;
              await settingsProvider.setExportFolderPath(effectivePath);
              if (ctx.mounted) {
                Navigator.pop(ctx);
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text('Export storage folder set to: $effectivePath'),
                    duration: const Duration(seconds: 3),
                    behavior: SnackBarBehavior.floating,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                );
              }
            },
            child: const Text('Save Path'),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmClearAllData() async {
    final theme = Theme.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Clear All Data?'),
        content: const Text(
          'This action will permanently delete all expense transactions and custom categories. This cannot be undone.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: theme.colorScheme.error),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Clear Everything'),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      await DatabaseHelper.instance.clearAllData(keepSession: true);
      if (mounted) {
        await context.read<ExpenseProvider>().refreshAll();
        if (mounted) await context.read<AccountProvider>().refreshAccounts();
        if (mounted) await context.read<CategoryProvider>().loadCategories();
        if (mounted) await context.read<SettingsProvider>().reloadSettings();

        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('All expense data cleared.')),
          );
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final settingsProvider = context.watch<SettingsProvider>();

    return Scaffold(
      appBar: AppBar(title: const Text('Backup, Export & Data')),
      body: SingleChildScrollView(
        physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 40),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SettingsSectionHeader(title: 'Export & Import', icon: Icons.folder_shared_outlined),
            SettingsCard(
              children: [
                SettingsTile(
                  icon: Icons.upload_file_rounded,
                  iconColor: const Color(0xFF10B981),
                  title: 'Export Data',
                  subtitle: 'Generate itemized lists or reports in Excel / PDF',
                  trailing: _isExporting
                      ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.chevron_right_rounded, size: 20, color: Colors.grey),
                  onTap: _isExporting ? null : _showExportFormatDialog,
                ),
                const Divider(height: 1),
                SettingsTile(
                  icon: Icons.table_chart_outlined,
                  iconColor: const Color(0xFF3B82F6),
                  title: 'Import Data (Excel / CSV)',
                  subtitle: 'Restore or import historical sheets from phone',
                  trailing: _isImporting
                      ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.chevron_right_rounded, size: 20, color: Colors.grey),
                  onTap: _isImporting ? null : _handleExcelImport,
                ),
                const Divider(height: 1),
                SettingsTile(
                  icon: Icons.folder_open_outlined,
                  iconColor: const Color(0xFF0284C7),
                  title: 'Export Storage Folder',
                  subtitle: settingsProvider.exportFolderPath,
                  trailing: const Icon(Icons.edit_outlined, size: 18, color: Colors.grey),
                  onTap: () => _showEditExportPathDialog(context),
                ),
              ],
            ),
            const SizedBox(height: 18),

            const SettingsSectionHeader(title: 'Cloud Backup & Verification', icon: Icons.fact_check_outlined),
            SettingsCard(
              children: [
                SettingsTile(
                  icon: Icons.history_rounded,
                  iconColor: const Color(0xFF6366F1),
                  title: 'Cloud Verification & Migration',
                  subtitle: 'Scan historical SQLite records, reconcile & verify SHA-256 hashes',
                  trailing: const Icon(Icons.chevron_right_rounded, size: 20, color: Colors.grey),
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const SyncHealthScreen()),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 18),

            SettingsSectionHeader(
              title: 'Danger Zone',
              icon: Icons.warning_amber_rounded,
              color: theme.colorScheme.error,
            ),
            SettingsCard(
              borderColor: theme.colorScheme.error.withValues(alpha: 0.3),
              children: [
                SettingsTile(
                  icon: Icons.delete_forever_rounded,
                  iconColor: theme.colorScheme.error,
                  title: 'Clear All Data',
                  subtitle: 'Delete all transactions and reset local workspace',
                  isDestructive: true,
                  onTap: _confirmClearAllData,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Category 6: App Updates & About
class AboutUpdatesSettingsScreen extends StatelessWidget {
  const AboutUpdatesSettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Updates & About')),
      body: SingleChildScrollView(
        physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 40),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SettingsSectionHeader(title: 'App Updates', icon: Icons.system_update_rounded),
            SettingsCard(
              children: [
                SettingsTile(
                  icon: Icons.system_update_rounded,
                  iconColor: const Color(0xFF6366F1),
                  title: 'Update App',
                  subtitle: 'Check for latest APK release on GitHub',
                  trailing: const Icon(Icons.chevron_right_rounded, size: 20, color: Colors.grey),
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (ctx) => const UpdateAppScreen()),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 18),

            const SettingsSectionHeader(title: 'About Application', icon: Icons.info_outline_rounded),
            SettingsCard(
              children: [
                const SettingsTile(
                  icon: Icons.verified_user_outlined,
                  iconColor: Color(0xFF10B981),
                  title: 'Expense Tracker Pro',
                  subtitle: 'Version 1.0.0 • Offline-First + Zero-Data-Loss Cloud Sync',
                ),
                const Divider(height: 1),
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(
                    'All entries save locally first in SQLite with permanent UUID v7 IDs, optimistic versioning, and SHA-256 verification before acknowledging cloud persistence.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.textTheme.bodySmall?.color?.withValues(alpha: 0.75),
                      height: 1.45,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
