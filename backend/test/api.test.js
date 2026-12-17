import assert from 'node:assert/strict';
import { after, before, describe, test } from 'node:test';
import { MongoMemoryServer } from 'mongodb-memory-server';

import { createApp } from '../src/app.js';
import { connectDatabase, disconnectDatabase } from '../src/config/db.js';
import { env } from '../src/config/env.js';
import { User } from '../src/models/User.js';
import { signToken } from '../src/utils/auth.js';

async function startServer() {
  const app = createApp();
  const server = app.listen(0, '127.0.0.1');
  await new Promise((resolve) => server.once('listening', resolve));
  const { port } = server.address();
  const baseUrl = `http://127.0.0.1:${port}/api`;

  async function call(method, path, { token, body, headers = {} } = {}) {
    const res = await fetch(`${baseUrl}${path}`, {
      method,
      headers: {
        ...(body !== undefined ? { 'Content-Type': 'application/json' } : {}),
        ...(token ? { Authorization: `Bearer ${token}` } : {}),
        ...headers,
      },
      body: body !== undefined ? JSON.stringify(body) : undefined,
    });
    const json = await res.json().catch(() => ({}));
    return { status: res.status, body: json, headers: res.headers };
  }

  return {
    call,
    close: () =>
      new Promise((resolve) => {
        server.closeAllConnections?.();
        server.close(resolve);
      }),
  };
}

describe('without a database connection', () => {
  let srv;
  before(async () => {
    srv = await startServer();
  });
  after(() => srv.close());

  test('health responds and DB-backed routes fail fast with 503', async () => {
    const health = await srv.call('GET', '/health');
    assert.equal(health.status, 200);
    assert.equal(health.body.database.connected, false);
    assert.equal(health.body.database.host, undefined, 'health must not leak the DB host');

    const started = Date.now();
    const login = await srv.call('POST', '/auth/login', { body: { email: 'a@b.co', password: 'x' } });
    assert.equal(login.status, 503);
    assert.ok(Date.now() - started < 2000, 'should not wait for Mongoose buffering');
  });
});

