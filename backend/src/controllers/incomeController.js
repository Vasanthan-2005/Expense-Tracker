import { asyncHandler } from '../middleware/errorHandler.js';
import { Income } from '../models/Income.js';
import { normalizeIncomePayload } from '../services/syncService.js';
import { allocateNextLocalId } from '../utils/defaults.js';
import { optionalInt, optionalIsoDate, parseLimit, parseLocalId, searchFilter } from '../utils/validation.js';

export const listIncomes = asyncHandler(async (req, res) => {
  const workspaceId = req.targetWorkspaceId;
  const filter = { workspaceId };

  const accountId = optionalInt(req.query.accountId);
  const categoryId = optionalInt(req.query.categoryId);
  const startDate = optionalIsoDate(req.query.startDate);
  const endDate = optionalIsoDate(req.query.endDate);
  const search = searchFilter(req.query.search);

  if (accountId !== undefined) filter.accountId = accountId;
  if (categoryId !== undefined) filter.categoryId = categoryId;
  if (startDate || endDate) {
    filter.date = {};
    if (startDate) filter.date.$gte = startDate;
    if (endDate) filter.date.$lte = endDate;
  }
  if (search) filter.sourceOrNote = search;

  const limit = parseLimit(req.query.limit);
  const incomes = await Income.find(filter)
    .sort({ date: -1, time: -1, localId: -1 })
    .limit(limit)
    .lean();

  res.json({ ok: true, data: incomes });
});

export const createIncome = asyncHandler(async (req, res) => {
  const workspaceId = req.targetWorkspaceId;
  const nextId = await allocateNextLocalId(Income, workspaceId);
  const normalized = normalizeIncomePayload(req.body, nextId);

  const saved = await Income.findOneAndUpdate(
    { workspaceId, localId: normalized.localId },
    { $set: { ...normalized, workspaceId } },
    { upsert: true, returnDocument: 'after' }
  ).lean();

  res.status(201).json({ ok: true, data: saved });
});

export const updateIncome = asyncHandler(async (req, res) => {
  const workspaceId = req.targetWorkspaceId;
  const localId = parseLocalId(req.params.localId);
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
    { returnDocument: 'after' }
  ).lean();

  res.json({ ok: true, data: updated });
});

export const deleteIncome = asyncHandler(async (req, res) => {
  const workspaceId = req.targetWorkspaceId;
  const localId = parseLocalId(req.params.localId);
  const result = await Income.deleteOne({ workspaceId, localId });
  if (result.deletedCount === 0) {
    return res.status(404).json({ ok: false, error: 'Income not found' });
  }
  res.json({ ok: true, deletedLocalId: localId });
});
