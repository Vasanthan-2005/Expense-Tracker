import { nextLocalId } from '../models/SyncCounter.js';
import { computeRecordChecksum } from '../sync/checksum.js';
import { uuidv7 } from '../sync/uids.js';
import { sessionOpts } from '../utils/transaction.js';

export const DEFAULT_EXPENSE_CATEGORIES = [
  { localId: 1, name: 'Petrol', iconCode: 0xe37c, colorValue: 0xffff9800, isDefault: true, sortOrder: 0, type: 'expense' },
  { localId: 2, name: 'Groceries', iconCode: 0xe59c, colorValue: 0xff4caf50, isDefault: true, sortOrder: 1, type: 'expense' },
  { localId: 3, name: 'Medicine', iconCode: 0xe3b8, colorValue: 0xffe91e63, isDefault: true, sortOrder: 2, type: 'expense' },
  { localId: 4, name: 'Vegetables & Fruits', iconCode: 0xe22c, colorValue: 0xff8bc34a, isDefault: true, sortOrder: 3, type: 'expense' },
  { localId: 5, name: 'Travel', iconCode: 0xe1d7, colorValue: 0xff2196f3, isDefault: true, sortOrder: 4, type: 'expense' },
  { localId: 6, name: 'Transfer', iconCode: 0xe8d4, colorValue: 0xff6366f1, isDefault: true, sortOrder: 5, type: 'expense' },
  { localId: 7, name: 'Dress', iconCode: 0xf19c, colorValue: 0xff9c27b0, isDefault: true, sortOrder: 6, type: 'expense' },
  { localId: 8, name: 'Investment', iconCode: 0xe8e5, colorValue: 0xff009688, isDefault: true, sortOrder: 7, type: 'expense' },
  { localId: 9, name: 'Insurance', iconCode: 0xe597, colorValue: 0xffff5722, isDefault: true, sortOrder: 8, type: 'expense' },
  { localId: 10, name: 'Misc', iconCode: 0xe402, colorValue: 0xff607d8b, isDefault: true, sortOrder: 9, type: 'expense' },
];

export const DEFAULT_INCOME_CATEGORIES = [
  { localId: 11, name: 'Salary', iconCode: 0xe480, colorValue: 0xff10b981, isDefault: true, sortOrder: 0, type: 'income' },
  { localId: 12, name: 'Jman Claim', iconCode: 0xe50e, colorValue: 0xff3b82f6, isDefault: true, sortOrder: 1, type: 'income' },
  { localId: 13, name: 'Rapido', iconCode: 0xe684, colorValue: 0xfff59e0b, isDefault: true, sortOrder: 2, type: 'income' },
];

export const DEFAULT_ACCOUNTS = [
  { localId: 1, name: 'Cash', openingBalance: 0, iconCode: 0xe480, colorValue: 0xff10b981, isDefault: false, balanceMode: 'overall', isCreditCard: false },
  { localId: 2, name: 'Expense Account', openingBalance: 0, iconCode: 0xe040, colorValue: 0xff6366f1, isDefault: true, balanceMode: 'overall', isCreditCard: false },
  { localId: 3, name: 'Salary Account', openingBalance: 0, iconCode: 0xe042, colorValue: 0xff3b82f6, isDefault: false, balanceMode: 'overall', isCreditCard: false },
  { localId: 4, name: 'Credit Card', openingBalance: 0, iconCode: 0xe19f, colorValue: 0xfff59e0b, isDefault: false, balanceMode: 'overall', isCreditCard: true },
];

export async function allocateNextLocalId(Model, workspaceId = 'default', session = null) {
  return nextLocalId(Model, Model.modelName.toLowerCase(), workspaceId, session);
}

export async function ensureSeededIfEmpty(
  { Account, Category },
  workspaceId = 'default',
  session = null,
) {
  const [accountCount, categoryCount] = await Promise.all([
    Account.countDocuments({ workspaceId, isDeleted: { $ne: true } }, sessionOpts(session)),
    Category.countDocuments({ workspaceId, isDeleted: { $ne: true } }, sessionOpts(session)),
  ]);

  const now = Date.now();
  if (accountCount === 0) {
    const existingAnyAcc = await Account.countDocuments({ workspaceId }, sessionOpts(session));
    if (existingAnyAcc === 0) {
      await Account.bulkWrite(
        DEFAULT_ACCOUNTS.map((acc) => {
          const uid = uuidv7(now);
          const doc = {
            ...acc,
            uid,
            workspaceId,
            iconFontFamily: 'MaterialIcons',
            createdAtMs: now,
            updatedAtMs: now,
            isDeleted: false,
          };
          doc.checksum = computeRecordChecksum('account', doc);
          return {
            updateOne: {
              filter: { workspaceId, localId: acc.localId },
              update: { $setOnInsert: doc },
              upsert: true,
            },
          };
        }),
        sessionOpts(session, { ordered: false }),
      );
    }
  }

  if (categoryCount === 0) {
    const existingAnyCat = await Category.countDocuments({ workspaceId }, sessionOpts(session));
    if (existingAnyCat === 0) {
      const allCats = [...DEFAULT_EXPENSE_CATEGORIES, ...DEFAULT_INCOME_CATEGORIES];
      await Category.bulkWrite(
        allCats.map((cat) => {
          const uid = uuidv7(now);
          const doc = {
            ...cat,
            uid,
            workspaceId,
            iconFontFamily: 'MaterialIcons',
            monthlyBudget: null,
            createdAtMs: now,
            updatedAtMs: now,
            isDeleted: false,
          };
          doc.checksum = computeRecordChecksum('category', doc);
          return {
            updateOne: {
              filter: { workspaceId, localId: cat.localId },
              update: { $setOnInsert: doc },
              upsert: true,
            },
          };
        }),
        sessionOpts(session, { ordered: false }),
      );
    }
  }
}
