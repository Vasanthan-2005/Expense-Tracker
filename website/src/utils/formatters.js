export function formatMinorUnits(minorUnits, symbol = '₹') {
  const value = Number(minorUnits || 0) / 100;
  const formatted = new Intl.NumberFormat('en-IN', {
    minimumFractionDigits: value % 1 === 0 ? 0 : 2,
    maximumFractionDigits: 2,
  }).format(Math.abs(value));
  return `${minorUnits < 0 ? '-' : ''}${symbol}${formatted}`;
}

export function minorUnitsToInput(minorUnits) {
  if (minorUnits === null || minorUnits === undefined) return '';
  return (Number(minorUnits) / 100).toString();
}

export function inputToMinorUnits(value) {
  const num = Number(value);
  if (!Number.isFinite(num)) return 0;
  return Math.round(num * 100);
}

export function intColorToHex(colorValue, fallback = '#6366f1') {
  if (typeof colorValue !== 'number' || Number.isNaN(colorValue)) return fallback;
  const rgb = colorValue & 0xffffff;
  return `#${rgb.toString(16).padStart(6, '0')}`;
}

export function hexToIntColor(hex) {
  const clean = String(hex || '#6366f1').replace('#', '');
  const parsed = Number.parseInt(clean, 16);
  if (Number.isNaN(parsed)) return 0xff6366f1;
  return (0xff000000 | parsed) >>> 0;
}

export function formatMonthYear(year, month) {
  const dt = new Date(Date.UTC(year, month - 1, 1));
  return dt.toLocaleString('en-US', { month: 'long', year: 'numeric', timeZone: 'UTC' });
}

export function todayIsoDate() {
  const now = new Date();
  const y = now.getFullYear();
  const m = String(now.getMonth() + 1).padStart(2, '0');
  const d = String(now.getDate()).padStart(2, '0');
  return `${y}-${m}-${d}`;
}

export function nowTimeString() {
  const now = new Date();
  return `${String(now.getHours()).padStart(2, '0')}:${String(now.getMinutes()).padStart(2, '0')}`;
}

export function exportExpensesCsv(expenses, categoriesMap, accountsMap) {
  const escapeCsv = (val) => `"${String(val ?? '').replace(/"/g, '""')}"`;
  const headers = ['Date', 'Time', 'Category', 'Account', 'Amount', 'Note'];
  const rows = expenses.map((e) => [
    e.date,
    e.time,
    categoriesMap.get(e.categoryId)?.name || `Category #${e.categoryId}`,
    accountsMap.get(e.accountId)?.name || `Account #${e.accountId}`,
    (e.amount / 100).toFixed(2),
    e.note || '',
  ]);
  const csv = [headers, ...rows].map((row) => row.map(escapeCsv).join(',')).join('\n');
  const blob = new Blob([csv], { type: 'text/csv;charset=utf-8;' });
  const url = URL.createObjectURL(blob);
  const link = document.createElement('a');
  link.href = url;
  link.download = `expenses_${todayIsoDate()}.csv`;
  link.click();
  URL.revokeObjectURL(url);
}
