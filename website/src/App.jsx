import { useCallback, useEffect, useState } from 'react';
import {
  ChevronLeft,
  ChevronRight,
  FolderKanban,
  LayoutDashboard,
  Moon,
  Plus,
  Receipt,
  RefreshCw,
  Settings,
  Sun,
  Wallet,
} from 'lucide-react';
import { api } from './api/client.js';
import { formatMonthYear } from './utils/formatters.js';
import { OverviewPage } from './pages/OverviewPage.jsx';
import { ExpensesPage } from './pages/ExpensesPage.jsx';
import { AccountsPage } from './pages/AccountsPage.jsx';
import { CategoriesPage } from './pages/CategoriesPage.jsx';
import { SettingsPage } from './pages/SettingsPage.jsx';
import { ExpenseModal } from './components/ExpenseModal.jsx';
import { IncomeModal } from './components/IncomeModal.jsx';
import { TransferModal } from './components/TransferModal.jsx';
import { AccountModal } from './components/AccountModal.jsx';
import { CategoryModal } from './components/CategoryModal.jsx';

const TABS = [
  { id: 'overview', label: 'Overview', icon: LayoutDashboard },
  { id: 'expenses', label: 'Expenses', icon: Receipt },
  { id: 'accounts', label: 'Accounts & Cashflow', icon: Wallet },
  { id: 'categories', label: 'Categories & Budgets', icon: FolderKanban },
  { id: 'settings', label: 'Settings', icon: Settings },
];

