import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import { after, before, test } from 'node:test';

// The public key must be configured before the app (and its auth middleware) loads.
const { publicKey, privateKey } = crypto.generateKeyPairSync('ed25519');
process.env.MYVERSE_ID_PUBLIC_KEY = publicKey.export({ type: 'spki', format: 'pem' }).toString();
const { MongoMemoryServer } = await import('mongodb-memory-server');
const { createApp } = await import('../src/app.js');
const { connectDatabase, disconnectDatabase } = await import('../src/config/db.js');
const { env } = await import('../src/config/env.js');
const { User } = await import('../src/models/User.js');
const { signUserToken } = await import('../src/utils/auth.js');

let mongod;
let server;
let base;
before(async () => {
  mongod = await MongoMemoryServer.create({ instance: { launchTimeout: 60000 } });
  env.mongodbUri = mongod.getUri();
  await connectDatabase();
  server = createApp().listen(0, '127.0.0.1');
  await new Promise((r) => server.once('listening', r));
  base = `http://127.0.0.1:${server.address().port}/api`;
});
after(async () => {
  server.closeAllConnections?.();
  await new Promise((r) => server.close(r));
  await disconnectDatabase();
  await mongod.stop();
});

const sign = (claims) => {
  const enc = (v) => Buffer.from(JSON.stringify(v)).toString('base64url');
  const u = `${enc({ alg: 'EdDSA', typ: 'JWT' })}.${enc({ iss: 'myverse-id', aud: ['myverse', 'expense'], exp: Math.floor(Date.now() / 1000) + 600, sub: 'mv-1', ...claims })}`;
  return `${u}.${crypto.sign(null, Buffer.from(u), privateKey).toString('base64url')}`;
};
const get = (p, token) => fetch(base + p, { headers: { Authorization: `Bearer ${token}` } });

test('MYVERSE ID tokens reach only the linked Expense Tracker account (additive SSO)', async () => {
  const a = await User.create({ userId: 'usr_a', email: 'a@x.io', passwordHash: 'x:y' });
  const b = await User.create({ userId: 'usr_b', email: 'b@x.io', passwordHash: 'x:y' });
  const created = await fetch(`${base}/expenses`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${signUserToken(a)}` },
    body: JSON.stringify({ amount: 4200, categoryId: 1, accountId: 2, note: 'A only', date: '2026-12-19' }),
  });
  assert.equal(created.status, 201);
  const asA = await get('/expenses', sign({ links: { expense: 'usr_a' } }));
  assert.equal(asA.status, 200);
  assert.equal((await asA.json()).data[0].note, 'A only');
  assert.equal((await (await get('/expenses', sign({ links: { expense: 'usr_b' } }))).json()).data.length, 0);
  assert.equal((await get('/expenses?workspaceId=usr_a', sign({ links: { expense: 'usr_b' } }))).status, 200, 'workspaceId param cannot escape the link');
  assert.equal((await (await get('/expenses?workspaceId=usr_a', sign({ links: { expense: 'usr_b' } }))).json()).data.length, 0);
  assert.equal((await get('/expenses', sign({ links: {} }))).status, 401);
  assert.equal((await get('/expenses', sign({ aud: ['myverse'], links: { expense: 'usr_a' } }))).status, 401);
  assert.equal((await get('/expenses', sign({ links: { expense: 'usr_a' } }).slice(0, -3) + 'AAA')).status, 401);
  assert.equal((await get('/expenses', signUserToken(b))).status, 200, "the app's own tokens still work");
});
