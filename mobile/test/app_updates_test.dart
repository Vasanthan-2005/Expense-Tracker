// Where the app mentions a new version. The updater itself is tested in packages/app_updater.
import 'dart:convert';
import 'dart:io';

import 'package:expense_tracker/screens/settings/settings_category_screens.dart';
import 'package:expense_tracker/services/app_updates.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _downloads = 'https://github.com/Vasanthan-2005/Expense-Tracker/releases/download';

/// Android as the updater sees it: an old version, and a newer one that was found before.
void _fakeAndroid(Directory folder) {
  const release = '$_downloads/v9.0.0/App-v9.0.0.apk';
  final state = jsonEncode({
    'lastChecked': DateTime.now().millisecondsSinceEpoch,
    'available': {
      'appName': 'App',
      'packageName': 'com.example.expensetracker.expense_tracker',
      'versionName': '9.0.0',
      'versionCode': 99999,
      'releaseTag': 'v9.0.0',
      'releaseNotes': '- Something new',
      'apkUrl': release,
      'apkSize': 1000,
      'sha256': 'a' * 64,
      'signerSha256': 'b' * 64,
      'releaseDate': '2027-01-01T00:00:00.000Z',
    },
  });
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
    const MethodChannel('com.myverse.app_updater'),
    (call) async => switch (call.method) {
      'installed' => {
        'packageName': 'com.example.expensetracker.expense_tracker',
        'versionName': '1.1.0',
        'versionCode': 10001,
      },
      'readState' => state,
      'updatesFolder' => folder.path,
      _ => null,
    },
  );
}

void main() {
  test('only Expense Tracker releases are ever downloaded', () {
    expect(appUpdater.config.downloadPrefix, '$_downloads/');
  });

  testWidgets('the settings show both versions, the notes and the update', (tester) async {
    final folder = Directory.systemTemp.createTempSync('expense_update');
    addTearDown(() => folder.deleteSync(recursive: true));
    _fakeAndroid(folder);
    await tester.runAsync(appUpdater.start);
    await tester.pumpWidget(const MaterialApp(home: AboutUpdatesSettingsScreen()));
    expect(find.text('1.1.0'), findsOneWidget);
    expect(find.text('9.0.0'), findsOneWidget);
    expect(find.textContaining('Version 1.1.0'), findsOneWidget);
    expect(find.text('Check for Updates'), findsOneWidget);
    expect(find.text('Update Now'), findsOneWidget);
    await tester.tap(find.text("What's New"));
    await tester.pumpAndSettle();
    expect(find.text('- Something new'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
