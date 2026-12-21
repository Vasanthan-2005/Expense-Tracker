import crypto from 'node:crypto';

/** Legacy namespace retained solely for identifying pre-v7 deterministic default UIDs during migration. */
export const UID_NAMESPACE = '6f8a3c1e-9b2d-4e5f-8a7b-1c2d3e4f5a6b';

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const UUID_V7_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

export function isUuid(value) {
  return typeof value === 'string' && UUID_RE.test(value);
}

export function isUuidV7(value) {
  return typeof value === 'string' && UUID_V7_RE.test(value);
}

let lastMs = 0;
let seq = 0;

/**
 * Generates an RFC 9562 UUID v7 with monotonic 12-bit sub-millisecond counter
 * so records created within the same millisecond are strictly ordered and unique.
 */
export function uuidv7(nowMs = Date.now()) {
  let ms = Math.max(0, Math.floor(nowMs));
  if (ms <= lastMs) {
    seq += 1;
    if (seq > 0x0fff) {
      lastMs += 1;
      seq = crypto.randomInt(0, 0x0400);
    }
    ms = lastMs;
  } else {
    lastMs = ms;
    seq = crypto.randomInt(0, 0x0400);
  }

  const buf = crypto.randomBytes(16);
  // 48-bit big-endian Unix epoch milliseconds in bytes 0..5
  buf[0] = Math.floor(ms / 0x10000000000) & 0xff;
  buf[1] = Math.floor(ms / 0x100000000) & 0xff;
  buf[2] = Math.floor(ms / 0x1000000) & 0xff;
  buf[3] = Math.floor(ms / 0x10000) & 0xff;
  buf[4] = Math.floor(ms / 0x100) & 0xff;
  buf[5] = ms & 0xff;

  // Version 7 (0111) + high 4 bits of 12-bit monotonic seq
  buf[6] = 0x70 | ((seq >>> 8) & 0x0f);
  // Low 8 bits of monotonic seq
  buf[7] = seq & 0xff;

  // RFC variant (10xx) + 6 random bits
  buf[8] = (buf[8] & 0x3f) | 0x80;

  const h = buf.toString('hex');
  return `${h.slice(0, 8)}-${h.slice(8, 12)}-${h.slice(12, 16)}-${h.slice(16, 20)}-${h.slice(20)}`;
}

/** RFC 4122 UUID version 5 (SHA-1, name-based). Retained for legacy default UID detection. */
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
 * Legacy deterministic UID for built-in defaults (pre-UUIDv7 v2 compatibility).
 * New records and migrated legacy records without IDs receive UUID v7.
 */
export function defaultUid(entity, localId) {
  return uuidv5(`expense-tracker:default:${entity}:${localId}`);
}
