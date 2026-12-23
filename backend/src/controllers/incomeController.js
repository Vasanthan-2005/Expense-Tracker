import { env } from '../config/env.js';
import { asyncHandler } from '../middleware/errorHandler.js';
import { Account } from '../models/Account.js';
import { Category } from '../models/Category.js';
import { Income } from '../models/Income.js';
import { SyncTombstone } from '../models/SyncTombstone.js';
import { recordAudit } from '../services/auditService.js';
import { normalizeIncomePayload } from '../services/syncService.js';
import { computeRecordChecksum } from '../sync/checksum.js';
import { removeDeletedRecords } from '../sync/removeDeleted.js';
import { uuidv7 } from '../sync/uids.js';
import { allocateNextLocalId } from '../utils/defaults.js';
import { runInTransaction, sessionOpts } from '../utils/transaction.js';
import { optionalInt, optionalIsoDate, parseLimit, parseLocalId, searchFilter } from '../utils/validation.js';

export const listIncomes = asyncHandler(async (req, res) => {
  const workspaceId = req.targetWorkspaceId;
  const filter = { workspaceId, isDeleted: { $ne: true } };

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

  const saved = await runInTransaction(async (session) => {
    const nextId = await allocateNextLocalId(Income, workspaceId, session);
    const normalized = normalizeIncomePayload(req.body, nextId);
    normalized.localId = nextId;

    const [acc, cat] = await Promise.all([
      Account.findOne({ workspaceId, localId: normalized.accountId, isDeleted: { $ne: true } }, null, sessionOpts(session)).select({ uid: 1 }).lean(),
      normalized.categoryId != null
        ? Category.findOne({ workspaceId, localId: normalized.categoryId, isDeleted: { $ne: true } }, null, sessionOpts(session)).select({ uid: 1 }).lean()
        : null,
    ]);

    const uid = uuidv7();
    const accountUid = acc?.uid ?? null;
    const categoryUid = cat?.uid ?? null;
    const checksum = computeRecordChecksum('income', {
      ...normalized,
      uid,
      accountUid,
      categoryUid,
      isDeleted: false,
    });

    const [doc] = await Income.create(
      [
        {
          ...normalized,
          workspaceId,
          uid,
          accountUid,
          categoryUid,
          checksum,
          isDeleted: false,
        },
      ],
      sessionOpts(session),
    );
    return doc.toObject();
  });

  res.status(201).json({ ok: true, data: saved });
});

export const updateIncome = asyncHandler(async (req, res) => {
  const workspaceId = req.targetWorkspaceId;
  const localId = parseLocalId(req.params.localId);

  const updated = await runInTransaction(async (session) => {
    const existing = await Income.findOne({ workspaceId, localId, isDeleted: { $ne: true } }, null, sessionOpts(session)).lean();
    if (!existing) return null;

    const normalized = normalizeIncomePayload(
      { ...existing, ...req.body, localId, createdAtMs: existing.createdAtMs, updatedAtMs: Date.now() },
      localId,
    );
    const [acc, cat] = await Promise.all([
      Account.findOne({ workspaceId, localId: normalized.accountId, isDeleted: { $ne: true } }, null, sessionOpts(session)).select({ uid: 1 }).lean(),
      normalized.categoryId != null
        ? Category.findOne({ workspaceId, localId: normalized.categoryId, isDeleted: { $ne: true } }, null, sessionOpts(session)).select({ uid: 1 }).lean()
        : null,
    ]);

    const uid = existing.uid || uuidv7();
    const accountUid = acc?.uid || existing.accountUid || null;
    const categoryUid = cat?.uid ?? (normalized.categoryId == null ? null : existing.categoryUid || null);
    const checksum = computeRecordChecksum('income', {
      ...normalized,
      uid,
      accountUid,
      categoryUid,
      isDeleted: false,
    });

    return Income.findOneAndUpdate(
      { _id: existing._id },
      { $set: { ...normalized, workspaceId, uid, accountUid, categoryUid, checksum } },
      sessionOpts(session, { returnDocument: 'after' }),
    ).lean();
  });

  if (!updated) {
    return res.status(404).json({ ok: false, error: 'Income not found' });
  }
  res.json({ ok: true, data: updated });
});

export const deleteIncome = asyncHandler(async (req, res) => {
  const workspaceId = req.targetWorkspaceId;
  const localId = parseLocalId(req.params.localId);

  const deleted = await runInTransaction(async (session) => {
    const existing = await Income.findOne({ workspaceId, localId, isDeleted: { $ne: true } }, null, sessionOpts(session)).lean();
    if (!existing) return null;

    const now = new Date();
    const uid = existing.uid || uuidv7();
    const nextVersion = (existing.version || 0) + 1;
    const retentionUntil = new Date(now.getTime() + env.tombstoneRetentionDays * 86400_000);
    const checksum = computeRecordChecksum('income', { ...existing, uid, isDeleted: true });

    await Income.updateOne(
      { _id: existing._id },
      {
        $set: {
          uid,
          isDeleted: true,
          deletedAt: now,
          deletedBy: req.auth?.userId || req.auth?.adminId || 'api',
          deletionReason: 'rest_delete',
          retentionUntil,
          version: nextVersion,
          checksum,
        },
      },
      sessionOpts(session),
    );

    await SyncTombstone.findOneAndUpdate(
      { workspaceId, entity: 'income', uid },
      {
        $set: {
          localId,
          version: nextVersion,
          checksum,
          deletedAt: now,
          deletedBy: req.auth?.userId || req.auth?.adminId || 'api',
          deletionReason: 'rest_delete',
          retentionUntil,
          syncUpdatedAt: now,
          snapshot: existing,
        },
      },
      sessionOpts(session, { upsert: true }),
    );
    await removeDeletedRecords(Income, 'income', { _id: existing._id }, session);

    await recordAudit({
      workspaceId,
      actorRole: req.auth?.role || 'user',
      actorId: req.auth?.userId || req.auth?.adminId,
      action: 'income_soft_deleted',
      outcome: 'success',
      entity: 'income',
      recordUid: uid,
      req,
      session,
    });

    return existing;
  });

  if (!deleted) {
    return res.status(404).json({ ok: false, error: 'Income not found' });
  }
  res.json({ ok: true, deletedLocalId: localId, uid: deleted.uid });
});
