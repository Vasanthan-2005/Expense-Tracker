import { env } from '../config/env.js';
import { Account } from '../models/Account.js';
import { Category } from '../models/Category.js';
import { Expense } from '../models/Expense.js';
import { Income } from '../models/Income.js';
import { Setting } from '../models/Setting.js';
import { SyncState } from '../models/SyncState.js';
import { SyncTombstone } from '../models/SyncTombstone.js';
import { Transfer } from '../models/Transfer.js';
import { computeRecordChecksum } from '../sync/checksum.js';
import { removeDeletedRecords } from '../sync/removeDeleted.js';
import { isUuid, uuidv7 } from '../sync/uids.js';
import { runInTransaction, sessionOpts } from '../utils/transaction.js';

function num(val, fallback = 0) {
  if (val === null || val === undefined || val === '') return fallback;
  const parsed = Number(val);
  return Number.isFinite(parsed) ? parsed : fallback;
}

function nullableNum(val) {
  if (val === null || val === undefined || val === '') return null;
  const parsed = Number(val);
  return Number.isFinite(parsed) ? parsed : null;
}

function bool(val, fallback = false) {
  if (typeof val === 'boolean') return val;
  if (val === 1 || val === '1' || val === 'true') return true;
  if (val === 0 || val === '0' || val === 'false') return false;
  return fallback;
}

export function normalizeAccountPayload(raw, fallbackLocalId) {
  const localId = num(raw.localId ?? raw.id ?? fallbackLocalId);
  const name = String(raw.name ?? '').trim() || 'Account';
  const isCreditCard =
    bool(raw.isCreditCard ?? raw.is_credit_card, false) ||
    name.toLowerCase().includes('credit card');

  return {
    localId,
    name,
    openingBalance: Math.round(num(raw.openingBalance ?? raw.opening_balance, 0)),
    iconCode: num(raw.iconCode ?? raw.icon_code, 0xe040),
    iconFontFamily: raw.iconFontFamily ?? raw.icon_font_family ?? 'MaterialIcons',
    colorValue: num(raw.colorValue ?? raw.color_value, 0xff6366f1),
    isDefault: bool(raw.isDefault ?? raw.is_default, false),
    balanceMode: (raw.balanceMode ?? raw.balance_mode) === 'monthly' ? 'monthly' : 'overall',
    isCreditCard,
    createdAtMs: num(raw.createdAtMs ?? raw.created_at, Date.now()),
    updatedAtMs: num(raw.updatedAtMs ?? raw.updated_at, Date.now()),
  };
}

export function normalizeCategoryPayload(raw, fallbackLocalId) {
  const localId = num(raw.localId ?? raw.id ?? fallbackLocalId);
  const type = raw.type === 'income' ? 'income' : 'expense';
  return {
    localId,
    name: String(raw.name ?? '').trim() || 'Category',
    iconCode: num(raw.iconCode ?? raw.icon_code, 0xe3f4),
    iconFontFamily: raw.iconFontFamily ?? raw.icon_font_family ?? 'MaterialIcons',
    colorValue: num(raw.colorValue ?? raw.color_value, 0xff607d8b),
    isDefault: bool(raw.isDefault ?? raw.is_default, false),
    monthlyBudget: nullableNum(raw.monthlyBudget ?? raw.monthly_budget),
    sortOrder: num(raw.sortOrder ?? raw.sort_order, 0),
    type,
    createdAtMs: num(raw.createdAtMs ?? raw.created_at, Date.now()),
    updatedAtMs: num(raw.updatedAtMs ?? raw.updated_at, Date.now()),
  };
}

