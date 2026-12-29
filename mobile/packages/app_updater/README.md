# app_updater

Finds, downloads and installs updates of an Android app from its own GitHub Releases.

The same folder is in IronLog, Expense Tracker and Task Manager. It has no app-specific code:
change it in one repository, run its tests, then copy the whole folder to the other two.

```dart
final updater = AppUpdater(
  const UpdaterConfig(appName: 'IRONLOG', owner: 'Vasanthan-2005', repository: 'IronLog'),
);
updater.start();        // after the first frame
UpdateBanner(updater)   // one line on the home screen, only while there is an update
UpdatePanel(updater)    // the "App Updates" part of the settings
```

- **Checks** 6 seconds after the start and when the app comes back, at most every 12 hours. A check
  that fails is repeated after an hour at the earliest and never disturbs the user.
- **Newer** means a higher `versionCode`. The version name is only shown.
- **Downloads** only files below `github.com/<owner>/<repository>/releases/download/`, and continues
  an interrupted download.
- **Before installing** it compares the SHA-256, the package name, the version code and the signing
  key. Android then asks the user, and checks the signing key again.
- **Debug builds** do not check by themselves. They are signed with another key.

`bin/release.dart` works out the next version and writes `update.json` in the release workflow.

Tests: `flutter test packages/app_updater/test`, from the app's folder.
