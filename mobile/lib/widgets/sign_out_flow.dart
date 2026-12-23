import 'package:flutter/material.dart';

import '../services/auth_service.dart';

enum _Choice { stay, retry, keepLocked }

/// Confirms, uploads what is waiting and signs out. If something could not be
/// uploaded the user decides; nothing is ever dropped silently.
/// Returns true once signed out.
Future<bool> signOutSafely(
  BuildContext context,
  Future<SignOutResult> Function({bool keepLocked}) signOut, {
  int pending = 0,
}) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Sign out?'),
      content: Text(
        '${pending > 0 ? '$pending change${pending == 1 ? '' : 's'} will be uploaded first. ' : ''}'
        'Your data is then removed from this phone. It stays in your account and comes back when you sign in.',
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Sign out')),
      ],
    ),
  );
  if (ok != true) return false;

  var keepLocked = false;
  while (true) {
    if (!context.mounted) return false;
    final navigator = Navigator.of(context, rootNavigator: true);
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => PopScope(
        canPop: false,
        child: AlertDialog(
          content: Row(
            children: [
              const SizedBox.square(dimension: 22, child: CircularProgressIndicator(strokeWidth: 2.4)),
              const SizedBox(width: 16),
              Expanded(child: Text(keepLocked ? 'Signing out…' : 'Uploading and checking your data…')),
            ],
          ),
        ),
      ),
    );
    SignOutResult result;
    try {
      result = await signOut(keepLocked: keepLocked);
    } catch (_) {
      result = (signedOut: false, unsynced: pending, message: 'Something went wrong; nothing was removed.');
    }
    navigator.pop();
    if (result.signedOut) return true;
    if (!context.mounted) return false;

    final choice = await showDialog<_Choice>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('Not everything is in the cloud'),
        content: Text(
          '${result.unsynced} record${result.unsynced == 1 ? '' : 's'} may be only on this phone. ${result.message}\n\n'
          'You can sign out and keep everything locked on this phone: nobody else sees it, and it comes back and '
          'uploads the next time you sign in here. Uninstalling the app before that would lose it.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, _Choice.stay), child: const Text('Stay signed in')),
          TextButton(onPressed: () => Navigator.pop(ctx, _Choice.keepLocked), child: const Text('Sign out, keep locked')),
          FilledButton(onPressed: () => Navigator.pop(ctx, _Choice.retry), child: const Text('Retry')),
        ],
      ),
    );
    if (choice == null || choice == _Choice.stay) return false;
    keepLocked = choice == _Choice.keepLocked;
  }
}
