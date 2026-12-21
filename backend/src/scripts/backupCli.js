import { connectDatabaseWithRetry, disconnectDatabase } from '../config/db.js';
import { validateEnv } from '../config/env.js';
import {
  applyBackupRetentionPolicy,
  createEncryptedBackup,
  listBackups,
  restoreBackupToDatabase,
  verifyBackupRestore,
} from '../services/backupService.js';

function parseArg(flag) {
  const idx = process.argv.indexOf(flag);
  return idx >= 0 && idx + 1 < process.argv.length ? process.argv[idx + 1] : null;
}

function hasFlag(flag) {
  return process.argv.includes(flag);
}

async function main() {
  const command = process.argv[2] || 'list';
  validateEnv();
  await connectDatabaseWithRetry();

  try {
    switch (command) {
      case 'create': {
        const scope = parseArg('--scope') === 'workspace' ? 'workspace' : 'full';
        const workspaceId = parseArg('--workspace');
        const backup = await createEncryptedBackup({
          scope,
          workspaceId,
          trigger: 'manual',
          actorRole: 'system',
          actorId: 'backup-cli',
        });
        const verify = await verifyBackupRestore(backup.backupId, {
          actorRole: 'system',
          actorId: 'backup-cli',
        });
        await applyBackupRetentionPolicy();
        console.log(
          JSON.stringify(
            {
              ok: verify.ok,
              backupId: backup.backupId,
              totalRecords: backup.totalRecords,
              verifiedRestore: verify.ok,
              filePath: backup.filePath,
            },
            null,
            2,
          ),
        );
        process.exitCode = verify.ok ? 0 : 1;
        break;
      }

      case 'verify': {
        let backupId = parseArg('--id');
        if (!backupId) {
          const recent = await listBackups({ limit: 1 });
          backupId = recent[0]?.backupId;
        }
        if (!backupId) {
          throw new Error('No backup found to verify.');
        }
        const report = await verifyBackupRestore(backupId, {
          actorRole: 'system',
          actorId: 'backup-cli',
        });
        console.log(JSON.stringify({ backupId, ...report }, null, 2));
        process.exitCode = report.ok ? 0 : 1;
        break;
      }

      case 'restore': {
        const backupId = parseArg('--id');
        if (!backupId) {
          throw new Error('Pass --id <backupId> to restore a specific backup.');
        }
        if (!hasFlag('--confirm')) {
          throw new Error('Refusing destructive restore without --confirm flag.');
        }
        const asOf = parseArg('--as-of');
        const result = await restoreBackupToDatabase(backupId, {
          asOf,
          createPreRestoreSnapshot: true,
          actorRole: 'system',
          actorId: 'backup-cli',
        });
        console.log(JSON.stringify({ ok: true, ...result }, null, 2));
        break;
      }

      case 'list':
      default: {
        const backups = await listBackups({ limit: 30 });
        console.log(JSON.stringify({ count: backups.length, backups }, null, 2));
        break;
      }
    }
  } finally {
    await disconnectDatabase();
  }
}

main().catch((err) => {
  console.error('[BackupCLI] Failed:', err?.message || err);
  process.exit(1);
});
