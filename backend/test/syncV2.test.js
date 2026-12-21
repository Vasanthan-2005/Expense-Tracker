import assert from 'node:assert/strict';
import { after, before, describe, test } from 'node:test';
import { MongoMemoryServer } from 'mongodb-memory-server';

import { createApp } from '../src/app.js';
import { connectDatabase, disconnectDatabase } from '../src/config/db.js';
import { env } from '../src/config/env.js';
import { Expense } from '../src/models/Expense.js';
import { User } from '../src/models/User.js';
import { SERVER_LOCAL_ID_BASE } from '../src/models/SyncCounter.js';
import { isUuidV7, uuidv7 } from '../src/sync/uids.js';
import { signUserToken } from '../src/utils/auth.js';

const uuid = () => uuidv7();
const NOW = Date.parse('2026-12-19T10:00:00Z');

describe('sync protocol v2', () => {
  let mongod;
  let server;
  let base;
  let originalUri;

  before(async () => {
    mongod = await MongoMemoryServer.create({ instance: { launchTimeout: 60000 } });
    originalUri = env.mongodbUri;
    env.mongodbUri = mongod.getUri();
    await connectDatabase();
    await User.init();
    await Expense.init();
    server = createApp().listen(0, '127.0.0.1');
    await new Promise((r) => server.once('listening', r));
    base = `http://127.0.0.1:${server.address().port}/api`;
  });

  after(async () => {
    server?.closeAllConnections?.();
    await new Promise((r) => server.close(r));
    await disconnectDatabase();
    await mongod?.stop();
    env.mongodbUri = originalUri;
  });

  async function call(method, path, token, body) {
    const res = await fetch(`${base}${path}`, {
      method,
      headers: { ...(body ? { 'Content-Type': 'application/json' } : {}), ...(token ? { Authorization: `Bearer ${token}` } : {}) },
      body: body ? JSON.stringify(body) : undefined,
    });
    return { status: res.status, body: await res.json() };
  }
  // Created directly (the real /auth/register is rate limited to 10 per hour per IP).
  async function user(email) {
    const u = await User.create({ userId: `usr_${uuid()}`, email, name: 'T', passwordHash: 'x:y', hasMigratedLocalData: true });
    return signUserToken(u);
  }
  const push = (token, mutations) => call('POST', '/sync/v2/push', token, { mutations });
  async function pullAll(token, cursor = null) {
    const out = [];
    let c = cursor;
    for (let i = 0; i < 50; i++) {
      const r = await call('GET', `/sync/v2/pull?limit=7${c ? `&cursor=${c}` : ''}`, token);
      assert.equal(r.status, 200);
      out.push(...r.body.changes);
      c = r.body.cursor;
      if (!r.body.hasMore) break;
    }
    return { changes: out, cursor: c };
  }

  const account = (uid, name = 'Wallet', extra = {}) => ({
    mutationId: uuid(), entity: 'account', uid, op: 'upsert', baseVersion: 0, clientUpdatedAtMs: NOW,
    data: { name, opening_balance: 0, icon_code: 1, icon_font_family: null, color_value: 4278190080, is_default: false, balance_mode: 'overall', is_credit_card: false, created_at: NOW, updated_at: NOW, ...extra },
  });
  const category = (uid, name = 'Food', extra = {}) => ({
    mutationId: uuid(), entity: 'category', uid, op: 'upsert', baseVersion: 0, clientUpdatedAtMs: NOW,
    data: { name, icon_code: 1, icon_font_family: null, color_value: 4278190080, is_default: false, monthly_budget: null, sort_order: 0, type: 'expense', created_at: NOW, updated_at: NOW, ...extra },
  });
  const expense = (uid, catUid, acctUid, amount = 12345, extra = {}) => ({
    mutationId: uuid(), entity: 'expense', uid, op: 'upsert', baseVersion: 0, clientUpdatedAtMs: NOW,
    data: { amount, category_uid: catUid, account_uid: acctUid, note: 'lunch', date: '2026-12-19', time: '13:05', created_at: NOW, updated_at: NOW, ...extra },
  });

  test('creates with UUIDs, retries are idempotent, server localIds never collide with phone ids', async () => {
    const t = await user('v2-create@example.com');
    const [a, c, e] = [uuid(), uuid(), uuid()];
    const muts = [account(a), category(c), expense(e, c, a)];
    const r1 = await push(t, muts);
    assert.deepEqual(r1.body.results.map((x) => x.status), ['applied', 'applied', 'applied']);
    const r2 = await push(t, muts); // the network dropped the response; device resends
    assert.ok(r2.body.results.every((x) => x.replayed && x.status === 'applied'));
    const list = await call('GET', '/expenses', t);
    assert.equal(list.body.data.length, 1, 'no duplicate');
    assert.equal(list.body.data[0].uid, e);
    assert.ok(list.body.data[0].localId >= SERVER_LOCAL_ID_BASE);
    assert.equal(list.body.data[0].amount, 12345);
  });

  test('a reference that has not arrived yet is retried, never dropped or pinned', async () => {
    const t = await user('v2-ref@example.com');
    const [a, c, e] = [uuid(), uuid(), uuid()];
    await push(t, [account(a)]);
    const exp = expense(e, c, a);
    const early = await push(t, [exp]);
    assert.equal(early.body.results[0].status, 'retry');
    await push(t, [category(c)]);
    const later = await push(t, [exp]); // same mutationId resent
    assert.equal(later.body.results[0].status, 'applied');
    assert.equal(later.body.results[0].replayed, undefined);
  });

  test('invalid data is rejected with a reason instead of rewritten', async () => {
    const t = await user('v2-invalid@example.com');
    const [a, c] = [uuid(), uuid()];
    await push(t, [account(a), category(c)]);
    const bad = [
      expense(uuid(), c, a, 0),
      expense(uuid(), c, a, 10.5),
      expense(uuid(), c, a, 100, { date: '2026-13-40' }),
      expense(uuid(), c, a, 100, { time: '25:00' }),
      { ...expense(uuid(), c, a), entity: 'nope' },
      { ...expense('not-a-uuid', c, a) },
    ];
    const r = await push(t, bad);
    assert.ok(r.body.results.every((x) => x.status === 'rejected' && x.error), JSON.stringify(r.body.results));
    assert.equal((await call('GET', '/expenses', t)).body.data.length, 0);
  });

  test('stale updates preserve competing conflict versions instead of silently overwriting by timestamp', async () => {
    const t = await user('v2-conflict@example.com');
    const [a, c, e] = [uuid(), uuid(), uuid()];
    await push(t, [account(a), category(c), expense(e, c, a, 100)]);
    const phone = { ...expense(e, c, a, 200), baseVersion: 1, clientUpdatedAtMs: NOW + 5000 };
    phone.data.updated_at = NOW + 5000;
    assert.equal((await push(t, [phone])).body.results[0].status, 'applied');
    const staleTablet = { ...expense(e, c, a, 300), baseVersion: 1, clientUpdatedAtMs: NOW + 1000 };
    const r = (await push(t, [staleTablet])).body.results[0];
    assert.equal(r.status, 'conflict');
    assert.equal(r.server.data.amount, 200);
    assert.equal(r.server.data.category_uid, c, 'server copy references by uid');
    // Even a newer timestamp on a stale baseVersion must preserve both versions as a conflict (Phase 5).
    const newer = { ...expense(e, c, a, 400), baseVersion: 1, clientUpdatedAtMs: NOW + 9000 };
    newer.data.updated_at = NOW + 9000;
    const w = (await push(t, [newer])).body.results[0];
    assert.equal(w.status, 'conflict');
    assert.ok(w.conflictId);
    assert.equal((await call('GET', '/expenses', t)).body.data[0].amount, 200, 'cloud record is not silently overwritten');

    // Explicit reconciliation resolves the conflict safely.
    const resolved = await call('POST', `/sync/v2/conflicts/${w.conflictId}/resolve`, t, {
      strategy: 'keep_local',
      resolutionNotes: 'Verified updated amount',
    });
    assert.equal(resolved.status, 200);
    assert.equal((await call('GET', '/expenses', t)).body.data[0].amount, 400);
  });

  test('deletes leave tombstones that pull delivers; stale resurrection is blocked and explicit restore requires conflict resolution', async () => {
    const t = await user('v2-delete@example.com');
    const [a, c, e] = [uuid(), uuid(), uuid()];
    await push(t, [account(a), category(c), expense(e, c, a)]);
    const del = await push(t, [{ mutationId: uuid(), entity: 'expense', uid: e, op: 'delete', baseVersion: 1, clientUpdatedAtMs: NOW + 1 }]);
    assert.equal(del.body.results[0].status, 'applied');
    const { changes } = await pullAll(t);
    const tomb = changes.find((x) => x.uid === e);
    assert.equal(tomb.deleted, true);
    assert.equal(tomb.version, 2);

    // Pushing an upsert against a deleted record must NEVER silently resurrect it.
    const again = { ...expense(e, c, a, 999), baseVersion: 2, clientUpdatedAtMs: NOW + 2 };
    const r = (await push(t, [again])).body.results[0];
    assert.equal(r.status, 'conflict');
    assert.ok(r.conflictId);
    assert.equal((await call('GET', '/expenses', t)).body.data.length, 0);

    // Explicit resolution via keep_local safely restores the deleted record at version 3.
    const restore = await call('POST', `/sync/v2/conflicts/${r.conflictId}/resolve`, t, { strategy: 'keep_local' });
    assert.equal(restore.status, 200);
    const after2 = (await pullAll(t)).changes.filter((x) => x.uid === e);
    assert.equal(after2.length, 1);
    assert.equal(after2[0].deleted, false);
    assert.equal(after2[0].version, 3);
  });

  test('every write path is visible to pull: v1 phone sync, admin REST create and delete', async () => {
    const t = await user('v2-paths@example.com');
    const catsRes = await call('GET', '/categories', t); // server seeds UUID v7 defaults
    const petrolCat = catsRes.body.data.find((x) => x.localId === 1);
    assert.ok(isUuidV7(petrolCat.uid), 'seeded default category uses permanent UUID v7');
    const first = await pullAll(t);
    // Old app version (v1) on a phone
    await call('POST', '/sync/batch', t, {
      items: [{ queueId: 1, entityType: 'expense', entityKey: '7', operation: 'upsert', payload: { id: 7, amount: 500, category_id: 1, account_id: 2, note: 'v1', date: '2026-12-18', time: '09:00', created_at: NOW, updated_at: NOW } }],
    });
    // Admin website REST
    const created = await call('POST', '/expenses', t, { amount: 700, categoryId: 2, accountId: 2, note: 'web', date: '2026-12-18' });
    assert.ok(created.body.data.localId >= SERVER_LOCAL_ID_BASE, 'website ids no longer max+1');
    const delta = await pullAll(t, first.cursor);
    const notes = delta.changes.filter((x) => x.entity === 'expense').map((x) => x.data?.note);
    assert.deepEqual(notes.sort(), ['v1', 'web']);
    const v1 = delta.changes.find((x) => x.data?.note === 'v1');
    assert.equal(v1.data.category_uid, petrolCat.uid, 'v1 expense links to permanent default category UUID v7');
    await call('DELETE', `/expenses/${created.body.data.localId}`, t);
    const delta2 = await pullAll(t, delta.cursor);
    assert.ok(delta2.changes.some((x) => x.deleted && x.uid === created.body.data.uid), 'REST delete produced a tombstone');
    const { SyncTombstone } = await import('../src/models/SyncTombstone.js');
    const tomb = await SyncTombstone.findOne({ uid: created.body.data.uid }).lean();
    assert.equal(tomb.snapshot.note, 'web', 'the deleted record is recoverable from its tombstone');
    assert.equal(tomb.snapshot.amount, 700);
  });

  test('first v2 push adopts this phone\'s v1 records and default categories via legacy_local_id instead of duplicating', async () => {
    const t = await user('v2-adopt@example.com');
    await call('GET', '/categories', t); // server seeds defaults
    await call('POST', '/sync/batch', t, {
      items: [{ queueId: 1, entityType: 'expense', entityKey: '5', operation: 'upsert', payload: { id: 5, amount: 500, category_id: 1, account_id: 2, note: 'from v1', date: '2026-12-18', time: '09:00', created_at: NOW, updated_at: NOW } }],
    });
    const phoneUid = uuid();
    const petrol = uuid();
    const acct = uuid();
    const r = await push(t, [
      { ...account(acct, 'Expense Account', { is_default: true, legacy_local_id: 2 }), clientUpdatedAtMs: NOW - 99999 },
      { ...category(petrol, 'Fuel (renamed)', { is_default: true, legacy_local_id: 1 }), clientUpdatedAtMs: NOW - 99999 },
      expense(phoneUid, petrol, acct, 500, { legacy_local_id: 5, note: 'from v1' }),
    ]);
    assert.deepEqual(
      r.body.results.map((x) => [x.status, x.resolution]),
      [['applied', 'adopted'], ['applied', 'adopted'], ['applied', 'adopted']],
    );
    const list = (await call('GET', '/expenses', t)).body.data;
    assert.equal(list.length, 1, 'adopted, not duplicated');
    assert.equal(list[0].uid, phoneUid);
    assert.equal(list[0].localId, 5, 'keeps its existing server id');
    const cats = (await call('GET', '/categories', t)).body.data;
    assert.equal(cats.filter((x) => x.localId === 1).length, 1);
    assert.equal(cats.find((x) => x.localId === 1).name, 'Fuel (renamed)', 'customised default survives');
  });

  test('a delete queued under v1 removes the legacy row via legacy_local_id', async () => {
    const t = await user('v2-legacy-delete@example.com');
    await call('POST', '/sync/batch', t, {
      items: [{ queueId: 1, entityType: 'expense', entityKey: '9', operation: 'upsert', payload: { id: 9, amount: 500, category_id: 1, account_id: 2, note: 'old', date: '2026-12-18', time: '09:00', created_at: NOW, updated_at: NOW } }],
    });
    const r = await push(t, [{ mutationId: uuid(), entity: 'expense', uid: uuid(), op: 'delete', baseVersion: 0, clientUpdatedAtMs: NOW + 1, data: { legacy_local_id: 9 } }]);
    assert.equal(r.body.results[0].status, 'applied');
    assert.equal((await call('GET', '/expenses', t)).body.data.length, 0);
  });

  test('users are isolated in push, pull and inventory', async () => {
    const ta = await user('v2-iso-a@example.com');
    const tb = await user('v2-iso-b@example.com');
    const [a, c, e] = [uuid(), uuid(), uuid()];
    await push(ta, [account(a), category(c), expense(e, c, a, 111)]);
    const pb = await pullAll(tb);
    assert.ok(!pb.changes.some((x) => x.uid === e));
    // B reuses A's uids: B gets B's own records; A's are untouched.
    await push(tb, [account(a), category(c), expense(e, c, a, 222)]);
    assert.equal((await call('GET', '/expenses', ta)).body.data[0].amount, 111);
    const inv = (await call('GET', '/sync/v2/inventory', tb)).body.items;
    assert.ok(inv.every((x) => x.entity !== 'expense' || x.uid === e));
  });

  test('settings: synced keys apply, auth/device keys are refused', async () => {
    const t = await user('v2-settings@example.com');
    const ok = { mutationId: uuid(), entity: 'setting', uid: 'overall_monthly_budget', op: 'upsert', baseVersion: 0, clientUpdatedAtMs: NOW, data: { value: '5000000', updated_at: NOW } };
    const bad = { ...ok, mutationId: uuid(), uid: 'auth_token', data: { value: 'x', updated_at: NOW } };
    const r = await push(t, [ok, bad]);
    assert.deepEqual(r.body.results.map((x) => x.status), ['applied', 'rejected']);
    assert.equal((await call('GET', '/settings', t)).body.data.overall_monthly_budget, '5000000');
  });

  test('concurrent duplicate submissions apply once', async () => {
    const t = await user('v2-concurrent@example.com');
    const [a, c, e] = [uuid(), uuid(), uuid()];
    await push(t, [account(a), category(c)]);
    const m = expense(e, c, a);
    await Promise.all(Array.from({ length: 12 }, () => push(t, [m])));
    const list = (await call('GET', '/expenses', t)).body.data;
    assert.equal(list.length, 1);
    assert.equal(list[0].version, 1);
  });

  test('push rejects oversized batches and unauthenticated calls', async () => {
    const t = await user('v2-limits@example.com');
    const big = Array.from({ length: 201 }, () => account(uuid()));
    assert.equal((await push(t, big)).status, 400);
    assert.equal((await push(null, [])).status, 401);
  });
});
