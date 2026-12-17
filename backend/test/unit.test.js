import assert from 'node:assert/strict';
import test from 'node:test';

import { env, validateEnv } from '../src/config/env.js';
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
  isAdminTokenCurrent,
  signAdminToken,
  signToken,
  verifyMasterCredentials,
  verifyPassword,
  verifyToken,
} from '../src/utils/auth.js';
import { escapeRegex, optionalIsoDate, parseLimit, parseLocalId } from '../src/utils/validation.js';

test('password hashing, token signing and master credential checks', async () => {
  const hash = await hashPassword('MySecret@123');
  assert.equal(await verifyPassword('MySecret@123', hash), true);
  assert.equal(await verifyPassword('WrongPass', hash), false);
  assert.equal(await verifyPassword('x', 'migrated_reset_required'), false);
  assert.equal(await verifyPassword('x', 'abc:def'), false);

  const token = signToken({ role: 'user', userId: 'usr_123', email: 'alice@example.com' });
  const decoded = verifyToken(token);
  assert.equal(decoded.userId, 'usr_123');
  assert.equal(decoded.role, 'user');

  // Tampered payload is rejected
  const [h, , s] = token.split('.');
  const forgedBody = Buffer.from(JSON.stringify({ role: 'admin', exp: 9999999999 })).toString('base64url');
  assert.equal(verifyToken(`${h}.${forgedBody}.${s}`), null);

  // Expired and role-less tokens are rejected
  assert.equal(verifyToken(signToken({ role: 'user', userId: 'u' }, { expiresInSeconds: -10 })), null);
  assert.equal(verifyToken(signToken({ userId: 'u' })), null);

  assert.equal(verifyMasterCredentials(env.masterAdminId, env.masterAdminPass), true);
  assert.equal(verifyMasterCredentials(env.masterAdminId.toUpperCase(), env.masterAdminPass), true);
  assert.equal(verifyMasterCredentials(env.masterAdminId, 'wrong-pass'), false);
});

test('admin tokens are invalidated when the master password rotates', () => {
  const token = signAdminToken();
  assert.equal(isAdminTokenCurrent(verifyToken(token)), true);

  const original = env.masterAdminPass;
  env.masterAdminPass = 'a-completely-different-password';
  try {
    assert.equal(isAdminTokenCurrent(verifyToken(token)), false);
  } finally {
    env.masterAdminPass = original;
  }
});

test('validateEnv refuses insecure production configuration', () => {
  const base = {
    isProduction: true,
    mongodbUri: 'mongodb://localhost/x',
    authSecret: 'replace-with-strong-random-secret',
    masterAdminId: 'admin@example.com',
    masterAdminPass: 'Master@1234',
    corsOrigins: [],
  };
  assert.throws(() => validateEnv(base), /AUTH_SECRET[\s\S]*MASTER_ADMIN_PASS[\s\S]*CORS_ORIGINS/);

  assert.doesNotThrow(() =>
    validateEnv({
      ...base,
      authSecret: 'f'.repeat(64),
      masterAdminPass: 'a-long-unique-master-password',
      corsOrigins: ['https://admin.example.com'],
    })
  );
});

test('validation helpers reject hostile input', () => {
  assert.equal(parseLocalId('42'), 42);
  assert.throws(() => parseLocalId('abc'), /Invalid id/);
  assert.throws(() => parseLocalId('1.5'), /Invalid id/);
  assert.equal(parseLimit('NaN'), 500);
  assert.equal(parseLimit('100000'), 500);
  assert.equal(parseLimit('0'), 1);
  assert.equal(optionalIsoDate('2026-12-01T10:00'), '2026-12-01');
  assert.equal(optionalIsoDate({ $gt: '' }), undefined);
  assert.equal(new RegExp(escapeRegex('(a+)+$')).test('(a+)+$'), true);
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
  const incomes = [{ workspaceId: 'usr_1', accountId: 2, amount: 300000, date: '2026-12-01' }];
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
