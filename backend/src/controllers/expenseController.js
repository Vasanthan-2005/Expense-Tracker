import { env } from '../config/env.js';
import { asyncHandler } from '../middleware/errorHandler.js';
import { Account } from '../models/Account.js';
import { Category } from '../models/Category.js';
import { Expense } from '../models/Expense.js';
import { Income } from '../models/Income.js';
import { SyncTombstone } from '../models/SyncTombstone.js';
import { Transfer } from '../models/Transfer.js';
import { recordAudit } from '../services/auditService.js';
import { normalizeExpensePayload } from '../services/syncService.js';
import { computeRecordChecksum } from '../sync/checksum.js';
import { removeDeletedRecords } from '../sync/removeDeleted.js';
import { uuidv7 } from '../sync/uids.js';
import { allocateNextLocalId } from '../utils/defaults.js';
import { runInTransaction, sessionOpts } from '../utils/transaction.js';
import { optionalInt, optionalIsoDate, parseLimit, parseLocalId, searchFilter } from '../utils/validation.js';

export const listExpenses = asyncHandler(async (req, res) => {
  const workspaceId = req.targetWorkspaceId;
  const filter = { workspaceId, isDeleted: { $ne: true } };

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

  const created = await runInTransaction(async (session) => {
    const [categories, accounts] = await Promise.all([
      Category.find({ workspaceId, isDeleted: { $ne: true } }, null, sessionOpts(session)).select({ localId: 1, uid: 1 }).lean(),
      Account.find({ workspaceId, isDeleted: { $ne: true } }, null, sessionOpts(session)).select({ localId: 1, uid: 1 }).lean(),
    ]);
    const catById = new Map(categories.map((c) => [c.localId, c.uid]));
    const accById = new Map(accounts.map((a) => [a.localId, a.uid]));

    const docs = [];
    for (const raw of rawItems) {
      const localId = await allocateNextLocalId(Expense, workspaceId, session);
      const normalized = normalizeExpensePayload(raw, localId);
      normalized.localId = localId;
      const uid = uuidv7();
      const categoryUid = catById.get(normalized.categoryId) ?? null;
      const accountUid = normalized.accountId != null ? (accById.get(normalized.accountId) ?? null) : null;
      const checksum = computeRecordChecksum('expense', {
        ...normalized,
        uid,
        categoryUid,
        accountUid,
        isDeleted: false,
      });

      const [saved] = await Expense.create(
        [
          {
            ...normalized,
            workspaceId,
            uid,
            categoryUid,
            accountUid,
            checksum,
            isDeleted: false,
          },
        ],
        sessionOpts(session),
      );
      docs.push(saved.toObject());
    }
    return docs;
  });

  res.status(201).json({
    ok: true,
    data: Array.isArray(req.body?.items) ? created : created[0],
  });
});

export const updateExpense = asyncHandler(async (req, res) => {
  const workspaceId = req.targetWorkspaceId;
  const localId = parseLocalId(req.params.localId);

  const updated = await runInTransaction(async (session) => {
    const existing = await Expense.findOne({ workspaceId, localId, isDeleted: { $ne: true } }, null, sessionOpts(session)).lean();
    if (!existing) return null;

    const merged = normalizeExpensePayload(
      {
        ...existing,
        ...req.body,
        localId,
        createdAtMs: existing.createdAtMs,
        updatedAtMs: Date.now(),
      },
      localId,
    );

    const [cat, acc] = await Promise.all([
      Category.findOne({ workspaceId, localId: merged.categoryId, isDeleted: { $ne: true } }, null, sessionOpts(session)).select({ uid: 1 }).lean(),
      merged.accountId != null
        ? Account.findOne({ workspaceId, localId: merged.accountId, isDeleted: { $ne: true } }, null, sessionOpts(session)).select({ uid: 1 }).lean()
        : null,
    ]);

    const uid = existing.uid || uuidv7();
    const categoryUid = cat?.uid || existing.categoryUid || null;
    const accountUid = acc?.uid ?? (merged.accountId == null ? null : existing.accountUid || null);
    const checksum = computeRecordChecksum('expense', {
      ...merged,
      uid,
      categoryUid,
      accountUid,
      isDeleted: false,
    });

    return Expense.findOneAndUpdate(
      { _id: existing._id, version: existing.version },
      {
        $set: {
          ...merged,
          workspaceId,
          uid,
          categoryUid,
          accountUid,
          checksum,
        },
      },
      sessionOpts(session, { returnDocument: 'after' }),
    ).lean();
  });

  if (!updated) {
    return res.status(404).json({ ok: false, error: 'Expense not found' });
  }
  res.json({ ok: true, data: updated });
});

export const deleteExpense = asyncHandler(async (req, res) => {
  const workspaceId = req.targetWorkspaceId;
  const localId = parseLocalId(req.params.localId);

  const deleted = await runInTransaction(async (session) => {
    const existing = await Expense.findOne({ workspaceId, localId, isDeleted: { $ne: true } }, null, sessionOpts(session)).lean();
    if (!existing) return null;

    const now = new Date();
    const uid = existing.uid || uuidv7();
    const nextVersion = (existing.version || 0) + 1;
    const retentionUntil = new Date(now.getTime() + env.tombstoneRetentionDays * 86400_000);
    const checksum = computeRecordChecksum('expense', { ...existing, uid, isDeleted: true });

    await Expense.updateOne(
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
      { workspaceId, entity: 'expense', uid },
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
    await removeDeletedRecords(Expense, 'expense', { _id: existing._id }, session);

    await recordAudit({
      workspaceId,
      actorRole: req.auth?.role || 'user',
      actorId: req.auth?.userId || req.auth?.adminId,
      action: 'expense_soft_deleted',
      outcome: 'success',
      entity: 'expense',
      recordUid: uid,
      req,
      session,
    });

    return existing;
  });

  if (!deleted) {
    return res.status(404).json({ ok: false, error: 'Expense not found' });
  }
  res.json({ ok: true, deletedLocalId: localId, uid: deleted.uid });
});
