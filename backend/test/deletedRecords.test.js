import assert from 'node:assert/strict';
import { after, before, test } from 'node:test';
import mongoose from 'mongoose';
import { MongoMemoryReplSet } from 'mongodb-memory-server';

import { createApp } from '../src/app.js';
import { connectDatabase, disconnectDatabase } from '../src/config/db.js';
import { env } from '../src/config/env.js';
import { Account } from '../src/models/Account.js';
import { Category } from '../src/models/Category.js';
import { Expense } from '../src/models/Expense.js';
import { Income } from '../src/models/Income.js';
import { SyncTombstone } from '../src/models/SyncTombstone.js';
import { Transfer } from '../src/models/Transfer.js';
import { User } from '../src/models/User.js';
import { uuidv7 } from '../src/sync/uids.js';
import { removeAllDeletedRecords } from '../src/sync/v2Engine.js';
import { signUserToken } from '../src/utils/auth.js';
import { resetTransactionSupportCache } from '../src/utils/transaction.js';

// A replica set, like Atlas: deletes run in real transactions.
const MODELS = { account: Account, category: Category, expense: Expense, income: Income, transfer: Transfer };
const T = 1_790_000_000_000;
let mongod;
let server;
let base;
let originalUri;

before(async () => {
  mongod = await MongoMemoryReplSet.create({ replSet: { count: 1 }, instanceOpts: [{ launchTimeout: 60000 }] });
  originalUri = env.mongodbUri;
  env.mongodbUri = mongod.getUri();
  resetTransactionSupportCache();
  await connectDatabase();
  await Promise.all(Object.values(mongoose.models).map((m) => m.init()));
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
  resetTransactionSupportCache();
});

async function user(name) {
  const u = await User.create({ userId: `usr_${uuidv7()}`, email: `${name}@example.com`, name, passwordHash: 'x:y', hasMigratedLocalData: true });
  const token = signUserToken(u);
  const call = async (method, path, body) => {
    const res = await fetch(`${base}${path}`, {
      method,
      headers: { Authorization: `Bearer ${token}`, ...(body ? { 'Content-Type': 'application/json' } : {}) },
      body: body ? JSON.stringify(body) : undefined,
    });
    return { status: res.status, body: await res.json() };
  };
  const push = async (...mutations) => (await call('POST', '/sync/v2/push', { mutations })).body.results;
  return { id: u.userId, call, push };
}

const stamp = { created_at: T, updated_at: T };
const put = (entity, uid, data, baseVersion = 0) => ({ mutationId: uuidv7(), entity, uid, op: 'upsert', baseVersion, clientUpdatedAtMs: T, data: { ...data, ...stamp } });
const del = (entity, uid, baseVersion = 1) => ({ mutationId: uuidv7(), entity, uid, op: 'delete', baseVersion, clientUpdatedAtMs: T + 1 });
const look = { icon_code: 1, icon_font_family: null, color_value: 4278190080, is_default: false };
const account = (uid, name) => put('account', uid, { ...look, name, opening_balance: 0, balance_mode: 'overall', is_credit_card: false });
const category = (uid, name) => put('category', uid, { ...look, name, monthly_budget: null, sort_order: 0, type: 'expense' });
const when = { date: '2026-12-23', time: '10:00' };

/** One record of every kind; `used` are the parents the others refer to. */
async function fill(u) {
  const ids = { account: uuidv7(), category: uuidv7(), expense: uuidv7(), income: uuidv7(), transfer: uuidv7() };
  const used = { a: uuidv7(), b: uuidv7(), c: uuidv7() };
  const results = await u.push(
    account(used.a, 'Bank'), account(used.b, 'Cash'), category(used.c, 'Food'),
    account(ids.account, 'Old card'), category(ids.category, 'Old category'),
    put('expense', ids.expense, { amount: 500, category_uid: used.c, account_uid: used.a, note: 'tea', ...when }),
    put('income', ids.income, { amount: 900, account_uid: used.a, category_uid: null, source_or_note: 'pay', ...when }),
    put('transfer', ids.transfer, { amount: 300, from_account_uid: used.a, to_account_uid: used.b, note: 'move', ...when }),
  );
  assert.ok(results.every((r) => r.status === 'applied'), JSON.stringify(results));
  return { ids, used };
}

async function assertGone(workspaceId, entity, uid, copy) {
  assert.equal(await MODELS[entity].countDocuments({ workspaceId, uid }), 0, `${entity} left its collection`);
  const tomb = await SyncTombstone.findOne({ workspaceId, entity, uid }).lean();
  assert.ok(tomb?.snapshot, `${entity} can still be recovered`);
  for (const [k, v] of Object.entries(copy)) assert.equal(tomb.snapshot[k], v);
}

const COPIES = { account: { name: 'Old card' }, category: { name: 'Old category' }, expense: { amount: 500, note: 'tea' }, income: { amount: 900 }, transfer: { amount: 300 } };

