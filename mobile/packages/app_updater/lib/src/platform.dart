import 'package:flutter/services.dart';

import 'release_info.dart';

/// The version that is running.
typedef InstalledApp = ({String packageName, String versionName, int versionCode});

/// What Android reads from an APK. [sameSigner] is null when Android does not say; its installer
/// checks the signature again in any case.
typedef ApkContents = ({String packageName, int versionCode, bool? sameSigner});

/// The parts that only Android can do. Replaced in tests.
abstract class UpdaterPlatform {
  Future<InstalledApp> installed();
  Future<String?> readState();
  Future<void> writeState(String state);

  /// A folder in the app's private cache.
  Future<String> updatesFolder();
  Future<int> freeBytes();
  Future<String> sha256(String path);
  Future<ApkContents?> inspect(String path);
  Future<bool> canInstall();
  Future<void> openInstallSettings();

  /// Hands the APK to Android, which asks the user. The outcome arrives at [onInstallResult];
  /// after a success the app is closed and nothing arrives.
  Future<void> install(String path);
  set onInstallResult(void Function(UpdateProblem problem)? listener);
}

class AndroidUpdaterPlatform implements UpdaterPlatform {
  static const _channel = MethodChannel('com.myverse.app_updater');

  @override
  Future<InstalledApp> installed() async {
    final app = (await _channel.invokeMapMethod<String, Object?>('installed'))!;
    return (
      packageName: app['packageName']! as String,
      versionName: app['versionName']! as String,
      versionCode: app['versionCode']! as int,
    );
  }

  @override
  Future<String?> readState() => _channel.invokeMethod<String>('readState');

  @override
  Future<void> writeState(String state) => _channel.invokeMethod<void>('writeState', state);

  @override
  Future<String> updatesFolder() async => (await _channel.invokeMethod<String>('updatesFolder'))!;

  @override
  Future<int> freeBytes() async => (await _channel.invokeMethod<int>('freeBytes'))!;

  @override
  Future<String> sha256(String path) async => (await _channel.invokeMethod<String>('sha256', path))!;

  @override
  Future<ApkContents?> inspect(String path) async {
    final apk = await _channel.invokeMapMethod<String, Object?>('inspect', path);
    if (apk == null) return null;
    return (
      packageName: apk['packageName']! as String,
      versionCode: apk['versionCode']! as int,
      sameSigner: apk['sameSigner'] as bool?,
    );
  }

  @override
  Future<bool> canInstall() async => (await _channel.invokeMethod<bool>('canInstall'))!;

  @override
  Future<void> openInstallSettings() => _channel.invokeMethod<void>('openInstallSettings');

  @override
  Future<void> install(String path) => _channel.invokeMethod<void>('install', path);

  @override
  set onInstallResult(void Function(UpdateProblem problem)? listener) {
    _channel.setMethodCallHandler(
      listener == null
          ? null
          : (call) async {
              if (call.method != 'installResult') return;
              listener(switch (call.arguments) {
                'aborted' => UpdateProblem.cancelled,
                'blocked' => UpdateProblem.blocked,
                'storage' => UpdateProblem.storage,
                'conflict' => UpdateProblem.signature,
                _ => UpdateProblem.installFailed,
              });
            },
    );
  }
}
