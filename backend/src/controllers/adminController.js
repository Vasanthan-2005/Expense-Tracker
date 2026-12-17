import { env } from '../config/env.js';
import { asyncHandler } from '../middleware/errorHandler.js';
import { Account } from '../models/Account.js';
import { Category } from '../models/Category.js';
import { Expense } from '../models/Expense.js';
import { Income } from '../models/Income.js';
import { Setting } from '../models/Setting.js';
import { SyncState } from '../models/SyncState.js';
import { Transfer } from '../models/Transfer.js';
import { User } from '../models/User.js';
import {
  computeAccountsWithBalances,
  getMonthDateBounds,
} from '../services/analyticsService.js';
import {
  ADMIN_TOKEN_TTL_SECONDS,
  hashPassword,
  signAdminToken,
  verifyMasterCredentials,
} from '../utils/auth.js';
import { isValidEmail, optionalMonth, optionalYear, validatePassword } from '../utils/validation.js';

export const adminLogin = asyncHandler(async (req, res) => {
  const id = String(req.body?.id ?? req.body?.email ?? '');
  const password = String(req.body?.password ?? '');

  if (!id.trim() || !password) {
    return res.status(400).json({ ok: false, error: 'Master ID and Password are required.' });
  }

  if (!verifyMasterCredentials(id, password)) {
    return res.status(401).json({ ok: false, error: 'Invalid Master ID or Password.' });
  }

  res.json({
    ok: true,
    token: signAdminToken(),
    expiresInSeconds: ADMIN_TOKEN_TTL_SECONDS,
    admin: {
      id: env.masterAdminId,
      role: 'admin',
    },
  });
});

export function buildUserStatisticsSummaries({
  users,
  accounts,
  categories,
  expenses,
  incomes,
  transfers,
  settings,
  syncStates,
  year,
  month,
}) {
  const now = new Date();
  const targetYear = year || now.getFullYear();
  const targetMonth = month || now.getMonth() + 1;
  const { startDate, endDate } = getMonthDateBounds(targetYear, targetMonth);

  const byWorkspace = (list) => {
    const map = new Map();
    for (const item of list) {
      const ws = item.workspaceId || 'default';
      if (!map.has(ws)) map.set(ws, []);
      map.get(ws).push(item);
    }
    return map;
  };

  const accByWs = byWorkspace(accounts);
  const catByWs = byWorkspace(categories);
  const expByWs = byWorkspace(expenses);
  const incByWs = byWorkspace(incomes);
  const trByWs = byWorkspace(transfers);
  const setByWs = byWorkspace(settings);
  const syncMap = new Map(syncStates.map((s) => [s.workspaceId, s]));

  const summaries = users.map((u) => {
    const ws = u.userId;
    const uAccs = accByWs.get(ws) || [];
    const uCats = catByWs.get(ws) || [];
    const uExps = expByWs.get(ws) || [];
    const uIncs = incByWs.get(ws) || [];
    const uTrs = trByWs.get(ws) || [];
    const uSettings = Object.fromEntries((setByWs.get(ws) || []).map((s) => [s.key, s.value]));
    const sync = syncMap.get(ws) || null;

    const enrichedAccounts = computeAccountsWithBalances({
      accounts: uAccs,
      expenses: uExps,
      incomes: uIncs,
      transfers: uTrs,
      year: targetYear,
      month: targetMonth,
    });

    const netWorth = enrichedAccounts.reduce(
      (sum, a) => (a.isCreditCard ? sum - a.overallBalance : sum + a.overallBalance),
      0
    );

    const allTimeSpent = uExps.reduce((s, e) => s + (e.amount || 0), 0);
    const monthSpent = uExps
      .filter((e) => e.date >= startDate && e.date <= endDate)
      .reduce((s, e) => s + (e.amount || 0), 0);

    const allTimeIncome = uIncs.reduce((s, i) => s + (i.amount || 0), 0);
    const monthIncome = uIncs
      .filter((i) => i.date >= startDate && i.date <= endDate)
      .reduce((s, i) => s + (i.amount || 0), 0);

    return {
      userId: ws,
      email: u.email,
      name: u.name || '',
      hasMigratedLocalData: Boolean(u.hasMigratedLocalData),
      createdAt: u.createdAt,
      lastLoginAt: u.lastLoginAt,
      lastPushAt: sync?.lastPushAt || null,
      totalSyncedItems: sync?.totalItemsProcessed || 0,
      currencySymbol: uSettings.currency_symbol || '₹',
      overallMonthlyBudget: uSettings.overall_monthly_budget
        ? Number(uSettings.overall_monthly_budget)
        : null,
      stats: {
        expenseCount: uExps.length,
        incomeCount: uIncs.length,
        transferCount: uTrs.length,
        accountCount: uAccs.length,
        categoryCount: uCats.length,
        allTimeSpent,
        monthSpent,
        allTimeIncome,
        monthIncome,
        netCashFlowMonth: monthIncome - monthSpent,
        netWorth,
      },
    };
  });

  const totals = summaries.reduce(
    (acc, u) => {
      acc.totalUsers += 1;
      if (u.lastPushAt || u.stats.expenseCount > 0 || u.stats.incomeCount > 0) {
        acc.activeUsersCount += 1;
      }
      acc.totalAllTimeSpent += u.stats.allTimeSpent;
      acc.totalMonthSpent += u.stats.monthSpent;
      acc.totalAllTimeIncome += u.stats.allTimeIncome;
      acc.totalMonthIncome += u.stats.monthIncome;
      acc.totalTransactions +=
        u.stats.expenseCount + u.stats.incomeCount + u.stats.transferCount;
      return acc;
    },
    {
      totalUsers: 0,
      activeUsersCount: 0,
      totalAllTimeSpent: 0,
      totalMonthSpent: 0,
      totalAllTimeIncome: 0,
      totalMonthIncome: 0,
      totalTransactions: 0,
    }
  );

  return { period: { year: targetYear, month: targetMonth, startDate, endDate }, totals, users: summaries };
}

