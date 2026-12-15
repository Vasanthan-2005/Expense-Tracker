import assert from 'node:assert/strict';
import test from 'node:test';

import { createApp } from '../src/app.js';
import { env } from '../src/config/env.js';
import { buildUserStatisticsSummaries } from '../src/controllers/adminController.js';
import { computeAccountsWithBalances } from '../src/services/analyticsService.js';
import {
  normalizeAccountPayload,
  normalizeCategoryPayload,
  normalizeExpensePayload,
  normalizeIncomePayload,
  normalizeTransferPayload,
} from '../src/services/syncService.js';
import {
  hashPassword,
  signToken,
  verifyMasterCredentials,
  verifyPassword,
  verifyToken,
} from '../src/utils/auth.js';

test('password hashing, JWT signing, and master credentials verification work securely', () => {
  const hash = hashPassword('MySecret@123');
  assert.equal(verifyPassword('MySecret@123', hash), true);
  assert.equal(verifyPassword('WrongPass', hash), false);

  const token = signToken({ role: 'user', userId: 'usr_123', email: 'alice@example.com' });
  const decoded = verifyToken(token);
  assert.equal(decoded.userId, 'usr_123');
  assert.equal(decoded.role, 'user');

  assert.equal(verifyMasterCredentials(env.masterAdminId, env.masterAdminPass), true);
  assert.equal(verifyMasterCredentials(env.masterAdminId, 'wrong-pass'), false);
});

test('HTTP auth middleware, admin login, and protected endpoints work cleanly', async () => {
  const app = createApp();
  const server = app.listen(0, '127.0.0.1');
  await new Promise((resolve) => server.once('listening', resolve));
  const { port } = server.address();
  const baseUrl = `http://127.0.0.1:${port}/api`;

  try {
    // Public health check
    const healthRes = await fetch(`${baseUrl}/health`);
    assert.equal(healthRes.status, 200);

    // Protected route rejects missing token
    const unauthRes = await fetch(`${baseUrl}/expenses`);
    assert.equal(unauthRes.status, 401);

    // Admin login fails with invalid credentials
    const badAdminRes = await fetch(`${baseUrl}/admin/login`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ id: env.masterAdminId, password: 'bad' }),
    });
    assert.equal(badAdminRes.status, 401);

    // Admin login succeeds with env Master credentials
    const goodAdminRes = await fetch(`${baseUrl}/admin/login`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ id: env.masterAdminId, password: env.masterAdminPass }),
    });
    assert.equal(goodAdminRes.status, 200);
    const adminBody = await goodAdminRes.json();
    assert.equal(adminBody.ok, true);
    assert.ok(adminBody.token);

    // Regular user token cannot hit admin endpoints (403)
    const userToken = signToken({ role: 'user', userId: 'usr_u1', email: 'u1@test.com' });
    const forbiddenRes = await fetch(`${baseUrl}/admin/users`, {
      headers: { Authorization: `Bearer ${userToken}` },
    });
    assert.equal(forbiddenRes.status, 403);

    // User can hit sync/batch with empty items cleanly
    const syncEmptyRes = await fetch(`${baseUrl}/sync/batch`, {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        Authorization: `Bearer ${userToken}`,
      },
      body: JSON.stringify({ items: [] }),
    });
    assert.equal(syncEmptyRes.status, 200);
    const syncEmptyBody = await syncEmptyRes.json();
    assert.equal(syncEmptyBody.ok, true);
    assert.equal(syncEmptyBody.workspaceId, 'usr_u1');
  } finally {
    await new Promise((resolve) => server.close(resolve));
  }
});

test('normalizes snake_case SQLite payloads for MongoDB storage', () => {
  const exp = normalizeExpensePayload({
    id: 42,
    amount: 25500,
    category_id: 2,
    account_id: 1,
    note: 'Supermarket',
    date: '2026-12-15',
    time: '14:05',
  });
  assert.equal(exp.localId, 42);
  assert.equal(exp.amount, 25500);

  const acc = normalizeAccountPayload({ id: 4, name: 'Credit Card', balance_mode: 'monthly', is_credit_card: 1 });
  assert.equal(acc.isCreditCard, true);
  assert.equal(acc.balanceMode, 'monthly');

  const cat = normalizeCategoryPayload({ id: 11, name: 'Salary', type: 'income', is_default: 1 });
  assert.equal(cat.type, 'income');

  const inc = normalizeIncomePayload({ id: 7, amount: 500000, account_id: 3, source_or_note: 'Monthly Salary' });
  assert.equal(inc.sourceOrNote, 'Monthly Salary');

  const tr = normalizeTransferPayload({ id: 3, amount: 100000, from_account_id: 3, to_account_id: 2 });
  assert.equal(tr.fromAccountId, 3);
});

test('computes asset, credit card balances, and per-user admin statistics accurately', () => {
  const accounts = [
    { workspaceId: 'usr_1', localId: 2, name: 'Expense Account', openingBalance: 100000, isCreditCard: false, balanceMode: 'overall' },
    { workspaceId: 'usr_1', localId: 4, name: 'Credit Card', openingBalance: 0, isCreditCard: true, balanceMode: 'overall' },
    { workspaceId: 'usr_2', localId: 2, name: 'Expense Account', openingBalance: 50000, isCreditCard: false, balanceMode: 'overall' },
  ];
  const expenses = [
    { workspaceId: 'usr_1', accountId: 2, amount: 25000, date: '2026-12-10' },
    { workspaceId: 'usr_1', accountId: 4, amount: 40000, date: '2026-12-11' },
    { workspaceId: 'usr_2', accountId: 2, amount: 10000, date: '2026-12-12' },
  ];
  const incomes = [
    { workspaceId: 'usr_1', accountId: 2, amount: 300000, date: '2026-12-01' },
  ];
  const transfers = [
    { workspaceId: 'usr_1', fromAccountId: 2, toAccountId: 4, amount: 15000, date: '2026-12-12' },
  ];

  const enrichedU1 = computeAccountsWithBalances({
    accounts: accounts.filter((a) => a.workspaceId === 'usr_1'),
    expenses: expenses.filter((e) => e.workspaceId === 'usr_1'),
    incomes: incomes.filter((i) => i.workspaceId === 'usr_1'),
    transfers: transfers.filter((t) => t.workspaceId === 'usr_1'),
    year: 2026,
    month: 12,
  });
  assert.equal(enrichedU1.find((a) => a.localId === 2).overallBalance, 360000);
  assert.equal(enrichedU1.find((a) => a.localId === 4).overallBalance, 25000);

  const summary = buildUserStatisticsSummaries({
    users: [
      { userId: 'usr_1', email: 'alice@test.com', name: 'Alice' },
      { userId: 'usr_2', email: 'bob@test.com', name: 'Bob' },
    ],
    accounts,
    categories: [],
    expenses,
    incomes,
    transfers,
    settings: [{ workspaceId: 'usr_1', key: 'currency_symbol', value: '₹' }],
    syncStates: [],
    year: 2026,
    month: 12,
  });

  assert.equal(summary.totals.totalUsers, 2);
  assert.equal(summary.totals.totalMonthSpent, 75000);
  assert.equal(summary.totals.totalMonthIncome, 300000);
  assert.equal(summary.users.find((u) => u.userId === 'usr_1').stats.monthSpent, 65000);
  assert.equal(summary.users.find((u) => u.userId === 'usr_2').stats.monthSpent, 10000);
});