export function normalizeExpensePayload(raw, fallbackLocalId) {
  const localId = num(raw.localId ?? raw.id ?? fallbackLocalId);
  return {
    localId,
    amount: Math.max(1, Math.round(num(raw.amount, 0))),
    categoryId: num(raw.categoryId ?? raw.category_id, 1),
    accountId: num(raw.accountId ?? raw.account_id, 2),
    note: raw.note != null ? String(raw.note) : '',
    date: String(raw.date ?? new Date().toISOString().slice(0, 10)).slice(0, 10),
    time: String(raw.time ?? '00:00'),
    createdAtMs: num(raw.createdAtMs ?? raw.created_at, Date.now()),
    updatedAtMs: num(raw.updatedAtMs ?? raw.updated_at, Date.now()),
  };
}

export function normalizeIncomePayload(raw, fallbackLocalId) {
  const localId = num(raw.localId ?? raw.id ?? fallbackLocalId);
  return {
    localId,
    amount: Math.max(1, Math.round(num(raw.amount, 0))),
    accountId: num(raw.accountId ?? raw.account_id, 2),
    categoryId: nullableNum(raw.categoryId ?? raw.category_id),
    sourceOrNote: raw.sourceOrNote ?? raw.source_or_note ?? '',
    date: String(raw.date ?? new Date().toISOString().slice(0, 10)).slice(0, 10),
    time: String(raw.time ?? '00:00'),
    createdAtMs: num(raw.createdAtMs ?? raw.created_at, Date.now()),
    updatedAtMs: num(raw.updatedAtMs ?? raw.updated_at, Date.now()),
  };
}

export function normalizeTransferPayload(raw, fallbackLocalId) {
  const localId = num(raw.localId ?? raw.id ?? fallbackLocalId);
  return {
    localId,
    amount: Math.max(1, Math.round(num(raw.amount, 0))),
    fromAccountId: num(raw.fromAccountId ?? raw.from_account_id, 1),
    toAccountId: num(raw.toAccountId ?? raw.to_account_id, 2),
    note: raw.note != null ? String(raw.note) : '',
    date: String(raw.date ?? new Date().toISOString().slice(0, 10)).slice(0, 10),
    time: String(raw.time ?? '00:00'),
    createdAtMs: num(raw.createdAtMs ?? raw.created_at, Date.now()),
    updatedAtMs: num(raw.updatedAtMs ?? raw.updated_at, Date.now()),
  };
}

const ENTITY_TO_MODEL = {
  expense: Expense,
  income: Income,
  transfer: Transfer,
  account: Account,
  category: Category,
  setting: Setting,
};

function resolveUid(raw, existingDoc) {
  if (existingDoc?.uid && isUuid(existingDoc.uid)) return existingDoc.uid;
  const candidate = raw?.uid ? String(raw.uid).trim().toLowerCase() : '';
  return isUuid(candidate) ? candidate : uuidv7();
}

function retentionDate() {
  return new Date(Date.now() + env.tombstoneRetentionDays * 86400_000);
}

async function softDeleteLegacy(Model, entity, workspaceId, filter, session) {
  const opts = sessionOpts(session);
  const existing = await Model.findOne({ workspaceId, ...filter, isDeleted: { $ne: true } }, null, opts).lean();
  if (!existing) return false;
  const now = new Date();
  const uid = existing.uid || (entity === 'setting' ? existing.key : String(existing.localId || uuidv7()));
  const nextVersion = (existing.version || 1) + 1;
  await Model.updateOne(
    { _id: existing._id },
    {
      $set: {
        isDeleted: true,
        deletedAt: now,
        deletedBy: 'legacy_sync',
        deletionReason: 'legacy_sync_delete',
        retentionUntil: retentionDate(),
        version: nextVersion,
        syncUpdatedAt: now,
      },
    },
    opts,
  );
  await SyncTombstone.findOneAndUpdate(
    { workspaceId, entity, uid },
    {
      $set: {
        workspaceId,
        entity,
        uid,
        localId: existing.localId ?? null,
        version: nextVersion,
        checksum: existing.checksum || '',
        deletedAt: now,
        deletedBy: 'legacy_sync',
        deletionReason: 'legacy_sync_delete',
        retentionUntil: retentionDate(),
        restoredAt: null,
        syncUpdatedAt: now,
        snapshot: existing,
      },
    },
    sessionOpts(session, { upsert: true }),
  );
  await removeDeletedRecords(Model, entity, { _id: existing._id }, session);
  return true;
}

