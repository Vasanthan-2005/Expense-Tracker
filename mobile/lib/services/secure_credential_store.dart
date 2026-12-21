import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Encrypts sensitive authentication credentials at rest inside app-private storage
/// using a random 256-bit device master key + HMAC-SHA256 authenticated stream cipher.
/// Keeps sensitive tokens out of plaintext SQLite `settings` backups/dumps.
class SecureCredentialStore {
  SecureCredentialStore._();
  static final SecureCredentialStore instance = SecureCredentialStore._();

  static const Set<String> sensitiveKeys = {
    'auth_token',
    'auth_local_pass_hash',
  };

  static const Set<String> transientSecretKeys = {
    'auth_pending_secret',
  };

  Directory? _overrideDir;
  final Map<String, String> _memoryFallback = {};
  Future<void> _opLock = Future.value();

  Future<T> _serialized<T>(Future<T> Function() fn) {
    final next = _opLock.then((_) => fn());
    _opLock = next.then((_) {}, onError: (_) {});
    return next;
  }

  /// Overrides storage directory during automated tests (`sqflite_common_ffi` without plugins).
  void setTestDirectory(Directory? dir) {
    _overrideDir = dir;
  }

  Future<Directory?> _resolveStorageDir() async {
    if (_overrideDir != null) return _overrideDir;
    try {
      final support = await getApplicationSupportDirectory();
      final secDir = Directory(p.join(support.path, '.foodbillx_secure'));
      if (!await secDir.exists()) {
        await secDir.create(recursive: true);
      }
      return secDir;
    } catch (_) {
      return null;
    }
  }

  Future<List<int>> _loadOrCreateMasterKey(Directory dir) async {
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    final keyFile = File(p.join(dir.path, 'keystore.bin'));
    if (await keyFile.exists()) {
      final bytes = await keyFile.readAsBytes();
      if (bytes.length == 32) return bytes;
    }
    final rnd = Random.secure();
    final masterKey = List<int>.generate(32, (_) => rnd.nextInt(256));
    await keyFile.writeAsBytes(masterKey, flush: true);
    return masterKey;
  }

  List<int> _deriveKeystream(List<int> encKey, List<int> nonce, int length) {
    final out = BytesBuilder();
    var counter = 0;
    while (out.length < length) {
      final block = Hmac(sha256, encKey).convert([
        ...nonce,
        (counter >> 24) & 0xff,
        (counter >> 16) & 0xff,
        (counter >> 8) & 0xff,
        counter & 0xff,
      ]).bytes;
      out.add(block);
      counter++;
    }
    return out.toBytes().sublist(0, length);
  }

  String _encryptMap(Map<String, String> payload, List<int> masterKey) {
    final encKey = Hmac(sha256, masterKey).convert(utf8.encode('enc-key-v1')).bytes;
    final macKey = Hmac(sha256, masterKey).convert(utf8.encode('mac-key-v1')).bytes;
    final rnd = Random.secure();
    final nonce = List<int>.generate(16, (_) => rnd.nextInt(256));
    final plain = utf8.encode(jsonEncode(payload));
    final stream = _deriveKeystream(encKey, nonce, plain.length);
    final cipher = Uint8List(plain.length);
    for (var i = 0; i < plain.length; i++) {
      cipher[i] = plain[i] ^ stream[i];
    }
    final mac = Hmac(sha256, macKey).convert([...nonce, ...cipher]).bytes;
    return jsonEncode({
      'v': 1,
      'nonce': base64Encode(nonce),
      'ct': base64Encode(cipher),
      'mac': base64Encode(mac),
    });
  }

  Map<String, String> _decryptMap(String raw, List<int> masterKey) {
    final env = jsonDecode(raw) as Map<String, dynamic>;
    if (env['v'] != 1) throw const FormatException('Unsupported credential envelope');
    final nonce = base64Decode(env['nonce'] as String);
    final cipher = base64Decode(env['ct'] as String);
    final mac = base64Decode(env['mac'] as String);
    final encKey = Hmac(sha256, masterKey).convert(utf8.encode('enc-key-v1')).bytes;
    final macKey = Hmac(sha256, masterKey).convert(utf8.encode('mac-key-v1')).bytes;
    final expectedMac = Hmac(sha256, macKey).convert([...nonce, ...cipher]).bytes;
    if (expectedMac.length != mac.length) throw const FormatException('Invalid MAC');
    var diff = 0;
    for (var i = 0; i < mac.length; i++) {
      diff |= mac[i] ^ expectedMac[i];
    }
    if (diff != 0) throw const FormatException('Credential integrity check failed');

    final stream = _deriveKeystream(encKey, nonce, cipher.length);
    final plain = Uint8List(cipher.length);
    for (var i = 0; i < cipher.length; i++) {
      plain[i] = cipher[i] ^ stream[i];
    }
    final decoded = jsonDecode(utf8.decode(plain)) as Map<String, dynamic>;
    return decoded.map((k, v) => MapEntry(k, v?.toString() ?? ''));
  }

  Future<Map<String, String>> _readAll() async {
    final dir = await _resolveStorageDir();
    if (dir == null) return Map<String, String>.from(_memoryFallback);
    final file = File(p.join(dir.path, 'credentials.enc'));
    if (!await file.exists()) return {};
    try {
      final masterKey = await _loadOrCreateMasterKey(dir);
      return _decryptMap(await file.readAsString(), masterKey);
    } catch (_) {
      return {};
    }
  }

  Future<void> _writeAll(Map<String, String> data) async {
    final dir = await _resolveStorageDir();
    if (dir == null) {
      _memoryFallback
        ..clear()
        ..addAll(data);
      return;
    }
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    final masterKey = await _loadOrCreateMasterKey(dir);
    final file = File(p.join(dir.path, 'credentials.enc'));
    final tmp = File(p.join(dir.path, 'credentials.enc.tmp'));
    await tmp.writeAsString(_encryptMap(data, masterKey), flush: true);
    try {
      await tmp.rename(file.path);
    } catch (_) {
      if (await file.exists()) await file.delete();
      await tmp.rename(file.path);
    }
  }

  Future<String?> readSecret(String key) => _serialized(() async {
        final all = await _readAll();
        return all[key];
      });

  Future<void> writeSecret(String key, String? value) => _serialized(() async {
        final all = await _readAll();
        if (value == null || value.isEmpty) {
          all.remove(key);
        } else {
          all[key] = value;
        }
        await _writeAll(all);
      });

  Future<void> deleteSecret(String key) => writeSecret(key, null);

  Future<void> clearAll() => _serialized(() async {
        _memoryFallback.clear();
        final dir = await _resolveStorageDir();
        if (dir != null) {
          final file = File(p.join(dir.path, 'credentials.enc'));
          if (await file.exists()) await file.delete();
        }
      });
}
