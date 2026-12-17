import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/database/database_helper.dart';
import '../../models/app_settings.dart';
import '../../providers/settings_provider.dart';
import '../../services/auth_service.dart';

class AuthScreen extends StatefulWidget {
  const AuthScreen({super.key});

  @override
  State<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends State<AuthScreen> {
  final _nameController = TextEditingController();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final _confirmController = TextEditingController();

  bool _isCreateMode = true;
  bool _hasExistingData = false;
  Map<String, int> _existingStats = const {};
  bool _checkedMigration = false;
  bool _isSubmitting = false;
  bool _obscurePassword = true;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _checkLocalData();
  }

  @override
  void dispose() {
    _nameController.dispose();
    _emailController.dispose();
    _passwordController.dispose();
    _confirmController.dispose();
    super.dispose();
  }

  Future<void> _checkLocalData() async {
    try {
      final db = DatabaseHelper.instance;
      final hasData = await db.hasExistingLocalUserData();
      final stats = await db.getExistingLocalDataStats();
      if (!mounted) return;
      setState(() {
        _hasExistingData = hasData;
        _existingStats = stats;
        _isCreateMode = hasData;
        _checkedMigration = true;
      });
    } catch (_) {
      if (mounted) {
        setState(() => _checkedMigration = true);
      }
    }
  }

