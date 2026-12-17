import { asyncHandler } from '../middleware/errorHandler.js';
import { Setting } from '../models/Setting.js';

export const getSettings = asyncHandler(async (req, res) => {
  const workspaceId = req.targetWorkspaceId;
  const rows = await Setting.find({ workspaceId }).lean();
  const data = Object.fromEntries(rows.map((r) => [r.key, r.value]));
  res.json({ ok: true, data });
});

export const updateSettings = asyncHandler(async (req, res) => {
  const workspaceId = req.targetWorkspaceId;
  const entries = req.body?.settings && typeof req.body.settings === 'object'
    ? Object.entries(req.body.settings)
    : Object.entries(req.body || {}).filter(([k]) => k !== 'workspaceId');

  if (entries.length > 200) {
    return res.status(400).json({ ok: false, error: 'Too many settings in one request (max 200).' });
  }
  if (entries.some(([key, value]) => !key || String(key).length > 100 || String(value ?? '').length > 10000)) {
    return res.status(400).json({ ok: false, error: 'Setting keys must be 1-100 characters and values at most 10000.' });
  }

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
