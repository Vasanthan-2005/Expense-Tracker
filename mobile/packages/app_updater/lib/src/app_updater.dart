import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'github_releases.dart';
import 'platform.dart';
import 'release_info.dart';

enum UpdatePhase {
  idle,
  checking,
  downloading,
  verifying,

  /// Downloaded and checked. Android still has to be asked.
  ready,

  /// Android does not let this app install anything yet.
  needsPermission,

  /// Android's own installer is open.
  installing,
}

/// Finds, downloads and installs updates, and remembers what it found.
///
/// Nothing here ever throws into the app: a check that fails changes nothing, and one the user
/// started leaves a [problem] to show.
class AppUpdater extends ChangeNotifier with WidgetsBindingObserver {
  AppUpdater(
    this.config, {
    UpdaterPlatform? platform,
    GitHubReleases? releases,
    this.busyReason,
    this.checksByItself = kReleaseMode,
    DateTime Function()? now,
  }) : _platform = platform ?? AndroidUpdaterPlatform(),
       _releases = releases ?? GitHubReleases(config),
       _now = now ?? DateTime.now;

  final UpdaterConfig config;

  /// Why the app must not be closed right now, or null. Installing closes it.
  final String? Function()? busyReason;

  /// Off in debug builds: they are signed with another key and could not be updated.
  final bool checksByItself;

  final UpdaterPlatform _platform;
  final GitHubReleases _releases;
  final DateTime Function() _now;

  InstalledApp? _installed;
  UpdatePhase _phase = UpdatePhase.idle;
  ReleaseInfo? _available;
  UpdateProblem? _problem;
  DateTime? _lastChecked;
  DateTime? _lastAttempt;
  int? _laterCode;
  DateTime? _laterUntil;
  int _received = 0;
  ApkDownload? _download;
  Future<void>? _started;
  bool _disposed = false;

  /// Null until [start] is done, and where there is no Android.
  InstalledApp? get installed => _installed;
  UpdatePhase get phase => _phase;

  /// The newer version, when there is one.
  ReleaseInfo? get available => _available;
  UpdateProblem? get problem => _problem;

  /// When GitHub last answered.
  DateTime? get lastChecked => _lastChecked;
  int get receivedBytes => _received;
  double get progress => _available == null ? 0 : (_received / _available!.apkSize).clamp(0, 1).toDouble();

  bool get isWorking =>
      _phase == UpdatePhase.checking || _phase == UpdatePhase.downloading || _phase == UpdatePhase.verifying;

  /// Whether to mention the update without being asked.
  bool get showsBanner {
    final release = _available;
    if (release == null || busyReason?.call() != null) return false;
    final until = _laterUntil;
    return release.versionCode != _laterCode || until == null || _now().isAfter(until);
  }

  /// Call once the first frame is there. The first automatic check waits for [delay], so that it
  /// does not compete with the app starting up.
  Future<void> start({Duration delay = const Duration(seconds: 6)}) => _started ??= _start(delay);

  Future<void> _start(Duration delay) async {
    try {
      final installed = await _platform.installed();
      _restore(await _platform.readState(), installed);
      _installed = installed;
      _platform.onInstallResult = _onInstallResult;
      await _removeOldFiles();
    } catch (e) {
      debugPrint('Updates are not available here: $e');
      return;
    }
    if (_disposed) return;
    WidgetsBinding.instance.addObserver(this);
    notifyListeners();
    if (checksByItself) Timer(delay, checkIfDue);
  }

  void _restore(String? state, InstalledApp installed) {
    if (state == null) return;
    try {
      final json = jsonDecode(state) as Map<String, Object?>;
      DateTime? time(String key) => json[key] is int ? DateTime.fromMillisecondsSinceEpoch(json[key]! as int) : null;
      _lastChecked = time('lastChecked');
      _lastAttempt = time('lastAttempt');
      _laterUntil = time('laterUntil');
      _laterCode = json['laterCode'] as int?;
      if (json['available'] != null) {
        final release = ReleaseInfo.fromJson(json['available']);
        if (release.versionCode > installed.versionCode) _available = release;
      }
    } catch (_) {
      // Unreadable: the next check writes it again.
    }
  }

