import { useState } from 'react';
import { X } from 'lucide-react';
import {
  inputToMinorUnits,
  minorUnitsToInput,
  nowTimeString,
  todayIsoDate,
} from '../utils/formatters.js';

export function IncomeModal({
  existingIncome,
  accounts,
  categories,
  currency,
  onClose,
  onSave,
}) {
  const incomeCategories = categories.filter((c) => c.type === 'income');
  const salaryAcc =
    accounts.find((a) => a.name.toLowerCase().includes('salary')) ||
    accounts.find((a) => !a.isCreditCard) ||
    accounts[0];

  const [amount, setAmount] = useState(
    existingIncome ? minorUnitsToInput(existingIncome.amount) : ''
  );
  const [accountId, setAccountId] = useState(
    existingIncome?.accountId ?? salaryAcc?.localId ?? 3
  );
  const [categoryId, setCategoryId] = useState(
    existingIncome?.categoryId ?? incomeCategories[0]?.localId ?? ''
  );
  const [sourceOrNote, setSourceOrNote] = useState(existingIncome?.sourceOrNote || '');
  const [date, setDate] = useState(existingIncome?.date || todayIsoDate());
  const [time, setTime] = useState(existingIncome?.time || nowTimeString());
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState('');

  async function handleSubmit(e) {
    e.preventDefault();
    const minor = inputToMinorUnits(amount);
    if (minor <= 0) {
      setError('Enter a valid positive amount.');
      return;
    }
    setSaving(true);
    try {
      await onSave({
        localId: existingIncome?.localId,
        amount: minor,
        accountId: Number(accountId),
        categoryId: categoryId ? Number(categoryId) : null,
        sourceOrNote: sourceOrNote.trim(),
        date,
        time,
      });
      onClose();
    } catch (err) {
      setError(err.message || 'Failed to save income.');
    } finally {
      setSaving(false);
    }
  }

  return (
    <div className="modal-backdrop" onClick={onClose}>
      <div className="modal" onClick={(e) => e.stopPropagation()}>
        <div className="card-header">
          <h3 className="card-title">{existingIncome ? 'Edit Income' : 'Add Income'}</h3>
          <button type="button" className="icon-btn" onClick={onClose} aria-label="Close">
            <X size={18} />
          </button>
        </div>

        {error && <div className="banner-error" style={{ marginBottom: 12 }}>{error}</div>}

        <form onSubmit={handleSubmit} style={{ display: 'flex', flexDirection: 'column', gap: 14 }}>
          <div className="form-grid">
            <div className="field">
              <label>Amount ({currency})</label>
              <input
                className="input"
                type="number"
                step="0.01"
                required
                value={amount}
                onChange={(e) => setAmount(e.target.value)}
              />
            </div>
            <div className="field">
              <label>Deposit Account</label>
              <select
                className="select"
                value={accountId}
                onChange={(e) => setAccountId(Number(e.target.value))}
              >
                {accounts.map((a) => (
                  <option key={a.localId} value={a.localId}>
                    {a.name}
                  </option>
                ))}
              </select>
            </div>
          </div>
          <div className="form-grid">
            <div className="field">
              <label>Income Category</label>
              <select
                className="select"
                value={categoryId}
                onChange={(e) => setCategoryId(e.target.value)}
              >
                <option value="">Uncategorized</option>
                {incomeCategories.map((c) => (
                  <option key={c.localId} value={c.localId}>
                    {c.name}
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
          </div>
          <div className="field">
            <label>Source / Note</label>
            <input
              className="input"
              type="text"
              placeholder="e.g. Monthly Salary, Freelance, Reimbursement"
              value={sourceOrNote}
              onChange={(e) => setSourceOrNote(e.target.value)}
            />
          </div>
          <div style={{ display: 'flex', justifyContent: 'flex-end', gap: 10 }}>
            <button type="button" className="btn" onClick={onClose}>
              Cancel
            </button>
            <button type="submit" className="btn btn-primary" disabled={saving}>
              {saving ? 'Saving...' : 'Save Income'}
            </button>
          </div>
        </form>
      </div>
    </div>
  );
}
