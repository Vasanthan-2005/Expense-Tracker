import { asyncHandler } from '../middleware/errorHandler.js';
import { Transfer } from '../models/Transfer.js';
import { normalizeTransferPayload } from '../services/syncService.js';
import { allocateNextLocalId } from '../utils/defaults.js';
import { optionalInt, optionalIsoDate, parseLocalId } from '../utils/validation.js';

export const listTransfers = asyncHandler(async (req, res) => {
  const workspaceId = req.targetWorkspaceId;
  const filter = { workspaceId };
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

  const nextId = await allocateNextLocalId(Transfer, workspaceId);
  const normalized = normalizeTransferPayload(body, nextId);
  const saved = await Transfer.findOneAndUpdate(
    { workspaceId, localId: normalized.localId },
    { $set: { ...normalized, workspaceId } },
    { upsert: true, returnDocument: 'after' }
  ).lean();

  res.status(201).json({ ok: true, data: saved });
});

export const updateTransfer = asyncHandler(async (req, res) => {
  const workspaceId = req.targetWorkspaceId;
  const localId = parseLocalId(req.params.localId);
  const existing = await Transfer.findOne({ workspaceId, localId }).lean();
  if (!existing) {
    return res.status(404).json({ ok: false, error: 'Transfer not found' });
  }

  const normalized = normalizeTransferPayload(
    { ...existing, ...req.body, localId, updatedAtMs: Date.now() },
    localId
  );
  if (normalized.fromAccountId === normalized.toAccountId) {
    return res.status(400).json({ ok: false, error: 'Source and destination accounts must differ' });
  }

  const updated = await Transfer.findOneAndUpdate(
    { workspaceId, localId },
    { $set: { ...normalized, workspaceId } },
    { returnDocument: 'after' }
  ).lean();

  res.json({ ok: true, data: updated });
});

export const deleteTransfer = asyncHandler(async (req, res) => {
  const workspaceId = req.targetWorkspaceId;
  const localId = parseLocalId(req.params.localId);
  const result = await Transfer.deleteOne({ workspaceId, localId });
  if (result.deletedCount === 0) {
    return res.status(404).json({ ok: false, error: 'Transfer not found' });
  }
  res.json({ ok: true, deletedLocalId: localId });
});
