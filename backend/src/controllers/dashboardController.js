import { env } from '../config/env.js';
import { asyncHandler } from '../middleware/errorHandler.js';
import { Account } from '../models/Account.js';
import { Category } from '../models/Category.js';
import { getWorkspaceAnalytics } from '../services/analyticsService.js';
import { ensureSeededIfEmpty } from '../utils/defaults.js';

export const getDashboard = asyncHandler(async (req, res) => {
  const workspaceId = String(req.targetWorkspaceId || req.query?.workspaceId || env.defaultWorkspaceId);
  await ensureSeededIfEmpty({ Account, Category }, workspaceId);

  const year = req.query.year ? Number(req.query.year) : undefined;
  const month = req.query.month ? Number(req.query.month) : undefined;
  const startDate = req.query.startDate ? String(req.query.startDate) : undefined;
  const endDate = req.query.endDate ? String(req.query.endDate) : undefined;

  const data = await getWorkspaceAnalytics({
    workspaceId,
    year,
    month,
    startDate,
    endDate,
  });

  res.json({ ok: true, workspaceId, ...data });
});
