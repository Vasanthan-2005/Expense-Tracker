import { useState } from 'react';
import { X } from 'lucide-react';
import {
  hexToIntColor,
  inputToMinorUnits,
  intColorToHex,
  minorUnitsToInput,
} from '../utils/formatters.js';

export function AccountModal({ existingAccount, currency, onClose, onSave }) {
  const [name, setName] = useState(existingAccount?.name || '');
  const [openingBalance, setOpeningBalance] = useState(
    existingAccount ? minorUnitsToInput(existingAccount.openingBalance) : '0'
  );
  const [balanceMode, setBalanceMode] = useState(
    existingAccount?.balanceMode || 'overall'
  );
  const [colorHex, setColorHex] = useState(
    existingAccount ? intColorToHex(existingAccount.colorValue) : '#6366f1'
  );
  const [isCreditCard, setIsCreditCard] = useState(
    Boolean(existingAccount?.isCreditCard)
  );
  const [isDefault, setIsDefault] = useState(Boolean(existingAccount?.isDefault));
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState('');

  async function handleSubmit(e) {
    e.preventDefault();
    if (!name.trim()) {
      setError('Account name is required.');
      return;
    }
    setSaving(true);
    try {
      await onSave({
        localId: existingAccount?.localId,
        name: name.trim(),
        openingBalance: inputToMinorUnits(openingBalance || 0),
        balanceMode,
        colorValue: hexToIntColor(colorHex),
        isCreditCard,
        isDefault,
      });
      onClose();
    } catch (err) {
      setError(err.message || 'Failed to save account.');
    } finally {
      setSaving(false);
    }
  }

  return (
    <div className="modal-backdrop" onClick={onClose}>
      <div className="modal" onClick={(e) => e.stopPropagation()}>
        <div className="card-header">
          <h3 className="card-title">{existingAccount ? 'Edit Account' : 'Add Account'}</h3>
          <button type="button" className="icon-btn" onClick={onClose} aria-label="Close">
            <X size={18} />
          </button>
        </div>

        {error && <div className="banner-error" style={{ marginBottom: 12 }}>{error}</div>}

        <form onSubmit={handleSubmit} style={{ display: 'flex', flexDirection: 'column', gap: 14 }}>
          <div className="form-grid">
            <div className="field">
              <label>Account Name</label>
              <input
                className="input"
                type="text"
                required
                placeholder="e.g. HDFC Savings"
                value={name}
                onChange={(e) => setName(e.target.value)}
              />
            </div>
            <div className="field">
              <label>Opening Balance ({currency})</label>
              <input
                className="input"
                type="number"
                step="0.01"
                value={openingBalance}
                onChange={(e) => setOpeningBalance(e.target.value)}
              />
            </div>
          </div>

          <div className="form-grid">
            <div className="field">
              <label>Balance Calculation Mode</label>
              <select
                className="select"
                value={balanceMode}
                onChange={(e) => setBalanceMode(e.target.value)}
              >
                <option value="overall">Overall Balance</option>
                <option value="monthly">Monthly Balance</option>
              </select>
            </div>
            <div className="field">
              <label>Accent Color</label>
              <input
                className="input"
                type="color"
                style={{ height: 42, padding: 4 }}
                value={colorHex}
                onChange={(e) => setColorHex(e.target.value)}
              />
            </div>
          </div>

          <label style={{ display: 'flex', alignItems: 'center', gap: 10, fontSize: 13.5, cursor: 'pointer' }}>
            <input
              type="checkbox"
              checked={isCreditCard}
              onChange={(e) => setIsCreditCard(e.target.checked)}
            />
            Credit Card account (expenses add to credit due)
          </label>

          <label style={{ display: 'flex', alignItems: 'center', gap: 10, fontSize: 13.5, cursor: 'pointer' }}>
            <input
              type="checkbox"
              checked={isDefault}
              onChange={(e) => setIsDefault(e.target.checked)}
            />
            Default expense account
          </label>

          <div style={{ display: 'flex', justifyContent: 'flex-end', gap: 10 }}>
            <button type="button" className="btn" onClick={onClose}>
              Cancel
            </button>
            <button type="submit" className="btn btn-primary" disabled={saving}>
              {saving ? 'Saving...' : 'Save Account'}
            </button>
          </div>
        </form>
      </div>
    </div>
  );
}
