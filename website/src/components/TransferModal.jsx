import { useState } from 'react';
import { X } from 'lucide-react';
import { inputToMinorUnits, nowTimeString, todayIsoDate } from '../utils/formatters.js';

export function TransferModal({ accounts, currency, onClose, onSave }) {
  const [fromAccountId, setFromAccountId] = useState(accounts[0]?.localId ?? 3);
  const [toAccountId, setToAccountId] = useState(
    accounts[1]?.localId ?? accounts[0]?.localId ?? 2
  );
  const [amount, setAmount] = useState('');
  const [note, setNote] = useState('');
  const [date, setDate] = useState(todayIsoDate());
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState('');

  async function handleSubmit(e) {
    e.preventDefault();
    const minor = inputToMinorUnits(amount);
    if (minor <= 0) {
      setError('Enter a valid positive amount.');
      return;
    }
    if (Number(fromAccountId) === Number(toAccountId)) {
      setError('From and To accounts must be different.');
      return;
    }
    setSaving(true);
    try {
      await onSave({
        amount: minor,
        fromAccountId: Number(fromAccountId),
        toAccountId: Number(toAccountId),
        note: note.trim(),
        date,
        time: nowTimeString(),
      });
      onClose();
    } catch (err) {
      setError(err.message || 'Transfer failed.');
    } finally {
      setSaving(false);
    }
  }

  return (
    <div className="modal-backdrop" onClick={onClose}>
      <div className="modal" onClick={(e) => e.stopPropagation()}>
        <div className="card-header">
          <h3 className="card-title">Transfer Money Between Accounts</h3>
          <button type="button" className="icon-btn" onClick={onClose} aria-label="Close">
            <X size={18} />
          </button>
        </div>

        {error && <div className="banner-error" style={{ marginBottom: 12 }}>{error}</div>}

        <form onSubmit={handleSubmit} style={{ display: 'flex', flexDirection: 'column', gap: 14 }}>
          <div className="field">
            <label>From Account</label>
            <select
              className="select"
              value={fromAccountId}
              onChange={(e) => setFromAccountId(Number(e.target.value))}
            >
              {accounts.map((a) => (
                <option key={a.localId} value={a.localId}>
                  {a.name}
                </option>
              ))}
            </select>
          </div>
          <div className="field">
            <label>To Account</label>
            <select
              className="select"
              value={toAccountId}
              onChange={(e) => setToAccountId(Number(e.target.value))}
            >
              {accounts.map((a) => (
                <option key={a.localId} value={a.localId}>
                  {a.name}
                </option>
              ))}
            </select>
          </div>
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
            <label>Note (Optional)</label>
            <input
              className="input"
              type="text"
              placeholder="e.g. Monthly wallet refill"
              value={note}
              onChange={(e) => setNote(e.target.value)}
            />
          </div>
          <div style={{ display: 'flex', justifyContent: 'flex-end', gap: 10 }}>
            <button type="button" className="btn" onClick={onClose}>
              Cancel
            </button>
            <button type="submit" className="btn btn-primary" disabled={saving}>
              {saving ? 'Saving...' : 'Complete Transfer'}
            </button>
          </div>
        </form>
      </div>
    </div>
  );
}
