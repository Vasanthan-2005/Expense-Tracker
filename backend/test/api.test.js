import assert from 'node:assert/strict';
import test from 'node:test';

import { createApp } from '../src/app.js';
import {
  normalizeAccountPayload,
  normalizeCategoryPayload,
  normalizeExpensePayload,
  normalizeIncomePayload,
  normalizeTransferPayload,
} from '../src/services/syncService.js';
import { computeAccountsWithBalances } from '../src/services/analyticsService.js';

test('HTTP API health endpoint and validation responses work cleanly', async () => {
  const app = createApp();
  const server = app.listen(0, '127.0.0.1');
  await new Promise((resolve) => server.once('listening', resolve));
  const { port } = server.address();
  const baseUrl = `http://127.0.0.1:${port}/api`;

  try {
    const healthRes = await fetch(`${baseUrl}/health`);
    assert.equal(healthRes.status, 200);
    const healthBody = await healthRes.json();
    assert.equal(healthBody.ok, true);
    assert.equal(healthBody.service, 'expense-tracker-backend');

    const emptyBatchRes = await fetch(`${baseUrl}/sync/batch`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ items: [] }),
    });
    assert.equal(emptyBatchRes.status, 200);
    const emptyBatchBody = await emptyBatchRes.json();
    assert.equal(emptyBatchBody.ok, true);
    assert.deepEqual(emptyBatchBody.processedQueueIds, []);

    const invalidTransferRes = await fetch(`${baseUrl}/transfers`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ amount: 5000, fromAccountId: 2, toAccountId: 2 }),
    });
    assert.equal(invalidTransferRes.status, 400);

    const notFoundRes = await fetch(`${baseUrl}/unknown-route`);
    assert.equal(notFoundRes.status, 404);
  } finally {
    await new Promise((resolve) => server.close(resolve));
  }
});

test('normalizes snake_case SQLite expense payload for MongoDB storage', () => {
  const normalized = normalizeExpensePayload({
    id: 42,
    amount: 25500,
    category_id: 2,
    account_id: 1,
    note: 'Supermarket',
    date: '2026-12-15',
    time: '14:05',
    created_at: 1700000000000,
    updated_at: 1700000001000,
  });

  assert.equal(normalized.localId, 42);
  assert.equal(normalized.amount, 25500);
  assert.equal(normalized.categoryId, 2);
  assert.equal(normalized.accountId, 1);
  assert.equal(normalized.note, 'Supermarket');
  assert.equal(normalized.date, '2026-12-15');
  assert.equal(normalized.time, '14:05');
});

test('normalizes account, category, income, and transfer payloads', () => {
  const acc = normalizeAccountPayload({
    id: 4,
    name: 'Credit Card',
    opening_balance: 0,
    icon_code: 123,
    color_value: 456,
    is_default: 0,
    balance_mode: 'monthly',
    is_credit_card: 1,
  });
  assert.equal(acc.isCreditCard, true);
  assert.equal(acc.balanceMode, 'monthly');

  const cat = normalizeCategoryPayload({
    id: 11,
    name: 'Salary',
    icon_code: 99,
    color_value: 88,
    is_default: 1,
    monthly_budget: null,
    sort_order: 0,
    type: 'income',
  });
  assert.equal(cat.type, 'income');
  assert.equal(cat.isDefault, true);

  const inc = normalizeIncomePayload({
    id: 7,
    amount: 500000,
    account_id: 3,
    category_id: 11,
    source_or_note: 'Monthly Salary',
    date: '2026-12-01',
    time: '09:00',
  });
  assert.equal(inc.sourceOrNote, 'Monthly Salary');

  const tr = normalizeTransferPayload({
    id: 3,
    amount: 100000,
    from_account_id: 3,
    to_account_id: 2,
    note: 'Wallet topup',
    date: '2026-12-02',
    time: '10:00',
  });
  assert.equal(tr.fromAccountId, 3);
  assert.equal(tr.toAccountId, 2);
});

test('computes asset and credit card balances accurately matching mobile rules', () => {
  const accounts = [
    { localId: 2, name: 'Expense Account', openingBalance: 100000, isCreditCard: false, balanceMode: 'overall' },
    { localId: 3, name: 'Salary Account', openingBalance: 0, isCreditCard: false, balanceMode: 'overall' },
    { localId: 4, name: 'Credit Card', openingBalance: 0, isCreditCard: true, balanceMode: 'overall' },
  ];
  const expenses = [
    { accountId: 2, amount: 25000, date: '2026-12-10' },
    { accountId: 4, amount: 40000, date: '2026-12-11' },
  ];
  const incomes = [
    { accountId: 3, amount: 300000, date: '2026-12-01' },
  ];
  const transfers = [
    { fromAccountId: 3, toAccountId: 2, amount: 50000, date: '2026-12-05' },
    { fromAccountId: 3, toAccountId: 4, amount: 15000, date: '2026-12-12' },
  ];

  const enriched = computeAccountsWithBalances({
    accounts,
    expenses,
    incomes,
    transfers,
    year: 2026,
    month: 12,
  });

  const expAcc = enriched.find((a) => a.localId === 2);
  const salAcc = enriched.find((a) => a.localId === 3);
  const ccAcc = enriched.find((a) => a.localId === 4);

  assert.equal(expAcc.overallBalance, 125000); // 100000 + 50000 - 25000
  assert.equal(salAcc.overallBalance, 235000); // 300000 - 50000 - 15000
  assert.equal(ccAcc.overallBalance, 25000); // Credit due: 40000 - 15000
});