  Future<void> _save() async {
    try {
      await _platform.writeState(
        jsonEncode({
          'lastChecked': _lastChecked?.millisecondsSinceEpoch,
          'lastAttempt': _lastAttempt?.millisecondsSinceEpoch,
          'laterCode': _laterCode,
          'laterUntil': _laterUntil?.millisecondsSinceEpoch,
          'available': _available?.toJson(),
        }),
      );
    } catch (e) {
      debugPrint('Could not save the update state: $e');
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    switch (_phase) {
      case UpdatePhase.needsPermission:
        unawaited(_installIfAllowed());
      case UpdatePhase.installing:
        // Android reports a cancellation, but not when its dialog was simply left.
        Timer(const Duration(seconds: 3), () {
          if (_phase == UpdatePhase.installing) _set(UpdatePhase.ready);
        });
      default:
        unawaited(checkIfDue());
    }
  }

  /// An automatic check, unless there was one recently.
  Future<void> checkIfDue() async {
    if (!checksByItself || _phase != UpdatePhase.idle) return;
    bool passed(DateTime? since, Duration time) =>
        since == null || since.isAfter(_now()) || _now().difference(since) >= time;
    if (!passed(_lastChecked, config.checkInterval) || !passed(_lastAttempt, config.retryInterval)) return;
    await _check(quiet: true);
  }

  /// A check the user asked for.
  Future<void> check() => _check(quiet: false);

  Future<void> _check({required bool quiet}) async {
    await start();
    final installed = _installed;
    if (isWorking || _phase == UpdatePhase.installing) return;
    if (installed == null) return _fail(UpdateProblem.unknown);
    final before = _phase;
    _problem = null;
    _set(UpdatePhase.checking);
    _lastAttempt = _now();
    try {
      final release = await _releases.latest(installed.packageName);
      _lastChecked = _now();
      final previous = _available?.versionCode;
      _available = release != null && release.versionCode > installed.versionCode ? release : null;
      await _save();
      _set(_available != null && _available!.versionCode == previous ? before : UpdatePhase.idle);
    } catch (e) {
      debugPrint('Update check: $e');
      await _save();
      if (!quiet) _problem = e is UpdateException ? e.problem : UpdateProblem.unknown;
      _set(before);
    }
  }

  /// Hides the banner for a while. The settings still show the update.
  Future<void> later() async {
    _laterCode = _available?.versionCode;
    _laterUntil = _now().add(config.laterInterval);
    notifyListeners();
    await _save();
  }

  /// Downloads the update if that did not happen yet, checks it and opens Android's installer.
  Future<void> update() async {
    final release = _available;
    final installed = _installed;
    if (release == null || installed == null || isWorking || _phase == UpdatePhase.installing) return;
    if (busyReason?.call() != null) return;
    _problem = null;
    _received = 0;
    _set(UpdatePhase.verifying);
    try {
      await _removeOldFiles();
      final file = await _file(release);
      if (!await file.exists()) {
        // The file, and Android's own copy while installing.
        if (await _platform.freeBytes() < release.apkSize * 2.5) {
          throw const UpdateException(UpdateProblem.storage);
        }
        _set(UpdatePhase.downloading);
        final download = _download = ApkDownload(release, file);
        if (!await download.run(_onProgress)) {
          _set(UpdatePhase.idle);
          return;
        }
        _set(UpdatePhase.verifying);
      }
      await _verify(file, release, installed);
      _set(UpdatePhase.ready);
      await _installIfAllowed();
    } catch (e) {
      debugPrint('Update: $e');
      _fail(e is UpdateException ? e.problem : UpdateProblem.unknown);
    } finally {
      _download = null;
    }
  }

  void cancelDownload() => _download?.cancel();

  Future<void> openInstallSettings() async {
    try {
      await _platform.openInstallSettings();
    } catch (e) {
      _fail(UpdateProblem.blocked);
    }
  }

  Future<void> _verify(File file, ReleaseInfo release, InstalledApp installed) async {
    try {
      if (await _platform.sha256(file.path) != release.sha256) {
        throw const UpdateException(UpdateProblem.checksum);
      }
      final apk = await _platform.inspect(file.path);
      if (apk == null) throw const UpdateException(UpdateProblem.checksum, 'not an APK');
      if (apk.packageName != installed.packageName || apk.versionCode != release.versionCode) {
        throw UpdateException(UpdateProblem.wrongApp, '${apk.packageName} ${apk.versionCode}');
      }
      if (apk.sameSigner == false) throw const UpdateException(UpdateProblem.signature);
    } on UpdateException {
      await file.delete();
      rethrow;
    }
  }

  Future<void> _installIfAllowed() async {
    // A workout may have started during the download.
    if (busyReason?.call() != null) return _set(UpdatePhase.ready);
    try {
      if (!await _platform.canInstall()) return _set(UpdatePhase.needsPermission);
      _set(UpdatePhase.installing);
      await _platform.install((await _file(_available!)).path);
    } catch (e) {
      debugPrint('Install: $e');
      _onInstallResult(UpdateProblem.installFailed);
    }
  }

  void _onInstallResult(UpdateProblem problem) {
    _problem = problem;
    _set(UpdatePhase.ready);
  }

  DateTime _lastNotice = DateTime(0);
  void _onProgress(int received) {
    _received = received;
    // Ten times a second is smooth enough; every chunk would rebuild far more often.
    final now = DateTime.now();
    if (received < _available!.apkSize && now.difference(_lastNotice).inMilliseconds < 100) return;
    _lastNotice = now;
    notifyListeners();
  }

  Future<File> _file(ReleaseInfo release) async =>
      File('${await _platform.updatesFolder()}/${release.versionCode}.apk');

  /// Everything except the update that is still wanted, so also the APK of the running version.
  Future<void> _removeOldFiles() async {
    final keep = _available == null ? null : '${_available!.versionCode}.apk';
    await for (final entry in Directory(await _platform.updatesFolder()).list()) {
      final name = entry.uri.pathSegments.last;
      if (entry is File && (keep == null || (name != keep && name != '$keep.part'))) await entry.delete();
    }
  }

  void _fail(UpdateProblem problem) {
    _problem = problem;
    _set(UpdatePhase.idle);
  }

  void _set(UpdatePhase phase) {
    _phase = phase;
    notifyListeners();
  }

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _download?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}
