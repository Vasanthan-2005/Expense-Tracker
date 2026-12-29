import 'package:app_updater/app_updater.dart';

/// Updates come from this app's own GitHub Releases, which .github/workflows/release.yml publishes.
final appUpdater = AppUpdater(
  const UpdaterConfig(appName: 'Expense Tracker', owner: 'Vasanthan-2005', repository: 'Expense-Tracker'),
);
