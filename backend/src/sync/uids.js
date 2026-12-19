import crypto from 'node:crypto';

/** Fixed RFC 4122 namespace for Expense Tracker deterministic UUIDs. */
export const UID_NAMESPACE = '6f8a3c1e-9b2d-4e5f-8a7b-1c2d3e4f5a6b';

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

export function isUuid(value) {
  return typeof value === 'string' && UUID_RE.test(value);
}

/** RFC 4122 UUID version 5 (SHA-1, name-based). Matches Dart `Uuid().v5`. */
export function uuidv5(name, namespace = UID_NAMESPACE) {
  const ns = Buffer.from(namespace.replace(/-/g, ''), 'hex');
  const hash = crypto.createHash('sha1').update(ns).update(Buffer.from(String(name), 'utf8')).digest();
  const b = hash.subarray(0, 16);
  b[6] = (b[6] & 0x0f) | 0x50;
  b[8] = (b[8] & 0x3f) | 0x80;
  const h = b.toString('hex');
  return `${h.slice(0, 8)}-${h.slice(8, 12)}-${h.slice(12, 16)}-${h.slice(16, 20)}-${h.slice(20)}`;
}

/**
 * UID for a built-in default account/category. Every device and the server
 * derive the same UID, so defaults merge instead of duplicating.
 */
export function defaultUid(entity, localId) {
  return uuidv5(`expense-tracker:default:${entity}:${localId}`);
}
