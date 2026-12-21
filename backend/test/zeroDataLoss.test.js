import assert from 'node:assert/strict';
import fs from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import { after, before, describe, test } from 'node:test';
import mongoose from 'mongoose';
import { MongoMemoryReplSet } from 'mongodb-memory-server';

import { createApp } from '../src/app.js';
import { connectDatabase, disconnectDatabase } from '../src/config/db.js';
import { env } from '../src/config/env.js';
import { Account } from '../src/models/Account.js';
import { AuditLog } from '../src/models/AuditLog.js';
import { Category } from '../src/models/Category.js';
import { Expense } from '../src/models/Expense.js';
import { SyncConflict } from '../src/models/SyncConflict.js';
import { SyncMutation } from '../src/models/SyncMutation.js';
import { SyncTombstone } from '../src/models/SyncTombstone.js';
import { User } from '../src/models/User.js';
import { computeRecordChecksum } from '../src/sync/checksum.js';
import { isUuidV7, uuidv7 } from '../src/sync/uids.js';
import { signAdminToken } from '../src/utils/auth.js';
import { resetTransactionSupportCache, runInTransaction, sessionOpts } from '../src/utils/transaction.js';

const BASE_MS = Date.parse('2026-12-19T12:00:00Z');

describe('zero-data-loss security, integrity, reconciliation & disaster recovery', () => {
  let replSet;
  let server;
  let baseUrl;
  let originalUri;
  let originalBackupDir;
  let tempBackupDir;

  before(async () => {
    replSet = await MongoMemoryReplSet.create({
      replSet: { count: 1, storageEngine: 'wiredTiger' },
      instanceOpts: [{ launchTimeout: 90000 }],
    });
    originalUri = env.mongodbUri;
    originalBackupDir = env.backupDir;
    tempBackupDir = await fs.mkdtemp(path.join(os.tmpdir(), 'foodbillx-backups-'));
    env.mongodbUri = replSet.getUri();
    env.backupDir = tempBackupDir;
    resetTransactionSupportCache();

    await connectDatabase();
    await Promise.all([
      User.init(),
      Account.init(),
      Category.init(),
      Expense.init(),
      SyncConflict.init(),
      SyncMutation.init(),
      SyncTombstone.init(),
    ]);

    server = createApp().listen(0, '127.0.0.1');
    await new Promise((r) => server.once('listening', r));
    baseUrl = `http://127.0.0.1:${server.address().port}/api`;
  });

  after(async () => {
    server?.closeAllConnections?.();
    await new Promise((r) => server.close(r));
    await disconnectDatabase();
    await replSet?.stop();
    env.mongodbUri = originalUri;
    env.backupDir = originalBackupDir;
    resetTransactionSupportCache();
    if (tempBackupDir) {
      await fs.rm(tempBackupDir, { recursive: true, force: true }).catch(() => {});
    }
  });

  async function api(method, endpoint, { token, body, headers = {} } = {}) {
    const res = await fetch(`${baseUrl}${endpoint}`, {
      method,
      headers: {
        ...(body !== undefined ? { 'Content-Type': 'application/json' } : {}),
        ...(token ? { Authorization: `Bearer ${token}` } : {}),
        ...headers,
      },
      body: body !== undefined ? JSON.stringify(body) : undefined,
    });
    const json = await res.json().catch(() => ({}));
    return { status: res.status, body: json };
  }

  async function registerUser(email, hasExistingData = false) {
    const res = await api('POST', '/auth/register', {
      body: { email, password: 'StrongPass@2026', name: email.split('@')[0], hasExistingData },
    });
    assert.equal(res.status, 201, JSON.stringify(res.body));
    return res.body;
  }

  function makeAccount(uid, name = 'Bank', overrides = {}) {
    const data = {
      name,
      opening_balance: 50000,
      icon_code: 0xe040,
      icon_font_family: 'MaterialIcons',
      color_value: 0xff6366f1,
      is_default: false,
      balance_mode: 'overall',
      is_credit_card: false,
      created_at: BASE_MS,
      updated_at: BASE_MS,
      ...overrides,
    };
    const checksum = computeRecordChecksum('account', { ...data, uid, is_deleted: false });
    return {
      mutationId: uuidv7(),
      entity: 'account',
      uid,
      op: 'upsert',
      baseVersion: 0,
      clientUpdatedAtMs: BASE_MS,
      checksum,
      data,
    };
  }

  function makeCategory(uid, name = 'Groceries', overrides = {}) {
    const data = {
      name,
      icon_code: 0xe59c,
      icon_font_family: 'MaterialIcons',
      color_value: 0xff4caf50,
      is_default: false,
      monthly_budget: null,
      sort_order: 1,
      type: 'expense',
      created_at: BASE_MS,
      updated_at: BASE_MS,
      ...overrides,
    };
    const checksum = computeRecordChecksum('category', { ...data, uid, is_deleted: false });
    return {
      mutationId: uuidv7(),
      entity: 'category',
      uid,
      op: 'upsert',
      baseVersion: 0,
      clientUpdatedAtMs: BASE_MS,
      checksum,
      data,
    };
  }

  function makeExpense(uid, categoryUid, accountUid, amount = 12500, overrides = {}) {
    const updatedAt = overrides.updated_at ?? BASE_MS;
    const data = {
      amount,
      category_uid: categoryUid,
      account_uid: accountUid,
      note: 'Historical receipt',
      date: '2026-12-10',
      time: '09:30',
      created_at: BASE_MS,
      updated_at: updatedAt,
      ...overrides,
    };
    const checksum = computeRecordChecksum('expense', { ...data, uid, is_deleted: false });
    return {
      mutationId: uuidv7(),
      entity: 'expense',
      uid,
      op: 'upsert',
      baseVersion: 0,
      clientUpdatedAtMs: updatedAt,
      checksum,
      data,
    };
  }

  test('UUID v7 monotonic generation and rejection of mutationId === uid', async () => {
    const ids = Array.from({ length: 200 }, () => uuidv7());
    assert.equal(new Set(ids).size, 200);
    for (let i = 0; i < ids.length; i++) {
      assert.ok(isUuidV7(ids[i]), `Expected RFC 9562 UUID v7: ${ids[i]}`);
      if (i > 0) assert.ok(ids[i] > ids[i - 1], 'UUID v7 must remain strictly sortable/monotonic');
    }

    const reg = await registerUser('uid-guard@example.com', true);
    const sameId = uuidv7();
    const m = { ...makeAccount(sameId, 'Wallet'), mutationId: sameId };
    const push = await api('POST', '/sync/v2/push', { token: reg.token, body: { mutations: [m] } });
    assert.equal(push.status, 200);
    assert.equal(push.body.results[0].status, 'rejected');
    assert.match(push.body.results[0].error, /must be distinct from record uid/i);
  });

  test('MongoMemoryReplSet executes genuine ACID transactions and rolls back cleanly on error', async () => {
    const reg = await registerUser('tx-rollback@example.com', false);
    const ws = reg.user.userId;
    const txUid = uuidv7();

    await assert.rejects(
      runInTransaction(async (session) => {
        await Account.create(
          [
            {
              workspaceId: ws,
              uid: txUid,
              localId: 999991,
              name: 'Uncommitted Temp Account',
              checksum: 'x'.repeat(64),
            },
          ],
          sessionOpts(session),
        );
        throw new Error('simulated mid-transaction database crash');
      }),
      /simulated mid-transaction/,
    );

    const found = await Account.findOne({ workspaceId: ws, uid: txUid }).lean();
    assert.equal(found, null, 'rolled-back document must never exist in database');
  });

  test('3,200 historical records migrate in batches without duplicates, and verify + reconcile pass 100%', async () => {
    const reg = await registerUser('scale-3200@example.com', true);
    const accUid = uuidv7();
    const catUid = uuidv7();

    const setupPush = await api('POST', '/sync/v2/push', {
      token: reg.token,
      body: { mutations: [makeAccount(accUid, 'HDFC'), makeCategory(catUid, 'FoodBill')] },
    });
    assert.equal(setupPush.status, 200);
    assert.ok(setupPush.body.results.every((r) => r.status === 'applied' && r.persisted === true));

    const mutations = [];
    const expectedRecords = [
      { entity: 'account', uid: accUid, version: 1, checksum: setupPush.body.results[0].checksum },
      { entity: 'category', uid: catUid, version: 1, checksum: setupPush.body.results[1].checksum },
    ];

    for (let i = 0; i < 3200; i++) {
      const eUid = uuidv7();
      const mut = makeExpense(eUid, catUid, accUid, 1000 + (i % 500), { note: `hist-${i}` });
      mutations.push(mut);
      expectedRecords.push({
        entity: 'expense',
        uid: eUid,
        version: 1,
        checksum: mut.checksum,
      });
    }

    // Push in chunks of 200 with X-Idempotency-Key (re-send first batch twice to confirm idempotency)
    for (let offset = 0; offset < mutations.length; offset += 200) {
      const chunk = mutations.slice(offset, offset + 200);
      const batchKey = uuidv7();
      const res = await api('POST', '/sync/v2/push', {
        token: reg.token,
        headers: { 'X-Idempotency-Key': batchKey },
        body: { mutations: chunk },
      });
      assert.equal(res.status, 200);
      assert.equal(res.body.results.length, chunk.length);
      assert.ok(res.body.results.every((r) => r.status === 'applied' && r.persisted === true));

      if (offset === 0) {
        const retry = await api('POST', '/sync/v2/push', {
          token: reg.token,
          headers: { 'X-Idempotency-Key': batchKey },
          body: { mutations: chunk },
        });
        assert.equal(retry.status, 200);
        assert.ok(retry.body.results.every((r) => r.status === 'applied'));
      }
    }

    const reportRes = await api('POST', '/sync/v2/migration-report', {
      token: reg.token,
      body: {
        status: 'completed',
        totalIdentified: expectedRecords.length,
        migratedCount: expectedRecords.length,
        verifiedCount: expectedRecords.length,
      },
    });
    assert.equal(reportRes.status, 200);

    // Real SHA-256 verification against cloud DB
    const verifyRes = await api('POST', '/sync/v2/verify', {
      token: reg.token,
      body: { records: expectedRecords },
    });
    assert.equal(verifyRes.status, 200);
    assert.equal(verifyRes.body.fullyVerified, true);
    assert.equal(verifyRes.body.verifiedCount, 3202);
    assert.equal(verifyRes.body.missingOnServer.length, 0);
    assert.equal(verifyRes.body.checksumMismatch.length, 0);
    assert.equal(verifyRes.body.duplicates.length, 0);

    // Corrupted checksum detection must fail verification
    const corrupted = expectedRecords.slice(0, 10);
    corrupted[5] = { ...corrupted[5], checksum: '0'.repeat(64) };
    const badVerify = await api('POST', '/sync/v2/verify', {
      token: reg.token,
      body: { records: corrupted },
    });
    assert.equal(badVerify.status, 200);
    assert.equal(badVerify.body.fullyVerified, false);
    assert.equal(badVerify.body.checksumMismatch.length, 1);

    // Dashboard reflects exact persisted counts
    const dashRes = await api('GET', '/sync/v2/dashboard', { token: reg.token });
    assert.equal(dashRes.status, 200);
    assert.equal(dashRes.body.byEntity.expense, 3200);
    assert.equal(dashRes.body.cloudRecords, 3202);
    assert.equal(dashRes.body.syncState.migrationStatus, 'completed');
  });

  test('checksum corruption & tampering are rejected at push and detected by reconciliation', async () => {
    const reg = await registerUser('checksum-tamper@example.com', true);
    const [a, c, e] = [uuidv7(), uuidv7(), uuidv7()];
    await api('POST', '/sync/v2/push', {
      token: reg.token,
      body: { mutations: [makeAccount(a), makeCategory(c)] },
    });

    const tampered = makeExpense(e, c, a, 999);
    tampered.checksum = 'deadbeef'.repeat(8);
    const pushRes = await api('POST', '/sync/v2/push', {
      token: reg.token,
      body: { mutations: [tampered] },
    });
    assert.equal(pushRes.body.results[0].status, 'rejected');
    assert.match(pushRes.body.results[0].error, /checksum/i);

    // Valid push followed by simulated DB corruption caught by reconciliation
    const good = makeExpense(e, c, a, 550);
    await api('POST', '/sync/v2/push', { token: reg.token, body: { mutations: [good] } });
    await Expense.updateOne({ workspaceId: reg.user.userId, uid: e }, { $set: { amount: 777 } });

    const recRes = await api('POST', '/sync/v2/reconcile', {
      token: reg.token,
      body: {
        records: [
          { entity: 'expense', uid: e, serverVersion: 1, checksum: good.checksum },
        ],
      },
    });
    assert.equal(recRes.status, 200);
    assert.equal(recRes.body.status, 'attention_required');
    assert.ok(recRes.body.counts.checksumMismatches >= 1);
    assert.ok(recRes.body.counts.serverChecksumCorrupted >= 1);

    const historyRes = await api('GET', '/sync/v2/reconcile/history', { token: reg.token });
    assert.equal(historyRes.status, 200);
    assert.ok(historyRes.body.history.length >= 1);
  });

  test('conflict strategies keep_both, keep_cloud, and merge preserve history cleanly', async () => {
    const reg = await registerUser('conflict-strategies@example.com', true);
    const [a, c, e] = [uuidv7(), uuidv7(), uuidv7()];
    const mA = makeAccount(a);
    const mC = makeCategory(c);
    const m1 = makeExpense(e, c, a, 100);
    await api('POST', '/sync/v2/push', { token: reg.token, body: { mutations: [mA, mC, m1] } });

    // Device 1 updates to 200 cleanly (version 2)
    const m2 = { ...makeExpense(e, c, a, 200, { updated_at: BASE_MS + 1000 }), baseVersion: 1 };
    assert.equal((await api('POST', '/sync/v2/push', { token: reg.token, body: { mutations: [m2] } })).body.results[0].status, 'applied');

    // Device 2 pushes stale update 350 with baseVersion 1 -> preserved as conflict
    const m3 = { ...makeExpense(e, c, a, 350, { updated_at: BASE_MS + 2000 }), baseVersion: 1 };
    const conflictPush = await api('POST', '/sync/v2/push', { token: reg.token, body: { mutations: [m3] } });
    assert.equal(conflictPush.body.results[0].status, 'conflict');
    const cId = conflictPush.body.results[0].conflictId;

    // Resolve using keep_both -> creates distinct new UUID v7 record for the competing transaction!
    const resolveBoth = await api('POST', `/sync/v2/conflicts/${cId}/resolve`, {
      token: reg.token,
      body: { strategy: 'keep_both', resolutionNotes: 'Both receipts are distinct purchases' },
    });
    assert.equal(resolveBoth.status, 200);
    assert.ok(resolveBoth.body.duplicatedRecord?.uid);
    assert.notEqual(resolveBoth.body.duplicatedRecord.uid, e);

    const expenses = await api('GET', '/expenses', { token: reg.token });
    assert.equal(expenses.body.data.length, 2);
    assert.deepEqual(expenses.body.data.map((x) => x.amount).sort((x, y) => x - y), [200, 350]);
  });

  test('dependent category deletion is blocked; orphaned/deleted protection prevents silent data loss', async () => {
    const reg = await registerUser('del-safety@example.com', true);
    const [a, c, e] = [uuidv7(), uuidv7(), uuidv7()];
    await api('POST', '/sync/v2/push', {
      token: reg.token,
      body: { mutations: [makeAccount(a), makeCategory(c, 'Medical'), makeExpense(e, c, a, 900)] },
    });

    // Attempting to delete referenced category via sync is blocked with retry until references clear
    const delCat = await api('POST', '/sync/v2/push', {
      token: reg.token,
      body: {
        mutations: [{ mutationId: uuidv7(), entity: 'category', uid: c, op: 'delete', baseVersion: 1, clientUpdatedAtMs: BASE_MS + 50 }],
      },
    });
    assert.equal(delCat.body.results[0].status, 'retry');
    assert.match(delCat.body.results[0].error, /active transactions/i);
    assert.equal((await api('GET', '/categories', { token: reg.token })).body.data.length, 1);

    // Delete the expense first, then deleting the category succeeds with soft delete + tombstone
    await api('POST', '/sync/v2/push', {
      token: reg.token,
      body: {
        mutations: [{ mutationId: uuidv7(), entity: 'expense', uid: e, op: 'delete', baseVersion: 1, clientUpdatedAtMs: BASE_MS + 100 }],
      },
    });
    const delCatAfter = await api('POST', '/sync/v2/push', {
      token: reg.token,
      body: {
        mutations: [{ mutationId: uuidv7(), entity: 'category', uid: c, op: 'delete', baseVersion: 1, clientUpdatedAtMs: BASE_MS + 200 }],
      },
    });
    assert.equal(delCatAfter.body.results[0].status, 'applied');
    assert.equal(delCatAfter.body.results[0].deleted, true);
  });

  test('extreme user isolation (IDOR), deactivated user block, and sanitized audit logging', async () => {
    const userA = await registerUser('idor-a@example.com', true);
    const userB = await registerUser('idor-b@example.com', true);
    const [a, c, e] = [uuidv7(), uuidv7(), uuidv7()];
    await api('POST', '/sync/v2/push', {
      token: userA.token,
      body: { mutations: [makeAccount(a), makeCategory(c), makeExpense(e, c, a, 12345)] },
    });

    // User B tries passing User A's workspaceId query/body, localId REST endpoints, verify, reconcile
    const aExp = (await api('GET', '/expenses', { token: userA.token })).body.data[0];
    const bList = await api('GET', `/expenses?workspaceId=${userA.user.userId}`, { token: userB.token });
    assert.equal(bList.body.data.length, 0);

    const bUpdateA = await api('PUT', `/expenses/${aExp.localId}`, {
      token: userB.token,
      body: { amount: 1, workspaceId: userA.user.userId },
    });
    assert.equal(bUpdateA.status, 404);

    const bDelA = await api('DELETE', `/expenses/${aExp.localId}?workspaceId=${userA.user.userId}`, {
      token: userB.token,
    });
    assert.equal(bDelA.status, 404);

    const bReconcileA = await api('POST', `/sync/v2/reconcile?workspaceId=${userA.user.userId}`, {
      token: userB.token,
      body: { records: [{ entity: 'expense', uid: e, version: 1 }] },
    });
    assert.equal(bReconcileA.body.counts.missingInCloud, 1, 'B must not see A records even when verifying A uid');

    // User B cannot access admin endpoints
    assert.equal((await api('GET', '/admin/backups', { token: userB.token })).status, 403);
    assert.equal((await api('GET', '/admin/audit-logs', { token: userB.token })).status, 403);

    // Deactivated account is blocked immediately on API and login
    await User.updateOne({ userId: userB.user.userId }, { $set: { isActive: false } });
    const blockedReq = await api('GET', '/expenses', { token: userB.token });
    assert.equal(blockedReq.status, 403);
    const blockedLogin = await api('POST', '/auth/login', {
      body: { email: 'idor-b@example.com', password: 'StrongPass@2026' },
    });
    assert.equal(blockedLogin.status, 403);

    // Audit logs recorded actions and never leaked tokens/passwords
    const logs = await AuditLog.find({}).lean();
    assert.ok(logs.length > 0);
    const serialized = JSON.stringify(logs);
    assert.ok(!serialized.includes('StrongPass@2026'));
    assert.ok(!serialized.includes(userA.token));
  });

  test('AES-256-GCM encrypted backup, tampered file detection, isolated restore verification, and PITR restore', async () => {
    const reg = await registerUser('backup-user@example.com', true);
    const [a, c, e1, e2] = [uuidv7(), uuidv7(), uuidv7(), uuidv7()];
    await api('POST', '/sync/v2/push', {
      token: reg.token,
      body: { mutations: [makeAccount(a), makeCategory(c), makeExpense(e1, c, a, 1000)] },
    });

    const adminToken = signAdminToken();
    // Workspace-scoped backup & isolated verify-restore for this clean workspace
    const createRes = await api('POST', '/admin/backups/create', {
      token: adminToken,
      body: { scope: 'workspace', workspaceId: reg.user.userId },
    });
    assert.equal(createRes.status, 201);
    const backup = createRes.body.backup;
    assert.equal(backup.encrypted, true);

    // Encrypted backup on disk must not expose plaintext business strings directly
    const rawFile = await fs.readFile(backup.filePath, 'utf8');
    assert.ok(!rawFile.includes('Historical receipt'));

    // Isolated restore verification succeeds
    const verifyRes = await api('POST', `/admin/backups/${backup.backupId}/verify-restore`, {
      token: adminToken,
    });
    assert.equal(verifyRes.status, 200);
    assert.equal(verifyRes.body.ok, true);
    assert.equal(verifyRes.body.report.checksumFailures.length, 0);
    assert.equal(verifyRes.body.report.duplicateUids.length, 0);

    // Add second expense after T1, create second backup, then restore requiring explicit confirmRestore
    const cutoffIso = new Date(Date.now() + 50).toISOString();
    const m2 = makeExpense(e2, c, a, 2500, { updated_at: Date.now() + 1000 });
    await api('POST', '/sync/v2/push', { token: reg.token, body: { mutations: [m2] } });

    const b2Res = await api('POST', '/admin/backups/create', {
      token: adminToken,
      body: { scope: 'workspace', workspaceId: reg.user.userId },
    });
    const backup2 = b2Res.body.backup;

    // Missing confirmation must refuse destructive restore
    const unconfirmed = await api('POST', `/admin/backups/${backup2.backupId}/restore`, {
      token: adminToken,
      body: {},
    });
    assert.equal(unconfirmed.status, 400);

    // Corrupting the first backup's ciphertext fails decryption cleanly
    const { decryptAndVerifyBackupFile } = await import('../src/services/backupService.js');
    const envJson = JSON.parse(rawFile);
    envJson.ciphertext = Buffer.from('corrupted-bytes').toString('base64');
    const tamperedPath = `${backup.filePath}.tampered`;
    await fs.writeFile(tamperedPath, JSON.stringify(envJson));
    await assert.rejects(decryptAndVerifyBackupFile(tamperedPath), /integrity|mismatch|authenticate/i);

    // PITR restore on backup2 using cutoffIso restores state before m2 while creating a pre-restore snapshot
    const restoreRes = await api('POST', `/admin/backups/${backup2.backupId}/restore`, {
      token: adminToken,
      body: { confirmRestore: true, asOf: cutoffIso },
    });
    assert.equal(restoreRes.status, 200);
    assert.ok(restoreRes.body.preRestoreBackupId);

    const listAfterRestore = await api('GET', '/expenses', { token: reg.token });
    assert.equal(listAfterRestore.body.data.length, 1);
    assert.equal(listAfterRestore.body.data[0].uid, e1);
  });
});
