import { AuditLog } from '../models/AuditLog.js';
import { uuidv7 } from '../sync/uids.js';
import { sessionOpts } from '../utils/transaction.js';

const SENSITIVE_KEY_RE = /pass|secret|token|authorization|cookie|key|hash|credential/i;

export function sanitizeAuditDetails(obj, depth = 0) {
  if (obj === null || obj === undefined) return obj;
  if (depth > 4) return '[truncated]';
  if (typeof obj !== 'object') return obj;
  if (Array.isArray(obj)) return obj.slice(0, 25).map((item) => sanitizeAuditDetails(item, depth + 1));

  const out = {};
  for (const [k, v] of Object.entries(obj)) {
    if (SENSITIVE_KEY_RE.test(k)) {
      out[k] = '[REDACTED]';
    } else {
      out[k] = sanitizeAuditDetails(v, depth + 1);
    }
  }
  return out;
}

export function extractClientIp(req) {
  if (!req) return null;
  const xff = req.headers?.['x-forwarded-for'];
  if (typeof xff === 'string' && xff.trim()) return xff.split(',')[0].trim().slice(0, 64);
  return req.ip || req.socket?.remoteAddress || null;
}

export async function recordAudit({
  workspaceId = null,
  actorRole = 'system',
  actorId = null,
  action,
  outcome = 'success',
  entity = null,
  recordUid = null,
  req = null,
  details = {},
  session = null,
}) {
  try {
    await AuditLog.create(
      [
        {
          auditId: uuidv7(),
          workspaceId,
          actorRole,
          actorId,
          action,
          outcome,
          entity,
          recordUid,
          ipAddress: extractClientIp(req),
          details: sanitizeAuditDetails(details),
        },
      ],
      sessionOpts(session),
    );
  } catch (err) {
    // Audit logging must never expose secrets in stderr or crash primary ops unless explicit.
    if (process.env.NODE_ENV !== 'test') {
      console.error('[Audit] Failed to persist audit entry:', action, err?.message);
    }
  }
}