  Future<bool> _confirmDiscardLocalData(String message) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Different account'),
        content: Text(
          '$message\n\nErasing removes every expense, income, transfer and account stored '
          'on this device. Data already synced to the other account stays on the server.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Theme.of(ctx).colorScheme.error),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Erase & Continue'),
          ),
        ],
      ),
    );
    return confirmed == true;
  }

  Future<void> _submit({bool discardLocalData = false}) async {
    FocusScope.of(context).unfocus();
    setState(() {
      _errorMessage = null;
      _isSubmitting = true;
    });

    final settingsProvider = context.read<SettingsProvider>();
    final email = _emailController.text.trim();
    final password = _passwordController.text;

    if (_isCreateMode) {
      if (_confirmController.text.isNotEmpty && _confirmController.text != password) {
        setState(() {
          _errorMessage = 'Passwords do not match.';
          _isSubmitting = false;
        });
        return;
      }

      final result = await AuthService.instance.register(
        settingsProvider: settingsProvider,
        email: email,
        password: password,
        name: _nameController.text.trim(),
        discardLocalData: discardLocalData,
      );

      if (!mounted) return;
      if (result.requiresLocalDataReset) {
        setState(() => _isSubmitting = false);
        if (await _confirmDiscardLocalData(result.message ?? '') && mounted) {
          await _submit(discardLocalData: true);
        }
        return;
      }
      if (!result.success) {
        setState(() {
          _errorMessage = result.message ?? 'Could not create account.';
          _isSubmitting = false;
        });
        return;
      }

      setState(() => _isSubmitting = false);
      if (result.message != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(result.message!)),
        );
      }
    } else {
      final result = await AuthService.instance.login(
        settingsProvider: settingsProvider,
        email: email,
        password: password,
        discardLocalData: discardLocalData,
      );

      if (!mounted) return;
      if (result.requiresLocalDataReset) {
        setState(() => _isSubmitting = false);
        if (await _confirmDiscardLocalData(result.message ?? '') && mounted) {
          await _submit(discardLocalData: true);
        }
        return;
      }
      if (!result.success) {
        setState(() {
          _errorMessage = result.message ?? 'Sign in failed.';
          _isSubmitting = false;
        });
        return;
      }
      setState(() => _isSubmitting = false);
    }
  }

  Future<void> _showMasterResetDialog() async {
    final masterIdCtrl = TextEditingController();
    final masterPassCtrl = TextEditingController();
    final currentEmailCtrl = TextEditingController(text: _emailController.text.trim());
    final newEmailCtrl = TextEditingController();
    final newPassCtrl = TextEditingController();
    String? dialogError;
    bool resetting = false;

    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          return AlertDialog(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
            title: const Row(
              children: [
                Icon(Icons.lock_reset_rounded, color: Color(0xFF6366F1)),
                SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Reset ID & Password',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18),
                  ),
                ),
              ],
            ),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Verify using Master Admin ID & Password to reset your account email or password without losing any expense data.',
                    style: TextStyle(fontSize: 12.5, height: 1.4),
                  ),
                  const SizedBox(height: 14),
                  if (dialogError != null) ...[
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: Colors.red.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        dialogError!,
                        style: const TextStyle(color: Colors.red, fontSize: 12.5, fontWeight: FontWeight.w600),
                      ),
                    ),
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
                    keyboardType: TextInputType.emailAddress,
                    decoration: InputDecoration(
                      labelText: 'Current Account Email',
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: newEmailCtrl,
                    keyboardType: TextInputType.emailAddress,
                    decoration: InputDecoration(
                      labelText: 'New Email (Optional)',
                      hintText: 'Leave blank to keep existing email',
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: newPassCtrl,
                    obscureText: true,
                    decoration: InputDecoration(
                      labelText: 'New Password (min 6 chars)',
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: resetting ? null : () => Navigator.pop(ctx),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: resetting
                    ? null
                    : () async {
                        setDialogState(() {
                          resetting = true;
                          dialogError = null;
                        });
                        final res = await AuthService.instance.resetWithMaster(
                          settingsProvider: context.read<SettingsProvider>(),
                          masterId: masterIdCtrl.text,
                          masterPassword: masterPassCtrl.text,
                          currentEmail: currentEmailCtrl.text,
                          newEmail: newEmailCtrl.text,
                          newPassword: newPassCtrl.text,
                        );
                        if (!ctx.mounted) return;
                        if (res.success) {
                          Navigator.pop(ctx);
                          if (mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text(res.message ?? 'Credentials updated.')),
                            );
                          }
                        } else {
                          setDialogState(() {
                            resetting = false;
                            dialogError = res.message ?? 'Reset failed.';
                          });
                        }
                      },
                child: Text(resetting ? 'Resetting...' : 'Reset & Sign In'),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _showBackendUrlDialog() async {
    final settingsProvider = context.read<SettingsProvider>();
    final ctrl = TextEditingController(text: settingsProvider.backendUrl);
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        title: const Text('Backend Server URL', style: TextStyle(fontWeight: FontWeight.bold)),
        content: TextField(
          controller: ctrl,
          keyboardType: TextInputType.url,
          decoration: InputDecoration(
            labelText: 'Server URL',
            hintText: AppSettings.defaultBackendUrl,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            onPressed: () async {
              final error = await settingsProvider.setBackendUrl(ctrl.text);
              if (!ctx.mounted) return;
              if (error != null) {
                ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(content: Text(error)));
                return;
              }
              Navigator.pop(ctx);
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
    final settingsProvider = context.watch<SettingsProvider>();
    final expCount = _existingStats['expenses'] ?? 0;
    final incCount = _existingStats['incomes'] ?? 0;

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.primary.withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(16),
                        ),
                        child: Icon(
                          Icons.account_balance_wallet_rounded,
                          color: theme.colorScheme.primary,
                          size: 28,
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Expense Tracker',
                              style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.bold),
                            ),
                            Text(
                              'Offline-First Cloud Sync Account',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.textTheme.bodySmall?.color?.withValues(alpha: 0.75),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 20),

                  if (_checkedMigration && _hasExistingData)
                    Container(
                      margin: const EdgeInsets.only(bottom: 16),
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: const Color(0xFF10B981).withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: const Color(0xFF10B981).withValues(alpha: 0.4)),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Icon(Icons.cloud_upload_rounded, color: Color(0xFF10B981), size: 22),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              'Existing local data detected ($expCount expenses, $incCount incomes). Create an email & password to map and sync all your existing history to your personal account.',
                              style: const TextStyle(fontSize: 12.5, height: 1.4, fontWeight: FontWeight.w500),
                            ),
                          ),
                        ],
                      ),
                    ),

                  Card(
                    elevation: 0,
                    color: theme.cardColor,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(20),
                      side: BorderSide(color: theme.dividerColor.withValues(alpha: 0.25)),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          SegmentedButton<bool>(
                            showSelectedIcon: false,
                            segments: const [
                              ButtonSegment<bool>(
                                value: true,
                                label: Text('Create Account', style: TextStyle(fontWeight: FontWeight.bold)),
                              ),
                              ButtonSegment<bool>(
                                value: false,
                                label: Text('Sign In', style: TextStyle(fontWeight: FontWeight.bold)),
                              ),
                            ],
                            selected: {_isCreateMode},
                            onSelectionChanged: (val) {
                              setState(() {
                                _isCreateMode = val.first;
                                _errorMessage = null;
                              });
                            },
                          ),
                          const SizedBox(height: 18),

                          if (_errorMessage != null) ...[
                            Container(
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: theme.colorScheme.error.withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: Text(
                                _errorMessage!,
                                style: TextStyle(
                                  color: theme.colorScheme.error,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            const SizedBox(height: 14),
                          ],

                          if (_isCreateMode) ...[
                            TextField(
                              controller: _nameController,
                              textCapitalization: TextCapitalization.words,
                              decoration: InputDecoration(
                                labelText: 'Your Name (Optional)',
                                prefixIcon: const Icon(Icons.person_outline_rounded),
                                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                              ),
                            ),
                            const SizedBox(height: 12),
                          ],

                          TextField(
                            controller: _emailController,
                            keyboardType: TextInputType.emailAddress,
                            decoration: InputDecoration(
                              labelText: 'Email Address',
                              prefixIcon: const Icon(Icons.email_outlined),
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                            ),
                          ),
                          const SizedBox(height: 12),

                          TextField(
                            controller: _passwordController,
                            obscureText: _obscurePassword,
                            decoration: InputDecoration(
                              labelText: _isCreateMode ? 'Create Password (min 6 chars)' : 'Password',
                              prefixIcon: const Icon(Icons.lock_outline_rounded),
                              suffixIcon: IconButton(
                                icon: Icon(_obscurePassword ? Icons.visibility_outlined : Icons.visibility_off_outlined),
                                onPressed: () => setState(() => _obscurePassword = !_obscurePassword),
                              ),
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                            ),
                          ),

                          if (_isCreateMode) ...[
                            const SizedBox(height: 12),
                            TextField(
                              controller: _confirmController,
                              obscureText: _obscurePassword,
                              decoration: InputDecoration(
                                labelText: 'Confirm Password',
                                prefixIcon: const Icon(Icons.lock_outline_rounded),
                                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                              ),
                            ),
                          ],

                          const SizedBox(height: 18),
                          FilledButton(
                            onPressed: _isSubmitting ? null : _submit,
                            style: FilledButton.styleFrom(
                              padding: const EdgeInsets.symmetric(vertical: 14),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                            ),
                            child: _isSubmitting
                                ? const SizedBox(
                                    width: 20,
                                    height: 20,
                                    child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                                  )
                                : Text(
                                    _isCreateMode
                                        ? (_hasExistingData ? 'Create Account & Sync Data' : 'Create Account & Continue')
                                        : 'Sign In',
                                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                                  ),
                          ),
                          const SizedBox(height: 10),

                          TextButton.icon(
                            onPressed: _showMasterResetDialog,
                            icon: const Icon(Icons.key_rounded, size: 17),
                            label: const Text('Forgot Password / Reset ID & Password'),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),

                  Center(
                    child: InkWell(
                      onTap: _showBackendUrlDialog,
                      borderRadius: BorderRadius.circular(10),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        child: Wrap(
                          crossAxisAlignment: WrapCrossAlignment.center,
                          spacing: 6,
                          children: [
                            const Icon(Icons.dns_outlined, size: 15, color: Colors.grey),
                            Text(
                              'Server: ${settingsProvider.backendUrl}',
                              style: theme.textTheme.bodySmall?.copyWith(color: Colors.grey),
                            ),
                            Icon(Icons.edit_outlined, size: 14, color: theme.colorScheme.primary),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
