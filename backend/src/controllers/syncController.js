import { asyncHandler } from '../middleware/errorHandler.js';
import { recordAudit } from '../services/auditService.js';
import { processSyncBatch, processSnapshotSync } from '../services/syncService.js';
import { Account } from '../models/Account.js';
import { Category } from '../models/Category.js';
import { Expense } from '../models/Expense.js';
import { Income } from '../models/Income.js';
import { Transfer } from '../models/Transfer.js';
import { Setting } from '../models/Setting.js';
import { SyncState } from '../models/SyncState.js';

const MAX_BATCH_ITEMS = 500;
const MAX_SNAPSHOT_RECORDS_PER_TYPE = 5000;
const SNAPSHOT_KEYS = ['accounts', 'categories', 'expenses', 'incomes', 'transfers', 'settings'];

export const syncBatch = asyncHandler(async (req, res) => {
  const workspaceId = req.targetWorkspaceId;
  const items = Array.isArray(req.body?.items) ? req.body.items : [];

  if (items.length > MAX_BATCH_ITEMS) {
    return res.status(400).json({ ok: false, error: `At most ${MAX_BATCH_ITEMS} sync items per batch.` });
  }

  if (items.length === 0) {
    return res.json({
      ok: true,
      workspaceId,
      processedQueueIds: [],
      failed: [],
      syncedAt: new Date().toISOString(),
    });
  }

  const result = await processSyncBatch(workspaceId, items);
  await recordAudit({
    workspaceId,
    actorRole: req.auth?.role || 'user',
    actorId: req.auth?.userId || req.auth?.adminId || workspaceId,
    action: 'legacy_sync_batch',
    outcome: result.failed.length === 0 ? 'success' : 'failure',
    req,
    details: { processed: result.processedQueueIds.length, failed: result.failed.length },
  });
  res.json({
    ok: result.failed.length === 0,
    workspaceId,
    processedQueueIds: result.processedQueueIds,
    failed: result.failed,
    syncedAt: new Date().toISOString(),
  });
});

export const syncSnapshot = asyncHandler(async (req, res) => {
  const workspaceId = req.targetWorkspaceId;
  const body = req.body && typeof req.body === 'object' ? req.body : {};

  for (const key of SNAPSHOT_KEYS) {
    if (body[key] === undefined) continue;
    if (!Array.isArray(body[key])) {
      return res.status(400).json({ ok: false, error: `Snapshot field "${key}" must be an array.` });
    }
    if (body[key].length > MAX_SNAPSHOT_RECORDS_PER_TYPE) {
      return res.status(400).json({
        ok: false,
        error: `Snapshot field "${key}" exceeds ${MAX_SNAPSHOT_RECORDS_PER_TYPE} records; send it in chunks.`,
      });
    }
    if (body[key].some((row) => !row || typeof row !== 'object')) {
      return res.status(400).json({ ok: false, error: `Snapshot field "${key}" contains invalid records.` });
    }
  }

  const result = await processSnapshotSync(workspaceId, body);
  await recordAudit({
    workspaceId,
    actorRole: req.auth?.role || 'user',
    actorId: req.auth?.userId || req.auth?.adminId || workspaceId,
    action: 'legacy_sync_snapshot',
    outcome: 'success',
    req,
    details: { counts: result.counts, replaceAll: Boolean(body.replaceAll) },
  });
  res.json({
    ok: true,
    workspaceId,
    ...result,
    syncedAt: new Date().toISOString(),
  });
});

export const getSyncStatus = asyncHandler(async (req, res) => {
  const workspaceId = req.targetWorkspaceId;
  const active = { workspaceId, isDeleted: { $ne: true } };
  const [syncState, expenses, incomes, transfers, accounts, categories, settings] =
    await Promise.all([
      SyncState.findOne({ workspaceId }).lean(),
      Expense.countDocuments(active),
      Income.countDocuments(active),
      Transfer.countDocuments(active),
      Account.countDocuments(active),
      Category.countDocuments(active),
      Setting.countDocuments(active),
    ]);

  res.json({
    ok: true,
    workspaceId,
    syncState: syncState || null,
    counts: { expenses, incomes, transfers, accounts, categories, settings },
  });
});
