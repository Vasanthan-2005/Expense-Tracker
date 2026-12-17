import crypto from 'node:crypto';
import { promisify } from 'node:util';
import { env } from '../config/env.js';

const scryptAsync = promisify(crypto.scrypt);
const KEY_LENGTH = 64;
const VALID_ROLES = new Set(['user', 'admin']);

export const USER_TOKEN_TTL_SECONDS = 60 * 60 * 24 * 90;
export const ADMIN_TOKEN_TTL_SECONDS = 60 * 60 * 12;

/** Hashes with scrypt off the main thread so logins don't block other requests. */
export async function hashPassword(password) {
  const salt = crypto.randomBytes(16).toString('hex');
  const derived = await scryptAsync(String(password), salt, KEY_LENGTH);
  return `${salt}:${derived.toString('hex')}`;
}

export async function verifyPassword(password, storedHash) {
  if (typeof storedHash !== 'string' || !storedHash.includes(':')) return false;
  const [salt, keyHex] = storedHash.split(':');
  if (!salt || !keyHex) return false;
  const keyBuf = Buffer.from(keyHex, 'hex');
  if (keyBuf.length !== KEY_LENGTH) return false;
  const derived = await scryptAsync(String(password), salt, KEY_LENGTH);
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

function hmac(data) {
  return crypto.createHmac('sha256', env.authSecret).update(data).digest('base64url');
}

export function signToken(payload, { expiresInSeconds = USER_TOKEN_TTL_SECONDS } = {}) {
  const header = base64UrlEncode({ alg: 'HS256', typ: 'JWT' });
  const nowSec = Math.floor(Date.now() / 1000);
  const body = base64UrlEncode({
    ...payload,
    iat: nowSec,
    exp: nowSec + expiresInSeconds,
  });
  const data = `${header}.${body}`;
  return `${data}.${hmac(data)}`;
}

export function verifyToken(token) {
  if (!token || typeof token !== 'string' || token.length > 4096) return null;
  const parts = token.split('.');
  if (parts.length !== 3) return null;

  const [header, body, sig] = parts;
  const expectedSig = hmac(`${header}.${body}`);

  const sigBuf = Buffer.from(sig);
  const expBuf = Buffer.from(expectedSig);
  if (sigBuf.length !== expBuf.length || !crypto.timingSafeEqual(sigBuf, expBuf)) {
    return null;
  }

  try {
    const decoded = base64UrlDecode(body);
    if (!decoded || typeof decoded !== 'object') return null;
    if (typeof decoded.exp !== 'number' || Math.floor(Date.now() / 1000) > decoded.exp) {
      return null;
    }
    if (!VALID_ROLES.has(decoded.role)) return null;
    return decoded;
  } catch {
    return null;
  }
}

/** Issues a user session token bound to the user's current tokenVersion. */
export function signUserToken(user) {
  return signToken(
    {
      role: 'user',
      userId: user.userId,
      email: user.email,
      tv: user.tokenVersion || 0,
    },
    { expiresInSeconds: USER_TOKEN_TTL_SECONDS }
  );
}

/**
 * Fingerprint of the current master credentials. Embedded in admin tokens so that
 * rotating MASTER_ADMIN_ID / MASTER_ADMIN_PASS invalidates every issued admin session.
 */
export function masterCredentialFingerprint() {
  return crypto
    .createHmac('sha256', env.authSecret)
    .update(`${String(env.masterAdminId).trim().toLowerCase()}\n${env.masterAdminPass}`)
    .digest('base64url')
    .slice(0, 22);
}

export function signAdminToken() {
  return signToken(
    { role: 'admin', adminId: env.masterAdminId, mfp: masterCredentialFingerprint() },
    { expiresInSeconds: ADMIN_TOKEN_TTL_SECONDS }
  );
}

export function isAdminTokenCurrent(decoded) {
  return (
    decoded?.role === 'admin' &&
    typeof decoded.mfp === 'string' &&
    constantTimeEquals(decoded.mfp, masterCredentialFingerprint())
  );
}

export function verifyMasterCredentials(masterId, masterPassword) {
  if (!env.masterAdminId || !env.masterAdminPass) return false;
  const idInput = String(masterId ?? '').trim().toLowerCase();
  const expectedId = String(env.masterAdminId ?? '').trim().toLowerCase();
  // Evaluate both comparisons so timing doesn't reveal which one failed.
  const idOk = constantTimeEquals(idInput, expectedId);
  const passOk = constantTimeEquals(String(masterPassword ?? ''), env.masterAdminPass);
  return idOk && passOk;
}
