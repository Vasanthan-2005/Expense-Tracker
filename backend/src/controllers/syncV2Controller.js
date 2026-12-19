import { asyncHandler } from '../middleware/errorHandler.js';
import { inventory, MAX_PUSH, pullChanges, pushMutations } from '../sync/v2Engine.js';

export const syncV2Push = asyncHandler(async (req, res) => {
  const mutations = req.body?.mutations;
  if (!Array.isArray(mutations)) {
    return res.status(400).json({ ok: false, error: 'mutations must be an array' });
  }
  if (mutations.length > MAX_PUSH) {
    return res.status(400).json({ ok: false, error: `At most ${MAX_PUSH} mutations per request` });
  }
  const results = await pushMutations(req.targetWorkspaceId, mutations);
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
