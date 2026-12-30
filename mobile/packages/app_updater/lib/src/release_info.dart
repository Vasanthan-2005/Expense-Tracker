// Plain Dart, no Flutter: bin/release.dart uses it on the build server too, so what the
// workflow writes and what the app reads cannot drift apart.

/// Why an update could not be found, downloaded or installed.
enum UpdateProblem {
  offline('No internet connection. Connect and try again.'),
  rateLimited('GitHub is limiting requests right now. Try again in an hour.'),
  server('GitHub is not answering properly. Try again later.'),
  badMetadata('The latest release has no valid update information.'),
  missingApk('The latest release has no app file to download.'),
  interrupted('The download was interrupted. Try again to continue where it stopped.'),
  checksum('The downloaded file is damaged and was deleted. Try again.'),
  wrongApp('The downloaded file does not belong to this app and was deleted.'),
  signature(
    'This update is signed with a different key, so Android cannot install it over this version. '
    'Do not uninstall the app before your data is backed up.',
  ),
  storage('There is not enough free space on this phone for the update.'),
  cancelled('The installation was cancelled. You can install the update at any time.'),
  blocked('This phone does not allow the installation.'),
  installFailed('Android could not install the update. Your app and data are unchanged.'),
  unknown('Something went wrong. Try again later.');

  const UpdateProblem(this.message);
  final String message;
}

class UpdateException implements Exception {
  const UpdateException(this.problem, [this.detail]);
  final UpdateProblem problem;
  final String? detail;

  @override
  String toString() => 'UpdateException(${problem.name}${detail == null ? '' : ': $detail'})';
}

/// A release as described by its `update.json`.
class ReleaseInfo {
  const ReleaseInfo({
    required this.appName,
    required this.packageName,
    required this.versionName,
    required this.versionCode,
    required this.releaseTag,
    required this.releaseNotes,
    required this.apkUrl,
    required this.apkSize,
    required this.sha256,
    required this.signerSha256,
    required this.releaseDate,
  });

  static const fileName = 'update.json';

  final String appName;
  final String packageName;
  final String versionName;

  /// Decides what is newer. [versionName] is only shown.
  final int versionCode;
  final String releaseTag;
  final String releaseNotes;
  final String apkUrl;
  final int apkSize;
  final String sha256;

  /// Certificate of the signing key. The workflow refuses to publish when it changes.
  final String signerSha256;
  final DateTime releaseDate;

  static final _hash = RegExp(r'^[0-9a-f]{64}$');

  /// Throws [UpdateProblem.badMetadata] unless every field is usable.
  factory ReleaseInfo.fromJson(Object? json) {
    Never bad(String field) => throw UpdateException(UpdateProblem.badMetadata, field);
    if (json is! Map) bad('not an object');
    String text(String key, {bool mayBeEmpty = false}) {
      final value = json[key];
      if (value is! String || (!mayBeEmpty && value.trim().isEmpty)) bad(key);
      return value;
    }

    int positive(String key) {
      final value = json[key];
      if (value is! int || value <= 0) bad(key);
      return value;
    }

    String hash(String key) {
      final value = text(key).toLowerCase();
      if (!_hash.hasMatch(value)) bad(key);
      return value;
    }

    return ReleaseInfo(
      appName: text('appName'),
      packageName: text('packageName'),
      versionName: text('versionName'),
      versionCode: positive('versionCode'),
      releaseTag: text('releaseTag'),
      releaseNotes: text('releaseNotes', mayBeEmpty: true),
      apkUrl: text('apkUrl'),
      apkSize: positive('apkSize'),
      sha256: hash('sha256'),
      signerSha256: hash('signerSha256'),
      releaseDate: DateTime.tryParse(text('releaseDate')) ?? bad('releaseDate'),
    );
  }

  Map<String, Object> toJson() => {
    'appName': appName,
    'packageName': packageName,
    'versionName': versionName,
    'versionCode': versionCode,
    'releaseTag': releaseTag,
    'releaseNotes': releaseNotes,
    'apkUrl': apkUrl,
    'apkSize': apkSize,
    'sha256': sha256,
    'signerSha256': signerSha256,
    'releaseDate': releaseDate.toUtc().toIso8601String(),
  };
}

/// The version of the next release.
///
/// The name comes from pubspec.yaml when that is higher than the last release, otherwise the last
/// number goes up by one. The code is always higher than the last one. [runNumber] keeps it
/// rising even when old releases were deleted, and the base of 20000 keeps it above every APK
/// built by hand: those have the 10000 from pubspec.yaml, and `--split-per-abi` adds up to 4000.
({String name, int code}) nextVersion({
  required String pubspecVersion,
  required int runNumber,
  String? previousName,
  int? previousCode,
}) {
  final wanted = _numbers(pubspecVersion.split('+').first);
  final last = previousName == null ? null : _numbers(previousName);
  final name = last == null || _compare(wanted, last) > 0 ? wanted : [last[0], last[1], last[2] + 1];
  final afterLast = (previousCode ?? 0) + 1;
  final byRun = 20000 + runNumber;
  return (name: name.join('.'), code: afterLast > byRun ? afterLast : byRun);
}

List<int> _numbers(String version) {
  final match = RegExp(r'^v?(\d+)\.(\d+)\.(\d+)$').firstMatch(version.trim());
  if (match == null) throw FormatException('Expected a version like 1.2.3', version);
  return [for (var i = 1; i <= 3; i++) int.parse(match[i]!)];
}

int _compare(List<int> a, List<int> b) {
  for (var i = 0; i < 3; i++) {
    if (a[i] != b[i]) return a[i].compareTo(b[i]);
  }
  return 0;
}
