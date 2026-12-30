import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:app_updater/app_updater.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_github.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;

  late FakeGitHub github;
  late FakePlatform platform;
  late DateTime now;
  String? busy;
  final open = <AppUpdater>[];

  AppUpdater create({bool checksByItself = true}) {
    final updater = AppUpdater(
      github.config,
      platform: platform,
      checksByItself: checksByItself,
      busyReason: () => busy,
      now: () => now,
    );
    open.add(updater);
    return updater;
  }

  Future<AppUpdater> started({bool checksByItself = true}) async {
    final updater = create(checksByItself: checksByItself);
    await updater.start(delay: const Duration(days: 1));
    return updater;
  }

  Future<AppUpdater> checked() async {
    final updater = await started();
    await updater.check();
    expect(updater.available?.versionCode, 10001);
    return updater;
  }

  setUp(() async {
    github = await FakeGitHub.start();
    platform = FakePlatform(Directory.systemTemp.createTempSync('app_updater_test'));
    now = DateTime(2026, 12, 29, 12);
    busy = null;
  });
  tearDown(() async {
    for (final updater in open) {
      updater.dispose();
    }
    open.clear();
    await github.stop();
    platform.folder.deleteSync(recursive: true);
  });

  group('checking', () {
    test('finds a release with a higher version code', () async {
      final updater = await checked();
      expect(updater.available!.versionName, '1.1.0');
      expect(updater.available!.releaseNotes, contains('Faster start'));
      expect(updater.lastChecked, now);
      expect(updater.problem, isNull);
      expect(updater.showsBanner, isTrue);
      expect(github.count('.apk'), 0, reason: 'a check downloads nothing');
    });

    test('compares the code, not the name', () async {
      platform.app = (packageName: packageName, versionName: '1.0.0', versionCode: 10001);
      final updater = await started();
      await updater.check();
      expect(updater.available, isNull);
      expect(updater.problem, isNull);
      expect(updater.lastChecked, now);
    });

    test('a repository without releases is up to date', () async {
      github.released = false;
      final updater = await started();
      await updater.check();
      expect(updater.available, isNull);
      expect(updater.problem, isNull);
      expect(updater.lastChecked, now);
    });

    test('works while the API is rate limited, through the file itself', () async {
      github.apiStatus = 403;
      final updater = await started();
      await updater.check();
      expect(updater.available?.versionCode, 10001);
      expect(github.requests.last, '/me/app/releases/latest/download/update.json');
    });

    final failures = <String, (void Function(), UpdateProblem)>{
      'rate limited everywhere': (() => github.apiStatus = github.metadataStatus = 429, UpdateProblem.rateLimited),
      'server error': (() => github.apiStatus = 503, UpdateProblem.server),
      'server error for the metadata': (() => github.metadataStatus = 500, UpdateProblem.server),
      'no metadata file': (() => github.hasMetadata = false, UpdateProblem.badMetadata),
      'metadata is not JSON': (() => github.rawMetadata = '<html>', UpdateProblem.badMetadata),
      'metadata is a list': (() => github.rawMetadata = '[]', UpdateProblem.badMetadata),
      'metadata without a code': (() => github.changes = {'versionCode': null}, UpdateProblem.badMetadata),
      'code is text': (() => github.changes = {'versionCode': '10001'}, UpdateProblem.badMetadata),
      'short checksum': (() => github.changes = {'sha256': 'abc'}, UpdateProblem.badMetadata),
      'metadata of another app': (() => github.changes = {'packageName': 'com.other'}, UpdateProblem.badMetadata),
      'APK of another repository': (
        () => github.changes = {'apkUrl': '${github.base}/me/other/releases/download/v1.1.0/a.apk'},
        UpdateProblem.badMetadata,
      ),
      'APK on another site': (
        () => github.changes = {'apkUrl': 'https://example.com/me/app/releases/download/v1/a.apk'},
        UpdateProblem.badMetadata,
      ),
      'no APK': (() => github.hasApk = false, UpdateProblem.missingApk),
    };
    failures.forEach((name, failure) {
      test('$name: tells the user, not the automatic check', () async {
        failure.$1();
        final updater = await started();
        await updater.checkIfDue();
        expect(github.requests, isNotEmpty);
        expect(updater.problem, isNull);
        expect(updater.phase, UpdatePhase.idle);
        await updater.check();
        expect(updater.problem, failure.$2);
        expect(updater.available, isNull);
        expect(updater.lastChecked, isNull);
        expect(updater.phase, UpdatePhase.idle);
      });
    });

    test('offline: tells the user, and keeps an update that was found before', () async {
      final updater = await checked();
      await github.stop();
      await updater.check();
      expect(updater.problem, UpdateProblem.offline);
      expect(updater.available?.versionCode, 10001);
    });
  });

  group('automatic checks', () {
    test('at most once per interval, also after a restart', () async {
      final updater = await started();
      await updater.checkIfDue();
      expect(github.count('/repos/'), 1);
      now = now.add(const Duration(hours: 11));
      await updater.checkIfDue();
      await (await started()).checkIfDue();
      expect(github.count('/repos/'), 1);
      now = now.add(const Duration(hours: 2));
      await updater.checkIfDue();
      expect(github.count('/repos/'), 2);
    });

    test('a failed one is repeated after an hour', () async {
      github.apiStatus = 500;
      final updater = await started();
      await updater.checkIfDue();
      now = now.add(const Duration(minutes: 30));
      await updater.checkIfDue();
      expect(github.count('/repos/'), 1);
      now = now.add(const Duration(minutes: 31));
      await updater.checkIfDue();
      expect(github.count('/repos/'), 2);
    });

    test('a clock that was set back does not stop them', () async {
      final updater = await started();
      await updater.checkIfDue();
      now = now.subtract(const Duration(days: 400));
      await updater.checkIfDue();
      expect(github.count('/repos/'), 2);
    });

    test('when the app comes back', () async {
      final updater = await started();
      updater.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await _until(() => updater.available != null);
    });

    test('never in a debug build', () async {
      final updater = await started(checksByItself: false);
      await updater.checkIfDue();
      expect(github.requests, isEmpty);
      await updater.check();
      expect(updater.available, isNotNull);
    });
  });

  group('remembering', () {
    test('the update is known right after a restart, without a request', () async {
      await checked();
      final requests = github.requests.length;
      final again = await started();
      expect(again.available?.versionCode, 10001);
      expect(again.lastChecked, now);
      expect(github.requests.length, requests);
    });

    test('it is gone once it is installed', () async {
      await checked();
      platform.app = (packageName: packageName, versionName: '1.1.0', versionCode: 10001);
      expect((await started()).available, isNull);
    });

    test('damaged state is ignored', () async {
      platform.state = '{"available": 7, "lastChecked": "x"';
      final updater = await started();
      expect(updater.available, isNull);
      await updater.check();
      expect(updater.available, isNotNull);
    });

    test('Later hides the banner for a day, but not for a newer version', () async {
      final updater = await checked();
      await updater.later();
      expect(updater.showsBanner, isFalse);
      expect((await started()).showsBanner, isFalse);
      expect(updater.available, isNotNull);
      now = now.add(const Duration(hours: 25));
      expect(updater.showsBanner, isTrue);
      await updater.later();
      github.changes = {'versionCode': 10002, 'versionName': '1.1.1'};
      await updater.check();
      expect(updater.showsBanner, isTrue);
    });

    test('the banner waits while the user is busy', () async {
      final updater = await checked();
      busy = 'Finish your workout first.';
      expect(updater.showsBanner, isFalse);
      await updater.update();
      expect(github.count('.apk'), 0);
      expect(platform.installs, isEmpty);
    });
  });

  group('downloading and installing', () {
    test('downloads with progress, checks the file and opens the installer', () async {
      final updater = await checked();
      final seen = <double>[];
      final phases = <UpdatePhase>[];
      updater.addListener(() {
        if (phases.isEmpty || phases.last != updater.phase) phases.add(updater.phase);
        if (updater.phase == UpdatePhase.downloading) seen.add(updater.progress);
      });
      await updater.update();
      expect(phases, [
        UpdatePhase.verifying,
        UpdatePhase.downloading,
        UpdatePhase.verifying,
        UpdatePhase.ready,
        UpdatePhase.installing,
      ]);
      expect(seen.first, 0);
      expect(seen.last, 1);
      expect(seen, orderedEquals([...seen]..sort()));
      expect(platform.installs.single, endsWith('/10001.apk'));
      expect(await File(platform.installs.single).readAsBytes(), github.apk);
    });

    test('a cancelled installation can be repeated without a new download', () async {
      final updater = await checked();
      await updater.update();
      platform.listener!(UpdateProblem.cancelled);
      expect(updater.phase, UpdatePhase.ready);
      expect(updater.problem, UpdateProblem.cancelled);
      await updater.update();
      expect(platform.installs, hasLength(2));
      expect(github.count('.apk'), 1);
    });

    test('a file from before a restart is used again', () async {
      await (await checked()).update();
      final again = await started();
      await again.update();
      expect(platform.installs, hasLength(2));
      expect(github.count('.apk'), 1);
    });

    test('asks for the permission first, and goes on when it is given', () async {
      platform.allowed = false;
      final updater = await checked();
      await updater.update();
      expect(updater.phase, UpdatePhase.needsPermission);
      expect(platform.installs, isEmpty);
      await updater.openInstallSettings();
      expect(platform.settingsOpened, 1);
      updater.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await pumpEventQueue();
      expect(updater.phase, UpdatePhase.needsPermission);
      platform.allowed = true;
      updater.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await _until(() => platform.installs.isNotEmpty);
      expect(github.count('.apk'), 1);
    });

    test('a workout that starts during the download is not interrupted', () async {
      final updater = await checked();
      updater.addListener(() {
        if (updater.phase == UpdatePhase.downloading) busy = 'Finish your workout first.';
      });
      await updater.update();
      expect(updater.phase, UpdatePhase.ready);
      expect(platform.installs, isEmpty);
      busy = null;
      await updater.update();
      expect(platform.installs, hasLength(1));
      expect(github.count('.apk'), 1);
    });

    test('an interrupted download continues where it stopped', () async {
      final updater = await checked();
      github.cutAfter = 120000;
      await updater.update();
      expect(updater.problem, UpdateProblem.interrupted);
      expect(updater.phase, UpdatePhase.idle);
      expect(platform.installs, isEmpty);
      final kept = File('${platform.folder.path}/10001.apk.part').lengthSync();
      expect(kept, greaterThan(0));
      await updater.update();
      expect(github.ranges, [null, 'bytes=$kept-']);
      expect(updater.problem, isNull);
      expect(await File(platform.installs.single).readAsBytes(), github.apk);
    });

    test('cancelling is not an error', () async {
      github.apk = Uint8List(20 * 1024 * 1024);
      final updater = await checked();
      updater.addListener(() {
        if (updater.phase == UpdatePhase.downloading && updater.receivedBytes > 0) updater.cancelDownload();
      });
      await updater.update();
      expect(updater.phase, UpdatePhase.idle);
      expect(updater.problem, isNull);
      expect(platform.installs, isEmpty);
    });

    test('cancelling just as the download ends does not open the installer', () async {
      final updater = await checked();
      void cancelAtTheEnd() {
        if (updater.phase == UpdatePhase.downloading && updater.progress == 1) updater.cancelDownload();
      }

      updater.addListener(cancelAtTheEnd);
      await updater.update();
      expect(updater.phase, UpdatePhase.idle);
      expect(updater.problem, isNull);
      expect(platform.installs, isEmpty);
      updater.removeListener(cancelAtTheEnd);
      await updater.update();
      expect(platform.installs, hasLength(1));
      expect(github.count('.apk'), 1, reason: 'the complete file is used');
    });

    test('offline while downloading', () async {
      final updater = await checked();
      await github.stop();
      await updater.update();
      expect(updater.problem, UpdateProblem.interrupted);
      expect(updater.available, isNotNull);
    });

    test('the APK is gone from the release', () async {
      final updater = await checked();
      github.apkStatus = 404;
      await updater.update();
      expect(updater.problem, UpdateProblem.missingApk);
    });

    test('a file with another checksum is deleted', () async {
      github.changes = {'sha256': '0' * 64};
      final updater = await checked();
      await updater.update();
      expect(updater.problem, UpdateProblem.checksum);
      expect(platform.files, isEmpty);
      expect(platform.installs, isEmpty);
    });

    test('a file that is larger than announced is deleted', () async {
      final updater = await checked();
      github.apk = Uint8List(400000);
      await updater.update();
      expect(updater.problem, UpdateProblem.checksum);
      expect(platform.files, isEmpty);
    });

    final wrong = <String, (ApkContents?, UpdateProblem)>{
      'not an APK': (null, UpdateProblem.checksum),
      'another app': ((packageName: 'com.other', versionCode: 10001, sameSigner: true), UpdateProblem.wrongApp),
      'another version': ((packageName: packageName, versionCode: 5, sameSigner: true), UpdateProblem.wrongApp),
      'another key': ((packageName: packageName, versionCode: 10001, sameSigner: false), UpdateProblem.signature),
    };
    wrong.forEach((name, value) {
      test('$name is never installed', () async {
        platform.apk = value.$1;
        final updater = await checked();
        await updater.update();
        expect(updater.problem, value.$2);
        expect(platform.files, isEmpty);
        expect(platform.installs, isEmpty);
      });
    });

    test('an unknown signer is left to Android', () async {
      platform.apk = (packageName: packageName, versionCode: 10001, sameSigner: null);
      final updater = await checked();
      await updater.update();
      expect(platform.installs, hasLength(1));
    });

    test('too little space: nothing is downloaded', () async {
      platform.free = 1000;
      final updater = await checked();
      await updater.update();
      expect(updater.problem, UpdateProblem.storage);
      expect(github.count('.apk'), 0);
    });

    test('old files are removed', () async {
      for (final name in ['5.apk', '10000.apk.part']) {
        File('${platform.folder.path}/$name').writeAsStringSync('old');
      }
      await checked();
      expect(platform.files, isEmpty);
    });

    test('the installed APK is removed after the update', () async {
      await (await checked()).update();
      expect(platform.files, ['10001.apk']);
      platform.app = (packageName: packageName, versionName: '1.1.0', versionCode: 10001);
      await started();
      expect(platform.files, isEmpty);
    });
  });

  group('nextVersion', () {
    test('the first release takes the name from pubspec.yaml', () {
      expect(nextVersion(pubspecVersion: '1.1.0+7', runNumber: 1), (name: '1.1.0', code: 20001));
    });
    test('later releases count up', () {
      expect(nextVersion(pubspecVersion: '1.1.0+7', runNumber: 5, previousName: 'v1.1.9', previousCode: 20004), (
        name: '1.1.10',
        code: 20005,
      ));
    });
    test('a higher name in pubspec.yaml wins', () {
      expect(nextVersion(pubspecVersion: '2.0.0', runNumber: 5, previousName: 'v1.10.3', previousCode: 20004), (
        name: '2.0.0',
        code: 20005,
      ));
    });
    test('the code rises even when the run number starts again', () {
      expect(
        nextVersion(pubspecVersion: '1.0.0', runNumber: 1, previousName: 'v1.0.0', previousCode: 20400).code,
        20401,
      );
    });
    test('a release is newer than every APK built by hand', () {
      final version = RegExp(
        r'^version:\s*(\S+)',
        multiLine: true,
      ).firstMatch(File('pubspec.yaml').readAsStringSync())![1]!;
      final byHand = int.parse(version.split('+').last) + 4000; // the most that --split-per-abi adds
      expect(nextVersion(pubspecVersion: version, runNumber: 1).code, greaterThan(byHand));
    });
    test('a strange version is refused', () {
      expect(() => nextVersion(pubspecVersion: '1.0', runNumber: 1), throwsFormatException);
    });
  });

  test('metadata survives writing and reading', () {
    final info = ReleaseInfo.fromJson(github.metadata);
    expect(ReleaseInfo.fromJson(jsonDecode(jsonEncode(info.toJson()))).toJson(), info.toJson());
  });
}

Future<void> _until(bool Function() condition) async {
  for (var i = 0; i < 200 && !condition(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(condition(), isTrue);
}
