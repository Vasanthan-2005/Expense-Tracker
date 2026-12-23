import { env } from '../config/env.js';
import { asyncHandler, HttpError } from '../middleware/errorHandler.js';
import { Account } from '../models/Account.js';
import { Category } from '../models/Category.js';
import { Expense } from '../models/Expense.js';
import { Income } from '../models/Income.js';
import { SyncTombstone } from '../models/SyncTombstone.js';
import { recordAudit } from '../services/auditService.js';
import { normalizeCategoryPayload } from '../services/syncService.js';
import { computeRecordChecksum } from '../sync/checksum.js';
import { removeDeletedRecords } from '../sync/removeDeleted.js';
import { uuidv7 } from '../sync/uids.js';
import { allocateNextLocalId, ensureSeededIfEmpty } from '../utils/defaults.js';
import { runInTransaction, sessionOpts } from '../utils/transaction.js';
import { optionalInt, parseLocalId } from '../utils/validation.js';

export const listCategories = asyncHandler(async (req, res) => {
  const workspaceId = req.targetWorkspaceId;
  await ensureSeededIfEmpty({ Account, Category }, workspaceId);

  const filter = { workspaceId, isDeleted: { $ne: true } };
  if (req.query.type === 'expense' || req.query.type === 'income') {
    filter.type = req.query.type;
  }

  const categories = await Category.find(filter)
    .sort({ type: 1, sortOrder: 1, localId: 1 })
    .lean();

  res.json({ ok: true, data: categories });
});

export const createCategory = asyncHandler(async (req, res) => {
  const workspaceId = req.targetWorkspaceId;

  const saved = await runInTransaction(async (session) => {
    const nextId = await allocateNextLocalId(Category, workspaceId, session);
    const catType = req.body?.type === 'income' ? 'income' : 'expense';

    const latestOrder = await Category.findOne({ workspaceId, type: catType, isDeleted: { $ne: true } }, null, sessionOpts(session))
      .sort({ sortOrder: -1 })
      .select('sortOrder')
      .lean();
    const nextOrder = latestOrder ? latestOrder.sortOrder + 1 : 0;

    const normalized = normalizeCategoryPayload({ sortOrder: nextOrder, ...req.body }, nextId);
    normalized.localId = nextId;
    const uid = uuidv7();
    const checksum = computeRecordChecksum('category', { ...normalized, uid, isDeleted: false });

    const [doc] = await Category.create(
      [{ ...normalized, workspaceId, uid, checksum, isDeleted: false }],
      sessionOpts(session),
    );
    return doc.toObject();
  });

  res.status(201).json({ ok: true, data: saved });
});

export const updateCategory = asyncHandler(async (req, res) => {
  const workspaceId = req.targetWorkspaceId;
  const localId = parseLocalId(req.params.localId);

  const updated = await runInTransaction(async (session) => {
    const existing = await Category.findOne({ workspaceId, localId, isDeleted: { $ne: true } }, null, sessionOpts(session)).lean();
    if (!existing) return null;

    const normalized = normalizeCategoryPayload(
      { ...existing, ...req.body, localId, createdAtMs: existing.createdAtMs, updatedAtMs: Date.now() },
      localId,
    );
    const uid = existing.uid || uuidv7();
    const checksum = computeRecordChecksum('category', { ...normalized, uid, isDeleted: false });

    return Category.findOneAndUpdate(
      { _id: existing._id },
      { $set: { ...normalized, workspaceId, uid, checksum } },
      sessionOpts(session, { returnDocument: 'after' }),
    ).lean();
  });

  if (!updated) {
    return res.status(404).json({ ok: false, error: 'Category not found' });
  }
  res.json({ ok: true, data: updated });
});

export const updateCategoryBudget = asyncHandler(async (req, res) => {
  const workspaceId = req.targetWorkspaceId;
  const localId = parseLocalId(req.params.localId);
  const rawBudget = req.body?.monthlyBudget;
  const monthlyBudget =
    rawBudget === null || rawBudget === undefined || rawBudget === '' ? null : Number(rawBudget);

  const updated = await runInTransaction(async (session) => {
    const existing = await Category.findOne({ workspaceId, localId, isDeleted: { $ne: true } }, null, sessionOpts(session)).lean();
    if (!existing) return null;

    const now = Date.now();
    const uid = existing.uid || uuidv7();
    const checksum = computeRecordChecksum('category', { ...existing, uid, monthlyBudget, updatedAtMs: now, isDeleted: false });
    return Category.findOneAndUpdate(
      { _id: existing._id },
      { $set: { monthlyBudget, updatedAtMs: now, uid, checksum } },
      sessionOpts(session, { returnDocument: 'after' }),
    ).lean();
  });

  if (!updated) {
    return res.status(404).json({ ok: false, error: 'Category not found' });
  }
  res.json({ ok: true, data: updated });
});

