import { getDatabaseHealth } from '../config/db.js';

/** Liveness probe: always 200 while the process is up; reports DB connectivity separately. */
export function getHealth(_req, res) {
  const { status } = getDatabaseHealth();
  res.json({
    ok: true,
    service: 'expense-tracker-backend',
    timestamp: new Date().toISOString(),
    uptimeSeconds: Math.round(process.uptime()),
    database: { status, connected: status === 'connected' },
  });
}