export const listUsersWithStats = asyncHandler(async (req, res) => {
  const year = optionalYear(req.query.year);
  const month = optionalMonth(req.query.month);

  // Project only the fields the statistics need to keep memory use bounded.
  const txnFields = 'workspaceId accountId amount date -_id';
  const [users, accounts, categories, expenses, incomes, transfers, settings, syncStates] =
    await Promise.all([
      User.find({}).select('-passwordHash').sort({ createdAt: -1 }).lean(),
      Account.find({}).select('workspaceId localId openingBalance isCreditCard balanceMode -_id').lean(),
      Category.find({}).select('workspaceId -_id').lean(),
      Expense.find({}).select(txnFields).lean(),
      Income.find({}).select(txnFields).lean(),
      Transfer.find({}).select('workspaceId fromAccountId toAccountId amount date -_id').lean(),
      Setting.find({ key: { $in: ['currency_symbol', 'overall_monthly_budget'] } })
        .select('workspaceId key value -_id')
        .lean(),
      SyncState.find({}).select('workspaceId lastPushAt totalItemsProcessed -_id').lean(),
    ]);

  const result = buildUserStatisticsSummaries({
    users,
    accounts,
    categories,
    expenses,
    incomes,
    transfers,
    settings,
    syncStates,
    year,
    month,
  });

  res.json({ ok: true, ...result });
});

export const resetUserCredentialsByAdmin = asyncHandler(async (req, res) => {
  const { userId } = req.params;
  const newPassword = String(req.body?.newPassword || '');
  const newEmailRaw = String(req.body?.newEmail || '').trim().toLowerCase();

  const passwordError = validatePassword(newPassword);
  if (passwordError) {
    return res.status(400).json({ ok: false, error: passwordError });
  }
  if (newEmailRaw && !isValidEmail(newEmailRaw)) {
    return res.status(400).json({ ok: false, error: 'New email format is invalid.' });
  }

  const user = await User.findOne({ userId: String(userId) });
  if (!user) {
    return res.status(404).json({ ok: false, error: 'User not found.' });
  }

  if (newEmailRaw && newEmailRaw !== user.email) {
    const conflict = await User.findOne({ email: newEmailRaw }).lean();
    if (conflict) {
      return res.status(409).json({ ok: false, error: `Email ${newEmailRaw} is already taken.` });
    }
    user.email = newEmailRaw;
  }

  user.passwordHash = await hashPassword(newPassword);
  user.tokenVersion = (user.tokenVersion || 0) + 1; // sign the user out everywhere
  await user.save();

  res.json({
    ok: true,
    message: `Credentials updated for ${user.email}`,
    user: { userId: user.userId, email: user.email, name: user.name },
  });
});

export const deleteUserByAdmin = asyncHandler(async (req, res) => {
  const { userId } = req.params;
  const user = await User.findOne({ userId: String(userId) }).lean();
  if (!user) {
    return res.status(404).json({ ok: false, error: 'User not found.' });
  }

  // Delete the user first so their tokens stop working before data removal starts.
  await User.deleteOne({ userId });
  await Promise.all([
    Expense.deleteMany({ workspaceId: userId }),
    Income.deleteMany({ workspaceId: userId }),
    Transfer.deleteMany({ workspaceId: userId }),
    Account.deleteMany({ workspaceId: userId }),
    Category.deleteMany({ workspaceId: userId }),
    Setting.deleteMany({ workspaceId: userId }),
    SyncState.deleteMany({ workspaceId: userId }),
  ]);

  res.json({ ok: true, deletedUserId: userId });
});
