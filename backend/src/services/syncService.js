import { Account } from '../models/Account.js';
import { Category } from '../models/Category.js';
import { Expense } from '../models/Expense.js';
import { Income } from '../models/Income.js';
import { Transfer } from '../models/Transfer.js';
import { Setting } from '../models/Setting.js';
import { SyncState } from '../models/SyncState.js';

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

export async function applySyncOperation(workspaceId, item) {
  const { entityType, entityKey, operation, payload = {} } = item;
  const localId = nullableNum(payload?.id ?? payload?.localId ?? entityKey);

  switch (entityType) {
    case 'expense': {
      if (operation === 'delete') {
        await Expense.deleteOne({ workspaceId, localId });
        return;
      }
      const doc = normalizeExpensePayload(payload, localId);
      await Expense.findOneAndUpdate(
        { workspaceId, localId: doc.localId },
        { $set: { ...doc, workspaceId } },
        { upsert: true, returnDocument: 'after' }
      );
      return;
    }

    case 'income': {
      if (operation === 'delete') {
        await Income.deleteOne({ workspaceId, localId });
        return;
      }
      const doc = normalizeIncomePayload(payload, localId);
      await Income.findOneAndUpdate(
        { workspaceId, localId: doc.localId },
        { $set: { ...doc, workspaceId } },
        { upsert: true, returnDocument: 'after' }
      );
      return;
    }

    case 'transfer': {
      if (operation === 'delete') {
        await Transfer.deleteOne({ workspaceId, localId });
        return;
      }
      const doc = normalizeTransferPayload(payload, localId);
      await Transfer.findOneAndUpdate(
        { workspaceId, localId: doc.localId },
        { $set: { ...doc, workspaceId } },
        { upsert: true, returnDocument: 'after' }
      );
      return;
    }

    case 'account': {
      if (operation === 'delete') {
        const fallbackId = nullableNum(payload?.fallback_account_id ?? payload?.fallbackAccountId);
        if (fallbackId != null && localId != null) {
          await Promise.all([
            Expense.updateMany({ workspaceId, accountId: localId }, { $set: { accountId: fallbackId } }),
            Income.updateMany({ workspaceId, accountId: localId }, { $set: { accountId: fallbackId } }),
            Transfer.deleteMany({ workspaceId, $or: [{ fromAccountId: localId }, { toAccountId: localId }] }),
          ]);
        }
        await Account.deleteOne({ workspaceId, localId });
        return;
      }
      if (operation === 'set_default') {
        await Account.updateMany({ workspaceId }, { $set: { isDefault: false } });
        await Account.updateOne(
          { workspaceId, localId },
          { $set: { isDefault: true, updatedAtMs: Date.now() } }
        );
        return;
      }
      if (operation === 'balance_mode') {
        const balanceMode = payload.balance_mode === 'monthly' ? 'monthly' : 'overall';
        await Account.updateOne(
          { workspaceId, localId },
          { $set: { balanceMode, updatedAtMs: Date.now() } }
        );
        return;
      }
      const doc = normalizeAccountPayload(payload, localId);
      if (doc.isDefault) {
        await Account.updateMany(
          { workspaceId, localId: { $ne: doc.localId } },
          { $set: { isDefault: false } }
        );
      }
      await Account.findOneAndUpdate(
        { workspaceId, localId: doc.localId },
        { $set: { ...doc, workspaceId } },
        { upsert: true, returnDocument: 'after' }
      );
      return;
    }

    case 'category': {
      if (operation === 'delete') {
        const fallbackId = nullableNum(payload?.fallback_category_id ?? payload?.fallbackCategoryId);
        const catType = payload?.category_type === 'income' ? 'income' : 'expense';
        if (fallbackId != null && localId != null) {
          if (catType === 'income') {
            await Income.updateMany({ workspaceId, categoryId: localId }, { $set: { categoryId: fallbackId } });
          } else {
            await Expense.updateMany({ workspaceId, categoryId: localId }, { $set: { categoryId: fallbackId } });
          }
        }
        await Category.deleteOne({ workspaceId, localId });
        return;
      }
      if (operation === 'budget') {
        const monthlyBudget = nullableNum(payload?.monthly_budget ?? payload?.monthlyBudget);
        await Category.updateOne(
          { workspaceId, localId },
          { $set: { monthlyBudget, updatedAtMs: Date.now() } }
        );
        return;
      }
      if (operation === 'reorder') {
        const orders = Array.isArray(payload?.orders) ? payload.orders : [];
        if (orders.length > 0) {
          await Category.bulkWrite(
            orders.map((o) => ({
              updateOne: {
                filter: { workspaceId, localId: num(o.id) },
                update: { $set: { sortOrder: num(o.sort_order ?? o.sortOrder), updatedAtMs: Date.now() } },
              },
            })),
            { ordered: false }
          );
        }
        return;
      }
      const doc = normalizeCategoryPayload(payload, localId);
      await Category.findOneAndUpdate(
        { workspaceId, localId: doc.localId },
        { $set: { ...doc, workspaceId } },
        { upsert: true, returnDocument: 'after' }
      );
      return;
    }

    case 'setting': {
      const key = String(payload?.key ?? entityKey ?? '').trim();
      if (!key) return;
      if (operation === 'delete') {
        await Setting.deleteOne({ workspaceId, key });
        return;
      }
      const value = payload?.value != null ? String(payload.value) : '';
      await Setting.findOneAndUpdate(
        { workspaceId, key },
        { $set: { workspaceId, key, value, updatedAtMs: Date.now() } },
        { upsert: true, returnDocument: 'after' }
      );
      return;
    }

    case 'workspace': {
      if (operation === 'clear_all') {
        await Promise.all([
          Expense.deleteMany({ workspaceId }),
          Income.deleteMany({ workspaceId }),
          Transfer.deleteMany({ workspaceId }),
          Category.deleteMany({ workspaceId }),
          Account.deleteMany({ workspaceId }),
          Setting.deleteMany({ workspaceId }),
        ]);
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
      await applySyncOperation(workspaceId, item);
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
    { upsert: true }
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

  if (replaceAll) {
    await applySyncOperation(workspaceId, { entityType: 'workspace', operation: 'clear_all' });
  }

  if (accounts.length > 0) {
    await Account.bulkWrite(
      accounts.map((raw) => {
        const doc = normalizeAccountPayload(raw);
        return {
          updateOne: {
            filter: { workspaceId, localId: doc.localId },
            update: { $set: { ...doc, workspaceId } },
            upsert: true,
          },
        };
      }),
      { ordered: false }
    );
  }

  if (categories.length > 0) {
    await Category.bulkWrite(
      categories.map((raw) => {
        const doc = normalizeCategoryPayload(raw);
        return {
          updateOne: {
            filter: { workspaceId, localId: doc.localId },
            update: { $set: { ...doc, workspaceId } },
            upsert: true,
          },
        };
      }),
      { ordered: false }
    );
  }

  if (expenses.length > 0) {
    await Expense.bulkWrite(
      expenses.map((raw) => {
        const doc = normalizeExpensePayload(raw);
        return {
          updateOne: {
            filter: { workspaceId, localId: doc.localId },
            update: { $set: { ...doc, workspaceId } },
            upsert: true,
          },
        };
      }),
      { ordered: false }
    );
  }

  if (incomes.length > 0) {
    await Income.bulkWrite(
      incomes.map((raw) => {
        const doc = normalizeIncomePayload(raw);
        return {
          updateOne: {
            filter: { workspaceId, localId: doc.localId },
            update: { $set: { ...doc, workspaceId } },
            upsert: true,
          },
        };
      }),
      { ordered: false }
    );
  }

  if (transfers.length > 0) {
    await Transfer.bulkWrite(
      transfers.map((raw) => {
        const doc = normalizeTransferPayload(raw);
        return {
          updateOne: {
            filter: { workspaceId, localId: doc.localId },
            update: { $set: { ...doc, workspaceId } },
            upsert: true,
          },
        };
      }),
      { ordered: false }
    );
  }

  if (settings.length > 0) {
    await Setting.bulkWrite(
      settings.map((s) => ({
        updateOne: {
          filter: { workspaceId, key: String(s.key) },
          update: { $set: { workspaceId, key: String(s.key), value: String(s.value ?? ''), updatedAtMs: Date.now() } },
          upsert: true,
        },
      })),
      { ordered: false }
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
    { upsert: true }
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
}
