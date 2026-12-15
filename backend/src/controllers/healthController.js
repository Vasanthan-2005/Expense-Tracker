import { getDatabaseHealth } from '../config/db.js';
import { env } from '../config/env.js';

export function getHealth(req, res) {
  const db = getDatabaseHealth();
  res.json({
    ok: true,
    service: 'expense-tracker-backend',
    timestamp: new Date().toISOString(),
    uptimeSeconds: Math.round(process.uptime()),
    defaultWorkspaceId: env.defaultWorkspaceId,
    database: db,
  });
}
