# FoodBillX / Expense Tracker — Backup & Disaster Recovery Runbook

## 1. Encryption & Storage Architecture

- **Cipher**: AES-256-GCM authenticated encryption with per-backup random 96-bit IV (`crypto.randomBytes(12)`) and Additional Authenticated Data (`foodbillx:backup:<backupId>`).
- **Key Derivation**: `scryptSync(BACKUP_ENCRYPTION_KEY, 'foodbillx-backup-aes256-salt-v1', 32)`. In production (`NODE_ENV=production`), `validateEnv()` refuses startup if `BACKUP_ENCRYPTION_KEY` is missing or weak.
- **Integrity Hashes**: Each `.fbx.enc` envelope stores both `plaintextSha256` and `ciphertextSha256` alongside collection record counts.
- **Filesystem Permissions**: Backup directory is created with mode `0700` and each archive is written with mode `0600`.
- **Never Rely on Sync Alone**: Sync reconciles active device state; backups capture complete encrypted snapshots (`users`, `accounts`, `categories`, `expenses`, `incomes`, `transfers`, `settings`, `sync_states`, `sync_counters`, `sync_mutations`, `sync_tombstones`, `sync_conflicts`, `reconciliation_logs`, `audit_logs`) on disk and verify restore fidelity independently.

## 2. Automated Scheduled Backups & Retention

- Configure `BACKUP_SCHEDULE_MINUTES` (e.g., `360` for every 6 hours), `BACKUP_RETENTION_DAYS` (default `30`), `BACKUP_MAX_COUNT` (default `50`), and `BACKUP_DIR`.
- When `BACKUP_SCHEDULE_MINUTES > 0`, `startBackupScheduler()` runs automated cycle:
  1. Creates encrypted full snapshot (`trigger: 'scheduled'`).
  2. Executes isolated restore verification (`verifyBackupRestore`) into an ephemeral verification database (`<db>_verify_<suffix>`), checks record counts, UUID uniqueness, and SHA-256 business checksums, then drops the ephemeral verification DB.
  3. Applies retention policy while **always protecting at least the newest verified backup**.

## 3. CLI & Admin API Procedures

### Create and Verify a Backup (CLI)

```bash
cd backend
npm run backup
```

Workspace-scoped backup:

```bash
node src/scripts/backupCli.js create --scope workspace --workspace usr_<uuidv7>
```

### Verify Restore Integrity (CLI)

```bash
cd backend
npm run backup:verify -- --id <backupId>
```

### Restore Backup (with Pre-Restore Snapshot & Optional Point-in-Time Cutoff)

Always create a pre-restore safety snapshot before overwriting target database collections (enabled automatically by `restoreBackupToDatabase` and `backupCli.js`).

```bash
cd backend
npm run backup:restore -- --id <backupId> --confirm
```

Point-in-time recovery (PITR cutoff by ISO timestamp):

```bash
node src/scripts/backupCli.js restore --id <backupId> --as-of 2026-12-20T18:00:00Z --confirm
```

### Admin API Endpoints (Master Admin Auth Required)

- `GET /api/admin/backups` — List encrypted backup records & verification results.
- `POST /api/admin/backups/create` — Create an encrypted snapshot (`{ scope: 'full' | 'workspace', workspaceId }`).
- `POST /api/admin/backups/:backupId/verify-restore` — Decrypt & test-restore into an isolated DB, verifying counts & SHA-256 checksums.
- `POST /api/admin/backups/:backupId/restore` — Restore into live database (requires `{ confirmRestore: true, asOf? }`; creates a pre-restore backup first).

## 4. Production Migration Safety Procedure

Before running any production migration or release deployment:
1. Run `npm run backup` (which creates + verifies a full restore snapshot).
2. Confirm `verifiedRestore: true` and `checksumFailures: []`.
3. Deploy updated backend with zero-downtime rolling restart; never drop collections or reset database state.
4. Monitor `GET /api/admin/audit-logs` and `GET /api/admin/users` reconciliation metrics.
5. In case of regression, execute `npm run backup:restore -- --id <preMigrationBackupId> --confirm` (and inspect pre-restore snapshot created automatically).
