import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

/// Must match `UID_NAMESPACE` in backend/src/sync/uids.js.
const String kUidNamespace = '6f8a3c1e-9b2d-4e5f-8a7b-1c2d3e4f5a6b';

final Random _random = Random.secure();

String _format(List<int> b) {
  final h = b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
  return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-'
      '${h.substring(16, 20)}-${h.substring(20, 32)}';
}

/// Random RFC 4122 version-4 UUID.
String uuidV4() {
  final b = List<int>.generate(16, (_) => _random.nextInt(256));
  b[6] = (b[6] & 0x0f) | 0x40;
  b[8] = (b[8] & 0x3f) | 0x80;
  return _format(b);
}

/// RFC 4122 version-5 (SHA-1) UUID; identical to the backend's `uuidv5`.
String uuidV5(String name, {String namespace = kUidNamespace}) {
  final hex = namespace.replaceAll('-', '');
  final ns = List<int>.generate(16, (i) => int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16));
  final digest = sha1.convert([...ns, ...utf8.encode(name)]).bytes.sublist(0, 16);
  digest[6] = (digest[6] & 0x0f) | 0x50;
  digest[8] = (digest[8] & 0x3f) | 0x80;
  return _format(digest);
}

/// UID of a built-in default account/category: the same on every device and on
/// the server, so defaults merge instead of duplicating.
String defaultUid(String entity, int localId) => uuidV5('expense-tracker:default:$entity:$localId');

final RegExp _uuidRe = RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$', caseSensitive: false);
bool isUuid(String? s) => s != null && _uuidRe.hasMatch(s);

/// SQLite expression producing a random UUID v4 (used inside triggers, so the
/// native quick-add bubble gets UIDs too).
const String kSqlUuid = "lower(hex(randomblob(4)) || '-' || hex(randomblob(2)) || '-4' || "
    "substr(hex(randomblob(2)), 2) || '-' || substr('89ab', 1 + (abs(random()) % 4), 1) || "
    "substr(hex(randomblob(2)), 2) || '-' || hex(randomblob(6)))";

/// SQLite expression for the current time in epoch milliseconds.
const String kSqlNowMs = "CAST(ROUND((julianday('now') - 2440587.5) * 86400000) AS INTEGER)";
