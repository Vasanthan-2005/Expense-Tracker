import crypto from 'node:crypto';
import { env } from '../config/env.js';

export function hashPassword(password) {
  const salt = crypto.randomBytes(16).toString('hex');
  const derived = crypto.scryptSync(String(password), salt, 64).toString('hex');
  return `${salt}:${derived}`;
}

export function verifyPassword(password, storedHash) {
  if (!storedHash || !storedHash.includes(':')) return false;
  const [salt, keyHex] = storedHash.split(':');
  if (!salt || !keyHex) return false;
  const keyBuf = Buffer.from(keyHex, 'hex');
  const derived = crypto.scryptSync(String(password), salt, 64);
  if (keyBuf.length !== derived.length) return false;
  return crypto.timingSafeEqual(keyBuf, derived);
}

export function constantTimeEquals(a, b) {
  const hashA = crypto.createHash('sha256').update(String(a ?? '')).digest();
  const hashB = crypto.createHash('sha256').update(String(b ?? '')).digest();
  return crypto.timingSafeEqual(hashA, hashB);
}

function base64UrlEncode(value) {
  const str = typeof value === 'string' ? value : JSON.stringify(value);
  return Buffer.from(str, 'utf8').toString('base64url');
}

function base64UrlDecode(str) {
  return JSON.parse(Buffer.from(str, 'base64url').toString('utf8'));
}

export function signToken(payload, { expiresInSeconds = 60 * 60 * 24 * 30 } = {}) {
  const header = base64UrlEncode({ alg: 'HS256', typ: 'JWT' });
  const nowSec = Math.floor(Date.now() / 1000);
  const body = base64UrlEncode({
    ...payload,
    iat: nowSec,
    exp: nowSec + expiresInSeconds,
  });
  const data = `${header}.${body}`;
  const sig = crypto
    .createHmac('sha256', env.authSecret)
    .update(data)
    .digest('base64url');
  return `${data}.${sig}`;
}

export function verifyToken(token) {
  if (!token || typeof token !== 'string') return null;
  const parts = token.split('.');
  if (parts.length !== 3) return null;

  const [header, body, sig] = parts;
  const data = `${header}.${body}`;
  const expectedSig = crypto
    .createHmac('sha256', env.authSecret)
    .update(data)
    .digest('base64url');

  const sigBuf = Buffer.from(sig);
  const expBuf = Buffer.from(expectedSig);
  if (sigBuf.length !== expBuf.length || !crypto.timingSafeEqual(sigBuf, expBuf)) {
    return null;
  }

  try {
    const decoded = base64UrlDecode(body);
    if (decoded.exp && Math.floor(Date.now() / 1000) > decoded.exp) {
      return null;
    }
    return decoded;
  } catch {
    return null;
  }
}

export function verifyMasterCredentials(masterId, masterPassword) {
  const idInput = String(masterId ?? '').trim().toLowerCase();
  const expectedId = String(env.masterAdminId ?? '').trim().toLowerCase();
  return (
    constantTimeEquals(idInput, expectedId) &&
    constantTimeEquals(String(masterPassword ?? ''), env.masterAdminPass)
  );
}