async function safeUpsertLegacy(Model, entity, workspaceId, filter, doc, session) {
  const opts = sessionOpts(session);
  const existing = await Model.findOne({ workspaceId, ...filter }, null, opts).lean();
  // Never let legacy v1 clobber a record managed or deleted by v2 sync.
  if (existing?.isDeleted || existing?.lastMutationId) {
    return;
  }
  const uid = entity === 'setting' ? undefined : resolveUid(doc, existing);
  if (uid) {
    const tomb = await SyncTombstone.findOne({ workspaceId, entity, uid, restoredAt: null }, null, opts).lean();
    if (tomb) return;
  }
  // These phones know a record only by its local id: a deleted one must not come back.
  if (!existing && filter.localId != null && (await SyncTombstone.exists({ workspaceId, entity, localId: filter.localId }).session(session))) {
    return;
  }
  const now = new Date();
  const version = existing ? (existing.version || 1) + 1 : 1;
  const fields = {
    ...doc,
    workspaceId,
    ...(uid ? { uid } : {}),
    isDeleted: false,
    deletedAt: null,
    deletedBy: null,
    deletionReason: null,
    version,
    syncUpdatedAt: now,
  };
  fields.checksum = computeRecordChecksum(entity, fields);
  await Model.findOneAndUpdate(
    { workspaceId, ...filter },
    { $set: fields },
    sessionOpts(session, { upsert: true, returnDocument: 'after' }),
  );
}

