import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

/// Must match `UID_NAMESPACE` in backend/src/sync/uids.js.
const String kUidNamespace = '6f8a3c1e-9b2d-4e5f-8a7b-1c2d3e4f5a6b';

final Random _random = Random.secure();
int _lastV7Ms = 0;
int _v7Seq = 0;

String _format(List<int> b) {
  final h = b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
  return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-'
      '${h.substring(16, 20)}-${h.substring(20, 32)}';
}

/// Monotonic RFC 9562 UUID v7 (48-bit millisecond timestamp + 12-bit monotonic sequence + 62 random bits).
/// Permanent record identity on creation and historical migration.
String uuidV7([int? epochMs]) {
  var nowMs = epochMs ?? DateTime.now().millisecondsSinceEpoch;
  if (nowMs <= _lastV7Ms) {
    _v7Seq = (_v7Seq + 1) & 0x0fff;
    if (_v7Seq == 0) nowMs = _lastV7Ms + 1;
  } else {
    _v7Seq = _random.nextInt(256);
  }
  _lastV7Ms = nowMs;

  final b = List<int>.generate(16, (_) => _random.nextInt(256));
  b[0] = (nowMs >> 40) & 0xff;
  b[1] = (nowMs >> 32) & 0xff;
  b[2] = (nowMs >> 24) & 0xff;
  b[3] = (nowMs >> 16) & 0xff;
  b[4] = (nowMs >> 8) & 0xff;
  b[5] = nowMs & 0xff;

  b[6] = 0x70 | ((_v7Seq >> 8) & 0x0f);
  b[7] = _v7Seq & 0xff;
  b[8] = (b[8] & 0x3f) | 0x80;
  return _format(b);
}

/// Random RFC 4122 version-4 UUID (used for idempotency keys / legacy compatibility).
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

/// Legacy deterministic default UID kept only for adopting pre-overhaul records.
String defaultUid(String entity, int localId) => uuidV5('expense-tracker:default:$entity:$localId');

final RegExp _uuidRe = RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$', caseSensitive: false);
final RegExp _uuidV7Re = RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$', caseSensitive: false);

bool isUuid(String? s) => s != null && _uuidRe.hasMatch(s);
bool isUuidV7(String? s) => s != null && _uuidV7Re.hasMatch(s);

/// SQLite expression producing an RFC 9562 UUID v7 (used inside triggers so
/// native Android quick-add inserts receive valid UUID v7s immediately).
const String kSqlUuid = "lower("
    "substr(printf('%012x', CAST(ROUND((julianday('now') - 2440587.5) * 86400000) AS INTEGER)), 1, 8) || '-' || "
    "substr(printf('%012x', CAST(ROUND((julianday('now') - 2440587.5) * 86400000) AS INTEGER)), 9, 4) || '-7' || "
    "substr(hex(randomblob(2)), 2) || '-' || "
    "substr('89ab', 1 + (abs(random()) % 4), 1) || "
    "substr(hex(randomblob(2)), 2) || '-' || hex(randomblob(6)))";

/// SQLite expression for the current time in epoch milliseconds.
const String kSqlNowMs = "CAST(ROUND((julianday('now') - 2440587.5) * 86400000) AS INTEGER)";
