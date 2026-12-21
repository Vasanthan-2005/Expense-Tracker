import 'dart:convert';

import 'package:crypto/crypto.dart';

/// Deterministic canonical business-content checksum helper.
/// Matches `backend/src/sync/checksum.js` byte-for-byte.
class SyncChecksum {
  static String _normFont(dynamic value) {
    if (value == null) return 'MaterialIcons';
    final s = value.toString();
    return s.isEmpty ? 'MaterialIcons' : s;
  }

  static int _normInt(dynamic value, [int fallback = 0]) {
    if (value == null) return fallback;
    if (value is int) return value;
    if (value is num) return value.isFinite ? value.truncate() : fallback;
    final parsed = num.tryParse(value.toString());
    return parsed != null && parsed.isFinite ? parsed.truncate() : fallback;
  }

  static int? _normNullableInt(dynamic value) {
    if (value == null) return null;
    if (value is int) return value;
    if (value is num) return value.isFinite ? value.truncate() : null;
    final parsed = num.tryParse(value.toString());
    return parsed != null && parsed.isFinite ? parsed.truncate() : null;
  }

  static bool _normBool(dynamic value, [bool fallback = false]) {
    if (value is bool) return value;
    if (value == 1 || value == '1' || value == 'true') return true;
    if (value == 0 || value == '0' || value == 'false') return false;
    return fallback;
  }

  static String _normStr(dynamic value, [String fallback = '']) {
    if (value == null) return fallback;
    return value.toString();
  }

  static String? _normNullableStr(dynamic value) {
    if (value == null) return null;
    final s = value.toString();
    return s.isEmpty ? null : s;
  }

