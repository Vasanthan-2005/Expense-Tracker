import { useCallback, useEffect, useState } from 'react';
import {
  ChevronLeft,
  ChevronRight,
  FolderKanban,
  LayoutDashboard,
  LogOut,
  Moon,
  Plus,
  Receipt,
  RefreshCw,
  Settings,
  Sun,
  Users,
  Wallet,
} from 'lucide-react';
import { api, getAdminToken, setAdminToken, setOnUnauthorized } from './api/client.js';
import { formatMonthYear } from './utils/formatters.js';
import { AdminLoginPage } from './pages/AdminLoginPage.jsx';
import { UsersOverviewPage } from './pages/UsersOverviewPage.jsx';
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
  { id: 'users', label: 'Users & Stats', icon: Users },
  { id: 'overview', label: 'User Overview', icon: LayoutDashboard },
  { id: 'expenses', label: 'Expenses', icon: Receipt },
  { id: 'accounts', label: 'Accounts & Cashflow', icon: Wallet },
  { id: 'categories', label: 'Categories & Budgets', icon: FolderKanban },
  { id: 'settings', label: 'Settings', icon: Settings },
];

export default function App() {
  const now = new Date();
  const [adminToken, setTokenState] = useState(getAdminToken());
  const [year, setYear] = useState(now.getFullYear());
  const [month, setMonth] = useState(now.getMonth() + 1);
  const [activeTab, setActiveTab] = useState('users');
  const [theme, setTheme] = useState('dark');

  const [adminData, setAdminData] = useState(null);
  const [selectedUserId, setSelectedUserId] = useState('');

  const [dashboard, setDashboard] = useState(null);
  const [expenses, setExpenses] = useState([]);
  const [incomes, setIncomes] = useState([]);
  const [transfers, setTransfers] = useState([]);
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState('');

  const [expenseModal, setExpenseModal] = useState(null);
  const [incomeModal, setIncomeModal] = useState(null);
  const [showTransferModal, setShowTransferModal] = useState(false);
  const [accountModal, setAccountModal] = useState(null);
  const [categoryModal, setCategoryModal] = useState(null);

  useEffect(() => {
    document.documentElement.setAttribute('data-theme', theme);
  }, [theme]);

  useEffect(() => {
    setOnUnauthorized(() => {
      setTokenState(null);
      setAdminData(null);
      setDashboard(null);
    });
  }, []);

  const loadAll = useCallback(async () => {
    if (!adminToken) return;
    setLoading(true);
    setError('');
    try {
      const usersRes = await api.listAdminUsers({ year, month });
      setAdminData(usersRes);

      const userList = usersRes.users || [];
      let activeWs = selectedUserId;
      if (!activeWs || !userList.some((u) => u.userId === activeWs)) {
        activeWs = userList[0]?.userId || '';
        setSelectedUserId(activeWs);
      }

      if (!activeWs) {
        setDashboard(null);
        setExpenses([]);
        setIncomes([]);
        setTransfers([]);
        return;
      }

      const [dashRes, expRes, incRes, trRes] = await Promise.all([
        api.getDashboard({ workspaceId: activeWs, year, month }),
        api.listExpenses({ workspaceId: activeWs, limit: 500 }),
        api.listIncomes({ workspaceId: activeWs, limit: 200 }),
        api.listTransfers({ workspaceId: activeWs }),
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
  }, [adminToken, year, month, selectedUserId]);

  useEffect(() => {
    loadAll();
  }, [loadAll]);

  function handleAdminSignOut() {
    setAdminToken(null);
    setTokenState(null);
    setAdminData(null);
    setSelectedUserId('');
  }

  function changeMonth(delta) {
    const dt = new Date(Date.UTC(year, month - 1 + delta, 1));
    setYear(dt.getUTCFullYear());
    setMonth(dt.getUTCMonth() + 1);
  }

  if (!adminToken) {
    return (
      <AdminLoginPage
        onAuthenticated={() => {
          setTokenState(getAdminToken());
        }}
      />
    );
  }

  const users = adminData?.users || [];
  const activeUser = users.find((u) => u.userId === selectedUserId) || null;
  const currency = dashboard?.settings?.currency_symbol || activeUser?.currencySymbol || '₹';
  const accounts = dashboard?.accounts || [];
  const categories = dashboard?.categories || [];

  async function handleSelectUser(userId, goToOverview = false) {
    setSelectedUserId(userId);
    if (goToOverview) setActiveTab('overview');
  }

  async function handleSaveExpenses({ isEditing, localId, items }) {
    if (!selectedUserId) return;
    if (isEditing && localId != null) {
      await api.updateExpense(selectedUserId, localId, items[0]);
    } else if (items.length === 1) {
      await api.createExpenses(selectedUserId, items[0]);
    } else {
      await api.createExpenses(selectedUserId, { items });
    }
    await loadAll();
  }

  async function handleDeleteExpense(localId) {
    if (!selectedUserId) return;
    await api.deleteExpense(selectedUserId, localId);
    await loadAll();
  }

  async function handleSaveIncome(data) {
    if (!selectedUserId) return;
    if (data.localId != null) {
      await api.updateIncome(selectedUserId, data.localId, data);
    } else {
      await api.createIncome(selectedUserId, data);
    }
    await loadAll();
  }

  async function handleDeleteIncome(localId) {
    if (!selectedUserId) return;
    await api.deleteIncome(selectedUserId, localId);
    await loadAll();
  }

  async function handleCreateTransfer(data) {
    if (!selectedUserId) return;
    await api.createTransfer(selectedUserId, data);
    await loadAll();
  }

  async function handleDeleteTransfer(localId) {
    if (!selectedUserId) return;
    await api.deleteTransfer(selectedUserId, localId);
    await loadAll();
  }

  async function handleSaveAccount(data) {
    if (!selectedUserId) return;
    if (data.localId != null) {
      await api.updateAccount(selectedUserId, data.localId, data);
    } else {
      await api.createAccount(selectedUserId, data);
    }
    await loadAll();
  }

  async function handleDeleteAccount(localId) {
    if (!selectedUserId) return;
    await api.deleteAccount(selectedUserId, localId);
    await loadAll();
  }

  async function handleSetDefaultAccount(localId) {
    if (!selectedUserId) return;
    await api.setDefaultAccount(selectedUserId, localId);
    await loadAll();
  }

  async function handleToggleBalanceMode(localId, mode) {
    if (!selectedUserId) return;
    await api.setAccountBalanceMode(selectedUserId, localId, mode);
    await loadAll();
  }

  async function handleSettleCreditCard(creditAcc, { amount, date, time }) {
    if (!selectedUserId) return;
    const source =
      accounts.find((a) => a.localId !== creditAcc.localId && a.name.toLowerCase().includes('salary')) ||
      accounts.find((a) => a.localId !== creditAcc.localId && !a.isCreditCard);
    if (!source) {
      setError('No asset account available to settle credit card from.');
      return;
    }
    await api.createTransfer(selectedUserId, {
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
    if (!selectedUserId) return;
    if (data.localId != null) {
      await api.updateCategory(selectedUserId, data.localId, data);
    } else {
      await api.createCategory(selectedUserId, data);
    }
    await loadAll();
  }

  async function handleDeleteCategory(localId) {
    if (!selectedUserId) return;
    await api.deleteCategory(selectedUserId, localId);
    await loadAll();
  }

  async function handleSaveSettingsForUser(settingsPayload) {
    if (!selectedUserId) return;
    await api.updateSettings(selectedUserId, settingsPayload);
  }

  async function handleResetUserCredentials(userId, payload) {
    await api.resetUserCredentials(userId, payload);
    await loadAll();
  }

  async function handleDeleteUser(userId) {
    await api.deleteUser(userId);
    if (userId === selectedUserId) setSelectedUserId('');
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
            <div className="brand-sub">Master Admin Console</div>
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

        <div style={{ marginTop: 'auto', display: 'flex', flexDirection: 'column', gap: 10 }}>
          {activeUser && (
            <div className="card" style={{ padding: 12, background: 'var(--bg-elevated)' }}>
              <div style={{ fontSize: 11, color: 'var(--text-muted)', fontWeight: 700 }}>
                VIEWING USER
              </div>
              <div style={{ fontSize: 13, fontWeight: 700, marginTop: 4 }}>
                {activeUser.name || activeUser.email}
              </div>
              <div style={{ fontSize: 11.5, color: 'var(--text-muted)' }}>{activeUser.email}</div>
            </div>
          )}
          <button type="button" className="btn btn-danger btn-sm" onClick={handleAdminSignOut}>
            <LogOut size={14} /> Sign Out Admin
          </button>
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

            {users.length > 0 && (
              <select
                className="select"
                style={{ width: 'auto', minWidth: 230, padding: '7px 12px', fontSize: 13.5 }}
                value={selectedUserId}
                onChange={(e) => handleSelectUser(e.target.value)}
                aria-label="Select User"
              >
                {users.map((u) => (
                  <option key={u.userId} value={u.userId}>
                    User: {u.name ? `${u.name} (${u.email})` : u.email}
                  </option>
                ))}
              </select>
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
            {selectedUserId && (
              <button
                type="button"
                className="btn btn-sm btn-primary"
                onClick={() => setExpenseModal({ mode: 'create' })}
              >
                <Plus size={14} /> Add Expense
              </button>
            )}
            <button type="button" className="btn btn-sm btn-danger" onClick={handleAdminSignOut}>
              <LogOut size={14} /> Sign Out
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

          {activeTab === 'users' && (
            <UsersOverviewPage
              adminData={adminData}
              selectedUserId={selectedUserId}
              onSelectUser={handleSelectUser}
              onResetUserCredentials={handleResetUserCredentials}
              onDeleteUser={handleDeleteUser}
            />
          )}

          {activeTab !== 'users' && activeTab !== 'settings' && !selectedUserId && (
            <div className="card">
              <h3 className="card-title">No User Selected</h3>
              <p style={{ color: 'var(--text-muted)', fontSize: 13.5, marginBottom: 12 }}>
                No registered user exists in MongoDB yet. Open Users & Stats to view registered users once a user creates an account in the mobile app.
              </p>
              <button type="button" className="btn btn-primary" onClick={() => setActiveTab('users')}>
                Go to Users & Stats
              </button>
            </div>
          )}

          {activeTab === 'overview' && selectedUserId && (
            <OverviewPage
              dashboard={dashboard}
              currency={currency}
              onAddExpense={() => setExpenseModal({ mode: 'create' })}
              onEditExpense={(exp) => setExpenseModal({ mode: 'edit', data: exp })}
              onDeleteExpense={handleDeleteExpense}
              onNavigateTab={setActiveTab}
            />
          )}

          {activeTab === 'expenses' && selectedUserId && (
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

          {activeTab === 'accounts' && selectedUserId && (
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

          {activeTab === 'categories' && selectedUserId && (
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
              selectedUserId={selectedUserId}
              settings={dashboard?.settings}
              syncState={dashboard?.syncState}
              onSaveSettings={handleSaveSettingsForUser}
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
