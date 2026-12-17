import { asyncHandler } from '../middleware/errorHandler.js';
import { Account } from '../models/Account.js';
import { Category } from '../models/Category.js';
import { getWorkspaceAnalytics } from '../services/analyticsService.js';
import { ensureSeededIfEmpty } from '../utils/defaults.js';
import { optionalIsoDate, optionalMonth, optionalYear } from '../utils/validation.js';

export const getDashboard = asyncHandler(async (req, res) => {
  const workspaceId = req.targetWorkspaceId;
  await ensureSeededIfEmpty({ Account, Category }, workspaceId);

  const year = optionalYear(req.query.year);
  const month = optionalMonth(req.query.month);
  const startDate = optionalIsoDate(req.query.startDate);
  const endDate = optionalIsoDate(req.query.endDate);

  const data = await getWorkspaceAnalytics({
    workspaceId,
    year,
    month,
    startDate,
    endDate,
  });

  res.json({ ok: true, workspaceId, ...data });
});
