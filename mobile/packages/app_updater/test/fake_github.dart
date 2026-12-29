import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:app_updater/app_updater.dart';

const packageName = 'com.example.app';

/// Good enough to notice a changed file. Only Android's own code computes real SHA-256.
String fakeSha256(List<int> bytes) {
  var a = 7, b = 11;
  for (final byte in bytes) {
    a = (a * 31 + byte) & 0x3fffffff;
    b = (b * 131 + byte + a) & 0x3fffffff;
  }
  return '${a.toRadixString(16)}${b.toRadixString(16)}'.padLeft(64, '0');
}

/// GitHub with one repository, on this computer.
class FakeGitHub {
  FakeGitHub._(this._server) {
    _server.listen(_answer);
  }

  static Future<FakeGitHub> start() async => FakeGitHub._(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));

  final HttpServer _server;
  String get base => 'http://127.0.0.1:${_server.port}';
  UpdaterConfig get config =>
      UpdaterConfig(appName: 'App', owner: 'me', repository: 'app', apiBase: base, webBase: base);

  final requests = <String>[];
  final ranges = <String?>[];
  int apiStatus = 200;
  int metadataStatus = 200;
  int apkStatus = 200;
  bool released = true;
  bool hasApk = true;
  bool hasMetadata = true;

  /// Cuts the connection after this many bytes, once.
  int? cutAfter;
  Uint8List apk = Uint8List.fromList(List.generate(300000, (i) => i * 7 % 251));
  Map<String, Object?> changes = {};
  String? rawMetadata;

  String get apkUrl => '$base/me/app/releases/download/v1.1.0/App-v1.1.0.apk';

  Map<String, Object?> get metadata => {
    'appName': 'App',
    'packageName': packageName,
    'versionName': '1.1.0',
    'versionCode': 10001,
    'releaseTag': 'v1.1.0',
    'releaseNotes': '- Faster start\n- Fixed a crash',
    'apkUrl': apkUrl,
    'apkSize': apk.length,
    'sha256': fakeSha256(apk),
    'signerSha256': 'ab' * 32,
    'releaseDate': '2026-12-29T10:00:00.000Z',
    ...changes,
  };

  int count(String part) => requests.where((r) => r.contains(part)).length;

  Future<void> _answer(HttpRequest request) async {
    final path = request.uri.path;
    requests.add(path);
    final response = request.response;
    Future<void> json(int status, Object? body) {
      response.statusCode = status;
      response.write(body is String ? body : jsonEncode(body));
      return response.close();
    }

    if (path == '/repos/me/app/releases/latest') {
      if (!released) return json(404, {'message': 'Not Found'});
      if (apiStatus != 200) return json(apiStatus, {'message': 'no'});
      return json(200, {
        'tag_name': 'v1.1.0',
        'assets': [
          if (hasApk) {'name': 'App-v1.1.0.apk', 'browser_download_url': apkUrl},
          if (hasMetadata)
            {'name': 'update.json', 'browser_download_url': '$base/me/app/releases/download/v1.1.0/update.json'},
        ],
      });
    }
    if (path.endsWith('/update.json')) {
      return json(metadataStatus, metadataStatus == 200 ? rawMetadata ?? metadata : 'no');
    }
    if (path.endsWith('.apk')) {
      final range = request.headers.value('range');
      ranges.add(range);
      if (apkStatus != 200) return json(apkStatus, 'no');
      final from = range == null ? 0 : int.parse(RegExp(r'bytes=(\d+)-').firstMatch(range)![1]!);
      response
        ..statusCode = range == null ? 200 : 206
        ..contentLength = apk.length - from
        ..bufferOutput = false;
      final cut = cutAfter;
      if (cut != null) {
        cutAfter = null;
        final socket = await response.detachSocket();
        socket.add(apk.sublist(from, from + cut));
        await socket.flush();
        socket.destroy();
        return;
      }
      response.add(apk.sublist(from));
      return response.close().then((_) {}, onError: (_) {});
    }
    return json(404, 'no');
  }

  Future<void> stop() => _server.close(force: true);
}

class FakePlatform implements UpdaterPlatform {
  FakePlatform(this.folder);

  final Directory folder;
  InstalledApp app = (packageName: packageName, versionName: '1.0.0', versionCode: 1);
  ApkContents? apk = (packageName: packageName, versionCode: 10001, sameSigner: true);
  String? state;
  int free = 1 << 40;
  bool allowed = true;
  int settingsOpened = 0;
  final installs = <String>[];
  void Function(UpdateProblem problem)? listener;

  List<String> get files => [for (final f in folder.listSync()) f.uri.pathSegments.last]..sort();

  @override
  Future<InstalledApp> installed() async => app;
  @override
  Future<String?> readState() async => state;
  @override
  Future<void> writeState(String state) async => this.state = state;
  @override
  Future<String> updatesFolder() async => folder.path;
  @override
  Future<int> freeBytes() async => free;
  @override
  Future<String> sha256(String path) async => fakeSha256(await File(path).readAsBytes());
  @override
  Future<ApkContents?> inspect(String path) async => apk;
  @override
  Future<bool> canInstall() async => allowed;
  @override
  Future<void> openInstallSettings() async => settingsOpened++;
  @override
  Future<void> install(String path) async => installs.add(path);
  @override
  set onInstallResult(void Function(UpdateProblem problem)? listener) => this.listener = listener;
}
