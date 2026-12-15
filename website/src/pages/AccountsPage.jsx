import { ArrowLeftRight, CreditCard, Edit2, Plus, Star, Trash2, TrendingUp } from 'lucide-react';
import { formatMinorUnits, intColorToHex, nowTimeString, todayIsoDate } from '../utils/formatters.js';

export function AccountsPage({
  accounts,
  incomes,
  transfers,
  categories,
  currency,
  onAddAccount,
  onEditAccount,
  onDeleteAccount,
  onSetDefaultAccount,
  onToggleBalanceMode,
  onAddIncome,
  onEditIncome,
  onDeleteIncome,
  onAddTransfer,
  onDeleteTransfer,
  onSettleCreditCard,
}) {
  const accMap = new Map(accounts.map((a) => [a.localId, a]));
  const catMap = new Map(categories.map((c) => [c.localId, c]));

  return (
    <>
      <div className="card">
        <div className="card-header">
          <h2 className="card-title">Accounts & Balances ({accounts.length})</h2>
          <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
            <button type="button" className="btn btn-emerald" onClick={onAddIncome}>
              <TrendingUp size={15} /> Add Income
            </button>
            <button type="button" className="btn" onClick={onAddTransfer}>
              <ArrowLeftRight size={15} /> Transfer
            </button>
            <button type="button" className="btn btn-primary" onClick={onAddAccount}>
              <Plus size={15} /> Add Account
            </button>
          </div>
        </div>

        <div className="grid-accounts">
          {accounts.map((acc) => {
            const hex = intColorToHex(acc.colorValue);
            const isCreditDue = acc.isCreditCard && (acc.activeBalance || 0) > 0;
            return (
              <div
                key={acc.localId}
                className="card"
                style={{ padding: 16, background: 'var(--bg-elevated)' }}
              >
                <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'flex-start', gap: 10 }}>
                  <div style={{ display: 'flex', alignItems: 'center', gap: 8 }}>
                    <span style={{ width: 12, height: 12, borderRadius: '50%', background: hex }} />
                    <div>
                      <div style={{ fontWeight: 700, fontSize: 15 }}>{acc.name}</div>
                      <div style={{ fontSize: 12, color: 'var(--text-muted)' }}>
                        {acc.isDefault ? 'Default account' : acc.isCreditCard ? 'Credit Card' : 'Asset account'}
                      </div>
                    </div>
                  </div>
                  <div style={{ display: 'flex', gap: 4 }}>
                    {!acc.isDefault && (
                      <button
                        type="button"
                        className="icon-btn"
                        title="Set as Default"
                        onClick={() => onSetDefaultAccount(acc.localId)}
                      >
                        <Star size={14} />
                      </button>
                    )}
                    <button
                      type="button"
                      className="icon-btn"
                      title="Edit Account"
                      onClick={() => onEditAccount(acc)}
                    >
                      <Edit2 size={14} />
                    </button>
                    {accounts.length > 1 && (
                      <button
                        type="button"
                        className="icon-btn"
                        title="Delete Account"
                        onClick={() => onDeleteAccount(acc.localId)}
                      >
                        <Trash2 size={14} color="var(--danger)" />
                      </button>
                    )}
                  </div>
                </div>

                <div style={{ marginTop: 12 }}>
                  <div style={{ fontSize: 11.5, color: 'var(--text-muted)' }}>
                    {acc.isCreditCard
                      ? 'Outstanding Credit'
                      : acc.balanceMode === 'monthly'
                      ? 'Monthly Balance'
                      : 'Live Overall Balance'}
                  </div>
                  <div
                    style={{
                      fontSize: 22,
                      fontWeight: 800,
                      color: acc.isCreditCard
                        ? isCreditDue
                          ? 'var(--amber)'
                          : 'var(--emerald)'
                        : (acc.activeBalance || 0) < 0
                        ? 'var(--danger)'
                        : 'var(--text)',
                    }}
                  >
                    {formatMinorUnits(acc.activeBalance || 0, currency)}
                  </div>
                  <div style={{ fontSize: 12, color: 'var(--text-muted)', marginTop: 4 }}>
                    Total Spent: {formatMinorUnits(acc.totalSpent || 0, currency)}
                  </div>
                </div>

                <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', marginTop: 12, gap: 8, flexWrap: 'wrap' }}>
                  <button
                    type="button"
                    className="btn btn-sm"
                    onClick={() =>
                      onToggleBalanceMode(
                        acc.localId,
                        acc.balanceMode === 'monthly' ? 'overall' : 'monthly'
                      )
                    }
                  >
                    Mode: {acc.balanceMode === 'monthly' ? 'Monthly' : 'Overall'}
                  </button>

                  {isCreditDue && (
                    <button
                      type="button"
                      className="btn btn-sm btn-emerald"
                      onClick={() =>
                        onSettleCreditCard(acc, {
                          amount: acc.activeBalance,
                          date: todayIsoDate(),
                          time: nowTimeString(),
                        })
                      }
                    >
                      <CreditCard size={13} /> Settle Bill
                    </button>
                  )}
                </div>
              </div>
            );
          })}
        </div>
      </div>

      <div className="grid-2">
        <div className="card">
          <div className="card-header">
            <h3 className="card-title">Incomes ({incomes.length})</h3>
            <button type="button" className="btn btn-sm btn-emerald" onClick={onAddIncome}>
              <Plus size={14} /> Add Income
            </button>
          </div>
          {incomes.length === 0 ? (
            <p style={{ color: 'var(--text-muted)', fontSize: 13 }}>No income entries yet.</p>
          ) : (
            <div className="table-wrap">
              <table>
                <thead>
                  <tr>
                    <th>Date</th>
                    <th>Account</th>
                    <th>Source / Category</th>
                    <th>Amount</th>
                    <th>Actions</th>
                  </tr>
                </thead>
                <tbody>
                  {incomes.slice(0, 15).map((inc) => (
                    <tr key={inc.localId}>
                      <td>{inc.date}</td>
                      <td>{accMap.get(inc.accountId)?.name || `#${inc.accountId}`}</td>
                      <td>
                        {inc.sourceOrNote || catMap.get(inc.categoryId)?.name || 'Income'}
                      </td>
                      <td style={{ fontWeight: 700, color: 'var(--emerald)' }}>
                        +{formatMinorUnits(inc.amount, currency)}
                      </td>
                      <td>
                        <div style={{ display: 'flex', gap: 4 }}>
                          <button type="button" className="icon-btn" onClick={() => onEditIncome(inc)}>
                            <Edit2 size={14} />
                          </button>
                          <button type="button" className="icon-btn" onClick={() => onDeleteIncome(inc.localId)}>
                            <Trash2 size={14} color="var(--danger)" />
                          </button>
                        </div>
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </div>

        <div className="card">
          <div className="card-header">
            <h3 className="card-title">Account Transfers ({transfers.length})</h3>
            <button type="button" className="btn btn-sm" onClick={onAddTransfer}>
              <Plus size={14} /> New Transfer
            </button>
          </div>
          {transfers.length === 0 ? (
            <p style={{ color: 'var(--text-muted)', fontSize: 13 }}>No transfers recorded yet.</p>
          ) : (
            <div className="table-wrap">
              <table>
                <thead>
                  <tr>
                    <th>Date</th>
                    <th>From → To</th>
                    <th>Amount</th>
                    <th>Action</th>
                  </tr>
                </thead>
                <tbody>
                  {transfers.slice(0, 15).map((tr) => (
                    <tr key={tr.localId}>
                      <td>{tr.date}</td>
                      <td>
                        <div>
                          {accMap.get(tr.fromAccountId)?.name || `#${tr.fromAccountId}`} →{' '}
                          {accMap.get(tr.toAccountId)?.name || `#${tr.toAccountId}`}
                        </div>
                        {tr.note && (
                          <div style={{ fontSize: 11.5, color: 'var(--text-muted)' }}>{tr.note}</div>
                        )}
                      </td>
                      <td style={{ fontWeight: 700 }}>{formatMinorUnits(tr.amount, currency)}</td>
                      <td>
                        <button
                          type="button"
                          className="icon-btn"
                          onClick={() => onDeleteTransfer(tr.localId)}
                        >
                          <Trash2 size={14} color="var(--danger)" />
                        </button>
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </div>
      </div>
    </>
  );
}
