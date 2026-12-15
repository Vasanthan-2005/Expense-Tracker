import { useState } from 'react';
import { getApiBaseUrl, setApiBaseUrl } from '../api/client.js';
import { inputToMinorUnits, minorUnitsToInput } from '../utils/formatters.js';

export function SettingsPage({
  settings,
  syncState,
  onSaveSettings,
  onRefresh,
}) {
  const [currencySymbol, setCurrencySymbol] = useState(settings?.currency_symbol || '₹');
  const [overallBudget, setOverallBudget] = useState(
    settings?.overall_monthly_budget
      ? minorUnitsToInput(Number(settings.overall_monthly_budget))
      : ''
  );
  const [accountDisplayMode, setAccountDisplayMode] = useState(
    settings?.account_display_mode || 'balance'
  );
  const [apiUrl, setApiUrl] = useState(getApiBaseUrl());
  const [saving, setSaving] = useState(false);
  const [message, setMessage] = useState('');

  async function handleSave(e) {
    e.preventDefault();
    setSaving(true);
    setMessage('');
    try {
      setApiBaseUrl(apiUrl);
      await onSaveSettings({
        currency_symbol: currencySymbol,
        overall_monthly_budget: overallBudget.trim()
          ? String(inputToMinorUnits(overallBudget))
          : '',
        account_display_mode: accountDisplayMode,
      });
      setMessage('Settings updated in MongoDB.');
      await onRefresh();
    } catch (err) {
      setMessage(err.message || 'Failed to update settings.');
    } finally {
      setSaving(false);
    }
  }

  return (
    <div className="grid-2">
      <div className="card">
        <div className="card-header">
          <h2 className="card-title">Preferences & Budgets</h2>
        </div>

        <form onSubmit={handleSave} style={{ display: 'flex', flexDirection: 'column', gap: 14 }}>
          <div className="field">
            <label>Currency Symbol</label>
            <select
              className="select"
              value={currencySymbol}
              onChange={(e) => setCurrencySymbol(e.target.value)}
            >
              <option value="₹">₹ Indian Rupee (INR)</option>
              <option value="$">$ US Dollar (USD)</option>
              <option value="€">€ Euro (EUR)</option>
              <option value="£">£ British Pound (GBP)</option>
              <option value="¥">¥ Yen / Yuan</option>
            </select>
          </div>

          <div className="field">
            <label>Overall Monthly Spending Budget ({currencySymbol})</label>
            <input
              className="input"
              type="number"
              step="0.01"
              min="0"
              placeholder="Optional monthly cap"
              value={overallBudget}
              onChange={(e) => setOverallBudget(e.target.value)}
            />
          </div>

          <div className="field">
            <label>Account Display Mode (Mobile Dashboard & Web)</label>
            <select
              className="select"
              value={accountDisplayMode}
              onChange={(e) => setAccountDisplayMode(e.target.value)}
            >
              <option value="balance">Live Balances</option>
              <option value="spendings">Show Spendings</option>
            </select>
          </div>

          <div className="field">
            <label>Backend API Base URL</label>
            <input
              className="input"
              type="text"
              placeholder="/api or http://localhost:5000/api"
              value={apiUrl}
              onChange={(e) => setApiUrl(e.target.value)}
            />
          </div>

          {message && (
            <div className="pill pill-primary" style={{ justifyContent: 'center', padding: 10 }}>
              {message}
            </div>
          )}

          <button type="submit" className="btn btn-primary" disabled={saving}>
            {saving ? 'Saving...' : 'Save Settings'}
          </button>
        </form>
      </div>

      <div className="card">
        <div className="card-header">
          <h2 className="card-title">MongoDB Cloud Sync Telemetry</h2>
        </div>
        <div style={{ display: 'flex', flexDirection: 'column', gap: 12, fontSize: 14 }}>
          <div style={{ display: 'flex', justifyContent: 'space-between', paddingBottom: 10, borderBottom: '1px solid var(--border)' }}>
            <span style={{ color: 'var(--text-muted)' }}>Architecture</span>
            <strong>Offline-First Mobile + Cloud Sync</strong>
          </div>
          <div style={{ display: 'flex', justifyContent: 'space-between', paddingBottom: 10, borderBottom: '1px solid var(--border)' }}>
            <span style={{ color: 'var(--text-muted)' }}>Last Mobile Push</span>
            <strong>
              {syncState?.lastPushAt
                ? new Date(syncState.lastPushAt).toLocaleString()
                : 'Waiting for first mobile sync'}
            </strong>
          </div>
          <div style={{ display: 'flex', justifyContent: 'space-between', paddingBottom: 10, borderBottom: '1px solid var(--border)' }}>
            <span style={{ color: 'var(--text-muted)' }}>Batches Processed</span>
            <strong>{syncState?.totalBatchesProcessed || 0}</strong>
          </div>
          <div style={{ display: 'flex', justifyContent: 'space-between' }}>
            <span style={{ color: 'var(--text-muted)' }}>Total Synced Items</span>
            <strong>{syncState?.totalItemsProcessed || 0}</strong>
          </div>
        </div>
      </div>
    </div>
  );
}
