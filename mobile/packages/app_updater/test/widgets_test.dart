import 'dart:io';

import 'package:app_updater/app_updater.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_github.dart';

/// Shows a state directly: what leads to it is covered in app_updater_test.dart.
class _Shown extends AppUpdater {
  _Shown({this.release, this.now = UpdatePhase.idle, this.trouble, this.received = 0, super.busyReason})
    : super(
        const UpdaterConfig(appName: 'App', owner: 'me', repository: 'app'),
        platform: FakePlatform(Directory.systemTemp),
      );

  final ReleaseInfo? release;
  UpdatePhase now;
  final UpdateProblem? trouble;
  final int received;
  final called = <String>[];
  bool banner = true;

  @override
  InstalledApp? get installed => (packageName: packageName, versionName: '1.0.0', versionCode: 1);
  @override
  ReleaseInfo? get available => release;
  @override
  UpdatePhase get phase => now;
  @override
  UpdateProblem? get problem => trouble;
  @override
  int get receivedBytes => received;
  @override
  double get progress => received / release!.apkSize;
  @override
  bool get showsBanner => banner && release != null;
  @override
  Future<void> check() async => called.add('check');
  @override
  Future<void> update() async => called.add('update');
  @override
  void cancelDownload() => called.add('cancel');
  void become(UpdatePhase phase) {
    now = phase;
    notifyListeners();
  }

  @override
  Future<void> openInstallSettings() async => called.add('settings');
  @override
  Future<void> later() async {
    called.add('later');
    banner = false;
    notifyListeners();
  }
}

final _release = ReleaseInfo(
  appName: 'App',
  packageName: packageName,
  versionName: '1.1.0',
  versionCode: 10001,
  releaseTag: 'v1.1.0',
  releaseNotes: '- Faster start\n- Fixed a crash',
  apkUrl: 'https://github.com/me/app/releases/download/v1.1.0/a.apk',
  apkSize: 40 * 1024 * 1024,
  sha256: 'a' * 64,
  signerSha256: 'b' * 64,
  releaseDate: DateTime.utc(2026, 12, 29),
);

void main() {
  Future<void> show(WidgetTester tester, Widget child, {double textScale = 1}) async {
    tester.view
      ..physicalSize = const Size(360, 740)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, app) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
          child: app!,
        ),
        home: Scaffold(body: SingleChildScrollView(child: child)),
      ),
    );
  }

  testWidgets('the settings show both versions and offer a check', (tester) async {
    final updater = _Shown();
    await show(tester, UpdatePanel(updater));
    expect(find.text('Installed version'), findsOneWidget);
    expect(find.text('1.0.0'), findsOneWidget);
    expect(find.text('Not checked yet'), findsOneWidget);
    expect(find.text('Never'), findsOneWidget);
    expect(find.text('Update Now'), findsNothing);
    await tester.tap(find.text('Check for Updates'));
    expect(updater.called, ['check']);
  });

  testWidgets('the settings offer a newer version', (tester) async {
    final updater = _Shown(release: _release);
    await show(tester, UpdatePanel(updater));
    expect(find.text('1.1.0'), findsOneWidget);
    await tester.tap(find.text('Update Now'));
    expect(updater.called, ['update']);
  });

  testWidgets('the banner opens a dialog with the notes, Later and Update Now', (tester) async {
    final updater = _Shown(release: _release);
    await show(tester, UpdateBanner(updater));
    await tester.tap(find.text('Update'));
    await tester.pumpAndSettle();
    expect(find.text('New Update Available'), findsOneWidget);
    expect(find.text('Latest version'), findsOneWidget);
    expect(find.text('Current version'), findsOneWidget);
    expect(find.textContaining('Fixed a crash'), findsOneWidget);
    await tester.tap(find.text('Update Now'));
    expect(updater.called, ['update']);
    await tester.tap(find.text('Later'));
    await tester.pumpAndSettle();
    expect(updater.called, ['update', 'later']);
    expect(find.text('New Update Available'), findsNothing);
    expect(find.byType(InkWell), findsNothing, reason: 'the banner is gone');
  });

  testWidgets('no banner without an update', (tester) async {
    await show(tester, UpdateBanner(_Shown()));
    expect(tester.getSize(find.byType(UpdateBanner)).height, 0);
  });

  testWidgets('a download shows its progress and can be cancelled', (tester) async {
    final updater = _Shown(release: _release, now: UpdatePhase.downloading, received: 10 * 1024 * 1024);
    await show(tester, UpdatePanel(updater));
    expect(find.text('Downloading 25% · 10.0 MB of 40.0 MB'), findsOneWidget);
    expect(tester.widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator)).value, 0.25);
    await tester.tap(find.text('Cancel'));
    expect(updater.called, ['cancel']);
  });

  testWidgets('explains the permission and opens the settings', (tester) async {
    final updater = _Shown(release: _release, now: UpdatePhase.needsPermission);
    await show(tester, UpdatePanel(updater));
    expect(find.textContaining('Allow from this source'), findsOneWidget);
    await tester.tap(find.text('Open Settings'));
    expect(updater.called, ['settings']);
  });

  testWidgets('at the end of a page the button stays on the screen when a message appears', (tester) async {
    final updater = _Shown(release: _release);
    await show(
      tester,
      Column(children: [const SizedBox(height: 1000), UpdatePanel(updater), const SizedBox(height: 40)]),
    );
    // Scrolled just far enough to press the button.
    final page = tester.state<ScrollableState>(find.byType(Scrollable)).position;
    page.jumpTo(page.maxScrollExtent - 40);
    await tester.pump();
    expect(find.text('Update Now').hitTestable(), findsOneWidget);
    updater.become(UpdatePhase.needsPermission);
    await tester.pumpAndSettle();
    expect(find.text('Open Settings').hitTestable(), findsOneWidget);
  });

  testWidgets('says why it does not install right now', (tester) async {
    await show(tester, UpdatePanel(_Shown(release: _release, busyReason: () => 'Finish your workout first.')));
    expect(find.text('Finish your workout first.'), findsOneWidget);
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed, isNull);
  });

  for (final phase in UpdatePhase.values) {
    testWidgets('fits a small phone with large text: ${phase.name}', (tester) async {
      final updater = _Shown(release: _release, now: phase, trouble: UpdateProblem.signature);
      await show(tester, Column(children: [UpdateBanner(updater), UpdatePanel(updater)]), textScale: 2);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Update').first);
      await tester.pump(const Duration(milliseconds: 400));
      expect(tester.takeException(), isNull);
      expect(find.byType(AlertDialog), findsOneWidget);
    });
  }
}