export default function App() {
  const now = new Date();
  const [year, setYear] = useState(now.getFullYear());
  const [month, setMonth] = useState(now.getMonth() + 1);
  const [activeTab, setActiveTab] = useState('overview');
  const [theme, setTheme] = useState('dark');

  const [dashboard, setDashboard] = useState(null);
  const [expenses, setExpenses] = useState([]);
  const [incomes, setIncomes] = useState([]);
  const [transfers, setTransfers] = useState([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');

  // Modal states
  const [expenseModal, setExpenseModal] = useState(null);
  const [incomeModal, setIncomeModal] = useState(null);
  const [showTransferModal, setShowTransferModal] = useState(false);
  const [accountModal, setAccountModal] = useState(null);
  const [categoryModal, setCategoryModal] = useState(null);

  useEffect(() => {
    document.documentElement.setAttribute('data-theme', theme);
  }, [theme]);

  const loadAll = useCallback(async () => {
    setLoading(true);
    setError('');
    try {
      const [dashRes, expRes, incRes, trRes] = await Promise.all([
        api.getDashboard({ year, month }),
        api.listExpenses({ limit: 500 }),
        api.listIncomes({ limit: 200 }),
        api.listTransfers(),
      ]);
      setDashboard(dashRes);
      setExpenses(expRes.data || []);
      setIncomes(incRes.data || []);
      setTransfers(trRes.data || []);
    } catch (err) {
      setError(err.message || 'Unable to connect to Expense Tracker backend.');
    } finally {
      setLoading(false);
    }
  }, [year, month]);

  useEffect(() => {
    loadAll();
  }, [loadAll]);

  function changeMonth(delta) {
    const dt = new Date(Date.UTC(year, month - 1 + delta, 1));
    setYear(dt.getUTCFullYear());
    setMonth(dt.getUTCMonth() + 1);
  }

  const currency = dashboard?.settings?.currency_symbol || '₹';
  const accounts = dashboard?.accounts || [];
  const categories = dashboard?.categories || [];

  async function handleSaveExpenses({ isEditing, localId, items }) {
    if (isEditing && localId != null) {
      await api.updateExpense(localId, items[0]);
    } else if (items.length === 1) {
      await api.createExpenses(items[0]);
    } else {
      await api.createExpenses({ items });
    }
    await loadAll();
  }

  async function handleDeleteExpense(localId) {
    await api.deleteExpense(localId);
    await loadAll();
  }

  async function handleSaveIncome(data) {
    if (data.localId != null) {
      await api.updateIncome(data.localId, data);
    } else {
      await api.createIncome(data);
    }
    await loadAll();
  }

  async function handleDeleteIncome(localId) {
    await api.deleteIncome(localId);
    await loadAll();
  }

  async function handleCreateTransfer(data) {
    await api.createTransfer(data);
    await loadAll();
  }

  async function handleDeleteTransfer(localId) {
    await api.deleteTransfer(localId);
    await loadAll();
  }

  async function handleSaveAccount(data) {
    if (data.localId != null) {
      await api.updateAccount(data.localId, data);
    } else {
      await api.createAccount(data);
    }
    await loadAll();
  }

  async function handleDeleteAccount(localId) {
    await api.deleteAccount(localId);
    await loadAll();
  }

  async function handleSetDefaultAccount(localId) {
    await api.setDefaultAccount(localId);
    await loadAll();
  }

  async function handleToggleBalanceMode(localId, mode) {
    await api.setAccountBalanceMode(localId, mode);
    await loadAll();
  }

  async function handleSettleCreditCard(creditAcc, { amount, date, time }) {
    const source =
      accounts.find((a) => a.localId !== creditAcc.localId && a.name.toLowerCase().includes('salary')) ||
      accounts.find((a) => a.localId !== creditAcc.localId && !a.isCreditCard);
    if (!source) {
      setError('No asset account available to settle credit card from.');
      return;
    }
    await api.createTransfer({
      amount,
      fromAccountId: source.localId,
      toAccountId: creditAcc.localId,
      note: 'Credit Card Bill Settlement',
      date,
      time,
    });
    await loadAll();
  }

  async function handleSaveCategory(data) {
    if (data.localId != null) {
      await api.updateCategory(data.localId, data);
    } else {
      await api.createCategory(data);
    }
    await loadAll();
  }

  async function handleDeleteCategory(localId) {
    await api.deleteCategory(localId);
    await loadAll();
  }

  return (
    <div className="app-shell">
      <aside className="sidebar">
        <div className="brand">
          <div className="brand-icon">
            <Wallet size={20} />
          </div>
          <div>
            <div className="brand-title">Expense Tracker</div>
            <div className="brand-sub">MongoDB Web Console</div>
          </div>
        </div>

        <nav className="nav-list">
          {TABS.map((t) => {
            const Icon = t.icon;
            return (
              <button
                key={t.id}
                type="button"
                className={`nav-btn ${activeTab === t.id ? 'active' : ''}`}
                onClick={() => setActiveTab(t.id)}
              >
                <Icon size={17} />
                <span>{t.label}</span>
              </button>
            );
          })}
        </nav>

        <div style={{ marginTop: 'auto', fontSize: 12, color: 'var(--text-muted)', padding: '0 8px' }}>
          Synced from mobile SQLite outbox via Node API.
        </div>
      </aside>

      <div className="main-area">
        <div className="mobile-nav">
          {TABS.map((t) => {
            const Icon = t.icon;
            return (
              <button
                key={t.id}
                type="button"
                className={`nav-btn ${activeTab === t.id ? 'active' : ''}`}
                onClick={() => setActiveTab(t.id)}
              >
                <Icon size={15} />
                <span>{t.label}</span>
              </button>
            );
          })}
        </div>

        <header className="topbar">
          <div className="topbar-left">
            <div className="month-switcher">
              <button type="button" className="icon-btn" onClick={() => changeMonth(-1)} aria-label="Previous Month">
                <ChevronLeft size={17} />
              </button>
              <span className="month-label">{formatMonthYear(year, month)}</span>
              <button type="button" className="icon-btn" onClick={() => changeMonth(1)} aria-label="Next Month">
                <ChevronRight size={17} />
              </button>
            </div>
            {dashboard?.syncState?.lastPushAt && (
              <span className="pill pill-emerald" style={{ fontSize: 11.5 }}>
                Last Mobile Sync: {new Date(dashboard.syncState.lastPushAt).toLocaleString()}
              </span>
            )}
          </div>

          <div className="topbar-right">
            <button type="button" className="btn btn-sm" onClick={loadAll} disabled={loading}>
              <RefreshCw size={14} /> {loading ? 'Loading...' : 'Refresh'}
            </button>
            <button
              type="button"
              className="btn btn-sm"
              onClick={() => setTheme((prev) => (prev === 'dark' ? 'light' : 'dark'))}
            >
              {theme === 'dark' ? <Sun size={14} /> : <Moon size={14} />}
              {theme === 'dark' ? 'Light' : 'Dark'}
            </button>
            <button
              type="button"
              className="btn btn-sm btn-primary"
              onClick={() => setExpenseModal({ mode: 'create' })}
            >
              <Plus size={14} /> Add Expense
            </button>
          </div>
        </header>

        <main className="content">
          {error && (
            <div className="banner-error">
              <span>{error}</span>
              <button type="button" className="btn btn-sm" onClick={loadAll}>
                Retry
              </button>
            </div>
          )}

          {activeTab === 'overview' && (
            <OverviewPage
              dashboard={dashboard}
              currency={currency}
              onAddExpense={() => setExpenseModal({ mode: 'create' })}
              onEditExpense={(exp) => setExpenseModal({ mode: 'edit', data: exp })}
              onDeleteExpense={handleDeleteExpense}
              onNavigateTab={setActiveTab}
            />
          )}

          {activeTab === 'expenses' && (
            <ExpensesPage
              expenses={expenses}
              categories={categories}
              accounts={accounts}
              currency={currency}
              onAddExpense={() => setExpenseModal({ mode: 'create' })}
              onEditExpense={(exp) => setExpenseModal({ mode: 'edit', data: exp })}
              onDeleteExpense={handleDeleteExpense}
            />
          )}

          {activeTab === 'accounts' && (
            <AccountsPage
              accounts={accounts}
              incomes={incomes}
              transfers={transfers}
              categories={categories}
              currency={currency}
              onAddAccount={() => setAccountModal({ mode: 'create' })}
              onEditAccount={(acc) => setAccountModal({ mode: 'edit', data: acc })}
              onDeleteAccount={handleDeleteAccount}
              onSetDefaultAccount={handleSetDefaultAccount}
              onToggleBalanceMode={handleToggleBalanceMode}
              onAddIncome={() => setIncomeModal({ mode: 'create' })}
              onEditIncome={(inc) => setIncomeModal({ mode: 'edit', data: inc })}
              onDeleteIncome={handleDeleteIncome}
              onAddTransfer={() => setShowTransferModal(true)}
              onDeleteTransfer={handleDeleteTransfer}
              onSettleCreditCard={handleSettleCreditCard}
            />
          )}

          {activeTab === 'categories' && (
            <CategoriesPage
              categories={categories}
              categoryBreakdown={dashboard?.categoryBreakdown || []}
              currency={currency}
              onAddCategory={() => setCategoryModal({ mode: 'create' })}
              onEditCategory={(cat) => setCategoryModal({ mode: 'edit', data: cat })}
              onDeleteCategory={handleDeleteCategory}
            />
          )}

          {activeTab === 'settings' && (
            <SettingsPage
              settings={dashboard?.settings}
              syncState={dashboard?.syncState}
              onSaveSettings={api.updateSettings}
              onRefresh={loadAll}
            />
          )}
        </main>
      </div>

      {expenseModal && (
        <ExpenseModal
          existingExpense={expenseModal.data}
          categories={categories}
          accounts={accounts}
          currency={currency}
          onClose={() => setExpenseModal(null)}
          onSave={handleSaveExpenses}
        />
      )}

      {incomeModal && (
        <IncomeModal
          existingIncome={incomeModal.data}
          accounts={accounts}
          categories={categories}
          currency={currency}
          onClose={() => setIncomeModal(null)}
          onSave={handleSaveIncome}
        />
      )}

      {showTransferModal && (
        <TransferModal
          accounts={accounts}
          currency={currency}
          onClose={() => setShowTransferModal(false)}
          onSave={handleCreateTransfer}
        />
      )}

      {accountModal && (
        <AccountModal
          existingAccount={accountModal.data}
          currency={currency}
          onClose={() => setAccountModal(null)}
          onSave={handleSaveAccount}
        />
      )}

      {categoryModal && (
        <CategoryModal
          existingCategory={categoryModal.data}
          currency={currency}
          onClose={() => setCategoryModal(null)}
          onSave={handleSaveCategory}
        />
      )}
    </div>
  );
}
