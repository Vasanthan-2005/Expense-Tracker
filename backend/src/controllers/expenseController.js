import { asyncHandler } from '../middleware/errorHandler.js';
import { Expense } from '../models/Expense.js';
import { normalizeExpensePayload } from '../services/syncService.js';
import { allocateNextLocalId } from '../utils/defaults.js';
import { optionalInt, optionalIsoDate, parseLimit, parseLocalId, searchFilter } from '../utils/validation.js';

export const listExpenses = asyncHandler(async (req, res) => {
  const workspaceId = req.targetWorkspaceId;
  const filter = { workspaceId };

  const categoryId = optionalInt(req.query.categoryId);
  const accountId = optionalInt(req.query.accountId);
  const startDate = optionalIsoDate(req.query.startDate);
  const endDate = optionalIsoDate(req.query.endDate);
  const search = searchFilter(req.query.search);

  if (categoryId !== undefined) filter.categoryId = categoryId;
  if (accountId !== undefined) filter.accountId = accountId;
  if (startDate || endDate) {
    filter.date = {};
    if (startDate) filter.date.$gte = startDate;
    if (endDate) filter.date.$lte = endDate;
  }
  if (search) filter.note = search;

  const sortOrder = req.query.sort === 'asc' ? 1 : -1;
  const limit = parseLimit(req.query.limit);

  const expenses = await Expense.find(filter)
    .sort({ date: sortOrder, time: sortOrder, localId: sortOrder })
    .limit(limit)
    .lean();

  res.json({ ok: true, data: expenses });
});

export const createExpenses = asyncHandler(async (req, res) => {
  const workspaceId = req.targetWorkspaceId;
  const rawItems = Array.isArray(req.body?.items) ? req.body.items : [req.body];

  if (rawItems.length === 0) {
    return res.status(400).json({ ok: false, error: 'At least one expense item is required' });
  }
  if (rawItems.length > 500) {
    return res.status(400).json({ ok: false, error: 'At most 500 expenses can be created per request' });
  }
  if (rawItems.some((raw) => !raw || typeof raw !== 'object' || Array.isArray(raw))) {
    return res.status(400).json({ ok: false, error: 'Each expense item must be an object' });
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
      { upsert: true, returnDocument: 'after' }
    ).lean();
    created.push(saved);
  }

  res.status(201).json({
    ok: true,
    data: Array.isArray(req.body?.items) ? created : created[0],
  });
});

export const updateExpense = asyncHandler(async (req, res) => {
  const workspaceId = req.targetWorkspaceId;
  const localId = parseLocalId(req.params.localId);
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
    { returnDocument: 'after' }
  ).lean();

  res.json({ ok: true, data: updated });
});

export const deleteExpense = asyncHandler(async (req, res) => {
  const workspaceId = req.targetWorkspaceId;
  const localId = parseLocalId(req.params.localId);
  const result = await Expense.deleteOne({ workspaceId, localId });
  if (result.deletedCount === 0) {
    return res.status(404).json({ ok: false, error: 'Expense not found' });
  }
  res.json({ ok: true, deletedLocalId: localId });
});
