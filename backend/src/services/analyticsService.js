import { Account } from '../models/Account.js';
import { Category } from '../models/Category.js';
import { Expense } from '../models/Expense.js';
import { Income } from '../models/Income.js';
import { Transfer } from '../models/Transfer.js';
import { Setting } from '../models/Setting.js';
import { SyncState } from '../models/SyncState.js';

export function getMonthDateBounds(year, month) {
  const y = String(year).padStart(4, '0');
  const m = String(month).padStart(2, '0');
  const lastDay = new Date(Date.UTC(year, month, 0)).getUTCDate();
  return {
    startDate: `${y}-${m}-01`,
    endDate: `${y}-${m}-${String(lastDay).padStart(2, '0')}`,
    daysInMonth: lastDay,
  };
}

export function computeAccountsWithBalances({
  accounts,
  expenses,
  incomes,
  transfers,
  year,
  month,
}) {
  const now = new Date();
  const targetYear = year || now.getFullYear();
  const targetMonth = month || now.getMonth() + 1;
  const { startDate, endDate } = getMonthDateBounds(targetYear, targetMonth);

  return accounts.map((acc) => {
    const accExpenses = expenses.filter((e) => e.accountId === acc.localId);
    const accIncomes = incomes.filter((i) => i.accountId === acc.localId);
    const accTransfersIn = transfers.filter((t) => t.toAccountId === acc.localId);
    const accTransfersOut = transfers.filter((t) => t.fromAccountId === acc.localId);

    const sum = (list) => list.reduce((s, item) => s + (item.amount || 0), 0);
    const inMonth = (item) => item.date >= startDate && item.date <= endDate;

    const expAll = sum(accExpenses);
    const incAll = sum(accIncomes);
    const trInAll = sum(accTransfersIn);
    const trOutAll = sum(accTransfersOut);

    const expMonth = sum(accExpenses.filter(inMonth));
    const incMonth = sum(accIncomes.filter(inMonth));
    const trInMonth = sum(accTransfersIn.filter(inMonth));
    const trOutMonth = sum(accTransfersOut.filter(inMonth));

    const overallBalance = acc.isCreditCard
      ? acc.openingBalance + expAll + trOutAll - incAll - trInAll
      : acc.openingBalance + incAll - expAll + trInAll - trOutAll;

    const monthlyBalance = acc.isCreditCard
      ? expMonth + trOutMonth - incMonth - trInMonth
      : incMonth - expMonth + trInMonth - trOutMonth;

    const activeBalance = acc.balanceMode === 'monthly' ? monthlyBalance : overallBalance;

    return {
      ...acc,
      overallBalance,
      monthlyBalance,
      activeBalance,
      totalSpent: expAll,
      monthlySpent: expMonth,
      stats: {
        expenseCount: accExpenses.length,
        expenseTotal: expAll,
        incomeCount: accIncomes.length,
        incomeTotal: incAll,
        transferCount: accTransfersIn.length + accTransfersOut.length,
        transferTotal: trInAll + trOutAll,
        totalCount: accExpenses.length + accIncomes.length + accTransfersIn.length + accTransfersOut.length,
      },
    };
  });
}

