import { formatMinorUnits, intColorToHex } from '../utils/formatters.js';

export function CategoryBreakdownChart({ items, currency }) {
  if (!items || items.length === 0) {
    return <p style={{ color: 'var(--text-muted)', fontSize: 13 }}>No category spending in this period.</p>;
  }

  return (
    <div style={{ display: 'flex', flexDirection: 'column', gap: 12 }}>
      {items.map((cat) => {
        const hex = intColorToHex(cat.colorValue);
        const pct = Math.min(100, Math.max(2, cat.percentage || 0));
        return (
          <div key={cat.categoryId} style={{ display: 'flex', flexDirection: 'column', gap: 6 }}>
            <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 10, flexWrap: 'wrap' }}>
              <div style={{ display: 'flex', alignItems: 'center', gap: 8 }}>
                <span style={{ width: 10, height: 10, borderRadius: '50%', background: hex }} />
                <span style={{ fontWeight: 600, fontSize: 13.5 }}>{cat.name}</span>
                <span style={{ fontSize: 12, color: 'var(--text-muted)' }}>({cat.count} items)</span>
              </div>
              <div style={{ display: 'flex', alignItems: 'center', gap: 8 }}>
                <span style={{ fontWeight: 700, fontSize: 13.5 }}>{formatMinorUnits(cat.total, currency)}</span>
                <span className="pill" style={{ padding: '2px 8px', fontSize: 11 }}>{cat.percentage}%</span>
              </div>
            </div>
            <div className="progress-track">
              <div className="progress-fill" style={{ width: `${pct}%`, background: hex }} />
            </div>
          </div>
        );
      })}
    </div>
  );
}

export function MonthlyTrendChart({ months, currency }) {
  if (!months || months.length === 0) {
    return <p style={{ color: 'var(--text-muted)', fontSize: 13 }}>No monthly trend data yet.</p>;
  }

  const maxVal = Math.max(1, ...months.flatMap((m) => [m.spent || 0, m.income || 0]));

  return (
    <div style={{ display: 'flex', flexDirection: 'column', gap: 14 }}>
      <div style={{ display: 'flex', gap: 16, fontSize: 12, color: 'var(--text-muted)' }}>
        <span style={{ display: 'inline-flex', alignItems: 'center', gap: 6 }}>
          <span style={{ width: 10, height: 10, borderRadius: 3, background: 'var(--emerald)' }} />
          Income
        </span>
        <span style={{ display: 'inline-flex', alignItems: 'center', gap: 6 }}>
          <span style={{ width: 10, height: 10, borderRadius: 3, background: 'var(--primary)' }} />
          Spending
        </span>
      </div>
      <div style={{ display: 'grid', gridTemplateColumns: `repeat(${months.length}, minmax(44px, 1fr))`, gap: 10, alignItems: 'end', height: 185, paddingTop: 12 }}>
        {months.map((m) => {
          const incPct = Math.round(((m.income || 0) / maxVal) * 100);
          const expPct = Math.round(((m.spent || 0) / maxVal) * 100);
          return (
            <div key={`${m.year}-${m.month}`} style={{ display: 'flex', flexDirection: 'column', alignItems: 'center', height: '100%', gap: 6 }}>
              <div style={{ flex: 1, width: '100%', display: 'flex', alignItems: 'flex-end', justifyContent: 'center', gap: 4 }}>
                <div
                  title={`Income: ${formatMinorUnits(m.income, currency)}`}
                  style={{
                    width: 14,
                    height: `${Math.max(4, incPct)}%`,
                    background: 'var(--emerald)',
                    borderRadius: '5px 5px 0 0',
                  }}
                />
                <div
                  title={`Spent: ${formatMinorUnits(m.spent, currency)}`}
                  style={{
                    width: 14,
                    height: `${Math.max(4, expPct)}%`,
                    background: 'var(--primary)',
                    borderRadius: '5px 5px 0 0',
                  }}
                />
              </div>
              <div style={{ fontSize: 11.5, fontWeight: 600, color: 'var(--text-muted)' }}>{m.label}</div>
            </div>
          );
        })}
      </div>
    </div>
  );
}
