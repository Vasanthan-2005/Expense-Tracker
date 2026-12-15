import { env } from '../config/env.js';
import { asyncHandler } from '../middleware/errorHandler.js';
import { processSyncBatch, processSnapshotSync } from '../services/syncService.js';
import { Account } from '../models/Account.js';
import { Category } from '../models/Category.js';
import { Expense } from '../models/Expense.js';
import { Income } from '../models/Income.js';
import { Transfer } from '../models/Transfer.js';
import { Setting } from '../models/Setting.js';
import { SyncState } from '../models/SyncState.js';
import { User } from '../models/User.js';

async function ensureUserRecordForSync(req, workspaceId) {
  if (req.auth?.role !== 'user' || !req.auth?.userId || !req.auth?.email) return;
  await User.findOneAndUpdate(
    { userId: workspaceId },
    {
      $setOnInsert: {
        userId: workspaceId,
        email: String(req.auth.email).toLowerCase(),
        name: '',
        passwordHash: 'migrated_reset_required',
        hasMigratedLocalData: true,
        lastLoginAt: new Date(),
      },
    },
    { upsert: true }
  );
}

export const syncBatch = asyncHandler(async (req, res) => {
  const workspaceId = String(req.targetWorkspaceId || req.body?.workspaceId || env.defaultWorkspaceId);
  const items = Array.isArray(req.body?.items) ? req.body.items : [];

  if (items.length === 0) {
    return res.json({
      ok: true,
      workspaceId,
      processedQueueIds: [],
      failed: [],
      syncedAt: new Date().toISOString(),
    });
  }

  await ensureUserRecordForSync(req, workspaceId);
  const result = await processSyncBatch(workspaceId, items);
  res.json({
    ok: result.failed.length === 0,
    workspaceId,
    processedQueueIds: result.processedQueueIds,
    failed: result.failed,
    syncedAt: new Date().toISOString(),
  });
});

export const syncSnapshot = asyncHandler(async (req, res) => {
  const workspaceId = String(req.targetWorkspaceId || req.body?.workspaceId || env.defaultWorkspaceId);
  await ensureUserRecordForSync(req, workspaceId);
  const result = await processSnapshotSync(workspaceId, req.body || {});
  res.json({
    ok: true,
    workspaceId,
    ...result,
    syncedAt: new Date().toISOString(),
  });
});

export const getSyncStatus = asyncHandler(async (req, res) => {
  const workspaceId = String(req.targetWorkspaceId || req.query?.workspaceId || env.defaultWorkspaceId);
  const [syncState, expenses, incomes, transfers, accounts, categories, settings] =
    await Promise.all([
      SyncState.findOne({ workspaceId }).lean(),
      Expense.countDocuments({ workspaceId }),
      Income.countDocuments({ workspaceId }),
      Transfer.countDocuments({ workspaceId }),
      Account.countDocuments({ workspaceId }),
      Category.countDocuments({ workspaceId }),
      Setting.countDocuments({ workspaceId }),
    ]);

  res.json({
    ok: true,
    workspaceId,
    syncState: syncState || null,
    counts: { expenses, incomes, transfers, accounts, categories, settings },
  });
});