  /// Excludes volatile sync metadata (`id`, `server_version`, `last_synced_checksum`, `mutation_id`)
  /// so SQLite rows and MongoDB documents produce identical canonical SHA-256 digests.
  static Map<String, dynamic> canonicalizeRecord(
    String entity,
    Map<String, dynamic> r, {
    Map<int, String>? accountUidById,
    Map<int, String>? categoryUidById,
  }) {
    final isDeleted = _normBool(r['is_deleted'] ?? r['isDeleted'], false);

    switch (entity) {
      case 'account':
        return {
          'balance_mode': _normStr(r['balance_mode'] ?? r['balanceMode'], 'overall'),
          'color_value': _normInt(r['color_value'] ?? r['colorValue'], 0xff6366f1),
          'created_at': _normInt(r['created_at'] ?? r['createdAtMs'], 0),
          'icon_code': _normInt(r['icon_code'] ?? r['iconCode'], 0xe040),
          'icon_font_family': _normFont(r['icon_font_family'] ?? r['iconFontFamily']),
          'is_credit_card': _normBool(r['is_credit_card'] ?? r['isCreditCard'], false),
          'is_default': _normBool(r['is_default'] ?? r['isDefault'], false),
          'is_deleted': isDeleted,
          'name': _normStr(r['name'], '').trim(),
          'opening_balance': _normInt(r['opening_balance'] ?? r['openingBalance'], 0),
          'uid': _normStr(r['uid'], ''),
          'updated_at': _normInt(r['updated_at'] ?? r['updatedAtMs'], 0),
        };

      case 'category':
        return {
          'color_value': _normInt(r['color_value'] ?? r['colorValue'], 0xff607d8b),
          'created_at': _normInt(r['created_at'] ?? r['createdAtMs'], 0),
          'icon_code': _normInt(r['icon_code'] ?? r['iconCode'], 0xe3f4),
          'icon_font_family': _normFont(r['icon_font_family'] ?? r['iconFontFamily']),
          'is_default': _normBool(r['is_default'] ?? r['isDefault'], false),
          'is_deleted': isDeleted,
          'monthly_budget': _normNullableInt(r['monthly_budget'] ?? r['monthlyBudget']),
          'name': _normStr(r['name'], '').trim(),
          'sort_order': _normInt(r['sort_order'] ?? r['sortOrder'], 0),
          'type': _normStr(r['type'], 'expense'),
          'uid': _normStr(r['uid'], ''),
          'updated_at': _normInt(r['updated_at'] ?? r['updatedAtMs'] ?? r['created_at'] ?? r['createdAtMs'], 0),
        };

      case 'expense':
        final catId = _normNullableInt(r['category_id'] ?? r['categoryId']);
        final acctId = _normNullableInt(r['account_id'] ?? r['accountId']);
        final catUid = _normNullableStr(r['category_uid'] ?? r['categoryUid']) ??
            (catId != null && categoryUidById != null ? categoryUidById[catId] : null);
        final acctUid = _normNullableStr(r['account_uid'] ?? r['accountUid']) ??
            (acctId != null && accountUidById != null ? accountUidById[acctId] : null);
        return {
          'account_uid': acctUid,
          'amount': _normInt(r['amount'], 0),
          'category_uid': catUid ?? '',
          'created_at': _normInt(r['created_at'] ?? r['createdAtMs'], 0),
          'date': _normStr(r['date'], ''),
          'is_deleted': isDeleted,
          'note': _normStr(r['note'], ''),
          'time': _normStr(r['time'], '00:00'),
          'uid': _normStr(r['uid'], ''),
          'updated_at': _normInt(r['updated_at'] ?? r['updatedAtMs'], 0),
        };

      case 'income':
        final acctId = _normNullableInt(r['account_id'] ?? r['accountId']);
        final catId = _normNullableInt(r['category_id'] ?? r['categoryId']);
        final acctUid = _normNullableStr(r['account_uid'] ?? r['accountUid']) ??
            (acctId != null && accountUidById != null ? accountUidById[acctId] : null);
        final catUid = _normNullableStr(r['category_uid'] ?? r['categoryUid']) ??
            (catId != null && categoryUidById != null ? categoryUidById[catId] : null);
        return {
          'account_uid': acctUid ?? '',
          'amount': _normInt(r['amount'], 0),
          'category_uid': catUid,
          'created_at': _normInt(r['created_at'] ?? r['createdAtMs'], 0),
          'date': _normStr(r['date'], ''),
          'is_deleted': isDeleted,
          'source_or_note': _normStr(r['source_or_note'] ?? r['sourceOrNote'], ''),
          'time': _normStr(r['time'], '00:00'),
          'uid': _normStr(r['uid'], ''),
          'updated_at': _normInt(r['updated_at'] ?? r['updatedAtMs'], 0),
        };

      case 'transfer':
        final fromId = _normNullableInt(r['from_account_id'] ?? r['fromAccountId']);
        final toId = _normNullableInt(r['to_account_id'] ?? r['toAccountId']);
        final fromUid = _normNullableStr(r['from_account_uid'] ?? r['fromAccountUid']) ??
            (fromId != null && accountUidById != null ? accountUidById[fromId] : null);
        final toUid = _normNullableStr(r['to_account_uid'] ?? r['toAccountUid']) ??
            (toId != null && accountUidById != null ? accountUidById[toId] : null);
        return {
          'amount': _normInt(r['amount'], 0),
          'created_at': _normInt(r['created_at'] ?? r['createdAtMs'], 0),
          'date': _normStr(r['date'], ''),
          'from_account_uid': fromUid ?? '',
          'is_deleted': isDeleted,
          'note': _normStr(r['note'], ''),
          'time': _normStr(r['time'], '00:00'),
          'to_account_uid': toUid ?? '',
          'uid': _normStr(r['uid'], ''),
          'updated_at': _normInt(r['updated_at'] ?? r['updatedAtMs'], 0),
        };

      case 'setting':
        return {
          'is_deleted': isDeleted,
          'key': _normStr(r['key'] ?? r['uid'], ''),
          'updated_at': _normInt(r['updated_at'] ?? r['updatedAtMs'], 0),
          'value': _normStr(r['value'], ''),
        };

      default:
        throw ArgumentError('Unsupported entity for canonical checksum: $entity');
    }
  }

  static String stableStringify(dynamic value) {
    if (value == null || value is! Object || (value is! Map && value is! List)) {
      return jsonEncode(value);
    }
    if (value is List) {
      return '[${value.map(stableStringify).join(',')}]';
    }
    final map = value as Map;
    final keys = map.keys.map((k) => k.toString()).toList()..sort();
    final parts = keys.map((k) => '${jsonEncode(k)}:${stableStringify(map[k])}');
    return '{${parts.join(',')}}';
  }

  static String computeRecordChecksum(
    String entity,
    Map<String, dynamic> record, {
    Map<int, String>? accountUidById,
    Map<int, String>? categoryUidById,
  }) {
    final canonical = canonicalizeRecord(
      entity,
      record,
      accountUidById: accountUidById,
      categoryUidById: categoryUidById,
    );
    final json = stableStringify(canonical);
    return sha256.convert(utf8.encode(json)).toString();
  }
}
