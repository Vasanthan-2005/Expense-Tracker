import { env } from '../config/env.js';
import { asyncHandler } from '../middleware/errorHandler.js';
import { Account } from '../models/Account.js';
import { Category } from '../models/Category.js';
import { Expense } from '../models/Expense.js';
import { Income } from '../models/Income.js';
import { Transfer } from '../models/Transfer.js';
import { computeAccountsWithBalances } from '../services/analyticsService.js';
import { normalizeAccountPayload } from '../services/syncService.js';
import { allocateNextLocalId, ensureSeededIfEmpty } from '../utils/defaults.js';

export const listAccounts = asyncHandler(async (req, res) => {
  const workspaceId = String(req.targetWorkspaceId || req.query?.workspaceId || env.defaultWorkspaceId);
  await ensureSeededIfEmpty({ Account, Category }, workspaceId);

  const year = req.query.year ? Number(req.query.year) : undefined;
  const month = req.query.month ? Number(req.query.month) : undefined;

  const [accounts, expenses, incomes, transfers] = await Promise.all([
    Account.find({ workspaceId }).sort({ isDefault: -1, localId: 1 }).lean(),
    Expense.find({ workspaceId }).lean(),
    Income.find({ workspaceId }).lean(),
    Transfer.find({ workspaceId }).lean(),
  ]);

  const enriched = computeAccountsWithBalances({
    accounts,
    expenses,
    incomes,
    transfers,
    year,
    month,
  });

  res.json({ ok: true, data: enriched });
});

export const createAccount = asyncHandler(async (req, res) => {
  const workspaceId = String(req.targetWorkspaceId || req.body?.workspaceId || env.defaultWorkspaceId);
  const nextId = await allocateNextLocalId(Account, workspaceId);
  const normalized = normalizeAccountPayload(req.body, nextId);

  if (normalized.isDefault) {
    await Account.updateMany({ workspaceId }, { $set: { isDefault: false } });
  }

  const saved = await Account.findOneAndUpdate(
    { workspaceId, localId: normalized.localId },
    { $set: { ...normalized, workspaceId } },
    { upsert: true, new: true }
  ).lean();

  res.status(201).json({ ok: true, data: saved });
});

export const updateAccount = asyncHandler(async (req, res) => {
  const workspaceId = String(req.targetWorkspaceId || req.body?.workspaceId || req.query?.workspaceId || env.defaultWorkspaceId);
  const localId = Number(req.params.localId);
  const existing = await Account.findOne({ workspaceId, localId }).lean();
  if (!existing) {
    return res.status(404).json({ ok: false, error: 'Account not found' });
  }

  const normalized = normalizeAccountPayload(
    { ...existing, ...req.body, localId, updatedAtMs: Date.now() },
    localId
  );

  if (normalized.isDefault) {
    await Account.updateMany(
      { workspaceId, localId: { $ne: localId } },
      { $set: { isDefault: false } }
    );
  }

  const updated = await Account.findOneAndUpdate(
    { workspaceId, localId },
    { $set: { ...normalized, workspaceId } },
    { new: true }
  ).lean();

  res.json({ ok: true, data: updated });
});

export const setDefaultAccount = asyncHandler(async (req, res) => {
  const workspaceId = String(req.targetWorkspaceId || req.body?.workspaceId || req.query?.workspaceId || env.defaultWorkspaceId);
  const localId = Number(req.params.localId);

  await Account.updateMany({ workspaceId }, { $set: { isDefault: false } });
  const updated = await Account.findOneAndUpdate(
    { workspaceId, localId },
    { $set: { isDefault: true, updatedAtMs: Date.now() } },
    { new: true }
  ).lean();

  if (!updated) {
    return res.status(404).json({ ok: false, error: 'Account not found' });
  }
  res.json({ ok: true, data: updated });
});

export const setAccountBalanceMode = asyncHandler(async (req, res) => {
  const workspaceId = String(req.targetWorkspaceId || req.body?.workspaceId || req.query?.workspaceId || env.defaultWorkspaceId);
  const localId = Number(req.params.localId);
  const balanceMode = req.body?.balanceMode === 'monthly' ? 'monthly' : 'overall';

  const updated = await Account.findOneAndUpdate(
    { workspaceId, localId },
    { $set: { balanceMode, updatedAtMs: Date.now() } },
    { new: true }
  ).lean();

  if (!updated) {
    return res.status(404).json({ ok: false, error: 'Account not found' });
  }
  res.json({ ok: true, data: updated });
});

export const deleteAccount = asyncHandler(async (req, res) => {
  const workspaceId = String(req.targetWorkspaceId || req.query?.workspaceId || env.defaultWorkspaceId);
  const localId = Number(req.params.localId);

  const count = await Account.countDocuments({ workspaceId });
  if (count <= 1) {
    return res.status(400).json({ ok: false, error: 'Cannot delete the last remaining account' });
  }

  const target = await Account.findOne({ workspaceId, localId }).lean();
  if (!target) {
    return res.status(404).json({ ok: false, error: 'Account not found' });
  }

  const fallback = await Account.findOne({ workspaceId, localId: { $ne: localId } }).sort({ localId: 1 }).lean();
  if (fallback) {
    await Promise.all([
      Expense.updateMany({ workspaceId, accountId: localId }, { $set: { accountId: fallback.localId } }),
      Income.updateMany({ workspaceId, accountId: localId }, { $set: { accountId: fallback.localId } }),
      Transfer.deleteMany({ workspaceId, $or: [{ fromAccountId: localId }, { toAccountId: localId }] }),
    ]);
    if (target.isDefault) {
      await Account.updateOne({ workspaceId, localId: fallback.localId }, { $set: { isDefault: true } });
    }
  }

  await Account.deleteOne({ workspaceId, localId });
  res.json({ ok: true, deletedLocalId: localId });
});
