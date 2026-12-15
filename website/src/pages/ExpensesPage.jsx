import { useState } from 'react';
import { Download, Edit2, Plus, Search, Trash2 } from 'lucide-react';
import { exportExpensesCsv, formatMinorUnits, intColorToHex } from '../utils/formatters.js';

export function ExpensesPage({
  expenses,
  categories,
  accounts,
  currency,
  onAddExpense,
  onEditExpense,
  onDeleteExpense,
}) {
  const [search, setSearch] = useState('');
  const [selectedCategory, setSelectedCategory] = useState('');
  const [selectedAccount, setSelectedAccount] = useState('');
  const [sortAsc, setSortAsc] = useState(false);

  const catMap = new Map(categories.map((c) => [c.localId, c]));
  const accMap = new Map(accounts.map((a) => [a.localId, a]));

  const filtered = expenses
    .filter((e) => {
      if (selectedCategory && String(e.categoryId) !== selectedCategory) return false;
      if (selectedAccount && String(e.accountId) !== selectedAccount) return false;
      if (search.trim()) {
        const q = search.trim().toLowerCase();
        const catName = (catMap.get(e.categoryId)?.name || '').toLowerCase();
        const note = (e.note || '').toLowerCase();
        if (!note.includes(q) && !catName.includes(q)) return false;
      }
      return true;
    })
    .sort((a, b) => {
      const cmp = `${a.date} ${a.time}`.localeCompare(`${b.date} ${b.time}`);
      return sortAsc ? cmp : -cmp;
    });

  const filteredTotal = filtered.reduce((sum, e) => sum + e.amount, 0);

  return (
    <>
      <div className="card">
        <div className="card-header">
          <div>
            <h2 className="card-title">All Expenses ({filtered.length})</h2>
            <div style={{ fontSize: 13, color: 'var(--text-muted)', marginTop: 4 }}>
              Filtered total: <strong>{formatMinorUnits(filteredTotal, currency)}</strong>
            </div>
          </div>
          <div style={{ display: 'flex', gap: 10, flexWrap: 'wrap' }}>
            <button
              type="button"
              className="btn"
              onClick={() => exportExpensesCsv(filtered, catMap, accMap)}
              disabled={filtered.length === 0}
            >
              <Download size={15} /> Export CSV
            </button>
            <button type="button" className="btn btn-primary" onClick={onAddExpense}>
              <Plus size={15} /> Add Expense
            </button>
          </div>
        </div>

        <div className="form-grid" style={{ marginBottom: 16 }}>
          <div className="field">
            <label>Search</label>
            <div style={{ position: 'relative' }}>
              <Search
                size={15}
                style={{ position: 'absolute', left: 10, top: 13, color: 'var(--text-muted)' }}
              />
              <input
                className="input"
                style={{ paddingLeft: 32 }}
                placeholder="Search notes or category..."
                value={search}
                onChange={(e) => setSearch(e.target.value)}
              />
            </div>
          </div>
          <div className="field">
            <label>Category</label>
            <select
              className="select"
              value={selectedCategory}
              onChange={(e) => setSelectedCategory(e.target.value)}
            >
              <option value="">All Categories</option>
              {categories
                .filter((c) => c.type !== 'income')
                .map((c) => (
                  <option key={c.localId} value={c.localId}>
                    {c.name}
                  </option>
                ))}
            </select>
          </div>
          <div className="field">
            <label>Account</label>
            <select
              className="select"
              value={selectedAccount}
              onChange={(e) => setSelectedAccount(e.target.value)}
            >
              <option value="">All Accounts</option>
              {accounts.map((a) => (
                <option key={a.localId} value={a.localId}>
                  {a.name}
                </option>
              ))}
            </select>
          </div>
          <div className="field">
            <label>Sort Order</label>
            <button
              type="button"
              className="btn"
              style={{ width: '100%', justifyContent: 'space-between' }}
              onClick={() => setSortAsc((prev) => !prev)}
            >
              <span>{sortAsc ? 'Oldest First' : 'Newest First'}</span>
            </button>
          </div>
        </div>

        {filtered.length === 0 ? (
          <p style={{ color: 'var(--text-muted)', fontSize: 13.5 }}>
            No matching expenses found.
          </p>
        ) : (
          <div className="table-wrap">
            <table>
              <thead>
                <tr>
                  <th>Date & Time</th>
                  <th>Category</th>
                  <th>Account</th>
                  <th>Description</th>
                  <th>Amount</th>
                  <th>Actions</th>
                </tr>
              </thead>
              <tbody>
                {filtered.map((exp) => {
                  const cat = catMap.get(exp.categoryId);
                  const acc = accMap.get(exp.accountId);
                  return (
                    <tr key={exp.localId}>
                      <td>{exp.date} • {exp.time}</td>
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
                            title="Edit expense"
                            onClick={() => onEditExpense(exp)}
                          >
                            <Edit2 size={15} />
                          </button>
                          <button
                            type="button"
                            className="icon-btn"
                            title="Delete expense"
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
