const API_URL_KEY = 'expense_tracker_api_url';
const ADMIN_TOKEN_KEY = 'expense_tracker_admin_token';

let unauthorizedListener = null;

export function setOnUnauthorized(listener) {
  unauthorizedListener = listener;
}

export function normalizeApiBaseUrl(rawUrl) {
  const clean = String(rawUrl || '').trim().replace(/\/+$/, '');
  if (!clean) return '/api';
  if (clean === '/api' || clean.endsWith('/api')) return clean;
  if (/^https?:\/\//i.test(clean)) {
    return `${clean}/api`;
  }
  return clean;
}

export function getApiBaseUrl() {
  const saved = typeof window !== 'undefined' ? window.localStorage.getItem(API_URL_KEY) : null;
  if (saved && saved.trim()) return normalizeApiBaseUrl(saved);
  return normalizeApiBaseUrl(import.meta.env.VITE_API_BASE_URL || '/api');
}

export function setApiBaseUrl(url) {
  if (typeof window === 'undefined') return;
  const raw = String(url || '').trim();
  if (!raw) {
    window.localStorage.removeItem(API_URL_KEY);
  } else {
    window.localStorage.setItem(API_URL_KEY, normalizeApiBaseUrl(raw));
  }
}

export function getAdminToken() {
  if (typeof window === 'undefined') return null;
  return window.localStorage.getItem(ADMIN_TOKEN_KEY) || null;
}

export function setAdminToken(token) {
  if (typeof window === 'undefined') return;
  if (!token) {
    window.localStorage.removeItem(ADMIN_TOKEN_KEY);
  } else {
    window.localStorage.setItem(ADMIN_TOKEN_KEY, token);
  }
}

async function request(path, options = {}) {
  const { skipAuthRedirect = false, headers: extraHeaders, ...fetchOptions } = options;
  const base = getApiBaseUrl();
  const token = getAdminToken();

  let res;
  try {
    res = await fetch(`${base}${path}`, {
      ...fetchOptions,
      headers: {
        'Content-Type': 'application/json',
        ...(extraHeaders || {}),
        ...(token ? { Authorization: `Bearer ${token}` } : {}),
      },
    });
  } catch {
    throw new Error('Cannot reach the Expense Tracker server. Check your connection and try again.');
  }

  const data = await res.json().catch(() => ({}));
  if (res.status === 401 && !skipAuthRedirect) {
    setAdminToken(null);
    unauthorizedListener?.();
  }
  if (!res.ok || data.ok === false) {
    throw new Error(data.error || `Request failed with HTTP ${res.status}`);
  }
  return data;
}

function withWorkspace(path, workspaceId, extraParams = {}) {
  const params = new URLSearchParams();
  if (workspaceId) params.set('workspaceId', workspaceId);
  Object.entries(extraParams).forEach(([k, v]) => {
    if (v !== undefined && v !== null && v !== '') params.set(k, String(v));
  });
  const qs = params.toString();
  return qs ? `${path}?${qs}` : path;
}

