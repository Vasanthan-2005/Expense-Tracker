import { Router } from 'express';
import { rateLimit } from 'express-rate-limit';
import { getHealth } from '../controllers/healthController.js';
import {
  registerUser,
  loginUser,
  resetWithMaster,
  getCurrentUser,
} from '../controllers/authController.js';
import {
  adminLogin,
  listUsersWithStats,
  resetUserCredentialsByAdmin,
  deleteUserByAdmin,
} from '../controllers/adminController.js';
import { syncBatch, syncSnapshot, getSyncStatus } from '../controllers/syncController.js';
import { getDashboard } from '../controllers/dashboardController.js';
import { syncV2Inventory, syncV2Pull, syncV2Push } from '../controllers/syncV2Controller.js';
import {
  listExpenses,
  createExpenses,
  updateExpense,
  deleteExpense,
} from '../controllers/expenseController.js';
import {
  listIncomes,
  createIncome,
  updateIncome,
  deleteIncome,
} from '../controllers/incomeController.js';
import {
  listTransfers,
  createTransfer,
  updateTransfer,
  deleteTransfer,
} from '../controllers/transferController.js';
import {
  listAccounts,
  createAccount,
  updateAccount,
  setDefaultAccount,
  setAccountBalanceMode,
  deleteAccount,
} from '../controllers/accountController.js';
import {
  listCategories,
  createCategory,
  updateCategory,
  updateCategoryBudget,
  deleteCategory,
} from '../controllers/categoryController.js';
import { getSettings, updateSettings } from '../controllers/settingController.js';
import { requireAdmin, requireAuth, requireDatabase } from '../middleware/auth.js';

function limiter({ windowMinutes, limit, message, skipSuccessfulRequests = false }) {
  return rateLimit({
    windowMs: windowMinutes * 60 * 1000,
    limit,
    standardHeaders: 'draft-8',
    legacyHeaders: false,
    skipSuccessfulRequests,
    message: { ok: false, error: message },
  });
}

export function createApiRouter() {
  const router = Router();

  // Brute-force protection on credential endpoints (per client IP).
  const loginLimiter = limiter({
    windowMinutes: 15,
    limit: 10,
    skipSuccessfulRequests: true,
    message: 'Too many failed sign-in attempts. Please wait 15 minutes and try again.',
  });
  const registerLimiter = limiter({
    windowMinutes: 60,
    limit: 10,
    message: 'Too many accounts created from this network. Please try again later.',
  });
  const masterLimiter = limiter({
    windowMinutes: 60,
    limit: 5,
    skipSuccessfulRequests: true,
    message: 'Too many failed master credential attempts. Please wait an hour and try again.',
  });
  const apiLimiter = limiter({
    windowMinutes: 15,
    limit: 1500,
    message: 'Too many requests. Please slow down.',
  });

  // Public health check (no DB requirement so it reports DB status instead of failing).
  router.get('/health', getHealth);

  router.use(apiLimiter, requireDatabase);

  // Public authentication endpoints
  router.post('/auth/register', registerLimiter, registerUser);
  router.post('/auth/login', loginLimiter, loginUser);
  router.post('/auth/reset-with-master', masterLimiter, resetWithMaster);
  router.get('/auth/me', requireAuth, getCurrentUser);

  // Master Admin authentication & user-level management
  router.post('/admin/login', masterLimiter, adminLogin);
  router.get('/admin/users', requireAdmin, listUsersWithStats);
  router.post('/admin/users/:userId/reset-credentials', requireAdmin, resetUserCredentialsByAdmin);
  router.delete('/admin/users/:userId', requireAdmin, deleteUserByAdmin);

  // Sync (scoped to the user's workspace, or the admin-selected workspace)
  router.post('/sync/batch', requireAuth, syncBatch);
  router.post('/sync/snapshot', requireAuth, syncSnapshot);
  router.get('/sync/status', requireAuth, getSyncStatus);

  // Sync protocol v2: UUID records, idempotent mutations, versions, tombstones, pull.
  router.post('/sync/v2/push', requireAuth, syncV2Push);
  router.get('/sync/v2/pull', requireAuth, syncV2Pull);
  router.get('/sync/v2/inventory', requireAuth, syncV2Inventory);

  // Dashboard & analytics
  router.get('/dashboard', requireAuth, getDashboard);

  // Expenses
  router.get('/expenses', requireAuth, listExpenses);
  router.post('/expenses', requireAuth, createExpenses);
  router.put('/expenses/:localId', requireAuth, updateExpense);
  router.delete('/expenses/:localId', requireAuth, deleteExpense);

  // Incomes
  router.get('/incomes', requireAuth, listIncomes);
  router.post('/incomes', requireAuth, createIncome);
  router.put('/incomes/:localId', requireAuth, updateIncome);
  router.delete('/incomes/:localId', requireAuth, deleteIncome);

  // Transfers
  router.get('/transfers', requireAuth, listTransfers);
  router.post('/transfers', requireAuth, createTransfer);
  router.put('/transfers/:localId', requireAuth, updateTransfer);
  router.delete('/transfers/:localId', requireAuth, deleteTransfer);

  // Accounts
  router.get('/accounts', requireAuth, listAccounts);
  router.post('/accounts', requireAuth, createAccount);
  router.put('/accounts/:localId', requireAuth, updateAccount);
  router.patch('/accounts/:localId/default', requireAuth, setDefaultAccount);
  router.patch('/accounts/:localId/balance-mode', requireAuth, setAccountBalanceMode);
  router.delete('/accounts/:localId', requireAuth, deleteAccount);

  // Categories
  router.get('/categories', requireAuth, listCategories);
  router.post('/categories', requireAuth, createCategory);
  router.put('/categories/:localId', requireAuth, updateCategory);
  router.patch('/categories/:localId/budget', requireAuth, updateCategoryBudget);
  router.delete('/categories/:localId', requireAuth, deleteCategory);

  // Settings
  router.get('/settings', requireAuth, getSettings);
  router.put('/settings', requireAuth, updateSettings);

  return router;
}
