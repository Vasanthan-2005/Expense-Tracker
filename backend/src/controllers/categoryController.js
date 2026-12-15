import { env } from '../config/env.js';
import { asyncHandler } from '../middleware/errorHandler.js';
import { Account } from '../models/Account.js';
import { Category } from '../models/Category.js';
import { Expense } from '../models/Expense.js';
import { Income } from '../models/Income.js';
import { normalizeCategoryPayload } from '../services/syncService.js';
import { allocateNextLocalId, ensureSeededIfEmpty } from '../utils/defaults.js';

export const listCategories = asyncHandler(async (req, res) => {
  const workspaceId = String(req.targetWorkspaceId || req.query?.workspaceId || env.defaultWorkspaceId);
  await ensureSeededIfEmpty({ Account, Category }, workspaceId);

  const filter = { workspaceId };
  if (req.query.type === 'expense' || req.query.type === 'income') {
    filter.type = req.query.type;
  }

  const categories = await Category.find(filter)
    .sort({ type: 1, sortOrder: 1, localId: 1 })
    .lean();

  res.json({ ok: true, data: categories });
});

export const createCategory = asyncHandler(async (req, res) => {
  const workspaceId = String(req.targetWorkspaceId || req.body?.workspaceId || env.defaultWorkspaceId);
  const nextId = await allocateNextLocalId(Category, workspaceId);
  const catType = req.body?.type === 'income' ? 'income' : 'expense';

  const latestOrder = await Category.findOne({ workspaceId, type: catType })
    .sort({ sortOrder: -1 })
    .select('sortOrder')
    .lean();
  const nextOrder = latestOrder ? latestOrder.sortOrder + 1 : 0;

  const normalized = normalizeCategoryPayload(
    { sortOrder: nextOrder, ...req.body },
    nextId
  );

  const saved = await Category.findOneAndUpdate(
    { workspaceId, localId: normalized.localId },
    { $set: { ...normalized, workspaceId } },
    { upsert: true, new: true }
  ).lean();

  res.status(201).json({ ok: true, data: saved });
});

export const updateCategory = asyncHandler(async (req, res) => {
  const workspaceId = String(req.targetWorkspaceId || req.body?.workspaceId || req.query?.workspaceId || env.defaultWorkspaceId);
  const localId = Number(req.params.localId);
  const existing = await Category.findOne({ workspaceId, localId }).lean();
  if (!existing) {
    return res.status(404).json({ ok: false, error: 'Category not found' });
  }

  const normalized = normalizeCategoryPayload(
    { ...existing, ...req.body, localId, updatedAtMs: Date.now() },
    localId
  );

  const updated = await Category.findOneAndUpdate(
    { workspaceId, localId },
    { $set: { ...normalized, workspaceId } },
    { new: true }
  ).lean();

  res.json({ ok: true, data: updated });
});

export const updateCategoryBudget = asyncHandler(async (req, res) => {
  const workspaceId = String(req.targetWorkspaceId || req.body?.workspaceId || req.query?.workspaceId || env.defaultWorkspaceId);
  const localId = Number(req.params.localId);
  const rawBudget = req.body?.monthlyBudget;
  const monthlyBudget =
    rawBudget === null || rawBudget === undefined || rawBudget === '' ? null : Number(rawBudget);

  const updated = await Category.findOneAndUpdate(
    { workspaceId, localId },
    { $set: { monthlyBudget, updatedAtMs: Date.now() } },
    { new: true }
  ).lean();

  if (!updated) {
    return res.status(404).json({ ok: false, error: 'Category not found' });
  }
  res.json({ ok: true, data: updated });
});

export const deleteCategory = asyncHandler(async (req, res) => {
  const workspaceId = String(req.targetWorkspaceId || req.query?.workspaceId || env.defaultWorkspaceId);
  const localId = Number(req.params.localId);
  const target = await Category.findOne({ workspaceId, localId }).lean();
  if (!target) {
    return res.status(404).json({ ok: false, error: 'Category not found' });
  }

  const sameTypeCount = await Category.countDocuments({ workspaceId, type: target.type });
  if (sameTypeCount <= 1) {
    return res.status(400).json({ ok: false, error: `Cannot delete last remaining ${target.type} category` });
  }

  const fallbackId = req.query.fallbackCategoryId ? Number(req.query.fallbackCategoryId) : null;
  let resolvedFallback = fallbackId;
  if (!resolvedFallback || resolvedFallback === localId) {
    const other = await Category.findOne({
      workspaceId,
      type: target.type,
      localId: { $ne: localId },
    })
      .sort({ localId: 1 })
      .lean();
    resolvedFallback = other?.localId ?? null;
  }

  if (resolvedFallback != null) {
    if (target.type === 'income') {
      await Income.updateMany({ workspaceId, categoryId: localId }, { $set: { categoryId: resolvedFallback } });
    } else {
      await Expense.updateMany({ workspaceId, categoryId: localId }, { $set: { categoryId: resolvedFallback } });
    }
  }

  await Category.deleteOne({ workspaceId, localId });
  res.json({ ok: true, deletedLocalId: localId });
});