export const deleteCategory = asyncHandler(async (req, res) => {
  const workspaceId = req.targetWorkspaceId;
  const localId = parseLocalId(req.params.localId);
  const fallbackId = optionalInt(req.query.fallbackCategoryId) ?? null;

  const deleted = await runInTransaction(async (session) => {
    const target = await Category.findOne({ workspaceId, localId, isDeleted: { $ne: true } }, null, sessionOpts(session)).lean();
    if (!target) return null;

    const sameTypeCount = await Category.countDocuments(
      { workspaceId, type: target.type, isDeleted: { $ne: true } },
      sessionOpts(session),
    );
    if (sameTypeCount <= 1) {
      throw new HttpError(400, `Cannot delete last remaining ${target.type} category`);
    }

    let resolvedFallback = fallbackId;
    let fallbackUid = null;
    if (!resolvedFallback || resolvedFallback === localId) {
      const other = await Category.findOne(
        { workspaceId, type: target.type, localId: { $ne: localId }, isDeleted: { $ne: true } },
        null,
        sessionOpts(session),
      )
        .sort({ localId: 1 })
        .lean();
      resolvedFallback = other?.localId ?? null;
      fallbackUid = other?.uid ?? null;
    } else {
      const explicitFallback = await Category.findOne(
        { workspaceId, localId: resolvedFallback, isDeleted: { $ne: true } },
        null,
        sessionOpts(session),
      ).lean();
      fallbackUid = explicitFallback?.uid ?? null;
    }

    if (resolvedFallback != null) {
      if (target.type === 'income') {
        await Income.updateMany(
          { workspaceId, categoryId: localId, isDeleted: { $ne: true } },
          { $set: { categoryId: resolvedFallback, categoryUid: fallbackUid, updatedAtMs: Date.now() } },
          sessionOpts(session),
        );
      } else {
        await Expense.updateMany(
          { workspaceId, categoryId: localId, isDeleted: { $ne: true } },
          { $set: { categoryId: resolvedFallback, categoryUid: fallbackUid, updatedAtMs: Date.now() } },
          sessionOpts(session),
        );
      }
    }

    const now = new Date();
    const uid = target.uid || uuidv7();
    const nextVersion = (target.version || 0) + 1;
    const retentionUntil = new Date(now.getTime() + env.tombstoneRetentionDays * 86400_000);
    const checksum = computeRecordChecksum('category', { ...target, uid, isDeleted: true });
    const actor = req.auth?.userId || req.auth?.adminId || 'api';

    await Category.updateOne(
      { _id: target._id },
      {
        $set: {
          uid,
          isDeleted: true,
          deletedAt: now,
          deletedBy: actor,
          deletionReason: 'rest_delete',
          retentionUntil,
          version: nextVersion,
          checksum,
        },
      },
      sessionOpts(session),
    );

    await SyncTombstone.findOneAndUpdate(
      { workspaceId, entity: 'category', uid },
      {
        $set: {
          localId,
          version: nextVersion,
          checksum,
          deletedAt: now,
          deletedBy: actor,
          deletionReason: 'rest_delete',
          retentionUntil,
          syncUpdatedAt: now,
          snapshot: target,
        },
      },
      sessionOpts(session, { upsert: true }),
    );
    await removeDeletedRecords(Category, 'category', { _id: target._id }, session);

    await recordAudit({
      workspaceId,
      actorRole: req.auth?.role || 'user',
      actorId: actor,
      action: 'category_soft_deleted',
      outcome: 'success',
      entity: 'category',
      recordUid: uid,
      req,
      details: { fallbackLocalId: resolvedFallback },
      session,
    });

    return target;
  });

  if (!deleted) {
    return res.status(404).json({ ok: false, error: 'Category not found' });
  }
  res.json({ ok: true, deletedLocalId: localId, uid: deleted.uid });
});
