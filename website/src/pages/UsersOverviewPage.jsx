import { useState } from 'react';
import { ArrowRight, KeyRound, Search, Trash2, Users, X } from 'lucide-react';
import { formatMinorUnits } from '../utils/formatters.js';

export function UsersOverviewPage({
  adminData,
  selectedUserId,
  onSelectUser,
  onResetUserCredentials,
  onDeleteUser,
}) {
  const [query, setQuery] = useState('');
  const [resetModalUser, setResetModalUser] = useState(null);
  const [newEmail, setNewEmail] = useState('');
  const [newPassword, setNewPassword] = useState('');
  const [modalError, setModalError] = useState('');
  const [savingReset, setSavingReset] = useState(false);

  const users = adminData?.users || [];
  const totals = adminData?.totals || {};

  const filtered = users.filter((u) => {
    if (!query.trim()) return true;
    const q = query.trim().toLowerCase();
    return (
      u.email.toLowerCase().includes(q) ||
      (u.name || '').toLowerCase().includes(q) ||
      u.userId.toLowerCase().includes(q)
    );
  });

  async function handleResetSubmit(e) {
    e.preventDefault();
    setModalError('');
    if (newPassword.length < 6) {
      setModalError('Password must be at least 6 characters.');
      return;
    }
    setSavingReset(true);
    try {
      await onResetUserCredentials(resetModalUser.userId, {
        ...(newEmail.trim() ? { newEmail: newEmail.trim() } : {}),
        newPassword,
      });
      setResetModalUser(null);
      setNewEmail('');
      setNewPassword('');
    } catch (err) {
      setModalError(err.message || 'Failed to update user credentials.');
    } finally {
      setSavingReset(false);
    }
  }

  return (
    <>
      <div className="grid-kpi">
        <div className="card">
          <div className="kpi-label">Registered Users</div>
          <div className="kpi-value" style={{ color: 'var(--primary)' }}>
            {totals.totalUsers || 0}
          </div>
          <div className="kpi-sub">{totals.activeUsersCount || 0} active / synced users</div>
        </div>

        <div className="card">
          <div className="kpi-label">All Users Month Spend</div>
          <div className="kpi-value" style={{ color: 'var(--danger)' }}>
            {formatMinorUnits(totals.totalMonthSpent || 0, '₹')}
          </div>
          <div className="kpi-sub">All-time: {formatMinorUnits(totals.totalAllTimeSpent || 0, '₹')}</div>
        </div>

        <div className="card">
          <div className="kpi-label">All Users Month Income</div>
          <div className="kpi-value" style={{ color: 'var(--emerald)' }}>
            {formatMinorUnits(totals.totalMonthIncome || 0, '₹')}
          </div>
          <div className="kpi-sub">All-time: {formatMinorUnits(totals.totalAllTimeIncome || 0, '₹')}</div>
        </div>

        <div className="card">
          <div className="kpi-label">Total Synced Records</div>
          <div className="kpi-value">{totals.totalTransactions || 0}</div>
          <div className="kpi-sub">Expenses, incomes & transfers combined</div>
        </div>
      </div>

      <div className="card">
        <div className="card-header">
          <div style={{ display: 'flex', alignItems: 'center', gap: 10 }}>
            <Users size={18} color="var(--primary)" />
            <h2 className="card-title">User Directory & Statistics ({filtered.length})</h2>
          </div>
          <div style={{ position: 'relative', minWidth: 260 }}>
            <Search
              size={15}
              style={{ position: 'absolute', left: 10, top: 12, color: 'var(--text-muted)' }}
            />
            <input
              className="input"
              style={{ paddingLeft: 32, paddingTop: 8, paddingBottom: 8 }}
              placeholder="Search user by name or email..."
              value={query}
              onChange={(e) => setQuery(e.target.value)}
            />
          </div>
        </div>

        {filtered.length === 0 ? (
          <p style={{ color: 'var(--text-muted)', fontSize: 13.5 }}>
            No registered mobile users yet. When users register or link existing app data on mobile, their statistics appear here automatically.
          </p>
        ) : (
          <div className="table-wrap">
            <table>
              <thead>
                <tr>
                  <th>User</th>
                  <th>Accounts & Entries</th>
                  <th>Month Spend</th>
                  <th>All-Time Spend</th>
                  <th>Month Income</th>
                  <th>Net Worth</th>
                  <th>Last Mobile Sync</th>
                  <th>Actions</th>
                </tr>
              </thead>
              <tbody>
                {filtered.map((u) => {
                  const isSelected = u.userId === selectedUserId;
                  const curr = u.currencySymbol || '₹';
                  return (
                    <tr
                      key={u.userId}
                      style={{
                        background: isSelected ? 'var(--primary-soft)' : undefined,
                      }}
                    >
                      <td>
                        <div style={{ fontWeight: 700, fontSize: 14 }}>
                          {u.name || u.email}
                          {isSelected && (
                            <span className="pill pill-primary" style={{ marginLeft: 8, fontSize: 10.5 }}>
                              Selected
                            </span>
                          )}
                        </div>
                        <div style={{ fontSize: 12, color: 'var(--text-muted)' }}>{u.email}</div>
                      </td>
                      <td>
                        <div style={{ fontWeight: 600 }}>
                          {u.stats.expenseCount} expenses • {u.stats.incomeCount} incomes
                        </div>
                        <div style={{ fontSize: 12, color: 'var(--text-muted)' }}>
                          {u.stats.accountCount} accounts • {u.stats.categoryCount} categories
                        </div>
                      </td>
                      <td style={{ fontWeight: 700, color: 'var(--danger)' }}>
                        {formatMinorUnits(u.stats.monthSpent, curr)}
                      </td>
                      <td style={{ fontWeight: 600 }}>
                        {formatMinorUnits(u.stats.allTimeSpent, curr)}
                      </td>
                      <td style={{ fontWeight: 700, color: 'var(--emerald)' }}>
                        {formatMinorUnits(u.stats.monthIncome, curr)}
                      </td>
                      <td style={{ fontWeight: 700 }}>
                        {formatMinorUnits(u.stats.netWorth, curr)}
                      </td>
                      <td style={{ fontSize: 12.5, color: 'var(--text-muted)' }}>
                        <div>{u.lastPushAt ? new Date(u.lastPushAt).toLocaleString() : 'Never pushed'}</div>
                        <div style={{ fontSize: 11.5, marginTop: 2 }}>
                          Verified: <strong>{u.verifiedRecordsCount || 0}</strong>
                          {u.openConflictsCount > 0 && (
                            <span style={{ color: 'var(--danger)', marginLeft: 6 }}>
                              ({u.openConflictsCount} conflicts)
                            </span>
                          )}
                          {u.lastReconciliationStatus && u.lastReconciliationStatus !== 'unverified' && (
                            <span style={{ marginLeft: 6 }}>• {u.lastReconciliationStatus}</span>
                          )}
                        </div>
                      </td>
                      <td>
                        <div style={{ display: 'flex', gap: 6, flexWrap: 'wrap' }}>
                          <button
                            type="button"
                            className="btn btn-sm btn-primary"
                            onClick={() => onSelectUser(u.userId, true)}
                          >
                            View Stats <ArrowRight size={13} />
                          </button>
                          <button
                            type="button"
                            className="icon-btn"
                            title="Reset User Email / Password"
                            onClick={() => {
                              setResetModalUser(u);
                              setNewEmail(u.email);
                              setNewPassword('');
                              setModalError('');
                            }}
                          >
                            <KeyRound size={15} />
                          </button>
                          <button
                            type="button"
                            className="icon-btn"
                            title="Delete User"
                            onClick={() => {
                              if (window.confirm(`Delete user ${u.email} and all their synced records?`)) {
                                onDeleteUser(u.userId);
                              }
                            }}
                          >
                            <Trash2 size={15} color="var(--danger)" />
                          </button>
                        </div>
                      </td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
        )}
      </div>

      {resetModalUser && (
        <div className="modal-backdrop" onClick={() => setResetModalUser(null)}>
          <div className="modal" onClick={(e) => e.stopPropagation()}>
            <div className="card-header">
              <h3 className="card-title">Reset User Credentials</h3>
              <button type="button" className="icon-btn" onClick={() => setResetModalUser(null)}>
                <X size={18} />
              </button>
            </div>
            <p style={{ fontSize: 13, color: 'var(--text-muted)', marginTop: 0 }}>
              Updating credentials for <strong>{resetModalUser.email}</strong>
            </p>
            {modalError && <div className="banner-error" style={{ marginBottom: 12 }}>{modalError}</div>}
            <form onSubmit={handleResetSubmit} style={{ display: 'flex', flexDirection: 'column', gap: 14 }}>
              <div className="field">
                <label>Email</label>
                <input
                  className="input"
                  type="email"
                  required
                  value={newEmail}
                  onChange={(e) => setNewEmail(e.target.value)}
                />
              </div>
              <div className="field">
                <label>New Password (min 6 chars)</label>
                <input
                  className="input"
                  type="password"
                  required
                  minLength={6}
                  value={newPassword}
                  onChange={(e) => setNewPassword(e.target.value)}
                />
              </div>
              <div style={{ display: 'flex', justifyContent: 'flex-end', gap: 10 }}>
                <button type="button" className="btn" onClick={() => setResetModalUser(null)}>
                  Cancel
                </button>
                <button type="submit" className="btn btn-primary" disabled={savingReset}>
                  {savingReset ? 'Updating...' : 'Save New Credentials'}
                </button>
              </div>
            </form>
          </div>
        </div>
      )}
    </>
  );
}
