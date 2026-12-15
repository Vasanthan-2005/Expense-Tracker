import { env } from '../config/env.js';
import { asyncHandler } from '../middleware/errorHandler.js';
import { Income } from '../models/Income.js';
import { normalizeIncomePayload } from '../services/syncService.js';
import { allocateNextLocalId } from '../utils/defaults.js';

export const listIncomes = asyncHandler(async (req, res) => {
  const workspaceId = String(req.targetWorkspaceId || req.query?.workspaceId || env.defaultWorkspaceId);
  const filter = { workspaceId };

  if (req.query.accountId) filter.accountId = Number(req.query.accountId);
  if (req.query.categoryId) filter.categoryId = Number(req.query.categoryId);
  if (req.query.startDate || req.query.endDate) {
    filter.date = {};
    if (req.query.startDate) filter.date.$gte = String(req.query.startDate).slice(0, 10);
    if (req.query.endDate) filter.date.$lte = String(req.query.endDate).slice(0, 10);
  }
  if (req.query.search && String(req.query.search).trim()) {
    filter.sourceOrNote = { $regex: String(req.query.search).trim(), $options: 'i' };
  }

  const limit = req.query.limit ? Math.min(500, Math.max(1, Number(req.query.limit))) : 500;
  const incomes = await Income.find(filter)
    .sort({ date: -1, time: -1, localId: -1 })
    .limit(limit)
    .lean();

  res.json({ ok: true, data: incomes });
});

export const createIncome = asyncHandler(async (req, res) => {
  const workspaceId = String(req.targetWorkspaceId || req.body?.workspaceId || env.defaultWorkspaceId);
  const nextId = await allocateNextLocalId(Income, workspaceId);
  const normalized = normalizeIncomePayload(req.body, nextId);

  const saved = await Income.findOneAndUpdate(
    { workspaceId, localId: normalized.localId },
    { $set: { ...normalized, workspaceId } },
    { upsert: true, new: true }
  ).lean();

  res.status(201).json({ ok: true, data: saved });
});

export const updateIncome = asyncHandler(async (req, res) => {
  const workspaceId = String(req.targetWorkspaceId || req.body?.workspaceId || req.query?.workspaceId || env.defaultWorkspaceId);
  const localId = Number(req.params.localId);
  const existing = await Income.findOne({ workspaceId, localId }).lean();
  if (!existing) {
    return res.status(404).json({ ok: false, error: 'Income not found' });
  }

  const normalized = normalizeIncomePayload(
    { ...existing, ...req.body, localId, updatedAtMs: Date.now() },
    localId
  );

  const updated = await Income.findOneAndUpdate(
    { workspaceId, localId },
    { $set: { ...normalized, workspaceId } },
    { new: true }
  ).lean();

  res.json({ ok: true, data: updated });
});

export const deleteIncome = asyncHandler(async (req, res) => {
  const workspaceId = String(req.targetWorkspaceId || req.query?.workspaceId || env.defaultWorkspaceId);
  const localId = Number(req.params.localId);
  const result = await Income.deleteOne({ workspaceId, localId });
  if (result.deletedCount === 0) {
    return res.status(404).json({ ok: false, error: 'Income not found' });
  }
  res.json({ ok: true, deletedLocalId: localId });
});