export async function applySyncOperation(workspaceId, item, session = null) {
  const { entityType, entityKey, operation, payload = {} } = item;
  const localId = nullableNum(payload?.id ?? payload?.localId ?? entityKey);
  const opts = sessionOpts(session);

  switch (entityType) {
    case 'expense': {
      if (operation === 'delete') {
        await softDeleteLegacy(Expense, 'expense', workspaceId, { localId }, session);
        return;
      }
      const doc = normalizeExpensePayload(payload, localId);
      await safeUpsertLegacy(Expense, 'expense', workspaceId, { localId: doc.localId }, { ...doc, uid: payload?.uid }, session);
      return;
    }

    case 'income': {
      if (operation === 'delete') {
        await softDeleteLegacy(Income, 'income', workspaceId, { localId }, session);
        return;
      }
      const doc = normalizeIncomePayload(payload, localId);
      await safeUpsertLegacy(Income, 'income', workspaceId, { localId: doc.localId }, { ...doc, uid: payload?.uid }, session);
      return;
    }

    case 'transfer': {
      if (operation === 'delete') {
        await softDeleteLegacy(Transfer, 'transfer', workspaceId, { localId }, session);
        return;
      }
      const doc = normalizeTransferPayload(payload, localId);
      await safeUpsertLegacy(Transfer, 'transfer', workspaceId, { localId: doc.localId }, { ...doc, uid: payload?.uid }, session);
      return;
    }

    case 'account': {
      if (operation === 'delete') {
        const fallbackId = nullableNum(payload?.fallback_account_id ?? payload?.fallbackAccountId);
        if (fallbackId != null && localId != null) {
          await Expense.updateMany({ workspaceId, accountId: localId, isDeleted: { $ne: true } }, { $set: { accountId: fallbackId } }, opts);
          await Income.updateMany({ workspaceId, accountId: localId, isDeleted: { $ne: true } }, { $set: { accountId: fallbackId } }, opts);
          const trs = await Transfer.find({ workspaceId, $or: [{ fromAccountId: localId }, { toAccountId: localId }], isDeleted: { $ne: true } }, null, opts).lean();
          for (const tr of trs) {
            await softDeleteLegacy(Transfer, 'transfer', workspaceId, { _id: tr._id }, session);
          }
        }
        await softDeleteLegacy(Account, 'account', workspaceId, { localId }, session);
        return;
      }
      if (operation === 'set_default') {
        await Account.updateMany({ workspaceId, isDeleted: { $ne: true } }, { $set: { isDefault: false } }, opts);
        await Account.updateOne(
          { workspaceId, localId, isDeleted: { $ne: true } },
          { $set: { isDefault: true, updatedAtMs: Date.now(), syncUpdatedAt: new Date() } },
          opts,
        );
        return;
      }
      if (operation === 'balance_mode') {
        const balanceMode = payload.balance_mode === 'monthly' ? 'monthly' : 'overall';
        await Account.updateOne(
          { workspaceId, localId, isDeleted: { $ne: true } },
          { $set: { balanceMode, updatedAtMs: Date.now(), syncUpdatedAt: new Date() } },
          opts,
        );
        return;
      }
      const doc = normalizeAccountPayload(payload, localId);
      if (doc.isDefault) {
        await Account.updateMany(
          { workspaceId, localId: { $ne: doc.localId }, isDeleted: { $ne: true } },
          { $set: { isDefault: false } },
          opts,
        );
      }
      await safeUpsertLegacy(Account, 'account', workspaceId, { localId: doc.localId }, { ...doc, uid: payload?.uid }, session);
      return;
    }

    case 'category': {
      if (operation === 'delete') {
        const fallbackId = nullableNum(payload?.fallback_category_id ?? payload?.fallbackCategoryId);
        const catType = payload?.category_type === 'income' ? 'income' : 'expense';
        if (fallbackId != null && localId != null) {
          if (catType === 'income') {
            await Income.updateMany({ workspaceId, categoryId: localId, isDeleted: { $ne: true } }, { $set: { categoryId: fallbackId } }, opts);
          } else {
            await Expense.updateMany({ workspaceId, categoryId: localId, isDeleted: { $ne: true } }, { $set: { categoryId: fallbackId } }, opts);
          }
        }
        await softDeleteLegacy(Category, 'category', workspaceId, { localId }, session);
        return;
      }
      if (operation === 'budget') {
        const monthlyBudget = nullableNum(payload?.monthly_budget ?? payload?.monthlyBudget);
        await Category.updateOne(
          { workspaceId, localId, isDeleted: { $ne: true } },
          { $set: { monthlyBudget, updatedAtMs: Date.now(), syncUpdatedAt: new Date() } },
          opts,
        );
        return;
      }
      if (operation === 'reorder') {
        const orders = Array.isArray(payload?.orders) ? payload.orders : [];
        for (const o of orders) {
          await Category.updateOne(
            { workspaceId, localId: num(o.id), isDeleted: { $ne: true } },
            { $set: { sortOrder: num(o.sort_order ?? o.sortOrder), updatedAtMs: Date.now(), syncUpdatedAt: new Date() } },
            opts,
          );
        }
        return;
      }
      const doc = normalizeCategoryPayload(payload, localId);
      await safeUpsertLegacy(Category, 'category', workspaceId, { localId: doc.localId }, { ...doc, uid: payload?.uid }, session);
      return;
    }

    case 'setting': {
      const key = String(payload?.key ?? entityKey ?? '').trim();
      if (!key) return;
      if (operation === 'delete') {
        await softDeleteLegacy(Setting, 'setting', workspaceId, { key }, session);
        return;
      }
      const value = payload?.value != null ? String(payload.value) : '';
      await safeUpsertLegacy(Setting, 'setting', workspaceId, { key }, { key, value, updatedAtMs: Date.now() }, session);
      return;
    }

    case 'workspace': {
      if (operation === 'clear_all') {
        for (const [ent, Model] of Object.entries(ENTITY_TO_MODEL)) {
          const docs = await Model.find({ workspaceId, isDeleted: { $ne: true } }, null, opts).lean();
          for (const d of docs) {
            await softDeleteLegacy(Model, ent, workspaceId, { _id: d._id }, session);
          }
        }
      }
      return;
    }

    default:
      throw new Error(`Unsupported entityType: ${entityType}`);
  }
}

