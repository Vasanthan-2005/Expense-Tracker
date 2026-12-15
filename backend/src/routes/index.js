import { Router } from 'express';
import { getHealth } from '../controllers/healthController.js';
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

const router = Router();

// Health & Sync
router.get('/health', getHealth);
router.post('/sync/batch', syncBatch);
router.post('/sync/snapshot', syncSnapshot);
router.get('/sync/status', getSyncStatus);

// Dashboard & Reports Analytics
router.get('/dashboard', getDashboard);

// Expenses
router.get('/expenses', listExpenses);
router.post('/expenses', createExpenses);
router.put('/expenses/:localId', updateExpense);
router.delete('/expenses/:localId', deleteExpense);

// Incomes
router.get('/incomes', listIncomes);
router.post('/incomes', createIncome);
router.put('/incomes/:localId', updateIncome);
router.delete('/incomes/:localId', deleteIncome);

// Transfers
router.get('/transfers', listTransfers);
router.post('/transfers', createTransfer);
router.put('/transfers/:localId', updateTransfer);
router.delete('/transfers/:localId', deleteTransfer);

// Accounts
router.get('/accounts', listAccounts);
router.post('/accounts', createAccount);
router.put('/accounts/:localId', updateAccount);
router.patch('/accounts/:localId/default', setDefaultAccount);
router.patch('/accounts/:localId/balance-mode', setAccountBalanceMode);
router.delete('/accounts/:localId', deleteAccount);

// Categories
router.get('/categories', listCategories);
router.post('/categories', createCategory);
router.put('/categories/:localId', updateCategory);
router.patch('/categories/:localId/budget', updateCategoryBudget);
router.delete('/categories/:localId', deleteCategory);

// Settings
router.get('/settings', getSettings);
router.put('/settings', updateSettings);

export default router;
