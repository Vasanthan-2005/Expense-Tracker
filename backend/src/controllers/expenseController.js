import { env } from '../config/env.js';
import { asyncHandler } from '../middleware/errorHandler.js';
import { Expense } from '../models/Expense.js';
import { normalizeExpensePayload } from '../services/syncService.js';
import { allocateNextLocalId } from '../utils/defaults.js';

export const listExpenses = asyncHandler(async (req, res) => {
  const workspaceId = String(req.targetWorkspaceId || req.query?.workspaceId || env.defaultWorkspaceId);
  const filter = { workspaceId };

  if (req.query.categoryId) {
    filter.categoryId = Number(req.query.categoryId);
  }
  if (req.query.accountId) {
    filter.accountId = Number(req.query.accountId);
  }
  if (req.query.startDate || req.query.endDate) {
    filter.date = {};
    if (req.query.startDate) filter.date.$gte = String(req.query.startDate).slice(0, 10);
    if (req.query.endDate) filter.date.$lte = String(req.query.endDate).slice(0, 10);
  }
  if (req.query.search && String(req.query.search).trim()) {
    filter.note = { $regex: String(req.query.search).trim(), $options: 'i' };
  }

  const sortOrder = req.query.sort === 'asc' ? 1 : -1;
  const limit = req.query.limit ? Math.min(500, Math.max(1, Number(req.query.limit))) : 500;

  const expenses = await Expense.find(filter)
    .sort({ date: sortOrder, time: sortOrder, localId: sortOrder })
    .limit(limit)
    .lean();

  res.json({ ok: true, data: expenses });
});

export const createExpenses = asyncHandler(async (req, res) => {
  const workspaceId = String(req.targetWorkspaceId || req.body?.workspaceId || env.defaultWorkspaceId);
  const rawItems = Array.isArray(req.body?.items) ? req.body.items : [req.body];

  if (rawItems.length === 0) {
    return res.status(400).json({ ok: false, error: 'At least one expense item is required' });
  }

  let nextId = await allocateNextLocalId(Expense, workspaceId);
  const created = [];

  for (const raw of rawItems) {
    const requestedId = raw.localId ?? raw.id;
    const localId = requestedId != null ? Number(requestedId) : nextId++;
    const normalized = normalizeExpensePayload(raw, localId);
    const saved = await Expense.findOneAndUpdate(
      { workspaceId, localId: normalized.localId },
      { $set: { ...normalized, workspaceId } },
      { upsert: true, new: true }
    ).lean();
    created.push(saved);
  }

  res.status(201).json({
    ok: true,
    data: Array.isArray(req.body?.items) ? created : created[0],
  });
});

export const updateExpense = asyncHandler(async (req, res) => {
  const workspaceId = String(req.targetWorkspaceId || req.body?.workspaceId || req.query?.workspaceId || env.defaultWorkspaceId);
  const localId = Number(req.params.localId);
  const existing = await Expense.findOne({ workspaceId, localId }).lean();
  if (!existing) {
    return res.status(404).json({ ok: false, error: 'Expense not found' });
  }

  const merged = normalizeExpensePayload(
    {
      ...existing,
      ...req.body,
      localId,
      updatedAtMs: Date.now(),
    },
    localId
  );

  const updated = await Expense.findOneAndUpdate(
    { workspaceId, localId },
    { $set: { ...merged, workspaceId } },
    { new: true }
  ).lean();

  res.json({ ok: true, data: updated });
});

export const deleteExpense = asyncHandler(async (req, res) => {
  const workspaceId = String(req.targetWorkspaceId || req.query?.workspaceId || env.defaultWorkspaceId);
  const localId = Number(req.params.localId);
  const result = await Expense.deleteOne({ workspaceId, localId });
  if (result.deletedCount === 0) {
    return res.status(404).json({ ok: false, error: 'Expense not found' });
  }
  res.json({ ok: true, deletedLocalId: localId });
});