export async function processSyncBatch(workspaceId, items) {
  const processedQueueIds = [];
  const failed = [];

  for (const item of items) {
    try {
      await runInTransaction((session) => applySyncOperation(workspaceId, item, session));
      if (item.queueId !== undefined && item.queueId !== null) {
        processedQueueIds.push(item.queueId);
      }
    } catch (error) {
      failed.push({
        queueId: item.queueId ?? null,
        entityType: item.entityType,
        entityKey: item.entityKey,
        error: error.message || 'Sync item failed',
      });
    }
  }

  await SyncState.findOneAndUpdate(
    { workspaceId },
    {
      $set: {
        lastPushAt: new Date(),
        lastClientPlatform: 'mobile',
      },
      $inc: {
        totalBatchesProcessed: 1,
        totalItemsProcessed: processedQueueIds.length,
      },
    },
    { upsert: true },
  );

  return { processedQueueIds, failed };
}

export async function processSnapshotSync(workspaceId, snapshot) {
  const {
    accounts = [],
    categories = [],
    expenses = [],
    incomes = [],
    transfers = [],
    settings = [],
    replaceAll = false,
  } = snapshot;

  return runInTransaction(async (session) => {
    if (replaceAll) {
      await applySyncOperation(workspaceId, { entityType: 'workspace', operation: 'clear_all' }, session);
    }

    for (const raw of accounts) {
      const doc = normalizeAccountPayload(raw);
      await safeUpsertLegacy(Account, 'account', workspaceId, { localId: doc.localId }, { ...doc, uid: raw?.uid }, session);
    }
    for (const raw of categories) {
      const doc = normalizeCategoryPayload(raw);
      await safeUpsertLegacy(Category, 'category', workspaceId, { localId: doc.localId }, { ...doc, uid: raw?.uid }, session);
    }
    for (const raw of expenses) {
      const doc = normalizeExpensePayload(raw);
      await safeUpsertLegacy(Expense, 'expense', workspaceId, { localId: doc.localId }, { ...doc, uid: raw?.uid }, session);
    }
    for (const raw of incomes) {
      const doc = normalizeIncomePayload(raw);
      await safeUpsertLegacy(Income, 'income', workspaceId, { localId: doc.localId }, { ...doc, uid: raw?.uid }, session);
    }
    for (const raw of transfers) {
      const doc = normalizeTransferPayload(raw);
      await safeUpsertLegacy(Transfer, 'transfer', workspaceId, { localId: doc.localId }, { ...doc, uid: raw?.uid }, session);
    }
    for (const s of settings) {
      await safeUpsertLegacy(
        Setting,
        'setting',
        workspaceId,
        { key: String(s.key) },
        { key: String(s.key), value: String(s.value ?? ''), updatedAtMs: Date.now() },
        session,
      );
    }

    const totalSynced =
      accounts.length +
      categories.length +
      expenses.length +
      incomes.length +
      transfers.length +
      settings.length;

    await SyncState.findOneAndUpdate(
      { workspaceId },
      {
        $set: { lastPushAt: new Date(), lastClientPlatform: 'mobile' },
        $inc: { totalBatchesProcessed: 1, totalItemsProcessed: totalSynced },
      },
      sessionOpts(session, { upsert: true }),
    );

    return {
      counts: {
        accounts: accounts.length,
        categories: categories.length,
        expenses: expenses.length,
        incomes: incomes.length,
        transfers: transfers.length,
        settings: settings.length,
      },
    };
  });
}
