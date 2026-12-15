const STORAGE_KEY = 'expense_tracker_api_url';

export function getApiBaseUrl() {
  const saved = typeof window !== 'undefined' ? window.localStorage.getItem(STORAGE_KEY) : null;
  if (saved && saved.trim()) return saved.trim().replace(/\/+$/, '');
  return (import.meta.env.VITE_API_BASE_URL || '/api').replace(/\/+$/, '');
}

export function setApiBaseUrl(url) {
  if (typeof window === 'undefined') return;
  const clean = String(url || '').trim().replace(/\/+$/, '');
  if (!clean) {
    window.localStorage.removeItem(STORAGE_KEY);
  } else {
    window.localStorage.setItem(STORAGE_KEY, clean);
  }
}

async function request(path, options = {}) {
  const base = getApiBaseUrl();
  const res = await fetch(`${base}${path}`, {
    headers: { 'Content-Type': 'application/json', ...(options.headers || {}) },
    ...options,
  });

  const data = await res.json().catch(() => ({}));
  if (!res.ok || data.ok === false) {
    throw new Error(data.error || `Request failed with HTTP ${res.status}`);
  }
  return data;
}

export const api = {
  getHealth: () => request('/health'),
  getDashboard: ({ year, month, startDate, endDate } = {}) => {
    const params = new URLSearchParams();
    if (year) params.set('year', String(year));
    if (month) params.set('month', String(month));
    if (startDate) params.set('startDate', startDate);
    if (endDate) params.set('endDate', endDate);
    return request(`/dashboard?${params.toString()}`);
  },
  listExpenses: (filters = {}) => {
    const params = new URLSearchParams();
    Object.entries(filters).forEach(([k, v]) => {
      if (v !== undefined && v !== null && v !== '') params.set(k, String(v));
    });
    return request(`/expenses?${params.toString()}`);
  },
  createExpenses: (payload) =>
    request('/expenses', { method: 'POST', body: JSON.stringify(payload) }),
  updateExpense: (localId, payload) =>
    request(`/expenses/${localId}`, { method: 'PUT', body: JSON.stringify(payload) }),
  deleteExpense: (localId) =>
    request(`/expenses/${localId}`, { method: 'DELETE' }),

  listIncomes: (filters = {}) => {
    const params = new URLSearchParams();
    Object.entries(filters).forEach(([k, v]) => {
      if (v !== undefined && v !== null && v !== '') params.set(k, String(v));
    });
    return request(`/incomes?${params.toString()}`);
  },
  createIncome: (payload) =>
    request('/incomes', { method: 'POST', body: JSON.stringify(payload) }),
  updateIncome: (localId, payload) =>
    request(`/incomes/${localId}`, { method: 'PUT', body: JSON.stringify(payload) }),
  deleteIncome: (localId) =>
    request(`/incomes/${localId}`, { method: 'DELETE' }),

  listTransfers: () => request('/transfers'),
  createTransfer: (payload) =>
    request('/transfers', { method: 'POST', body: JSON.stringify(payload) }),
  deleteTransfer: (localId) =>
    request(`/transfers/${localId}`, { method: 'DELETE' }),

  listAccounts: ({ year, month } = {}) => {
    const params = new URLSearchParams();
    if (year) params.set('year', String(year));
    if (month) params.set('month', String(month));
    return request(`/accounts?${params.toString()}`);
  },
  createAccount: (payload) =>
    request('/accounts', { method: 'POST', body: JSON.stringify(payload) }),
  updateAccount: (localId, payload) =>
    request(`/accounts/${localId}`, { method: 'PUT', body: JSON.stringify(payload) }),
  setDefaultAccount: (localId) =>
    request(`/accounts/${localId}/default`, { method: 'PATCH' }),
  setAccountBalanceMode: (localId, balanceMode) =>
    request(`/accounts/${localId}/balance-mode`, {
      method: 'PATCH',
      body: JSON.stringify({ balanceMode }),
    }),
  deleteAccount: (localId) =>
    request(`/accounts/${localId}`, { method: 'DELETE' }),

  listCategories: (type) =>
    request(`/categories${type ? `?type=${encodeURIComponent(type)}` : ''}`),
  createCategory: (payload) =>
    request('/categories', { method: 'POST', body: JSON.stringify(payload) }),
  updateCategory: (localId, payload) =>
    request(`/categories/${localId}`, { method: 'PUT', body: JSON.stringify(payload) }),
  updateCategoryBudget: (localId, monthlyBudget) =>
    request(`/categories/${localId}/budget`, {
      method: 'PATCH',
      body: JSON.stringify({ monthlyBudget }),
    }),
  deleteCategory: (localId) =>
    request(`/categories/${localId}`, { method: 'DELETE' }),

  getSettings: () => request('/settings'),
  updateSettings: (settings) =>
    request('/settings', { method: 'PUT', body: JSON.stringify({ settings }) }),
};