export const api = {
  getHealth: () => request('/health', { skipAuthRedirect: true }),

  adminLogin: ({ id, password }) =>
    request('/admin/login', {
      method: 'POST',
      body: JSON.stringify({ id, password }),
      skipAuthRedirect: true,
    }),

  listAdminUsers: ({ year, month } = {}) =>
    request(withWorkspace('/admin/users', null, { year, month })),

  resetUserCredentials: (userId, payload) =>
    request(`/admin/users/${encodeURIComponent(userId)}/reset-credentials`, {
      method: 'POST',
      body: JSON.stringify(payload),
    }),

  deleteUser: (userId) =>
    request(`/admin/users/${encodeURIComponent(userId)}`, {
      method: 'DELETE',
    }),

  getDashboard: ({ workspaceId, year, month, startDate, endDate } = {}) =>
    request(withWorkspace('/dashboard', workspaceId, { year, month, startDate, endDate })),

  listExpenses: ({ workspaceId, ...filters } = {}) =>
    request(withWorkspace('/expenses', workspaceId, filters)),

  createExpenses: (workspaceId, payload) =>
    request('/expenses', {
      method: 'POST',
      body: JSON.stringify({ ...payload, workspaceId }),
    }),

  updateExpense: (workspaceId, localId, payload) =>
    request(withWorkspace(`/expenses/${localId}`, workspaceId), {
      method: 'PUT',
      body: JSON.stringify({ ...payload, workspaceId }),
    }),

  deleteExpense: (workspaceId, localId) =>
    request(withWorkspace(`/expenses/${localId}`, workspaceId), {
      method: 'DELETE',
    }),

  listIncomes: ({ workspaceId, ...filters } = {}) =>
    request(withWorkspace('/incomes', workspaceId, filters)),

  createIncome: (workspaceId, payload) =>
    request('/incomes', {
      method: 'POST',
      body: JSON.stringify({ ...payload, workspaceId }),
    }),

  updateIncome: (workspaceId, localId, payload) =>
    request(withWorkspace(`/incomes/${localId}`, workspaceId), {
      method: 'PUT',
      body: JSON.stringify({ ...payload, workspaceId }),
    }),

  deleteIncome: (workspaceId, localId) =>
    request(withWorkspace(`/incomes/${localId}`, workspaceId), {
      method: 'DELETE',
    }),

  listTransfers: ({ workspaceId } = {}) =>
    request(withWorkspace('/transfers', workspaceId)),

  createTransfer: (workspaceId, payload) =>
    request('/transfers', {
      method: 'POST',
      body: JSON.stringify({ ...payload, workspaceId }),
    }),

  deleteTransfer: (workspaceId, localId) =>
    request(withWorkspace(`/transfers/${localId}`, workspaceId), {
      method: 'DELETE',
    }),

  listAccounts: ({ workspaceId, year, month } = {}) =>
    request(withWorkspace('/accounts', workspaceId, { year, month })),

  createAccount: (workspaceId, payload) =>
    request('/accounts', {
      method: 'POST',
      body: JSON.stringify({ ...payload, workspaceId }),
    }),

  updateAccount: (workspaceId, localId, payload) =>
    request(withWorkspace(`/accounts/${localId}`, workspaceId), {
      method: 'PUT',
      body: JSON.stringify({ ...payload, workspaceId }),
    }),

  setDefaultAccount: (workspaceId, localId) =>
    request(withWorkspace(`/accounts/${localId}/default`, workspaceId), {
      method: 'PATCH',
      body: JSON.stringify({ workspaceId }),
    }),

  setAccountBalanceMode: (workspaceId, localId, balanceMode) =>
    request(withWorkspace(`/accounts/${localId}/balance-mode`, workspaceId), {
      method: 'PATCH',
      body: JSON.stringify({ workspaceId, balanceMode }),
    }),

  deleteAccount: (workspaceId, localId) =>
    request(withWorkspace(`/accounts/${localId}`, workspaceId), {
      method: 'DELETE',
    }),

  listCategories: (workspaceId, type) =>
    request(withWorkspace('/categories', workspaceId, { type })),

  createCategory: (workspaceId, payload) =>
    request('/categories', {
      method: 'POST',
      body: JSON.stringify({ ...payload, workspaceId }),
    }),

  updateCategory: (workspaceId, localId, payload) =>
    request(withWorkspace(`/categories/${localId}`, workspaceId), {
      method: 'PUT',
      body: JSON.stringify({ ...payload, workspaceId }),
    }),

  deleteCategory: (workspaceId, localId) =>
    request(withWorkspace(`/categories/${localId}`, workspaceId), {
      method: 'DELETE',
    }),

  getSettings: (workspaceId) => request(withWorkspace('/settings', workspaceId)),

  updateSettings: (workspaceId, settings) =>
    request('/settings', {
      method: 'PUT',
      body: JSON.stringify({ workspaceId, settings }),
    }),
};
