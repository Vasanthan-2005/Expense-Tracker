import { Router } from 'express';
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
import { requireAdmin, requireAuth } from '../middleware/auth.js';

const router = Router();

// Public Health & Authentication endpoints
router.get('/health', getHealth);
router.post('/auth/register', registerUser);
router.post('/auth/login', loginUser);
router.post('/auth/reset-with-master', resetWithMaster);
router.get('/auth/me', requireAuth, getCurrentUser);

// Master Admin Authentication & User-level Management
router.post('/admin/login', adminLogin);
router.get('/admin/users', requireAdmin, listUsersWithStats);
router.post('/admin/users/:userId/reset-credentials', requireAdmin, resetUserCredentialsByAdmin);
router.delete('/admin/users/:userId', requireAdmin, deleteUserByAdmin);

// Protected Sync endpoints (scoped to user workspace for mobile, or admin-selected workspace)
router.post('/sync/batch', requireAuth, syncBatch);
router.post('/sync/snapshot', requireAuth, syncSnapshot);
router.get('/sync/status', requireAuth, getSyncStatus);

// Protected Dashboard & Reports Analytics
router.get('/dashboard', requireAuth, getDashboard);

// Protected Expenses
router.get('/expenses', requireAuth, listExpenses);
router.post('/expenses', requireAuth, createExpenses);
router.put('/expenses/:localId', requireAuth, updateExpense);
router.delete('/expenses/:localId', requireAuth, deleteExpense);

// Protected Incomes
router.get('/incomes', requireAuth, listIncomes);
router.post('/incomes', requireAuth, createIncome);
router.put('/incomes/:localId', requireAuth, updateIncome);
router.delete('/incomes/:localId', requireAuth, deleteIncome);

// Protected Transfers
router.get('/transfers', requireAuth, listTransfers);
router.post('/transfers', requireAuth, createTransfer);
router.put('/transfers/:localId', requireAuth, updateTransfer);
router.delete('/transfers/:localId', requireAuth, deleteTransfer);

// Protected Accounts
router.get('/accounts', requireAuth, listAccounts);
router.post('/accounts', requireAuth, createAccount);
router.put('/accounts/:localId', requireAuth, updateAccount);
router.patch('/accounts/:localId/default', requireAuth, setDefaultAccount);
router.patch('/accounts/:localId/balance-mode', requireAuth, setAccountBalanceMode);
router.delete('/accounts/:localId', requireAuth, deleteAccount);

// Protected Categories
router.get('/categories', requireAuth, listCategories);
router.post('/categories', requireAuth, createCategory);
router.put('/categories/:localId', requireAuth, updateCategory);
router.patch('/categories/:localId/budget', requireAuth, updateCategoryBudget);
router.delete('/categories/:localId', requireAuth, deleteCategory);

// Protected Settings
router.get('/settings', requireAuth, getSettings);
router.put('/settings', requireAuth, updateSettings);

export default router;
