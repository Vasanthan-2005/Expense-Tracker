import { useState } from 'react';
import { Plus, Trash2, X } from 'lucide-react';
import {
  formatMinorUnits,
  inputToMinorUnits,
  minorUnitsToInput,
  nowTimeString,
  todayIsoDate,
} from '../utils/formatters.js';

export function ExpenseModal({
  existingExpense,
  categories,
  accounts,
  currency,
  onClose,
  onSave,
}) {
  const expenseCategories = categories.filter((c) => c.type !== 'income');
  const defaultCatId =
    existingExpense?.categoryId ??
    expenseCategories[0]?.localId ??
    categories[0]?.localId ??
    1;
  const defaultAcc =
    accounts.find((a) => a.isDefault) || accounts[0] || { localId: 2 };
  const defaultAccId = existingExpense?.accountId ?? defaultAcc.localId;

  const isEditing = Boolean(existingExpense);
  const [mode, setMode] = useState('single'); // 'single' | 'multiple'
  const [date, setDate] = useState(existingExpense?.date || todayIsoDate());
  const [time, setTime] = useState(existingExpense?.time || nowTimeString());
  const [accountId, setAccountId] = useState(defaultAccId);

  // Single mode fields
  const [amount, setAmount] = useState(
    existingExpense ? minorUnitsToInput(existingExpense.amount) : ''
  );
  const [categoryId, setCategoryId] = useState(defaultCatId);
  const [note, setNote] = useState(existingExpense?.note || '');

  // Multiple mode fields
  const [totalValue, setTotalValue] = useState('');
  const [entries, setEntries] = useState([
    { amount: '', categoryId: defaultCatId, note: '' },
  ]);

  const [error, setError] = useState('');
  const [saving, setSaving] = useState(false);

  const enteredTotalPaise = entries.reduce(
    (sum, item) => sum + inputToMinorUnits(item.amount),
    0
  );
  const targetTotalPaise = totalValue.trim() ? inputToMinorUnits(totalValue) : 0;
  const remainingPaise = targetTotalPaise - enteredTotalPaise;

  async function handleSubmit(e) {
    e.preventDefault();
    setError('');

    if (isEditing || mode === 'single') {
      const minor = inputToMinorUnits(amount);
      if (minor <= 0) {
        setError('Please enter a valid positive amount.');
        return;
      }
      setSaving(true);
      try {
        await onSave({
          isEditing,
          localId: existingExpense?.localId,
          items: [
            {
              amount: minor,
              categoryId: Number(categoryId),
              accountId: Number(accountId),
              note: note.trim(),
              date,
              time,
            },
          ],
        });
        onClose();
      } catch (err) {
        setError(err.message || 'Failed to save expense.');
      } finally {
        setSaving(false);
      }
      return;
    }

    // Multiple Entry Mode
    const validItems = [];
    for (let i = 0; i < entries.length; i++) {
      const row = entries[i];
      const minor = inputToMinorUnits(row.amount);
      if (!row.amount.trim() && !row.note.trim()) continue;
      if (minor <= 0) {
        setError(`Entry #${i + 1} needs a valid positive amount.`);
        return;
      }
      validItems.push({
        amount: minor,
        categoryId: Number(row.categoryId),
        accountId: Number(accountId),
        note: row.note.trim(),
        date,
        time,
      });
    }

    if (validItems.length === 0) {
      setError('Add at least one valid expense entry.');
      return;
    }

    setSaving(true);
    try {
      await onSave({ isEditing: false, items: validItems });
      onClose();
    } catch (err) {
      setError(err.message || 'Failed to save entries.');
    } finally {
      setSaving(false);
    }
  }

  return (
    <div className="modal-backdrop" onClick={onClose}>
      <div className="modal" onClick={(e) => e.stopPropagation()}>
        <div className="card-header">
          <h3 className="card-title">{isEditing ? 'Edit Expense' : 'Add Expense'}</h3>
          <button type="button" className="icon-btn" onClick={onClose} aria-label="Close">
            <X size={18} />
          </button>
        </div>

        {!isEditing && (
          <div style={{ marginBottom: 16 }}>
            <div className="segmented">
              <button
                type="button"
                className={mode === 'single' ? 'active' : ''}
                onClick={() => setMode('single')}
              >
                Single Entry
              </button>
              <button
                type="button"
                className={mode === 'multiple' ? 'active' : ''}
                onClick={() => setMode('multiple')}
              >
                Multiple Entry
              </button>
            </div>
          </div>
        )}

        {error && (
          <div className="banner-error" style={{ marginBottom: 14 }}>
            <span>{error}</span>
          </div>
        )}

        <form onSubmit={handleSubmit} style={{ display: 'flex', flexDirection: 'column', gap: 14 }}>
          {isEditing || mode === 'single' ? (
            <>
              <div className="form-grid">
                <div className="field">
                  <label>Amount ({currency})</label>
                  <input
                    className="input"
                    type="number"
                    step="0.01"
                    min="0.01"
                    required
                    placeholder="0.00"
                    value={amount}
                    onChange={(e) => setAmount(e.target.value)}
                  />
                </div>
                <div className="field">
                  <label>Category</label>
                  <select
                    className="select"
                    value={categoryId}
                    onChange={(e) => setCategoryId(Number(e.target.value))}
                  >
                    {expenseCategories.map((c) => (
                      <option key={c.localId} value={c.localId}>
                        {c.name}
                      </option>
                    ))}
                  </select>
                </div>
              </div>
              <div className="field">
                <label>Description / Note</label>
                <input
                  className="input"
                  type="text"
                  placeholder="Optional expense note"
                  value={note}
                  onChange={(e) => setNote(e.target.value)}
                />
              </div>
            </>
          ) : (
            <>
              <div className="card" style={{ padding: 14, background: 'var(--bg-elevated)' }}>
                <div style={{ display: 'flex', justifyContent: 'space-between', flexWrap: 'wrap', gap: 8, marginBottom: 8 }}>
                  <span style={{ fontWeight: 700, fontSize: 13 }}>Total Value (Optional)</span>
                  <span className="pill" style={{ fontSize: 11.5 }}>
                    Entered: {formatMinorUnits(enteredTotalPaise, currency)}
                  </span>
                </div>
                <input
                  className="input"
                  type="number"
                  step="0.01"
                  min="0"
                  placeholder="Optional total value to split across entries"
                  value={totalValue}
                  onChange={(e) => setTotalValue(e.target.value)}
                />
                {targetTotalPaise > 0 && (
                  <div style={{ marginTop: 8, fontSize: 12.5, fontWeight: 600 }}>
                    {remainingPaise === 0 ? (
                      <span style={{ color: 'var(--emerald)' }}>Matched Total</span>
                    ) : remainingPaise > 0 ? (
                      <span style={{ color: 'var(--amber)' }}>
                        Remaining: {formatMinorUnits(remainingPaise, currency)}
                      </span>
                    ) : (
                      <span style={{ color: 'var(--danger)' }}>
                        Over by: {formatMinorUnits(-remainingPaise, currency)}
                      </span>
                    )}
                  </div>
                )}
              </div>

              <div style={{ display: 'flex', flexDirection: 'column', gap: 10 }}>
                {entries.map((entry, idx) => (
                  <div
                    key={idx}
                    className="card"
                    style={{ padding: 14, background: 'var(--bg-elevated)' }}
                  >
                    <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', marginBottom: 10, gap: 8 }}>
                      <span className="pill pill-primary">Entry #{idx + 1}</span>
                      <div style={{ display: 'flex', alignItems: 'center', gap: 6 }}>
                        {remainingPaise > 0 && !entry.amount && (
                          <button
                            type="button"
                            className="btn btn-sm btn-emerald"
                            onClick={() => {
                              const next = [...entries];
                              next[idx] = { ...next[idx], amount: (remainingPaise / 100).toFixed(2) };
                              setEntries(next);
                            }}
                          >
                            Use {formatMinorUnits(remainingPaise, currency)}
                          </button>
                        )}
                        {entries.length > 1 && (
                          <button
                            type="button"
                            className="icon-btn"
                            onClick={() => setEntries(entries.filter((_, i) => i !== idx))}
                            aria-label="Remove entry"
                          >
                            <Trash2 size={15} color="var(--danger)" />
                          </button>
                        )}
                      </div>
                    </div>
                    <div className="form-grid">
                      <div className="field">
                        <label>Amount ({currency})</label>
                        <input
                          className="input"
                          type="number"
                          step="0.01"
                          placeholder="0.00"
                          value={entry.amount}
                          onChange={(e) => {
                            const next = [...entries];
                            next[idx] = { ...next[idx], amount: e.target.value };
                            setEntries(next);
                          }}
                        />
                      </div>
                      <div className="field">
                        <label>Category</label>
                        <select
                          className="select"
                          value={entry.categoryId}
                          onChange={(e) => {
                            const next = [...entries];
                            next[idx] = { ...next[idx], categoryId: Number(e.target.value) };
                            setEntries(next);
                          }}
                        >
                          {expenseCategories.map((c) => (
                            <option key={c.localId} value={c.localId}>
                              {c.name}
                            </option>
                          ))}
                        </select>
                      </div>
                    </div>
                    <div className="field" style={{ marginTop: 8 }}>
                      <label>Description</label>
                      <input
                        className="input"
                        type="text"
                        placeholder="Entry note"
                        value={entry.note}
                        onChange={(e) => {
                          const next = [...entries];
                          next[idx] = { ...next[idx], note: e.target.value };
                          setEntries(next);
                        }}
                      />
                    </div>
                  </div>
                ))}
                <button
                  type="button"
                  className="btn"
                  onClick={() =>
                    setEntries([...entries, { amount: '', categoryId: defaultCatId, note: '' }])
                  }
                >
                  <Plus size={16} /> Add Another Entry
                </button>
              </div>
            </>
          )}

          <div className="form-grid">
            <div className="field">
              <label>Paid From Account</label>
              <select
                className="select"
                value={accountId}
                onChange={(e) => setAccountId(Number(e.target.value))}
              >
                {accounts.map((acc) => (
                  <option key={acc.localId} value={acc.localId}>
                    {acc.name}
                  </option>
                ))}
              </select>
            </div>
            <div className="field">
              <label>Date</label>
              <input
                className="input"
                type="date"
                required
                value={date}
                onChange={(e) => setDate(e.target.value)}
              />
            </div>
            <div className="field">
              <label>Time</label>
              <input
                className="input"
                type="time"
                value={time}
                onChange={(e) => setTime(e.target.value)}
              />
            </div>
          </div>

          <div style={{ display: 'flex', justifyContent: 'flex-end', gap: 10, marginTop: 8 }}>
            <button type="button" className="btn" onClick={onClose}>
              Cancel
            </button>
            <button type="submit" className="btn btn-primary" disabled={saving}>
              {saving
                ? 'Saving...'
                : isEditing
                ? 'Save Changes'
                : mode === 'multiple'
                ? 'Save Separate Expenses'
                : 'Save Expense'}
            </button>
          </div>
        </form>
      </div>
    </div>
  );
}
