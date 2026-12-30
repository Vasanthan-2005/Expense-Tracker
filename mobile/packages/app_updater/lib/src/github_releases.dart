import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'release_info.dart';

/// Which repository an app updates itself from.
class UpdaterConfig {
  const UpdaterConfig({
    required this.appName,
    required this.owner,
    required this.repository,
    this.apiBase = const String.fromEnvironment('UPDATER_API_BASE', defaultValue: 'https://api.github.com'),
    this.webBase = const String.fromEnvironment('UPDATER_WEB_BASE', defaultValue: 'https://github.com'),
    this.checkInterval = const Duration(hours: 12),
    this.retryInterval = const Duration(hours: 1),
    this.laterInterval = const Duration(hours: 24),
  });

  final String appName;
  final String owner;
  final String repository;

  /// Only changed when building for a test against a local server.
  final String apiBase;
  final String webBase;

  /// Between two automatic checks.
  final Duration checkInterval;

  /// Before an automatic check that failed is repeated.
  final Duration retryInterval;

  /// How long the banner stays away after "Later".
  final Duration laterInterval;

  /// Every file of a release starts with this. Nothing else is ever downloaded, so one app
  /// cannot end up with the APK of another.
  String get downloadPrefix => '$webBase/$owner/$repository/releases/download/';
}

/// Reads releases through GitHub's public API, without an account or a token.
class GitHubReleases {
  GitHubReleases(this.config, {this.timeout = const Duration(seconds: 20)});

  final UpdaterConfig config;
  final Duration timeout;
  static const _maxBytes = 1024 * 1024;

  /// The latest release for [packageName], or null when nothing was ever released.
  Future<ReleaseInfo?> latest(String packageName) => _guarded((client) async {
    final api = '${config.apiBase}/repos/${config.owner}/${config.repository}/releases/latest';
    final (status, body) = await _get(client, api, accept: 'application/vnd.github+json');
    switch (status) {
      case 200:
        final release = _decode(body);
        final assets = release is Map ? release['assets'] : null;
        final urls = [
          if (assets is List)
            for (final asset in assets)
              if (asset is Map && asset['browser_download_url'] is String) asset['browser_download_url'] as String,
        ];
        final metadata = urls.where((url) => url.endsWith('/${ReleaseInfo.fileName}')).firstOrNull;
        if (metadata == null) throw const UpdateException(UpdateProblem.badMetadata, 'no update.json');
        final info = await _metadata(client, metadata, packageName);
        if (!urls.contains(info.apkUrl)) throw UpdateException(UpdateProblem.missingApk, info.apkUrl);
        return info;
      case 404:
        return null;
      case 403 || 429:
        // The API allows 60 requests an hour per address, which a shared network can use up.
        // The file itself is not limited that way.
        final direct =
            '${config.webBase}/${config.owner}/${config.repository}/releases/latest/download/${ReleaseInfo.fileName}';
        try {
          return await _metadata(client, direct, packageName);
        } on UpdateException {
          throw UpdateException(UpdateProblem.rateLimited, 'HTTP $status');
        }
      default:
        throw UpdateException(UpdateProblem.server, 'HTTP $status');
    }
  });

  Future<ReleaseInfo> _metadata(HttpClient client, String url, String packageName) async {
    if (!url.startsWith('${config.webBase}/${config.owner}/${config.repository}/releases/')) {
      throw UpdateException(UpdateProblem.badMetadata, url);
    }
    final (status, body) = await _get(client, url, accept: 'application/json');
    if (status == 404) throw const UpdateException(UpdateProblem.badMetadata, 'update.json: HTTP 404');
    if (status != 200) throw UpdateException(UpdateProblem.server, 'update.json: HTTP $status');
    final info = ReleaseInfo.fromJson(_decode(body));
    if (info.packageName != packageName) throw UpdateException(UpdateProblem.badMetadata, info.packageName);
    if (!info.apkUrl.startsWith(config.downloadPrefix) || !info.apkUrl.endsWith('.apk')) {
      throw UpdateException(UpdateProblem.badMetadata, info.apkUrl);
    }
    return info;
  }

