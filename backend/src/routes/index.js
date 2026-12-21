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
  createBackupHandler,
  deleteUserByAdmin,
  listAuditLogsHandler,
  listBackupsHandler,
  listUsersWithStats,
  resetUserCredentialsByAdmin,
  restoreBackupHandler,
  verifyBackupHandler,
} from '../controllers/adminController.js';
import { syncBatch, syncSnapshot, getSyncStatus } from '../controllers/syncController.js';
import { getDashboard } from '../controllers/dashboardController.js';
import {
  syncV2Conflicts,
  syncV2Dashboard,
  syncV2Inventory,
  syncV2MigrationReport,
  syncV2Pull,
  syncV2Push,
  syncV2Reconcile,
  syncV2ReconcileHistory,
  syncV2ResolveConflict,
  syncV2Verify,
} from '../controllers/syncV2Controller.js';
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
  const syncLimiter = limiter({
    windowMinutes: 1,
    limit: 240,
    message: 'Sync rate limit reached. Please retry after a brief pause.',
  });
  const adminLimiter = limiter({
    windowMinutes: 15,
    limit: 300,
    message: 'Admin rate limit reached. Please slow down.',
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
  router.get('/admin/users', adminLimiter, requireAdmin, listUsersWithStats);
  router.post('/admin/users/:userId/reset-credentials', adminLimiter, requireAdmin, resetUserCredentialsByAdmin);
  router.delete('/admin/users/:userId', adminLimiter, requireAdmin, deleteUserByAdmin);
  router.get('/admin/backups', adminLimiter, requireAdmin, listBackupsHandler);
  router.post('/admin/backups/create', adminLimiter, requireAdmin, createBackupHandler);
  router.post('/admin/backups/:backupId/verify-restore', adminLimiter, requireAdmin, verifyBackupHandler);
  router.post('/admin/backups/:backupId/restore', adminLimiter, requireAdmin, restoreBackupHandler);
  router.get('/admin/audit-logs', adminLimiter, requireAdmin, listAuditLogsHandler);

  // Sync (scoped to the user's workspace, or the admin-selected workspace)
  router.post('/sync/batch', syncLimiter, requireAuth, syncBatch);
  router.post('/sync/snapshot', syncLimiter, requireAuth, syncSnapshot);
  router.get('/sync/status', syncLimiter, requireAuth, getSyncStatus);

  // Sync protocol v2: UUID v7 records, idempotent mutations, versions, SHA-256 verification, conflicts, reconciliation.
  router.post('/sync/v2/push', syncLimiter, requireAuth, syncV2Push);
  router.get('/sync/v2/pull', syncLimiter, requireAuth, syncV2Pull);
  router.get('/sync/v2/inventory', syncLimiter, requireAuth, syncV2Inventory);
  router.post('/sync/v2/verify', syncLimiter, requireAuth, syncV2Verify);
  router.get('/sync/v2/dashboard', syncLimiter, requireAuth, syncV2Dashboard);
  router.get('/sync/v2/conflicts', syncLimiter, requireAuth, syncV2Conflicts);
  router.post('/sync/v2/conflicts/:conflictId/resolve', syncLimiter, requireAuth, syncV2ResolveConflict);
  router.post('/sync/v2/reconcile', syncLimiter, requireAuth, syncV2Reconcile);
  router.get('/sync/v2/reconcile/history', syncLimiter, requireAuth, syncV2ReconcileHistory);
  router.post('/sync/v2/migration-report', syncLimiter, requireAuth, syncV2MigrationReport);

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
