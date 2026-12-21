/**
 * Accepts MYVERSE ID access tokens (EdDSA / Ed25519) as an ALTERNATIVE to
 * Expense Tracker's own session tokens. Expense Tracker holds only the public key, so it can
 * verify but never mint identities. The token's `links.expense` claim names the
 * existing Expense Tracker user it was linked to (ownership was proven by signing in to
 * Expense Tracker itself), so no Expense Tracker account is created, merged or changed.
 *
 * Configure with MYVERSE_ID_PUBLIC_KEY (SPKI PEM, or base64 of it). When unset,
 * only Expense Tracker's own tokens are accepted (behaviour unchanged).
 */
import crypto from 'node:crypto';

export function createMyverseIdVerifier(publicKeyPemOrB64, audience = 'expense') {
  const raw = String(publicKeyPemOrB64 || '').trim();
  if (!raw) return null;
  const pem = raw.includes('BEGIN') ? raw : Buffer.from(raw, 'base64').toString('utf8');
  const key = crypto.createPublicKey(pem);
  if (key.asymmetricKeyType !== 'ed25519') throw new Error('MYVERSE_ID_PUBLIC_KEY must be an Ed25519 public key.');

  return function verify(token) {
    if (typeof token !== 'string' || token.length > 4096) return null;
    const parts = token.split('.');
    if (parts.length !== 3) return null;
    try {
      const header = JSON.parse(Buffer.from(parts[0], 'base64url').toString('utf8'));
      if (header.alg !== 'EdDSA') return null;
      const ok = crypto.verify(null, Buffer.from(`${parts[0]}.${parts[1]}`), key, Buffer.from(parts[2], 'base64url'));
      if (!ok) return null;
      const c = JSON.parse(Buffer.from(parts[1], 'base64url').toString('utf8'));
      if (c.iss !== 'myverse-id' || !Array.isArray(c.aud) || !c.aud.includes(audience)) return null;
      if (typeof c.exp !== 'number' || c.exp < Math.floor(Date.now() / 1000)) return null;
      const linked = c.links && typeof c.links[audience] === 'string' ? c.links[audience] : null;
      if (!linked) return null; // MYVERSE ID not linked to an account in this app
      return { linkedUserId: linked, email: typeof c.email === 'string' ? c.email : '', myverseId: c.sub };
    } catch {
      return null;
    }
  };
}
