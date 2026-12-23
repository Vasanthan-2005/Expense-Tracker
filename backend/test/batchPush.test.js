import assert from 'node:assert/strict';
import { after, before, test } from 'node:test';
import mongoose from 'mongoose';
import { MongoMemoryReplSet } from 'mongodb-memory-server';

import { connectDatabase, disconnectDatabase } from '../src/config/db.js';
import { env } from '../src/config/env.js';
import { Expense } from '../src/models/Expense.js';
import { SyncMutation } from '../src/models/SyncMutation.js';
import { SyncTombstone } from '../src/models/SyncTombstone.js';
import { pushMutations } from '../src/sync/v2Engine.js';
import { uuidv7 } from '../src/sync/uids.js';
import { resetTransactionSupportCache } from '../src/utils/transaction.js';

// A replica set, like Atlas: batches run in real transactions.
let mongod;
let originalUri;
let commands = 0;
const T = 1_790_000_000_000;

before(async () => {
  mongod = await MongoMemoryReplSet.create({ replSet: { count: 1 } });
  originalUri = env.mongodbUri;
  env.mongodbUri = mongod.getUri();
  resetTransactionSupportCache();
  await connectDatabase();
  await Promise.all(Object.values(mongoose.models).map((m) => m.init()));
});

after(async () => {
  await disconnectDatabase();
  await mongod?.stop();
  env.mongodbUri = originalUri;
  resetTransactionSupportCache();
});

const mut = (entity, uid, data, extra = {}) => ({ mutationId: uuidv7(), entity, uid, op: 'upsert', baseVersion: 0, data: { created_at: T, updated_at: T, ...data }, ...extra });
const parents = () => {
  const account = uuidv7();
  const category = uuidv7();
  return {
    account,
    category,
    mutations: [
      mut('account', account, { name: 'Wallet', opening_balance: 0, icon_code: 1, color_value: 1, is_default: true, balance_mode: 'overall', is_credit_card: false }),
      mut('category', category, { name: 'Food', icon_code: 1, color_value: 1, is_default: true, monthly_budget: null, sort_order: 0, type: 'expense' }),
    ],
  };
};
const expense = (p, amount, uid = uuidv7(), extra = {}) =>
  mut('expense', uid, { amount, note: 'n', date: '2026-12-20', time: '10:00', category_uid: p.category, account_uid: p.account }, extra);

/** Counts database calls made through mongoose while `fn` runs. */
async function counting(fn) {
  const { Collection } = mongoose.mongo;
  const names = ['find', 'findOne', 'findOneAndUpdate', 'updateOne', 'updateMany', 'insertOne', 'insertMany', 'bulkWrite', 'countDocuments', 'aggregate'];
  const originals = names.map((n) => Collection.prototype[n]);
  commands = 0;
  names.forEach((n, i) => {
    Collection.prototype[n] = function (...a) {
      commands += 1;
      return originals[i].apply(this, a);
    };
  });
  try {
    return await fn();
  } finally {
    names.forEach((n, i) => (Collection.prototype[n] = originals[i]));
  }
}

test('parents and 98 expenses go up together in a fixed number of database calls', async () => {
  const small = parents();
  await counting(() => pushMutations('ws-small', [...small.mutations, expense(small, 1)]));
  const forThree = commands;

  const p = parents();
  const batch = [...p.mutations, ...Array.from({ length: 98 }, (_, i) => expense(p, 100 + i))];
  const results = await counting(() => pushMutations('ws-fast', batch));
  assert.ok(results.every((r) => r.status === 'applied' && r.persisted && r.version === 1), JSON.stringify(results.find((r) => r.status !== 'applied')));
  assert.equal(commands, forThree, 'three records or a hundred: the same number of database calls');

  const docs = await Expense.find({ workspaceId: 'ws-fast' }).lean();
  assert.equal(docs.length, 98);
  assert.equal(new Set(docs.map((d) => d.localId)).size, 98, 'localIds are unique');
  assert.ok(docs.every((d) => d.syncUpdatedAt && d.accountId >= 1_000_000 && d.categoryId >= 1_000_000), 'linked to the parents created in the same batch');

  // The reply was lost and the phone sends the same batch again.
  const again = await counting(() => pushMutations('ws-fast', batch));
  assert.ok(commands <= 2, `${commands} database calls to answer a resent batch`);
  assert.ok(again.every((r, i) => r.replayed && r.version === results[i].version));
  assert.equal(await Expense.countDocuments({ workspaceId: 'ws-fast' }), 98);
});

test('a conflict or bad record in the middle affects only itself', async () => {
  const p = parents();
  const [a, b, c, d] = Array.from({ length: 4 }, () => uuidv7());
  await pushMutations('ws-mix', [...p.mutations, expense(p, 1, a), expense(p, 2, b), expense(p, 3, c), expense(p, 4, d)]);
  await pushMutations('ws-mix', [expense(p, 20, b, { baseVersion: 1 })]); // another device moved b to v2
  const results = await pushMutations('ws-mix', [
    expense(p, 10, a, { baseVersion: 1 }),
    expense(p, 99, b, { baseVersion: 1 }), // stale: conflict
    expense(p, -5, uuidv7()), // invalid: rejected
    expense(p, 30, c, { baseVersion: 1 }),
    mut('expense', d, {}, { op: 'delete', baseVersion: 1 }),
    expense(p, 31, c, { baseVersion: 2 }), // same record twice in one batch
  ]);
  assert.deepEqual(results.map((r) => r.status), ['applied', 'conflict', 'rejected', 'applied', 'applied', 'applied']);
  const amounts = Object.fromEntries((await Expense.find({ workspaceId: 'ws-mix', isDeleted: false }).lean()).map((x) => [x.uid, x.amount]));
  assert.deepEqual(amounts, { [a]: 10, [b]: 20, [c]: 31 });
  assert.equal((await SyncTombstone.findOne({ workspaceId: 'ws-mix', uid: d }).lean()).snapshot.amount, 4, 'deleted data stays recoverable');
});

test('if storing the batch fails, none of it is stored', async () => {
  const p = parents();
  await pushMutations('ws-atomic', p.mutations);
  const batch = Array.from({ length: 5 }, (_, i) => expense(p, 100 + i));
  const insertMany = SyncMutation.insertMany;
  SyncMutation.insertMany = async () => {
    throw new Error('connection lost');
  };
  try {
    await assert.rejects(pushMutations('ws-atomic', batch), /connection lost/);
  } finally {
    SyncMutation.insertMany = insertMany;
  }
  assert.equal(await Expense.countDocuments({ workspaceId: 'ws-atomic' }), 0);
  assert.ok((await pushMutations('ws-atomic', batch)).every((r) => r.status === 'applied' && r.version === 1));
});
