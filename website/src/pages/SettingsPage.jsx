import { useCallback, useEffect, useState } from 'react';
import { api, getApiBaseUrl, setApiBaseUrl } from '../api/client.js';
import { inputToMinorUnits, minorUnitsToInput } from '../utils/formatters.js';

export function SettingsPage({
  selectedUserId,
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

  const [syncDash, setSyncDash] = useState(null);
  const [conflicts, setConflicts] = useState([]);
  const [backups, setBackups] = useState([]);
  const [auditLogs, setAuditLogs] = useState([]);
  const [opsBusy, setOpsBusy] = useState(false);
  const [opsMsg, setOpsMsg] = useState('');

  const loadOpsData = useCallback(async () => {
    try {
      const [bRes, aRes] = await Promise.all([
        api.listBackups(15),
        api.listAuditLogs({ workspaceId: selectedUserId || undefined, limit: 20 }),
      ]);
      setBackups(bRes.backups || []);
      setAuditLogs(aRes.logs || []);
      if (selectedUserId) {
        const [dRes, cRes] = await Promise.all([
          api.getSyncDashboard(selectedUserId),
          api.getSyncConflicts(selectedUserId, 'open'),
        ]);
        setSyncDash(dRes);
        setConflicts(cRes.conflicts || []);
      } else {
        setSyncDash(null);
        setConflicts([]);
      }
    } catch {
      // Keep UI functional even if telemetry call fails intermittently
    }
  }, [selectedUserId]);

  useEffect(() => {
    loadOpsData();
  }, [loadOpsData]);

  async function handleSave(e) {
    e.preventDefault();
    setSaving(true);
    setMessage('');
    try {
      setApiBaseUrl(apiUrl);
      if (selectedUserId) {
        await onSaveSettings({
          currency_symbol: currencySymbol,
          overall_monthly_budget: overallBudget.trim()
            ? String(inputToMinorUnits(overallBudget))
            : '',
          account_display_mode: accountDisplayMode,
        });
      }
      setMessage('Settings updated in MongoDB.');
      await onRefresh();
    } catch (err) {
      setMessage(err.message || 'Failed to update settings.');
    } finally {
      setSaving(false);
    }
  }

  async function handleCreateBackup(scope = 'full') {
    setOpsBusy(true);
    setOpsMsg('');
    try {
      const res = await api.createBackup({
        scope,
        workspaceId: scope === 'workspace' ? selectedUserId : null,
      });
      setOpsMsg(`Encrypted backup created (${res.backup.backupId}). Running restore verification...`);
      const ver = await api.verifyBackup(res.backup.backupId);
      setOpsMsg(
        ver.ok
          ? `Encrypted backup ${res.backup.backupId} verified clean against isolated test DB (${res.backup.totalRecords} records).`
          : `Backup verification reported integrity issues!`
      );
      await loadOpsData();
    } catch (err) {
      setOpsMsg(err.message || 'Backup failed.');
    } finally {
      setOpsBusy(false);
    }
  }

  async function handleVerifyBackup(backupId) {
    setOpsBusy(true);
    setOpsMsg('');
    try {
      const ver = await api.verifyBackup(backupId);
      setOpsMsg(
        ver.ok
          ? `Backup ${backupId} verified clean (0 checksum failures, 0 duplicates).`
          : `Verification failed: ${ver.report?.checksumFailures?.length || 0} checksum mismatches.`
      );
      await loadOpsData();
    } catch (err) {
      setOpsMsg(err.message || 'Verification failed.');
    } finally {
      setOpsBusy(false);
    }
  }

  async function handleRestoreBackup(backupId) {
    if (
      !window.confirm(
        `Restore database from encrypted backup ${backupId}? A pre-restore safety snapshot will be created automatically first.`
      )
    ) {
      return;
    }
    setOpsBusy(true);
    setOpsMsg('');
    try {
      const res = await api.restoreBackup(backupId, { confirmRestore: true });
      setOpsMsg(`Restored ${backupId} cleanly (pre-restore backup: ${res.preRestoreBackupId || 'N/A'}).`);
      await Promise.all([onRefresh(), loadOpsData()]);
    } catch (err) {
      setOpsMsg(err.message || 'Restore failed.');
    } finally {
      setOpsBusy(false);
    }
  }

  async function handleResolveConflict(conflictId, strategy) {
    if (!selectedUserId) return;
    setOpsBusy(true);
    setOpsMsg('');
    try {
      await api.resolveSyncConflict(selectedUserId, conflictId, { strategy });
      setOpsMsg(`Conflict ${conflictId} resolved (${strategy}).`);
      await Promise.all([onRefresh(), loadOpsData()]);
    } catch (err) {
      setOpsMsg(err.message || 'Failed to resolve conflict.');
    } finally {
      setOpsBusy(false);
    }
  }

  async function handleRunReconcile() {
    if (!selectedUserId) return;
    setOpsBusy(true);
    setOpsMsg('');
    try {
      const res = await api.runReconciliation(selectedUserId);
      setOpsMsg(
        `Cloud reconciliation finished (${res.status}). Cloud records: ${res.counts?.cloudRecords ?? 0}, Open conflicts: ${res.counts?.openConflicts ?? 0}.`
      );
      await loadOpsData();
    } catch (err) {
      setOpsMsg(err.message || 'Reconciliation failed.');
    } finally {
      setOpsBusy(false);
    }
  }

  const effectiveSyncState = syncDash?.syncState || syncState;

  return (
    <div style={{ display: 'flex', flexDirection: 'column', gap: 18 }}>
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
                disabled={!selectedUserId}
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
                disabled={!selectedUserId}
              />
            </div>

            <div className="field">
              <label>Account Display Mode (Mobile Dashboard & Web)</label>
              <select
                className="select"
                value={accountDisplayMode}
                onChange={(e) => setAccountDisplayMode(e.target.value)}
                disabled={!selectedUserId}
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
            <h2 className="card-title">Cloud Verification & Reconciliation</h2>
            {selectedUserId && (
              <button type="button" className="btn btn-sm" onClick={handleRunReconcile} disabled={opsBusy}>
                Verify Cloud Integrity
              </button>
            )}
          </div>
          <div style={{ display: 'flex', flexDirection: 'column', gap: 10, fontSize: 13.5 }}>
            <div style={{ display: 'flex', justifyContent: 'space-between', paddingBottom: 8, borderBottom: '1px solid var(--border)' }}>
              <span style={{ color: 'var(--text-muted)' }}>Cloud Active Records</span>
              <strong>{syncDash?.cloudRecords ?? 0}</strong>
            </div>
            <div style={{ display: 'flex', justifyContent: 'space-between', paddingBottom: 8, borderBottom: '1px solid var(--border)' }}>
              <span style={{ color: 'var(--text-muted)' }}>Verified Records</span>
              <strong>{effectiveSyncState?.verifiedRecordsCount || 0}</strong>
            </div>
            <div style={{ display: 'flex', justifyContent: 'space-between', paddingBottom: 8, borderBottom: '1px solid var(--border)' }}>
              <span style={{ color: 'var(--text-muted)' }}>Open Version Conflicts</span>
              <strong style={{ color: (syncDash?.openConflicts || 0) > 0 ? 'var(--danger)' : undefined }}>
                {syncDash?.openConflicts || 0}
              </strong>
            </div>
            <div style={{ display: 'flex', justifyContent: 'space-between', paddingBottom: 8, borderBottom: '1px solid var(--border)' }}>
              <span style={{ color: 'var(--text-muted)' }}>Recoverable Tombstones</span>
              <strong>{syncDash?.tombstonesCount || 0}</strong>
            </div>
            <div style={{ display: 'flex', justifyContent: 'space-between', paddingBottom: 8, borderBottom: '1px solid var(--border)' }}>
              <span style={{ color: 'var(--text-muted)' }}>Historical Migration</span>
              <strong>
                {effectiveSyncState?.migrationStatus || 'not_started'} (
                {effectiveSyncState?.migrationVerifiedCount || 0}/
                {effectiveSyncState?.migrationTotalIdentified || 0})
              </strong>
            </div>
            <div style={{ display: 'flex', justifyContent: 'space-between', paddingBottom: 8, borderBottom: '1px solid var(--border)' }}>
              <span style={{ color: 'var(--text-muted)' }}>Last Verified Sync</span>
              <strong>
                {effectiveSyncState?.lastVerifiedAt
                  ? new Date(effectiveSyncState.lastVerifiedAt).toLocaleString()
                  : 'Verification required'}
              </strong>
            </div>
            <div style={{ display: 'flex', justifyContent: 'space-between' }}>
              <span style={{ color: 'var(--text-muted)' }}>Last Reconciliation</span>
              <strong>
                {effectiveSyncState?.lastFullReconciliationAt
                  ? `${new Date(effectiveSyncState.lastFullReconciliationAt).toLocaleString()} (${effectiveSyncState.lastReconciliationStatus})`
                  : 'Never run'}
              </strong>
            </div>
          </div>
        </div>
      </div>

      {opsMsg && (
        <div className="pill pill-primary" style={{ padding: '10px 14px' }}>
          {opsMsg}
        </div>
      )}

      {conflicts.length > 0 && (
        <div className="card">
          <div className="card-header">
            <h2 className="card-title">Open Financial Record Conflicts ({conflicts.length})</h2>
          </div>
          <div style={{ display: 'flex', flexDirection: 'column', gap: 10 }}>
            {conflicts.map((c) => (
              <div
                key={c.conflictId}
                style={{
                  padding: 12,
                  borderRadius: 10,
                  border: '1px solid var(--border)',
                  display: 'flex',
                  justifyContent: 'space-between',
                  alignItems: 'center',
                  gap: 12,
                  flexWrap: 'wrap',
                }}
              >
                <div>
                  <div style={{ fontWeight: 700, fontSize: 13.5 }}>
                    {c.entity} • {c.uid}
                  </div>
                  <div style={{ fontSize: 12, color: 'var(--text-muted)' }}>
                    Reason: {c.reason} • Local v{c.localVersion} vs Cloud v{c.serverVersion}
                  </div>
                </div>
                <div style={{ display: 'flex', gap: 8 }}>
                  <button
                    type="button"
                    className="btn btn-sm"
                    disabled={opsBusy}
                    onClick={() => handleResolveConflict(c.conflictId, 'keep_local')}
                  >
                    Keep Local
                  </button>
                  <button
                    type="button"
                    className="btn btn-sm"
                    disabled={opsBusy}
                    onClick={() => handleResolveConflict(c.conflictId, 'keep_cloud')}
                  >
                    Keep Cloud
                  </button>
                  {c.entity !== 'setting' && (
                    <button
                      type="button"
                      className="btn btn-sm btn-primary"
                      disabled={opsBusy}
                      onClick={() => handleResolveConflict(c.conflictId, 'keep_both')}
                    >
                      Keep Both
                    </button>
                  )}
                </div>
              </div>
            ))}
          </div>
        </div>
      )}

      <div className="card">
        <div className="card-header">
          <h2 className="card-title">Encrypted Database Backups & Disaster Recovery</h2>
          <div style={{ display: 'flex', gap: 8 }}>
            {selectedUserId && (
              <button
                type="button"
                className="btn btn-sm"
                disabled={opsBusy}
                onClick={() => handleCreateBackup('workspace')}
              >
                Backup Selected User
              </button>
            )}
            <button
              type="button"
              className="btn btn-sm btn-primary"
              disabled={opsBusy}
              onClick={() => handleCreateBackup('full')}
            >
              Create & Verify Full Backup
            </button>
          </div>
        </div>
        {backups.length === 0 ? (
          <p style={{ color: 'var(--text-muted)', fontSize: 13 }}>
            No encrypted backups created yet. Click &quot;Create &amp; Verify Full Backup&quot; to archive and verify recovery integrity.
          </p>
        ) : (
          <div className="table-wrap">
            <table>
              <thead>
                <tr>
                  <th>Backup ID</th>
                  <th>Scope</th>
                  <th>Records</th>
                  <th>Restore Verified</th>
                  <th>Created</th>
                  <th>Actions</th>
                </tr>
              </thead>
              <tbody>
                {backups.map((b) => (
                  <tr key={b.backupId}>
                    <td style={{ fontFamily: 'monospace', fontSize: 12 }}>{b.backupId.slice(0, 18)}…</td>
                    <td>{b.scope === 'workspace' ? `User (${b.workspaceId})` : 'Full DB'}</td>
                    <td>{b.totalRecords}</td>
                    <td>
                      <span className={`pill ${b.verifiedRestore ? 'pill-primary' : ''}`}>
                        {b.verifiedRestore ? 'Verified' : 'Unverified'}
                      </span>
                    </td>
                    <td style={{ fontSize: 12 }}>{new Date(b.createdAt).toLocaleString()}</td>
                    <td>
                      <div style={{ display: 'flex', gap: 6 }}>
                        <button
                          type="button"
                          className="btn btn-sm"
                          disabled={opsBusy}
                          onClick={() => handleVerifyBackup(b.backupId)}
                        >
                          Verify Restore
                        </button>
                        <button
                          type="button"
                          className="btn btn-sm"
                          style={{ color: 'var(--danger)' }}
                          disabled={opsBusy}
                          onClick={() => handleRestoreBackup(b.backupId)}
                        >
                          Restore
                        </button>
                      </div>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </div>

      <div className="card">
        <div className="card-header">
          <h2 className="card-title">Security & Sync Audit Log</h2>
        </div>
        {auditLogs.length === 0 ? (
          <p style={{ color: 'var(--text-muted)', fontSize: 13 }}>No audit log entries recorded yet.</p>
        ) : (
          <div className="table-wrap">
            <table>
              <thead>
                <tr>
                  <th>Timestamp</th>
                  <th>Action</th>
                  <th>Actor</th>
                  <th>Outcome</th>
                  <th>Workspace</th>
                </tr>
              </thead>
              <tbody>
                {auditLogs.map((log) => (
                  <tr key={log.auditId}>
                    <td style={{ fontSize: 12 }}>{new Date(log.createdAt).toLocaleString()}</td>
                    <td style={{ fontWeight: 600 }}>{log.action}</td>
                    <td style={{ fontSize: 12 }}>{log.actorRole}</td>
                    <td>{log.outcome}</td>
                    <td style={{ fontFamily: 'monospace', fontSize: 11.5 }}>{log.workspaceId || 'global'}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </div>
    </div>
  );
}
