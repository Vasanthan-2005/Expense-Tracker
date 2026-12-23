import { env } from '../config/env.js';
import { asyncHandler, HttpError } from '../middleware/errorHandler.js';
import { Account } from '../models/Account.js';
import { Category } from '../models/Category.js';
import { Expense } from '../models/Expense.js';
import { Income } from '../models/Income.js';
import { SyncTombstone } from '../models/SyncTombstone.js';
import { Transfer } from '../models/Transfer.js';
import { computeAccountsWithBalances } from '../services/analyticsService.js';
import { recordAudit } from '../services/auditService.js';
import { normalizeAccountPayload } from '../services/syncService.js';
import { computeRecordChecksum } from '../sync/checksum.js';
import { removeDeletedRecords } from '../sync/removeDeleted.js';
import { uuidv7 } from '../sync/uids.js';
import { allocateNextLocalId, ensureSeededIfEmpty } from '../utils/defaults.js';
import { runInTransaction, sessionOpts } from '../utils/transaction.js';
import { optionalMonth, optionalYear, parseLocalId } from '../utils/validation.js';

export const listAccounts = asyncHandler(async (req, res) => {
  const workspaceId = req.targetWorkspaceId;
  await ensureSeededIfEmpty({ Account, Category }, workspaceId);

  const year = optionalYear(req.query.year);
  const month = optionalMonth(req.query.month);

  const activeFilter = { workspaceId, isDeleted: { $ne: true } };
  const [accounts, expenses, incomes, transfers] = await Promise.all([
    Account.find(activeFilter).sort({ isDefault: -1, localId: 1 }).lean(),
    Expense.find(activeFilter).lean(),
    Income.find(activeFilter).lean(),
    Transfer.find(activeFilter).lean(),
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
  const workspaceId = req.targetWorkspaceId;

  const saved = await runInTransaction(async (session) => {
    const nextId = await allocateNextLocalId(Account, workspaceId, session);
    const normalized = normalizeAccountPayload(req.body, nextId);
    normalized.localId = nextId;

    if (normalized.isDefault) {
      await Account.updateMany({ workspaceId, isDeleted: { $ne: true } }, { $set: { isDefault: false } }, sessionOpts(session));
    }

    const uid = uuidv7();
    const checksum = computeRecordChecksum('account', { ...normalized, uid, isDeleted: false });
    const [doc] = await Account.create(
      [{ ...normalized, workspaceId, uid, checksum, isDeleted: false }],
      sessionOpts(session),
    );
    return doc.toObject();
  });

  res.status(201).json({ ok: true, data: saved });
});

export const updateAccount = asyncHandler(async (req, res) => {
  const workspaceId = req.targetWorkspaceId;
  const localId = parseLocalId(req.params.localId);

  const updated = await runInTransaction(async (session) => {
    const existing = await Account.findOne({ workspaceId, localId, isDeleted: { $ne: true } }, null, sessionOpts(session)).lean();
    if (!existing) return null;

    const normalized = normalizeAccountPayload(
      { ...existing, ...req.body, localId, createdAtMs: existing.createdAtMs, updatedAtMs: Date.now() },
      localId,
    );

    if (normalized.isDefault) {
      await Account.updateMany(
        { workspaceId, localId: { $ne: localId }, isDeleted: { $ne: true } },
        { $set: { isDefault: false } },
        sessionOpts(session),
      );
    }

    const uid = existing.uid || uuidv7();
    const checksum = computeRecordChecksum('account', { ...normalized, uid, isDeleted: false });

    return Account.findOneAndUpdate(
      { _id: existing._id },
      { $set: { ...normalized, workspaceId, uid, checksum } },
      sessionOpts(session, { returnDocument: 'after' }),
    ).lean();
  });

  if (!updated) {
    return res.status(404).json({ ok: false, error: 'Account not found' });
  }
  res.json({ ok: true, data: updated });
});

export const setDefaultAccount = asyncHandler(async (req, res) => {
  const workspaceId = req.targetWorkspaceId;
  const localId = parseLocalId(req.params.localId);

  const updated = await runInTransaction(async (session) => {
    const existing = await Account.findOne({ workspaceId, localId, isDeleted: { $ne: true } }, null, sessionOpts(session)).lean();
    if (!existing) return null;

    await Account.updateMany({ workspaceId, isDeleted: { $ne: true } }, { $set: { isDefault: false } }, sessionOpts(session));
    const now = Date.now();
    const uid = existing.uid || uuidv7();
    const checksum = computeRecordChecksum('account', { ...existing, uid, isDefault: true, updatedAtMs: now, isDeleted: false });
    return Account.findOneAndUpdate(
      { _id: existing._id },
      { $set: { isDefault: true, updatedAtMs: now, uid, checksum } },
      sessionOpts(session, { returnDocument: 'after' }),
    ).lean();
  });

  if (!updated) {
    return res.status(404).json({ ok: false, error: 'Account not found' });
  }
  res.json({ ok: true, data: updated });
});

export const setAccountBalanceMode = asyncHandler(async (req, res) => {
  const workspaceId = req.targetWorkspaceId;
  const localId = parseLocalId(req.params.localId);
  const balanceMode = req.body?.balanceMode === 'monthly' ? 'monthly' : 'overall';

  const updated = await runInTransaction(async (session) => {
    const existing = await Account.findOne({ workspaceId, localId, isDeleted: { $ne: true } }, null, sessionOpts(session)).lean();
    if (!existing) return null;

    const now = Date.now();
    const uid = existing.uid || uuidv7();
    const checksum = computeRecordChecksum('account', { ...existing, uid, balanceMode, updatedAtMs: now, isDeleted: false });
    return Account.findOneAndUpdate(
      { _id: existing._id },
      { $set: { balanceMode, updatedAtMs: now, uid, checksum } },
      sessionOpts(session, { returnDocument: 'after' }),
    ).lean();
  });

  if (!updated) {
    return res.status(404).json({ ok: false, error: 'Account not found' });
  }
  res.json({ ok: true, data: updated });
});

export const deleteAccount = asyncHandler(async (req, res) => {
  const workspaceId = req.targetWorkspaceId;
  const localId = parseLocalId(req.params.localId);

  const deleted = await runInTransaction(async (session) => {
    const count = await Account.countDocuments({ workspaceId, isDeleted: { $ne: true } }, sessionOpts(session));
    if (count <= 1) {
      throw new HttpError(400, 'Cannot delete the last remaining account');
    }

    const target = await Account.findOne({ workspaceId, localId, isDeleted: { $ne: true } }, null, sessionOpts(session)).lean();
    if (!target) return null;

    const fallback = await Account.findOne(
      { workspaceId, localId: { $ne: localId }, isDeleted: { $ne: true } },
      null,
      sessionOpts(session),
    )
      .sort({ localId: 1 })
      .lean();

    const now = new Date();
    const retentionUntil = new Date(now.getTime() + env.tombstoneRetentionDays * 86400_000);
    const actor = req.auth?.userId || req.auth?.adminId || 'api';

    if (fallback) {
      await Expense.updateMany(
        { workspaceId, accountId: localId, isDeleted: { $ne: true } },
        { $set: { accountId: fallback.localId, accountUid: fallback.uid || null, updatedAtMs: Date.now() } },
        sessionOpts(session),
      );
      await Income.updateMany(
        { workspaceId, accountId: localId, isDeleted: { $ne: true } },
        { $set: { accountId: fallback.localId, accountUid: fallback.uid || null, updatedAtMs: Date.now() } },
        sessionOpts(session),
      );
      await Transfer.updateMany(
        { workspaceId, isDeleted: { $ne: true }, $or: [{ fromAccountId: localId }, { toAccountId: localId }] },
        {
          $set: {
            isDeleted: true,
            deletedAt: now,
            deletedBy: actor,
            deletionReason: 'cascade_account_delete',
            retentionUntil,
          },
        },
        sessionOpts(session),
      );
      if (target.isDefault) {
        await Account.updateOne({ _id: fallback._id }, { $set: { isDefault: true, updatedAtMs: Date.now() } }, sessionOpts(session));
      }
    }

    const uid = target.uid || uuidv7();
    const nextVersion = (target.version || 0) + 1;
    const checksum = computeRecordChecksum('account', { ...target, uid, isDeleted: true });

    await Account.updateOne(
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
      { workspaceId, entity: 'account', uid },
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
    await removeDeletedRecords(Account, 'account', { _id: target._id }, session);
    await removeDeletedRecords(Transfer, 'transfer', { workspaceId }, session);

    await recordAudit({
      workspaceId,
      actorRole: req.auth?.role || 'user',
      actorId: actor,
      action: 'account_soft_deleted',
      outcome: 'success',
      entity: 'account',
      recordUid: uid,
      req,
      details: { fallbackLocalId: fallback?.localId || null },
      session,
    });

    return target;
  });

  if (!deleted) {
    return res.status(404).json({ ok: false, error: 'Account not found' });
  }
  res.json({ ok: true, deletedLocalId: localId, uid: deleted.uid });
});
