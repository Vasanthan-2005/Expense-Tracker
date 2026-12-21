import mongoose from 'mongoose';
import { env } from '../config/env.js';
import { User } from '../models/User.js';
import { recordAudit } from '../services/auditService.js';
import { isAdminTokenCurrent, verifyToken } from '../utils/auth.js';
import { createMyverseIdVerifier } from '../utils/myverseId.js';

// Optional single sign-on with MYVERSE ID (public key only; unset = unchanged behaviour).
const verifyMyverseId = createMyverseIdVerifier(process.env.MYVERSE_ID_PUBLIC_KEY || '', 'expense');
import { asyncHandler } from './errorHandler.js';

export function extractBearerToken(req) {
  const authHeader = req.headers.authorization || '';
  if (authHeader.startsWith('Bearer ')) {
    return authHeader.slice(7).trim();
  }
  const alt = req.headers['x-auth-token'];
  return typeof alt === 'string' ? alt.trim() : null;
}

/** Normalises a client-supplied workspace id (query values may arrive as arrays). */
function readWorkspaceParam(value) {
  const raw = Array.isArray(value) ? value[0] : value;
  if (typeof raw !== 'string') return '';
  return raw.trim().slice(0, 128);
}

/**
 * Responds 503 when MongoDB is unavailable. During an in-progress cold-start
 * connect (`readyState === 2`), waits briefly so woken containers can serve the
 * request cleanly instead of failing immediately with 503.
 */
export const requireDatabase = asyncHandler(async (_req, res, next) => {
  if (mongoose.connection.readyState === 1) return next();
  if (mongoose.connection.readyState === 2) {
    const deadline = Date.now() + 8000;
    while (mongoose.connection.readyState === 2 && Date.now() < deadline) {
      await new Promise((r) => setTimeout(r, 200));
    }
    if (mongoose.connection.readyState === 1) return next();
  }
  return res.status(503).json({
    ok: false,
    error: 'Database is temporarily unavailable. Please retry shortly.',
  });
});

export const requireAuth = asyncHandler(async (req, res, next) => {
  const token = extractBearerToken(req);
  const decoded = verifyToken(token);
  if (!decoded && verifyMyverseId) {
    const id = verifyMyverseId(token);
    if (id) {
      // Maps strictly to the Expense Tracker account this MYVERSE ID was linked to.
      const user = await User.findOne({ userId: id.linkedUserId }).select('userId email isActive').lean();
      if (!user) return res.status(401).json({ ok: false, error: 'Linked account not found. Please log in.' });
      if (user.isActive === false) {
        await recordAudit({
          workspaceId: user.userId,
          actorRole: 'user',
          actorId: user.userId,
          action: 'auth_denied_inactive',
          outcome: 'denied',
          req,
        });
        return res.status(403).json({ ok: false, error: 'Account is deactivated.' });
      }
      req.auth = { role: 'user', userId: user.userId, email: user.email, viaMyverseId: true };
      req.targetWorkspaceId = user.userId;
      return next();
    }
  }
  if (!decoded) {
    if (token) {
      await recordAudit({
        actorRole: 'anonymous',
        action: 'auth_invalid_token',
        outcome: 'denied',
        req,
      });
    }
    return res.status(401).json({ ok: false, error: 'Authentication required. Please log in.' });
  }

  if (decoded.role === 'admin') {
    if (!isAdminTokenCurrent(decoded)) {
      await recordAudit({
        actorRole: 'admin',
        actorId: decoded.adminId || null,
        action: 'admin_session_expired',
        outcome: 'denied',
        req,
      });
      return res.status(401).json({ ok: false, error: 'Admin session expired. Please log in again.' });
    }
    req.auth = decoded;
    req.targetWorkspaceId =
      readWorkspaceParam(req.query?.workspaceId) ||
      readWorkspaceParam(req.body?.workspaceId) ||
      env.defaultWorkspaceId;
    return next();
  }

  const userId = typeof decoded.userId === 'string' ? decoded.userId : '';
  if (!userId) {
    return res.status(401).json({ ok: false, error: 'Invalid user session token' });
  }

  // Tokens are revoked when the account is deleted or its credentials are reset.
  const user = await User.findOne({ userId }).select('userId email tokenVersion isActive').lean();
  if (!user || (user.tokenVersion || 0) !== (decoded.tv || 0)) {
    await recordAudit({
      workspaceId: userId,
      actorRole: 'user',
      actorId: userId,
      action: 'auth_session_revoked',
      outcome: 'denied',
      req,
    });
    return res.status(401).json({
      ok: false,
      code: 'SESSION_REVOKED',
      error: 'Your session has expired. Please sign in again.',
    });
  }
  if (user.isActive === false) {
    await recordAudit({
      workspaceId: userId,
      actorRole: 'user',
      actorId: userId,
      action: 'auth_denied_inactive',
      outcome: 'denied',
      req,
    });
    return res.status(403).json({
      ok: false,
      code: 'ACCOUNT_DEACTIVATED',
      error: 'Your account has been deactivated.',
    });
  }

  req.auth = { ...decoded, email: user.email };
  req.targetWorkspaceId = userId;
  next();
});

export function requireAdmin(req, res, next) {
  const decoded = verifyToken(extractBearerToken(req));
  if (!decoded) {
    return res.status(401).json({ ok: false, error: 'Admin login required.' });
  }
  if (decoded.role !== 'admin') {
    return res.status(403).json({ ok: false, error: 'Master admin access required.' });
  }
  if (!isAdminTokenCurrent(decoded)) {
    return res.status(401).json({ ok: false, error: 'Admin session expired. Please log in again.' });
  }

  req.auth = decoded;
  next();
}
