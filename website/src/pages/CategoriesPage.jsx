import { Edit2, Plus, Trash2 } from 'lucide-react';
import { formatMinorUnits, intColorToHex } from '../utils/formatters.js';

export function CategoriesPage({
  categories,
  categoryBreakdown,
  currency,
  onAddCategory,
  onEditCategory,
  onDeleteCategory,
}) {
  const spentByCat = new Map((categoryBreakdown || []).map((c) => [c.categoryId, c.total]));
  const expenseCats = categories.filter((c) => c.type !== 'income');
  const incomeCats = categories.filter((c) => c.type === 'income');

  return (
    <>
      <div className="card">
        <div className="card-header">
          <h2 className="card-title">Expense Categories & Budgets ({expenseCats.length})</h2>
          <button type="button" className="btn btn-primary" onClick={onAddCategory}>
            <Plus size={15} /> Add Category
          </button>
        </div>

        <div className="grid-accounts">
          {expenseCats.map((cat) => {
            const hex = intColorToHex(cat.colorValue);
            const spent = spentByCat.get(cat.localId) || 0;
            const budget = cat.monthlyBudget || 0;
            const pct = budget > 0 ? Math.min(100, Math.round((spent / budget) * 100)) : 0;

            return (
              <div
                key={cat.localId}
                className="card"
                style={{ padding: 15, background: 'var(--bg-elevated)' }}
              >
                <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 8 }}>
                  <div style={{ display: 'flex', alignItems: 'center', gap: 10 }}>
                    <span style={{ width: 12, height: 12, borderRadius: '50%', background: hex }} />
                    <span style={{ fontWeight: 700, fontSize: 14.5 }}>{cat.name}</span>
                  </div>
                  <div style={{ display: 'flex', gap: 4 }}>
                    <button
                      type="button"
                      className="icon-btn"
                      onClick={() => onEditCategory(cat)}
                      title="Edit"
                    >
                      <Edit2 size={14} />
                    </button>
                    {expenseCats.length > 1 && (
                      <button
                        type="button"
                        className="icon-btn"
                        onClick={() => onDeleteCategory(cat.localId)}
                        title="Delete"
                      >
                        <Trash2 size={14} color="var(--danger)" />
                      </button>
                    )}
                  </div>
                </div>

                <div style={{ fontSize: 13, color: 'var(--text-muted)', marginTop: 10 }}>
                  Month spent: <strong style={{ color: 'var(--text)' }}>{formatMinorUnits(spent, currency)}</strong>
                </div>

                {budget > 0 ? (
                  <div style={{ marginTop: 10 }}>
                    <div style={{ display: 'flex', justifyContent: 'space-between', fontSize: 12, marginBottom: 4 }}>
                      <span>Budget: {formatMinorUnits(budget, currency)}</span>
                      <span style={{ fontWeight: 700, color: spent > budget ? 'var(--danger)' : 'var(--emerald)' }}>
                        {pct}%
                      </span>
                    </div>
                    <div className="progress-track">
                      <div
                        className="progress-fill"
                        style={{
                          width: `${pct}%`,
                          background: spent > budget ? 'var(--danger)' : hex,
                        }}
                      />
                    </div>
                  </div>
                ) : (
                  <div style={{ fontSize: 12, color: 'var(--text-muted)', marginTop: 8 }}>
                    No monthly limit set
                  </div>
                )}
              </div>
            );
          })}
        </div>
      </div>

      <div className="card">
        <div className="card-header">
          <h3 className="card-title">Income Categories ({incomeCats.length})</h3>
        </div>
        <div className="grid-accounts">
          {incomeCats.map((cat) => (
            <div
              key={cat.localId}
              className="card"
              style={{
                padding: 14,
                background: 'var(--bg-elevated)',
                display: 'flex',
                justifyContent: 'space-between',
                alignItems: 'center',
              }}
            >
              <div style={{ display: 'flex', alignItems: 'center', gap: 10 }}>
                <span style={{ width: 12, height: 12, borderRadius: '50%', background: intColorToHex(cat.colorValue) }} />
                <span style={{ fontWeight: 700 }}>{cat.name}</span>
              </div>
              <div style={{ display: 'flex', gap: 4 }}>
                <button type="button" className="icon-btn" onClick={() => onEditCategory(cat)}>
                  <Edit2 size={14} />
                </button>
                {incomeCats.length > 1 && (
                  <button type="button" className="icon-btn" onClick={() => onDeleteCategory(cat.localId)}>
                    <Trash2 size={14} color="var(--danger)" />
                  </button>
                )}
              </div>
            </div>
          ))}
        </div>
      </div>
    </>
  );
}