for (const mode of ['one by one', 'in one batch']) {
  test(`a record deleted in the app is gone from its collection, for every kind of record, ${mode}`, async () => {
    const u = await user(`all-${mode.replace(/ /g, '-')}`);
    const { ids } = await fill(u);
    const deletes = Object.entries(ids).map(([entity, uid]) => del(entity, uid));
    const results = mode === 'in one batch' ? await u.push(...deletes) : (await Promise.all(deletes.map((d) => u.push(d)))).flat();
    assert.ok(results.every((r) => r.status === 'applied' && r.deleted && r.persisted), JSON.stringify(results));

    for (const [entity, uid] of Object.entries(ids)) await assertGone(u.id, entity, uid, COPIES[entity]);
    for (const Model of Object.values(MODELS)) assert.equal(await Model.countDocuments({ workspaceId: u.id, isDeleted: true }), 0);
    assert.equal(await Account.countDocuments({ workspaceId: u.id }), 2, 'nothing else was removed');

    // Other phones hear about every deletion, and the app's own check agrees with the database.
    const { changes } = (await u.call('GET', '/sync/v2/pull?limit=100')).body;
    const { items } = (await u.call('GET', '/sync/v2/inventory')).body;
    for (const uid of Object.values(ids)) {
      assert.deepEqual(changes.filter((c) => c.uid === uid).map((c) => [c.deleted, c.version]), [[true, 2]]);
      assert.deepEqual(items.filter((c) => c.uid === uid).map((c) => [c.deleted, c.version]), [[true, 2]]);
    }

    // The reply was lost and the phone sends the same deletes again; another phone deletes them too.
    assert.ok((await u.push(...deletes)).every((r) => r.status === 'applied' && r.replayed));
    assert.ok((await u.push(...Object.entries(ids).map(([e, id]) => del(e, id)))).every((r) => r.status === 'applied' && r.deleted));
  });
}

test('an old copy on another phone cannot bring a deleted record back, but its owner can', async () => {
  const u = await user('stale');
  const { ids, used } = await fill(u);
  await u.push(del('expense', ids.expense));
  const stale = put('expense', ids.expense, { amount: 777, category_uid: used.c, account_uid: used.a, note: 'edited offline', ...when }, 1);
  const [conflict] = await u.push(stale);
  assert.equal(conflict.status, 'conflict');
  assert.equal(await Expense.countDocuments({ workspaceId: u.id }), 0);

  const phone = [{ entity: 'expense', uid: ids.expense, version: 1, serverVersion: 1, checksum: 'x', lastSyncedChecksum: 'x', pending: false }];
  const rec = await u.call('POST', '/sync/v2/reconcile', { records: phone });
  assert.equal(rec.status, 200);
  assert.deepEqual((rec.body.report ?? rec.body).actions.deleteLocally.map((r) => r.uid), [ids.expense], 'the phone is told to delete its copy, not to upload it');

  await u.call('POST', `/sync/v2/conflicts/${conflict.conflictId}/resolve`, { strategy: 'keep_local' });
  assert.deepEqual((await Expense.find({ workspaceId: u.id }).lean()).map((e) => [e.uid, e.amount, e.isDeleted]), [[ids.expense, 777, false]]);
  assert.equal(await SyncTombstone.countDocuments({ workspaceId: u.id, entity: 'expense' }), 0);
});

test('deleting on the website removes the record, and an account takes its transfers with it', async () => {
  const u = await user('web');
  const { ids, used } = await fill(u);
  const localId = async (entity, uid) => (await MODELS[entity].findOne({ workspaceId: u.id, uid }).lean()).localId;
  for (const [path, entity] of [['expenses', 'expense'], ['incomes', 'income'], ['categories', 'category']]) {
    const r = await u.call('DELETE', `/${path}/${await localId(entity, ids[entity])}`);
    assert.equal(r.status, 200, `${path}: ${JSON.stringify(r.body)}`);
    await assertGone(u.id, entity, ids[entity], COPIES[entity]);
  }
  assert.equal((await u.call('DELETE', `/accounts/${await localId('account', used.b)}`)).status, 200);
  await assertGone(u.id, 'account', used.b, { name: 'Cash' });
  await assertGone(u.id, 'transfer', ids.transfer, { amount: 300 });
});

test('a phone with the old app version deletes for good too', async () => {
  const u = await user('v1');
  await u.call('GET', '/categories');
  const item = (operation, note) => ({ queueId: 1, entityType: 'expense', entityKey: '7', operation, payload: { id: 7, amount: 500, category_id: 1, account_id: 2, note, date: when.date, time: when.time, created_at: T, updated_at: T } });
  await u.call('POST', '/sync/batch', { items: [item('upsert', 'old')] });
  assert.equal(await Expense.countDocuments({ workspaceId: u.id }), 1);
  await u.call('POST', '/sync/batch', { items: [item('delete', 'old')] });
  await u.call('POST', '/sync/batch', { items: [item('upsert', 'sent again by an old phone')] });
  assert.equal(await Expense.countDocuments({ workspaceId: u.id }), 0);
});

test('records an earlier version only flagged as deleted are moved out once, with their data', async () => {
  const u = await user('flagged');
  const { ids } = await fill(u);
  const flag = { $set: { isDeleted: true, deletedAt: new Date(T), deletionReason: 'client_delete' } };
  await Expense.collection.updateOne({ workspaceId: u.id, uid: ids.expense }, flag);
  await Transfer.collection.updateOne({ workspaceId: u.id, uid: ids.transfer }, flag);
  await SyncTombstone.create({ workspaceId: u.id, entity: 'transfer', uid: ids.transfer, version: 2, deletedAt: new Date(T), syncUpdatedAt: new Date(T), snapshot: null });

  assert.equal(await removeAllDeletedRecords(), 2);
  await assertGone(u.id, 'expense', ids.expense, COPIES.expense);
  await assertGone(u.id, 'transfer', ids.transfer, COPIES.transfer);
  assert.equal(await Income.countDocuments({ workspaceId: u.id }), 1, 'live records stay');
  assert.equal(await removeAllDeletedRecords(), 0);
});