describe('with a database', () => {
  let mongod;
  let srv;
  let originalUri;

  before(async () => {
    mongod = await MongoMemoryServer.create({ instance: { launchTimeout: 60000 } });
    originalUri = env.mongodbUri;
    env.mongodbUri = mongod.getUri();
    await connectDatabase();
    await User.init(); // build unique indexes before concurrent inserts
    srv = await startServer();
  });

  after(async () => {
    await srv?.close();
    await disconnectDatabase();
    await mongod?.stop();
    env.mongodbUri = originalUri;
  });

  async function register(email, password = 'Secret123') {
    const res = await srv.call('POST', '/auth/register', { body: { email, password, name: 'T' } });
    assert.equal(res.status, 201, JSON.stringify(res.body));
    return res.body;
  }

  test('register, login and /auth/me', async () => {
    const reg = await register('alice@example.com');
    assert.ok(reg.token);
    assert.match(reg.user.userId, /^usr_/);
    assert.equal(reg.user.passwordHash, undefined);

    const dup = await srv.call('POST', '/auth/register', {
      body: { email: 'ALICE@example.com', password: 'Secret123' },
    });
    assert.equal(dup.status, 409);

    const bad = await srv.call('POST', '/auth/login', { body: { email: 'alice@example.com', password: 'nope' } });
    assert.equal(bad.status, 401);
    const unknown = await srv.call('POST', '/auth/login', { body: { email: 'ghost@example.com', password: 'nope' } });
    assert.equal(unknown.status, 401);

    const good = await srv.call('POST', '/auth/login', {
      body: { email: 'alice@example.com', password: 'Secret123' },
    });
    assert.equal(good.status, 200);

    const me = await srv.call('GET', '/auth/me', { token: good.body.token });
    assert.equal(me.status, 200);
    assert.equal(me.body.user.email, 'alice@example.com');

    // New users get seeded default accounts and categories
    const accounts = await srv.call('GET', '/accounts', { token: good.body.token });
    assert.equal(accounts.body.data.length, 4);
  });

  test('users are isolated even if they pass another workspaceId', async () => {
    const a = await register('iso-a@example.com');
    const b = await register('iso-b@example.com');

    const created = await srv.call('POST', '/expenses', {
      token: a.token,
      body: { amount: 1000, categoryId: 1, accountId: 2, note: 'private', date: '2026-12-01' },
    });
    assert.equal(created.status, 201);

    const asB = await srv.call('GET', `/expenses?workspaceId=${a.user.userId}`, { token: b.token });
    assert.equal(asB.status, 200);
    assert.equal(asB.body.data.length, 0);

    const del = await srv.call('DELETE', `/expenses/${created.body.data.localId}?workspaceId=${a.user.userId}`, {
      token: b.token,
    });
    assert.equal(del.status, 404);
  });

  test('hostile query input is handled without server errors', async () => {
    const { token } = await register('hostile@example.com');
    const regex = await srv.call('GET', `/expenses?search=${encodeURIComponent('(a+)+$[')}&limit=abc`, { token });
    assert.equal(regex.status, 200);

    const badId = await srv.call('PUT', '/expenses/not-a-number', { token, body: { amount: 5 } });
    assert.equal(badId.status, 400);

    const badDash = await srv.call('GET', '/dashboard?year=abc&month=13', { token });
    assert.equal(badDash.status, 200);

    const badTransfer = await srv.call('POST', '/transfers', { token, body: { amount: 100 } });
    assert.equal(badTransfer.status, 400);

    const nullItems = await srv.call('POST', '/expenses', { token, body: { items: [null] } });
    assert.equal(nullItems.status, 400);

    const badSnapshot = await srv.call('POST', '/sync/snapshot', { token, body: { expenses: 'nope' } });
    assert.equal(badSnapshot.status, 400);
  });

  test('sync batch upserts and deletes records', async () => {
    const { token } = await register('sync@example.com');
    const res = await srv.call('POST', '/sync/batch', {
      token,
      body: {
        items: [
          { queueId: 1, entityType: 'expense', entityKey: '50', operation: 'upsert', payload: { id: 50, amount: 700, category_id: 1, account_id: 2, date: '2026-12-02' } },
          { queueId: 2, entityType: 'bogus', entityKey: 'x', operation: 'upsert', payload: {} },
        ],
      },
    });
    assert.equal(res.status, 200);
    assert.deepEqual(res.body.processedQueueIds, [1]);
    assert.equal(res.body.failed.length, 1);

    const list = await srv.call('GET', '/expenses', { token });
    assert.equal(list.body.data.find((e) => e.localId === 50).amount, 700);
  });

  test('master reset revokes old sessions; deleted users cannot resurrect via sync', async () => {
    const reg = await register('victim@example.com');
    const oldToken = reg.token;

    const wrongMaster = await srv.call('POST', '/auth/reset-with-master', {
      body: { masterId: env.masterAdminId, masterPassword: 'wrong', email: 'victim@example.com', newPassword: 'NewSecret1' },
    });
    assert.equal(wrongMaster.status, 401);

    const reset = await srv.call('POST', '/auth/reset-with-master', {
      body: {
        masterId: env.masterAdminId,
        masterPassword: env.masterAdminPass,
        email: 'victim@example.com',
        newPassword: 'NewSecret1',
      },
    });
    assert.equal(reset.status, 200);

    const stale = await srv.call('GET', '/auth/me', { token: oldToken });
    assert.equal(stale.status, 401);
    assert.equal(stale.body.code, 'SESSION_REVOKED');

    const fresh = reset.body.token;
    assert.equal((await srv.call('GET', '/auth/me', { token: fresh })).status, 200);

    const admin = await srv.call('POST', '/admin/login', {
      body: { id: env.masterAdminId, password: env.masterAdminPass },
    });
    assert.equal(admin.status, 200);

    const removed = await srv.call('DELETE', `/admin/users/${reset.body.user.userId}`, { token: admin.body.token });
    assert.equal(removed.status, 200);

    const sync = await srv.call('POST', '/sync/batch', {
      token: fresh,
      body: { items: [{ queueId: 1, entityType: 'setting', entityKey: 'k', operation: 'upsert', payload: { key: 'k', value: 'v' } }] },
    });
    assert.equal(sync.status, 401);
    assert.equal(await User.countDocuments({ email: 'victim@example.com' }), 0);
  });

  test('admin endpoints require a current admin token', async () => {
    const user = await register('plain@example.com');
    const asUser = await srv.call('GET', '/admin/users', { token: user.token });
    assert.equal(asUser.status, 403);

    // Admin token minted without the master-credential fingerprint (old format) is rejected
    const legacyAdmin = signToken({ role: 'admin', adminId: env.masterAdminId });
    assert.equal((await srv.call('GET', '/admin/users', { token: legacyAdmin })).status, 401);

    const admin = await srv.call('POST', '/admin/login', {
      body: { id: env.masterAdminId, password: env.masterAdminPass },
    });
    const list = await srv.call('GET', '/admin/users', { token: admin.body.token });
    assert.equal(list.status, 200);
    assert.ok(list.body.users.every((u) => u.passwordHash === undefined));

    const badEmail = await srv.call('POST', `/admin/users/${user.user.userId}/reset-credentials`, {
      token: admin.body.token,
      body: { newPassword: 'Another123', newEmail: 'not-an-email' },
    });
    assert.equal(badEmail.status, 400);
  });

  test('CORS only reflects allow-listed origins', async () => {
    const original = env.corsOrigins;
    env.corsOrigins = ['https://admin.example.com'];
    try {
      const allowed = await srv.call('GET', '/health', { headers: { Origin: 'https://admin.example.com' } });
      assert.equal(allowed.headers.get('access-control-allow-origin'), 'https://admin.example.com');
      const denied = await srv.call('GET', '/health', { headers: { Origin: 'https://evil.example.com' } });
      assert.equal(denied.headers.get('access-control-allow-origin'), null);
    } finally {
      env.corsOrigins = original;
    }
  });

  test('failed master logins are rate limited', async () => {
    const fresh = await startServer();
    try {
      let last;
      for (let i = 0; i < 6; i += 1) {
        last = await fresh.call('POST', '/admin/login', { body: { id: env.masterAdminId, password: `bad-${i}` } });
      }
      assert.equal(last.status, 429);
    } finally {
      await fresh.close();
    }
  });
});
