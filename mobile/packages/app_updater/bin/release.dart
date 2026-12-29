// Used by the release workflow, from the app's folder:
//   dart packages/app_updater/bin/release.dart next      prints name=, code= and tag= for the next release
//   dart packages/app_updater/bin/release.dart describe  writes update.json for a finished APK
// Both read their input from environment variables, so that nothing from a commit message is ever
// part of a command.
import 'dart:convert';
import 'dart:io';

import 'package:app_updater/src/release_info.dart';

void main(List<String> arguments) {
  final env = Platform.environment;
  String need(String key) {
    final value = env[key];
    if (value == null || value.isEmpty) throw ArgumentError('$key is not set');
    return value;
  }

  switch (arguments.singleOrNull) {
    case 'next':
      final version = RegExp(r'^version:\s*(\S+)', multiLine: true).firstMatch(File('pubspec.yaml').readAsStringSync());
      if (version == null) throw const FormatException('pubspec.yaml has no version');
      final previousFile = File(env['PREVIOUS_JSON'] ?? '');
      final previous = previousFile.existsSync()
          ? ReleaseInfo.fromJson(jsonDecode(previousFile.readAsStringSync()))
          : null;
      final previousTag = env['PREVIOUS_TAG'] ?? '';
      final next = nextVersion(
        pubspecVersion: version[1]!,
        runNumber: int.parse(need('GITHUB_RUN_NUMBER')),
        // The highest tag, which also counts a release that was deleted: its tag cannot be used again.
        previousName: previousTag.isEmpty ? previous?.versionName : previousTag,
        previousCode: previous?.versionCode,
      );
      stdout.writeln('name=${next.name}\ncode=${next.code}\ntag=v${next.name}');
    case 'describe':
      final info = ReleaseInfo.fromJson({
        'appName': need('APP_NAME'),
        'packageName': need('PACKAGE_NAME'),
        'versionName': need('VERSION_NAME'),
        'versionCode': int.parse(need('VERSION_CODE')),
        'releaseTag': need('RELEASE_TAG'),
        'releaseNotes': File(need('NOTES_FILE')).readAsStringSync().trim(),
        'apkUrl': need('APK_URL'),
        'apkSize': File(need('APK_FILE')).lengthSync(),
        'sha256': need('APK_SHA256'),
        'signerSha256': need('SIGNER_SHA256'),
        'releaseDate': DateTime.now().toUtc().toIso8601String(),
      });
      File(need('OUTPUT')).writeAsStringSync('${const JsonEncoder.withIndent('  ').convert(info.toJson())}\n');
    default:
      stderr.writeln('Expected "next" or "describe".');
      exitCode = 64;
  }
}
