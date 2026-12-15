import { env } from '../config/env.js';
import { asyncHandler } from '../middleware/errorHandler.js';
import { Transfer } from '../models/Transfer.js';
import { normalizeTransferPayload } from '../services/syncService.js';
import { allocateNextLocalId } from '../utils/defaults.js';

export const listTransfers = asyncHandler(async (req, res) => {
  const workspaceId = String(req.targetWorkspaceId || req.query?.workspaceId || env.defaultWorkspaceId);
  const filter = { workspaceId };
  if (req.query.accountId) {
    const id = Number(req.query.accountId);
    filter.$or = [{ fromAccountId: id }, { toAccountId: id }];
  }
  if (req.query.startDate || req.query.endDate) {
    filter.date = {};
    if (req.query.startDate) filter.date.$gte = String(req.query.startDate).slice(0, 10);
    if (req.query.endDate) filter.date.$lte = String(req.query.endDate).slice(0, 10);
  }

  const transfers = await Transfer.find(filter)
    .sort({ date: -1, time: -1, localId: -1 })
    .lean();

  res.json({ ok: true, data: transfers });
});

export const createTransfer = asyncHandler(async (req, res) => {
  const workspaceId = String(req.targetWorkspaceId || req.body?.workspaceId || env.defaultWorkspaceId);
  const fromId = Number(req.body?.fromAccountId ?? req.body?.from_account_id);
  const toId = Number(req.body?.toAccountId ?? req.body?.to_account_id);
  if (fromId === toId) {
    return res.status(400).json({ ok: false, error: 'Source and destination accounts must differ' });
  }

  const nextId = await allocateNextLocalId(Transfer, workspaceId);
  const normalized = normalizeTransferPayload(req.body, nextId);
  const saved = await Transfer.findOneAndUpdate(
    { workspaceId, localId: normalized.localId },
    { $set: { ...normalized, workspaceId } },
    { upsert: true, new: true }
  ).lean();

  res.status(201).json({ ok: true, data: saved });
});

export const updateTransfer = asyncHandler(async (req, res) => {
  const workspaceId = String(req.targetWorkspaceId || req.body?.workspaceId || req.query?.workspaceId || env.defaultWorkspaceId);
  const localId = Number(req.params.localId);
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
    { new: true }
  ).lean();

  res.json({ ok: true, data: updated });
});

export const deleteTransfer = asyncHandler(async (req, res) => {
  const workspaceId = String(req.targetWorkspaceId || req.query?.workspaceId || env.defaultWorkspaceId);
  const localId = Number(req.params.localId);
  const result = await Transfer.deleteOne({ workspaceId, localId });
  if (result.deletedCount === 0) {
    return res.status(404).json({ ok: false, error: 'Transfer not found' });
  }
  res.json({ ok: true, deletedLocalId: localId });
});