  Future<(int, String)> _get(HttpClient client, String url, {required String accept}) async {
    final request = await client.getUrl(Uri.parse(url));
    request.headers
      ..set(HttpHeaders.acceptHeader, accept)
      ..set(HttpHeaders.userAgentHeader, '${config.repository}-updater');
    final response = await request.close();
    final bytes = <int>[];
    await for (final chunk in response) {
      bytes.addAll(chunk);
      if (bytes.length > _maxBytes) throw const UpdateException(UpdateProblem.badMetadata, 'too large');
    }
    return (response.statusCode, utf8.decode(bytes, allowMalformed: true));
  }

  Object? _decode(String body) {
    try {
      return jsonDecode(body);
    } on FormatException {
      throw const UpdateException(UpdateProblem.badMetadata, 'not JSON');
    }
  }

  Future<T> _guarded<T>(Future<T> Function(HttpClient client) action) async {
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      return await action(client).timeout(timeout * 2);
    } on TimeoutException {
      throw const UpdateException(UpdateProblem.offline, 'timeout');
    } on SocketException catch (e) {
      throw UpdateException(UpdateProblem.offline, e.message);
    } on HandshakeException catch (e) {
      throw UpdateException(UpdateProblem.offline, e.message);
    } on HttpException catch (e) {
      throw UpdateException(UpdateProblem.server, e.message);
    } finally {
      client.close(force: true);
    }
  }
}

/// One download, which continues a file that an earlier attempt left behind.
class ApkDownload {
  ApkDownload(this.release, this.target, {this.stallTimeout = const Duration(seconds: 30)});

  final ReleaseInfo release;
  final File target;
  final Duration stallTimeout;

  HttpClient? _client;
  bool _cancelled = false;

  void cancel() {
    _cancelled = true;
    _client?.close(force: true);
  }

  /// Returns false when it was cancelled.
  Future<bool> run(void Function(int received) onProgress) async {
    final part = File('${target.path}.part');
    final client = _client = HttpClient()..connectionTimeout = stallTimeout;
    IOSink? sink;
    try {
      var received = await part.exists() ? await part.length() : 0;
      if (received >= release.apkSize) {
        await part.delete();
        received = 0;
      }
      final request = await client.getUrl(Uri.parse(release.apkUrl));
      if (received > 0) request.headers.set(HttpHeaders.rangeHeader, 'bytes=$received-');
      final response = await request.close().timeout(stallTimeout);
      if (response.statusCode == 404) throw UpdateException(UpdateProblem.missingApk, release.apkUrl);
      if (response.statusCode == 416) throw const UpdateException(UpdateProblem.checksum, 'range');
      if (response.statusCode != 200 && response.statusCode != 206) {
        throw UpdateException(UpdateProblem.server, 'HTTP ${response.statusCode}');
      }
      if (response.statusCode == 200) received = 0; // The server started from the beginning.
      sink = part.openWrite(mode: received == 0 ? FileMode.write : FileMode.append);
      onProgress(received);
      await sink.addStream(
        response.timeout(stallTimeout).map((chunk) {
          received += chunk.length;
          if (received > release.apkSize) throw const UpdateException(UpdateProblem.checksum, 'too large');
          onProgress(received);
          return chunk;
        }),
      );
      await sink.close();
      sink = null;
      if (received != release.apkSize) throw const UpdateException(UpdateProblem.interrupted, 'too short');
      // Complete, so it is kept even when it was cancelled at the last moment.
      await part.rename(target.path);
      return !_cancelled;
    } on UpdateException catch (e) {
      if (_cancelled) return false;
      if (e.problem == UpdateProblem.checksum) {
        await _closeQuietly(sink);
        sink = null;
        if (await part.exists()) await part.delete();
      }
      rethrow;
    } on FileSystemException catch (e) {
      if (_cancelled) return false;
      throw UpdateException(UpdateProblem.storage, e.message);
    } on Exception catch (e) {
      if (_cancelled) return false;
      throw UpdateException(UpdateProblem.interrupted, '$e');
    } finally {
      await _closeQuietly(sink);
      client.close(force: true);
    }
  }

  Future<void> _closeQuietly(IOSink? sink) async {
    try {
      await sink?.close();
    } catch (_) {
      // The error that led here is the one that counts.
    }
  }
}