export async function getWorkspaceAnalytics({ workspaceId, startDate, endDate, year, month }) {
  const now = new Date();
  const targetYear = year || now.getFullYear();
  const targetMonth = month || now.getMonth() + 1;
  const bounds = getMonthDateBounds(targetYear, targetMonth);
  const effectiveStart = startDate || bounds.startDate;
  const effectiveEnd = endDate || bounds.endDate;

  const activeFilter = { workspaceId, isDeleted: { $ne: true } };
  const [accounts, categories, expenses, incomes, transfers, settings, syncState] =
    await Promise.all([
      Account.find(activeFilter).sort({ isDefault: -1, localId: 1 }).lean(),
      Category.find(activeFilter).sort({ type: 1, sortOrder: 1, localId: 1 }).lean(),
      Expense.find(activeFilter).sort({ date: -1, time: -1, localId: -1 }).lean(),
      Income.find(activeFilter).sort({ date: -1, time: -1, localId: -1 }).lean(),
      Transfer.find(activeFilter).sort({ date: -1, time: -1, localId: -1 }).lean(),
      Setting.find(activeFilter).lean(),
      SyncState.findOne({ workspaceId }).lean(),
    ]);

  const enrichedAccounts = computeAccountsWithBalances({
    accounts,
    expenses,
    incomes,
    transfers,
    year: targetYear,
    month: targetMonth,
  });

  const periodExpenses = expenses.filter((e) => e.date >= effectiveStart && e.date <= effectiveEnd);
  const periodIncomes = incomes.filter((i) => i.date >= effectiveStart && i.date <= effectiveEnd);

  const totalSpent = periodExpenses.reduce((s, e) => s + e.amount, 0);
  const totalIncome = periodIncomes.reduce((s, i) => s + i.amount, 0);
  const highestExpense = periodExpenses.reduce((max, e) => (e.amount > max ? e.amount : max), 0);

  const todayIso = now.toISOString().slice(0, 10);
  const todayTotal = expenses
    .filter((e) => e.date === todayIso)
    .reduce((s, e) => s + e.amount, 0);

  const startMs = new Date(`${effectiveStart}T00:00:00Z`).getTime();
  const endMs = new Date(`${effectiveEnd}T00:00:00Z`).getTime();
  const daySpan = Math.max(1, Math.round((endMs - startMs) / 86400000) + 1);
  const dailyAverage = Math.round(totalSpent / daySpan);

  // Category breakdown
  const catMap = new Map(categories.map((c) => [c.localId, c]));
  const catTotals = new Map();
  for (const exp of periodExpenses) {
    const entry = catTotals.get(exp.categoryId) || { total: 0, count: 0 };
    entry.total += exp.amount;
    entry.count += 1;
    catTotals.set(exp.categoryId, entry);
  }

  const categoryBreakdown = Array.from(catTotals.entries())
    .map(([categoryId, data]) => {
      const cat = catMap.get(categoryId);
      return {
        categoryId,
        name: cat?.name || `Category #${categoryId}`,
        colorValue: cat?.colorValue ?? 0xff6366f1,
        iconCode: cat?.iconCode ?? 0xe402,
        monthlyBudget: cat?.monthlyBudget ?? null,
        total: data.total,
        count: data.count,
        percentage: totalSpent > 0 ? Number(((data.total / totalSpent) * 100).toFixed(1)) : 0,
      };
    })
    .sort((a, b) => b.total - a.total);

  // Daily spend trend inside period
  const dailyMap = new Map();
  for (const exp of periodExpenses) {
    dailyMap.set(exp.date, (dailyMap.get(exp.date) || 0) + exp.amount);
  }
  const dailyTrend = Array.from(dailyMap.entries())
    .sort(([a], [b]) => a.localeCompare(b))
    .map(([date, amount]) => ({ date, amount }));

  // 6-month history
  const monthlyTrend = [];
  for (let offset = 5; offset >= 0; offset--) {
    const dt = new Date(Date.UTC(targetYear, targetMonth - 1 - offset, 1));
    const y = dt.getUTCFullYear();
    const m = dt.getUTCMonth() + 1;
    const b = getMonthDateBounds(y, m);
    const expSum = expenses
      .filter((e) => e.date >= b.startDate && e.date <= b.endDate)
      .reduce((s, e) => s + e.amount, 0);
    const incSum = incomes
      .filter((i) => i.date >= b.startDate && i.date <= b.endDate)
      .reduce((s, i) => s + i.amount, 0);
    monthlyTrend.push({
      year: y,
      month: m,
      label: dt.toLocaleString('en-US', { month: 'short', year: '2-digit', timeZone: 'UTC' }),
      spent: expSum,
      income: incSum,
    });
  }

  const settingsObject = Object.fromEntries(settings.map((s) => [s.key, s.value]));
  const totalNetWorth = enrichedAccounts.reduce(
    (s, acc) => (acc.isCreditCard ? s - acc.overallBalance : s + acc.overallBalance),
    0
  );

  return {
    period: { startDate: effectiveStart, endDate: effectiveEnd, year: targetYear, month: targetMonth },
    summary: {
      totalSpent,
      totalIncome,
      netCashFlow: totalIncome - totalSpent,
      transactionCount: periodExpenses.length,
      dailyAverage,
      highestExpense,
      todayTotal,
      totalNetWorth,
    },
    accounts: enrichedAccounts,
    categories,
    categoryBreakdown,
    dailyTrend,
    monthlyTrend,
    recentExpenses: periodExpenses.slice(0, 20),
    settings: settingsObject,
    syncState: syncState || null,
  };
}
