import { env } from '../config/env.js';
import { verifyToken } from '../utils/auth.js';

export function extractBearerToken(req) {
  const authHeader = req.headers.authorization || '';
  if (authHeader.startsWith('Bearer ')) {
    return authHeader.slice(7).trim();
  }
  const alt = req.headers['x-auth-token'];
  return typeof alt === 'string' ? alt.trim() : null;
}

export function requireAuth(req, res, next) {
  const token = extractBearerToken(req);
  const decoded = verifyToken(token);
  if (!decoded) {
    return res.status(401).json({
      ok: false,
      error: 'Authentication required. Please log in.',
    });
  }

  req.auth = decoded;

  if (decoded.role === 'admin') {
    req.targetWorkspaceId = String(
      req.query?.workspaceId || req.body?.workspaceId || env.defaultWorkspaceId
    );
  } else {
    req.targetWorkspaceId = String(decoded.userId || '');
    if (!req.targetWorkspaceId) {
      return res.status(401).json({ ok: false, error: 'Invalid user session token' });
    }
  }

  next();
}

export function requireAdmin(req, res, next) {
  const token = extractBearerToken(req);
  const decoded = verifyToken(token);
  if (!decoded) {
    return res.status(401).json({
      ok: false,
      error: 'Admin login required.',
    });
  }
  if (decoded.role !== 'admin') {
    return res.status(403).json({
      ok: false,
      error: 'Master admin access required.',
    });
  }

  req.auth = decoded;
  next();
}
