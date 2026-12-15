import { Edit2, Plus, Trash2 } from 'lucide-react';
import { CategoryBreakdownChart, MonthlyTrendChart } from '../components/Charts.jsx';
import { formatMinorUnits, intColorToHex } from '../utils/formatters.js';

export function OverviewPage({
  dashboard,
  currency,
  onAddExpense,
  onEditExpense,
  onDeleteExpense,
  onNavigateTab,
}) {
  const summary = dashboard?.summary || {};
  const accounts = dashboard?.accounts || [];
  const categories = dashboard?.categories || [];
  const settings = dashboard?.settings || {};
  const isSpendingsMode = settings.account_display_mode === 'spendings';

  const catMap = new Map(categories.map((c) => [c.localId, c]));
  const accMap = new Map(accounts.map((a) => [a.localId, a]));

  const overallBudget = settings.overall_monthly_budget
    ? Number(settings.overall_monthly_budget)
    : 0;
  const budgetPct = overallBudget > 0
    ? Math.min(100, Math.round(((summary.totalSpent || 0) / overallBudget) * 100))
    : 0;

  return (
    <>
      <div className="grid-kpi">
        <div className="card">
          <div className="kpi-label">Month Spending</div>
          <div className="kpi-value" style={{ color: 'var(--primary)' }}>
            {formatMinorUnits(summary.totalSpent || 0, currency)}
          </div>
          <div className="kpi-sub">
            {summary.transactionCount || 0} expenses • Today:{' '}
            {formatMinorUnits(summary.todayTotal || 0, currency)}
          </div>
          {overallBudget > 0 && (
            <div style={{ marginTop: 10 }}>
              <div style={{ display: 'flex', justifyContent: 'space-between', fontSize: 11.5, marginBottom: 4 }}>
                <span>Budget: {formatMinorUnits(overallBudget, currency)}</span>
                <span style={{ fontWeight: 700, color: budgetPct >= 100 ? 'var(--danger)' : 'var(--emerald)' }}>
                  {budgetPct}%
                </span>
              </div>
              <div className="progress-track">
                <div
                  className="progress-fill"
                  style={{
                    width: `${budgetPct}%`,
                    background: budgetPct >= 100 ? 'var(--danger)' : 'var(--emerald)',
                  }}
                />
              </div>
            </div>
          )}
        </div>

        <div className="card">
          <div className="kpi-label">Month Income</div>
          <div className="kpi-value" style={{ color: 'var(--emerald)' }}>
            {formatMinorUnits(summary.totalIncome || 0, currency)}
          </div>
          <div className="kpi-sub">
            Net Cash Flow:{' '}
            <strong style={{ color: (summary.netCashFlow || 0) >= 0 ? 'var(--emerald)' : 'var(--danger)' }}>
              {formatMinorUnits(summary.netCashFlow || 0, currency)}
            </strong>
          </div>
        </div>

        <div className="card">
          <div className="kpi-label">Total Net Balance</div>
          <div className="kpi-value">{formatMinorUnits(summary.totalNetWorth || 0, currency)}</div>
          <div className="kpi-sub">Across {accounts.length} synced accounts</div>
        </div>

        <div className="card">
          <div className="kpi-label">Daily Avg & Peak</div>
          <div className="kpi-value">{formatMinorUnits(summary.dailyAverage || 0, currency)}</div>
          <div className="kpi-sub">
            Highest expense: {formatMinorUnits(summary.highestExpense || 0, currency)}
          </div>
        </div>
      </div>

      {!isSpendingsMode && accounts.length > 0 && (
        <div className="card">
          <div className="card-header">
            <h3 className="card-title">Accounts Snapshot</h3>
            <button type="button" className="btn btn-sm" onClick={() => onNavigateTab('accounts')}>
              Manage Accounts
            </button>
          </div>
          <div className="grid-accounts">
            {accounts.map((acc) => {
              const hex = intColorToHex(acc.colorValue);
              return (
                <div
                  key={acc.localId}
                  style={{
                    background: 'var(--bg-elevated)',
                    border: '1px solid var(--border)',
                    borderRadius: 14,
                    padding: 14,
                  }}
                >
                  <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 8 }}>
                    <div style={{ display: 'flex', alignItems: 'center', gap: 8 }}>
                      <span style={{ width: 10, height: 10, borderRadius: '50%', background: hex }} />
                      <span style={{ fontWeight: 700, fontSize: 14 }}>{acc.name}</span>
                    </div>
                    <span className={`pill ${acc.isCreditCard ? 'pill-amber' : 'pill-primary'}`} style={{ fontSize: 11 }}>
                      {acc.isCreditCard ? 'Credit Due' : acc.balanceMode === 'monthly' ? 'Monthly' : 'Overall'}
                    </span>
                  </div>
                  <div style={{ fontSize: 20, fontWeight: 800, marginTop: 10 }}>
                    {formatMinorUnits(acc.activeBalance || 0, currency)}
                  </div>
                  <div style={{ fontSize: 12, color: 'var(--text-muted)', marginTop: 4 }}>
                    Spent: {formatMinorUnits(acc.totalSpent || 0, currency)} • {acc.stats?.totalCount || 0} txns
                  </div>
                </div>
              );
            })}
          </div>
        </div>
      )}

      <div className="grid-2">
        <div className="card">
          <div className="card-header">
            <h3 className="card-title">Category Breakdown</h3>
            <button type="button" className="btn btn-sm" onClick={() => onNavigateTab('categories')}>
              Budgets
            </button>
          </div>
          <CategoryBreakdownChart
            items={dashboard?.categoryBreakdown || []}
            currency={currency}
          />
        </div>

        <div className="card">
          <div className="card-header">
            <h3 className="card-title">6-Month Income vs Spending</h3>
          </div>
          <MonthlyTrendChart months={dashboard?.monthlyTrend || []} currency={currency} />
        </div>
      </div>

      <div className="card">
        <div className="card-header">
          <h3 className="card-title">Recent Expenses</h3>
          <div style={{ display: 'flex', gap: 8 }}>
            <button type="button" className="btn btn-sm" onClick={() => onNavigateTab('expenses')}>
              View All
            </button>
            <button type="button" className="btn btn-sm btn-primary" onClick={onAddExpense}>
              <Plus size={14} /> Add Expense
            </button>
          </div>
        </div>

        {(dashboard?.recentExpenses || []).length === 0 ? (
          <p style={{ color: 'var(--text-muted)', fontSize: 13.5 }}>
            No expenses recorded in MongoDB yet. Add an entry on mobile or click Add Expense.
          </p>
        ) : (
          <div className="table-wrap">
            <table>
              <thead>
                <tr>
                  <th>Date</th>
                  <th>Category</th>
                  <th>Account</th>
                  <th>Note</th>
                  <th>Amount</th>
                  <th>Actions</th>
                </tr>
              </thead>
              <tbody>
                {dashboard.recentExpenses.map((exp) => {
                  const cat = catMap.get(exp.categoryId);
                  const acc = accMap.get(exp.accountId);
                  return (
                    <tr key={exp.localId}>
                      <td>{exp.date} {exp.time}</td>
                      <td>
                        <span className="pill" style={{ borderColor: intColorToHex(cat?.colorValue) }}>
                          {cat?.name || `Category #${exp.categoryId}`}
                        </span>
                      </td>
                      <td>{acc?.name || `Account #${exp.accountId}`}</td>
                      <td>{exp.note || '—'}</td>
                      <td style={{ fontWeight: 700 }}>{formatMinorUnits(exp.amount, currency)}</td>
                      <td>
                        <div style={{ display: 'flex', gap: 6 }}>
                          <button
                            type="button"
                            className="icon-btn"
                            title="Edit"
                            onClick={() => onEditExpense(exp)}
                          >
                            <Edit2 size={15} />
                          </button>
                          <button
                            type="button"
                            className="icon-btn"
                            title="Delete"
                            onClick={() => onDeleteExpense(exp.localId)}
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
    </>
  );
}
