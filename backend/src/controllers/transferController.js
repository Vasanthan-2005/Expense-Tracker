import { env } from '../config/env.js';
import { asyncHandler } from '../middleware/errorHandler.js';
import { Account } from '../models/Account.js';
import { SyncTombstone } from '../models/SyncTombstone.js';
import { Transfer } from '../models/Transfer.js';
import { recordAudit } from '../services/auditService.js';
import { normalizeTransferPayload } from '../services/syncService.js';
import { computeRecordChecksum } from '../sync/checksum.js';
import { removeDeletedRecords } from '../sync/removeDeleted.js';
import { uuidv7 } from '../sync/uids.js';
import { allocateNextLocalId } from '../utils/defaults.js';
import { runInTransaction, sessionOpts } from '../utils/transaction.js';
import { optionalInt, optionalIsoDate, parseLocalId } from '../utils/validation.js';

export const listTransfers = asyncHandler(async (req, res) => {
  const workspaceId = req.targetWorkspaceId;
  const filter = { workspaceId, isDeleted: { $ne: true } };
  const accountId = optionalInt(req.query.accountId);
  const startDate = optionalIsoDate(req.query.startDate);
  const endDate = optionalIsoDate(req.query.endDate);
  if (accountId !== undefined) {
    filter.$or = [{ fromAccountId: accountId }, { toAccountId: accountId }];
  }
  if (startDate || endDate) {
    filter.date = {};
    if (startDate) filter.date.$gte = startDate;
    if (endDate) filter.date.$lte = endDate;
  }

  const transfers = await Transfer.find(filter)
    .sort({ date: -1, time: -1, localId: -1 })
    .lean();

  res.json({ ok: true, data: transfers });
});

export const createTransfer = asyncHandler(async (req, res) => {
  const workspaceId = req.targetWorkspaceId;
  const body = req.body && typeof req.body === 'object' ? req.body : {};
  const fromId = optionalInt(body.fromAccountId ?? body.from_account_id);
  const toId = optionalInt(body.toAccountId ?? body.to_account_id);
  if (fromId === undefined || toId === undefined) {
    return res.status(400).json({ ok: false, error: 'Source and destination accounts are required' });
  }
  if (fromId === toId) {
    return res.status(400).json({ ok: false, error: 'Source and destination accounts must differ' });
  }

  const saved = await runInTransaction(async (session) => {
    const nextId = await allocateNextLocalId(Transfer, workspaceId, session);
    const normalized = normalizeTransferPayload(body, nextId);
    normalized.localId = nextId;

    const [fromAcc, toAcc] = await Promise.all([
      Account.findOne({ workspaceId, localId: normalized.fromAccountId, isDeleted: { $ne: true } }, null, sessionOpts(session)).select({ uid: 1 }).lean(),
      Account.findOne({ workspaceId, localId: normalized.toAccountId, isDeleted: { $ne: true } }, null, sessionOpts(session)).select({ uid: 1 }).lean(),
    ]);
    const uid = uuidv7();
    const fromAccountUid = fromAcc?.uid ?? null;
    const toAccountUid = toAcc?.uid ?? null;
    const checksum = computeRecordChecksum('transfer', {
      ...normalized,
      uid,
      fromAccountUid,
      toAccountUid,
      isDeleted: false,
    });

    const [doc] = await Transfer.create(
      [
        {
          ...normalized,
          workspaceId,
          uid,
          fromAccountUid,
          toAccountUid,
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

export const updateTransfer = asyncHandler(async (req, res) => {
  const workspaceId = req.targetWorkspaceId;
  const localId = parseLocalId(req.params.localId);

  const existing = await Transfer.findOne({ workspaceId, localId, isDeleted: { $ne: true } }).lean();
  if (!existing) {
    return res.status(404).json({ ok: false, error: 'Transfer not found' });
  }

  const normalized = normalizeTransferPayload(
    { ...existing, ...req.body, localId, createdAtMs: existing.createdAtMs, updatedAtMs: Date.now() },
    localId,
  );
  if (normalized.fromAccountId === normalized.toAccountId) {
    return res.status(400).json({ ok: false, error: 'Source and destination accounts must differ' });
  }

  const updated = await runInTransaction(async (session) => {
    const [fromAcc, toAcc] = await Promise.all([
      Account.findOne({ workspaceId, localId: normalized.fromAccountId, isDeleted: { $ne: true } }, null, sessionOpts(session)).select({ uid: 1 }).lean(),
      Account.findOne({ workspaceId, localId: normalized.toAccountId, isDeleted: { $ne: true } }, null, sessionOpts(session)).select({ uid: 1 }).lean(),
    ]);
    const uid = existing.uid || uuidv7();
    const fromAccountUid = fromAcc?.uid || existing.fromAccountUid || null;
    const toAccountUid = toAcc?.uid || existing.toAccountUid || null;
    const checksum = computeRecordChecksum('transfer', {
      ...normalized,
      uid,
      fromAccountUid,
      toAccountUid,
      isDeleted: false,
    });

    return Transfer.findOneAndUpdate(
      { _id: existing._id },
      { $set: { ...normalized, workspaceId, uid, fromAccountUid, toAccountUid, checksum } },
      sessionOpts(session, { returnDocument: 'after' }),
    ).lean();
  });

  res.json({ ok: true, data: updated });
});

export const deleteTransfer = asyncHandler(async (req, res) => {
  const workspaceId = req.targetWorkspaceId;
  const localId = parseLocalId(req.params.localId);

  const deleted = await runInTransaction(async (session) => {
    const existing = await Transfer.findOne({ workspaceId, localId, isDeleted: { $ne: true } }, null, sessionOpts(session)).lean();
    if (!existing) return null;

    const now = new Date();
    const uid = existing.uid || uuidv7();
    const nextVersion = (existing.version || 0) + 1;
    const retentionUntil = new Date(now.getTime() + env.tombstoneRetentionDays * 86400_000);
    const checksum = computeRecordChecksum('transfer', { ...existing, uid, isDeleted: true });

    await Transfer.updateOne(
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
      { workspaceId, entity: 'transfer', uid },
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
    await removeDeletedRecords(Transfer, 'transfer', { _id: existing._id }, session);

    await recordAudit({
      workspaceId,
      actorRole: req.auth?.role || 'user',
      actorId: req.auth?.userId || req.auth?.adminId,
      action: 'transfer_soft_deleted',
      outcome: 'success',
      entity: 'transfer',
      recordUid: uid,
      req,
      session,
    });

    return existing;
  });

  if (!deleted) {
    return res.status(404).json({ ok: false, error: 'Transfer not found' });
  }
  res.json({ ok: true, deletedLocalId: localId, uid: deleted.uid });
});
