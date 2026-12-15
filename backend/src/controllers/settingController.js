import { env } from '../config/env.js';
import { asyncHandler } from '../middleware/errorHandler.js';
import { Setting } from '../models/Setting.js';

export const getSettings = asyncHandler(async (req, res) => {
  const workspaceId = String(req.targetWorkspaceId || req.query?.workspaceId || env.defaultWorkspaceId);
  const rows = await Setting.find({ workspaceId }).lean();
  const data = Object.fromEntries(rows.map((r) => [r.key, r.value]));
  res.json({ ok: true, data });
});

export const updateSettings = asyncHandler(async (req, res) => {
  const workspaceId = String(req.targetWorkspaceId || req.body?.workspaceId || req.query?.workspaceId || env.defaultWorkspaceId);
  const entries = req.body?.settings && typeof req.body.settings === 'object'
    ? Object.entries(req.body.settings)
    : Object.entries(req.body || {}).filter(([k]) => k !== 'workspaceId');

  if (entries.length > 0) {
    await Setting.bulkWrite(
      entries.map(([key, value]) => ({
        updateOne: {
          filter: { workspaceId, key: String(key) },
          update: { $set: { workspaceId, key: String(key), value: String(value ?? ''), updatedAtMs: Date.now() } },
          upsert: true,
        },
      })),
      { ordered: false }
    );
  }

  const rows = await Setting.find({ workspaceId }).lean();
  const data = Object.fromEntries(rows.map((r) => [r.key, r.value]));
  res.json({ ok: true, data });
});
