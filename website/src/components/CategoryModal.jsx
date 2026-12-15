import { useState } from 'react';
import { X } from 'lucide-react';
import {
  hexToIntColor,
  inputToMinorUnits,
  intColorToHex,
  minorUnitsToInput,
} from '../utils/formatters.js';

export function CategoryModal({ existingCategory, currency, onClose, onSave }) {
  const [name, setName] = useState(existingCategory?.name || '');
  const [type, setType] = useState(existingCategory?.type || 'expense');
  const [monthlyBudget, setMonthlyBudget] = useState(
    existingCategory?.monthlyBudget != null
      ? minorUnitsToInput(existingCategory.monthlyBudget)
      : ''
  );
  const [colorHex, setColorHex] = useState(
    existingCategory ? intColorToHex(existingCategory.colorValue) : '#10b981'
  );
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState('');

  async function handleSubmit(e) {
    e.preventDefault();
    if (!name.trim()) {
      setError('Category name is required.');
      return;
    }
    setSaving(true);
    try {
      await onSave({
        localId: existingCategory?.localId,
        name: name.trim(),
        type,
        monthlyBudget:
          type === 'expense' && monthlyBudget.trim() !== ''
            ? inputToMinorUnits(monthlyBudget)
            : null,
        colorValue: hexToIntColor(colorHex),
      });
      onClose();
    } catch (err) {
      setError(err.message || 'Failed to save category.');
    } finally {
      setSaving(false);
    }
  }

  return (
    <div className="modal-backdrop" onClick={onClose}>
      <div className="modal" onClick={(e) => e.stopPropagation()}>
        <div className="card-header">
          <h3 className="card-title">{existingCategory ? 'Edit Category' : 'Add Category'}</h3>
          <button type="button" className="icon-btn" onClick={onClose} aria-label="Close">
            <X size={18} />
          </button>
        </div>

        {error && <div className="banner-error" style={{ marginBottom: 12 }}>{error}</div>}

        <form onSubmit={handleSubmit} style={{ display: 'flex', flexDirection: 'column', gap: 14 }}>
          <div className="form-grid">
            <div className="field">
              <label>Category Name</label>
              <input
                className="input"
                type="text"
                required
                placeholder="e.g. Dining Out"
                value={name}
                onChange={(e) => setName(e.target.value)}
              />
            </div>
            <div className="field">
              <label>Category Type</label>
              <select
                className="select"
                value={type}
                disabled={Boolean(existingCategory)}
                onChange={(e) => setType(e.target.value)}
              >
                <option value="expense">Expense</option>
                <option value="income">Income</option>
              </select>
            </div>
          </div>

          <div className="form-grid">
            {type === 'expense' && (
              <div className="field">
                <label>Monthly Budget ({currency}, optional)</label>
                <input
                  className="input"
                  type="number"
                  step="0.01"
                  min="0"
                  placeholder="Leave empty for no cap"
                  value={monthlyBudget}
                  onChange={(e) => setMonthlyBudget(e.target.value)}
                />
              </div>
            )}
            <div className="field">
              <label>Color</label>
              <input
                className="input"
                type="color"
                style={{ height: 42, padding: 4 }}
                value={colorHex}
                onChange={(e) => setColorHex(e.target.value)}
              />
            </div>
          </div>

          <div style={{ display: 'flex', justifyContent: 'flex-end', gap: 10 }}>
            <button type="button" className="btn" onClick={onClose}>
              Cancel
            </button>
            <button type="submit" className="btn btn-primary" disabled={saving}>
              {saving ? 'Saving...' : 'Save Category'}
            </button>
          </div>
        </form>
      </div>
    </div>
  );
}
