import crypto from 'node:crypto';

function normFont(value) {
  if (value === null || value === undefined || value === '') return 'MaterialIcons';
  return String(value);
}

function normInt(value, fallback = 0) {
  if (value === null || value === undefined) return fallback;
  const n = Number(value);
  return Number.isFinite(n) ? Math.trunc(n) : fallback;
}

function normNullableInt(value) {
  if (value === null || value === undefined) return null;
  const n = Number(value);
  return Number.isFinite(n) ? Math.trunc(n) : null;
}

function normBool(value, fallback = false) {
  if (value === true || value === 1 || value === '1' || value === 'true') return true;
  if (value === false || value === 0 || value === '0' || value === 'false') return false;
  return fallback;
}

function normStr(value, fallback = '') {
  if (value === null || value === undefined) return fallback;
  return String(value);
}

function normNullableStr(value) {
  if (value === null || value === undefined || value === '') return null;
  return String(value);
}

/**
 * Produces a deterministic canonical business object per entity.
 * Volatile sync metadata (localId, version, syncUpdatedAt, lastMutationId, workspaceId)
 * is strictly excluded so local SQLite and cloud MongoDB hashes match identically.
 */
export function canonicalizeRecord(entity, record, refMaps = null) {
  const r = record || {};
  const isDeleted = normBool(r.is_deleted ?? r.isDeleted, false);

  switch (entity) {
    case 'account':
      return {
        balance_mode: normStr(r.balance_mode ?? r.balanceMode, 'overall'),
        color_value: normInt(r.color_value ?? r.colorValue, 0xff6366f1),
        created_at: normInt(r.created_at ?? r.createdAtMs, 0),
        icon_code: normInt(r.icon_code ?? r.iconCode, 0xe040),
        icon_font_family: normFont(r.icon_font_family ?? r.iconFontFamily),
        is_credit_card: normBool(r.is_credit_card ?? r.isCreditCard, false),
        is_default: normBool(r.is_default ?? r.isDefault, false),
        is_deleted: isDeleted,
        name: normStr(r.name, '').trim(),
        opening_balance: normInt(r.opening_balance ?? r.openingBalance, 0),
        uid: normStr(r.uid, ''),
        updated_at: normInt(r.updated_at ?? r.updatedAtMs, 0),
      };

    case 'category':
      return {
        color_value: normInt(r.color_value ?? r.colorValue, 0xff607d8b),
        created_at: normInt(r.created_at ?? r.createdAtMs, 0),
        icon_code: normInt(r.icon_code ?? r.iconCode, 0xe3f4),
        icon_font_family: normFont(r.icon_font_family ?? r.iconFontFamily),
        is_default: normBool(r.is_default ?? r.isDefault, false),
        is_deleted: isDeleted,
        monthly_budget: normNullableInt(r.monthly_budget ?? r.monthlyBudget),
        name: normStr(r.name, '').trim(),
        sort_order: normInt(r.sort_order ?? r.sortOrder, 0),
        type: normStr(r.type, 'expense'),
        uid: normStr(r.uid, ''),
        updated_at: normInt(r.updated_at ?? r.updatedAtMs ?? r.created_at ?? r.createdAtMs, 0),
      };

    case 'expense': {
      const catUid =
        normNullableStr(r.category_uid ?? r.categoryUid) ??
        (refMaps?.category && r.categoryId != null ? refMaps.category.get(r.categoryId) ?? null : null);
      const acctUid =
        normNullableStr(r.account_uid ?? r.accountUid) ??
        (refMaps?.account && r.accountId != null ? refMaps.account.get(r.accountId) ?? null : null);
      return {
        account_uid: acctUid,
        amount: normInt(r.amount, 0),
        category_uid: catUid ?? '',
        created_at: normInt(r.created_at ?? r.createdAtMs, 0),
        date: normStr(r.date, ''),
        is_deleted: isDeleted,
        note: normStr(r.note, ''),
        time: normStr(r.time, '00:00'),
        uid: normStr(r.uid, ''),
        updated_at: normInt(r.updated_at ?? r.updatedAtMs, 0),
      };
    }

    case 'income': {
      const acctUid =
        normNullableStr(r.account_uid ?? r.accountUid) ??
        (refMaps?.account && r.accountId != null ? refMaps.account.get(r.accountId) ?? null : null);
      const catUid =
        normNullableStr(r.category_uid ?? r.categoryUid) ??
        (refMaps?.category && r.categoryId != null ? refMaps.category.get(r.categoryId) ?? null : null);
      return {
        account_uid: acctUid ?? '',
        amount: normInt(r.amount, 0),
        category_uid: catUid,
        created_at: normInt(r.created_at ?? r.createdAtMs, 0),
        date: normStr(r.date, ''),
        is_deleted: isDeleted,
        source_or_note: normStr(r.source_or_note ?? r.sourceOrNote, ''),
        time: normStr(r.time, '00:00'),
        uid: normStr(r.uid, ''),
        updated_at: normInt(r.updated_at ?? r.updatedAtMs, 0),
      };
    }

    case 'transfer': {
      const fromUid =
        normNullableStr(r.from_account_uid ?? r.fromAccountUid) ??
        (refMaps?.account && r.fromAccountId != null ? refMaps.account.get(r.fromAccountId) ?? null : null);
      const toUid =
        normNullableStr(r.to_account_uid ?? r.toAccountUid) ??
        (refMaps?.account && r.toAccountId != null ? refMaps.account.get(r.toAccountId) ?? null : null);
      return {
        amount: normInt(r.amount, 0),
        created_at: normInt(r.created_at ?? r.createdAtMs, 0),
        date: normStr(r.date, ''),
        from_account_uid: fromUid ?? '',
        is_deleted: isDeleted,
        note: normStr(r.note, ''),
        time: normStr(r.time, '00:00'),
        to_account_uid: toUid ?? '',
        uid: normStr(r.uid, ''),
        updated_at: normInt(r.updated_at ?? r.updatedAtMs, 0),
      };
    }

    case 'setting':
      return {
        is_deleted: isDeleted,
        key: normStr(r.key ?? r.uid, ''),
        updated_at: normInt(r.updated_at ?? r.updatedAtMs, 0),
        value: normStr(r.value, ''),
      };

    default:
      throw new Error(`Unsupported entity for canonical checksum: ${entity}`);
  }
}

export function stableStringify(value) {
  if (value === null || typeof value !== 'object') {
    return JSON.stringify(value);
  }
  if (Array.isArray(value)) {
    return `[${value.map((v) => stableStringify(v)).join(',')}]`;
  }
  const keys = Object.keys(value).sort();
  return `{${keys.map((k) => `${JSON.stringify(k)}:${stableStringify(value[k])}`).join(',')}}`;
}

export function computeRecordChecksum(entity, record, refMaps = null) {
  const canonical = canonicalizeRecord(entity, record, refMaps);
  const json = stableStringify(canonical);
  return crypto.createHash('sha256').update(json, 'utf8').digest('hex');
}
