import { asyncHandler } from '../middleware/errorHandler.js';
import { SyncState } from '../models/SyncState.js';
import { User } from '../models/User.js';
import { getReconciliationHistory, reconcileWorkspace } from '../sync/reconcileEngine.js';
import {
  getSyncDashboard,
  inventory,
  listConflicts,
  MAX_PUSH,
  pullChanges,
  pushMutations,
  resolveConflict,
  verifyWorkspaceRecords,
} from '../sync/v2Engine.js';

export const syncV2Push = asyncHandler(async (req, res) => {
  const mutations = req.body?.mutations;
  if (!Array.isArray(mutations)) {
    return res.status(400).json({ ok: false, error: 'mutations must be an array' });
  }
  if (mutations.length > MAX_PUSH) {
    return res.status(400).json({ ok: false, error: `At most ${MAX_PUSH} mutations per request` });
  }
  const batchKey = req.headers['x-idempotency-key'] || req.body?.idempotencyKey || null;
  const results = await pushMutations(req.targetWorkspaceId, mutations, {
    batchKey: typeof batchKey === 'string' ? batchKey.slice(0, 128) : null,
    actorRole: req.auth?.role || 'user',
    actorId: req.auth?.userId || req.auth?.adminId || req.targetWorkspaceId,
    req,
  });
  res.json({ ok: true, results, serverTime: Date.now() });
});

export const syncV2Pull = asyncHandler(async (req, res) => {
  const cursor = typeof req.query.cursor === 'string' ? req.query.cursor.slice(0, 200) : null;
  const page = await pullChanges(req.targetWorkspaceId, {
    cursor,
    resume: req.query.resume === '1',
    limit: Number(req.query.limit) || 500,
  });
  res.json({ ok: true, ...page });
});

export const syncV2Inventory = asyncHandler(async (req, res) => {
  const items = await inventory(req.targetWorkspaceId);
  res.json({ ok: true, items, serverTime: Date.now() });
});

export const syncV2Verify = asyncHandler(async (req, res) => {
  const records = req.body?.records;
  if (!Array.isArray(records)) {
    return res.status(400).json({ ok: false, error: 'records must be an array' });
  }
  const report = await verifyWorkspaceRecords(req.targetWorkspaceId, records, { markVerified: true });
  res.json({ ok: true, ...report });
});

export const syncV2Dashboard = asyncHandler(async (req, res) => {
  const dashboard = await getSyncDashboard(req.targetWorkspaceId);
  res.json({ ok: true, ...dashboard });
});

export const syncV2Conflicts = asyncHandler(async (req, res) => {
  const status = typeof req.query.status === 'string' ? req.query.status : 'open';
  const conflicts = await listConflicts(req.targetWorkspaceId, { status });
  res.json({ ok: true, conflicts });
});

export const syncV2ResolveConflict = asyncHandler(async (req, res) => {
  const { conflictId } = req.params;
  const { strategy, mergedData, resolutionNotes } = req.body || {};
  const result = await resolveConflict(req.targetWorkspaceId, String(conflictId), {
    strategy,
    mergedData,
    resolutionNotes,
    actorId: req.auth?.userId || req.auth?.adminId || req.targetWorkspaceId,
    actorRole: req.auth?.role || 'user',
    req,
  });
  if (!result) {
    return res.status(404).json({ ok: false, error: 'Conflict not found' });
  }
  res.json({ ok: true, ...result });
});

export const syncV2Reconcile = asyncHandler(async (req, res) => {
  const records = Array.isArray(req.body?.records) ? req.body.records : [];
  const report = await reconcileWorkspace(req.targetWorkspaceId, records, {
    actorId: req.auth?.userId || req.auth?.adminId || req.targetWorkspaceId,
    actorRole: req.auth?.role || 'user',
    req,
  });
  res.json({ ok: true, ...report });
});

export const syncV2ReconcileHistory = asyncHandler(async (req, res) => {
  const history = await getReconciliationHistory(req.targetWorkspaceId, {
    limit: Number(req.query.limit) || 20,
  });
  res.json({ ok: true, history });
});

export const syncV2MigrationReport = asyncHandler(async (req, res) => {
  const { status, totalIdentified, migratedCount, verifiedCount } = req.body || {};
  const allowed = new Set(['not_started', 'in_progress', 'completed', 'partial', 'failed']);
  if (status && !allowed.has(status)) {
    return res.status(400).json({ ok: false, error: 'Invalid migration status' });
  }
  const update = {};
  if (status) update.migrationStatus = status;
  if (Number.isInteger(totalIdentified) && totalIdentified >= 0) update.migrationTotalIdentified = totalIdentified;
  if (Number.isInteger(migratedCount) && migratedCount >= 0) update.migrationMigratedCount = migratedCount;
  if (Number.isInteger(verifiedCount) && verifiedCount >= 0) update.migrationVerifiedCount = verifiedCount;

  const state = await SyncState.findOneAndUpdate(
    { workspaceId: req.targetWorkspaceId },
    { $set: update },
    { upsert: true, returnDocument: 'after' },
  ).lean();

  if (status === 'completed') {
    await User.updateOne({ userId: req.targetWorkspaceId }, { $set: { hasMigratedLocalData: true } });
  }
  res.json({ ok: true, syncState: state });
});
