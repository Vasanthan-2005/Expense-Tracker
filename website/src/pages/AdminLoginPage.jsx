import { useState } from 'react';
import { KeyRound, Lock, ShieldCheck, Wallet } from 'lucide-react';
import { api, getApiBaseUrl, setAdminToken, setApiBaseUrl } from '../api/client.js';

export function AdminLoginPage({ onAuthenticated }) {
  const [masterId, setMasterId] = useState('');
  const [password, setPassword] = useState('');
  const [apiUrl, setApiUrl] = useState(getApiBaseUrl());
  const [showServerConfig, setShowServerConfig] = useState(false);
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState('');

  async function handleSubmit(e) {
    e.preventDefault();
    setError('');
    if (!masterId.trim() || !password) {
      setError('Master ID and Master Password are required.');
      return;
    }

    setLoading(true);
    try {
      setApiBaseUrl(apiUrl);
      const res = await api.adminLogin({ id: masterId.trim(), password });
      setAdminToken(res.token);
      onAuthenticated(res.admin);
    } catch (err) {
      setError(err.message || 'Invalid Master credentials.');
    } finally {
      setLoading(false);
    }
  }

  return (
    <div
      style={{
        minHeight: '100vh',
        display: 'grid',
        placeItems: 'center',
        padding: 20,
        background: 'var(--bg)',
      }}
    >
      <div className="card" style={{ width: '100%', maxWidth: 440, padding: 28 }}>
        <div style={{ display: 'flex', alignItems: 'center', gap: 14, marginBottom: 20 }}>
          <div className="brand-icon" style={{ width: 48, height: 48 }}>
            <Wallet size={24} />
          </div>
          <div>
            <h1 style={{ margin: 0, fontSize: 20, fontWeight: 800 }}>Expense Tracker Admin</h1>
            <p style={{ margin: '4px 0 0', fontSize: 13, color: 'var(--text-muted)' }}>
              Sign in with Master ID & Password from backend .env
            </p>
          </div>
        </div>

        <div
          className="pill pill-primary"
          style={{ width: '100%', justifyContent: 'flex-start', padding: '10px 12px', marginBottom: 18 }}
        >
          <ShieldCheck size={16} />
          <span>Protected User-Level Analytics & Management Console</span>
        </div>

        {error && (
          <div className="banner-error" style={{ marginBottom: 16 }}>
            <span>{error}</span>
          </div>
        )}

        <form onSubmit={handleSubmit} style={{ display: 'flex', flexDirection: 'column', gap: 14 }}>
          <div className="field">
            <label>Master ID</label>
            <div style={{ position: 'relative' }}>
              <KeyRound
                size={15}
                style={{ position: 'absolute', left: 12, top: 13, color: 'var(--text-muted)' }}
              />
              <input
                className="input"
                style={{ paddingLeft: 36 }}
                type="text"
                required
                placeholder="Enter Master ID"
                value={masterId}
                onChange={(e) => setMasterId(e.target.value)}
              />
            </div>
          </div>

          <div className="field">
            <label>Master Password</label>
            <div style={{ position: 'relative' }}>
              <Lock
                size={15}
                style={{ position: 'absolute', left: 12, top: 13, color: 'var(--text-muted)' }}
              />
              <input
                className="input"
                style={{ paddingLeft: 36 }}
                type="password"
                required
                placeholder="Enter Master Password"
                value={password}
                onChange={(e) => setPassword(e.target.value)}
              />
            </div>
          </div>

          {showServerConfig && (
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
          )}

          <button type="submit" className="btn btn-primary" style={{ marginTop: 4, padding: '12px 16px' }} disabled={loading}>
            {loading ? 'Verifying...' : 'Sign In as Master Admin'}
          </button>

          <button
            type="button"
            className="btn btn-sm"
            style={{ alignSelf: 'center', marginTop: 4 }}
            onClick={() => setShowServerConfig((v) => !v)}
          >
            {showServerConfig ? 'Hide Server URL' : `Backend API: ${apiUrl}`}
          </button>
        </form>
      </div>
    </div>
  );
}
