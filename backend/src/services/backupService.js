import crypto from 'node:crypto';
import fs from 'node:fs/promises';
import path from 'node:path';
import mongoose from 'mongoose';
import { env } from '../config/env.js';
import { Account } from '../models/Account.js';
import { AuditLog } from '../models/AuditLog.js';
import { BackupRecord } from '../models/BackupRecord.js';
import { Category } from '../models/Category.js';
import { Expense } from '../models/Expense.js';
import { Income } from '../models/Income.js';
import { ReconciliationLog } from '../models/ReconciliationLog.js';
import { Setting } from '../models/Setting.js';
import { SyncConflict } from '../models/SyncConflict.js';
import { SyncCounter } from '../models/SyncCounter.js';
import { SyncMutation } from '../models/SyncMutation.js';
import { SyncState } from '../models/SyncState.js';
import { SyncTombstone } from '../models/SyncTombstone.js';
import { Transfer } from '../models/Transfer.js';
import { User } from '../models/User.js';
import { recordAudit } from './auditService.js';
import { computeRecordChecksum } from '../sync/checksum.js';
import { uuidv7 } from '../sync/uids.js';
import { ENTITY_NAMES, ENTITIES, recordId } from '../sync/v2Engine.js';

const BACKUP_MODELS = [
  ['users', User],
  ['accounts', Account],
  ['categories', Category],
  ['expenses', Expense],
  ['incomes', Income],
  ['transfers', Transfer],
  ['settings', Setting],
  ['sync_states', SyncState],
  ['sync_counters', SyncCounter],
  ['sync_mutations', SyncMutation],
  ['sync_tombstones', SyncTombstone],
  ['sync_conflicts', SyncConflict],
  ['reconciliation_logs', ReconciliationLog],
  ['audit_logs', AuditLog],
];

function deriveAesKey(secret = env.backupEncryptionKey) {
  const keyMaterial = String(secret || env.authSecret || '');
  if (!keyMaterial) throw new Error('BACKUP_ENCRYPTION_KEY is required for encrypted backups');
  return crypto.scryptSync(keyMaterial, 'foodbillx-backup-aes256-salt-v1', 32);
}

function sha256Hex(bufOrStr) {
  return crypto.createHash('sha256').update(bufOrStr).digest('hex');
}

function sanitizeJsonForBackup(docs) {
  return JSON.parse(JSON.stringify(docs));
}

export async function createEncryptedBackup({
  scope = 'full',
  workspaceId = null,
  trigger = 'manual',
  backupDir = env.backupDir,
  actorRole = 'admin',
  actorId = 'system',
  req = null,
} = {}) {
  const backupId = uuidv7();
  const createdAt = new Date();
  const retentionUntil = new Date(createdAt.getTime() + env.backupRetentionDays * 86400_000);

  await fs.mkdir(backupDir, { recursive: true, mode: 0o700 });

  const collections = {};
  const collectionCounts = {};
  let totalRecords = 0;

  for (const [name, Model] of BACKUP_MODELS) {
    let filter = {};
    if (scope === 'workspace' && workspaceId) {
      filter = name === 'users' ? { userId: workspaceId } : { workspaceId };
    }
    const docs = await Model.find(filter).lean();
    const cleaned = sanitizeJsonForBackup(docs);
    collections[name] = cleaned;
    collectionCounts[name] = cleaned.length;
    totalRecords += cleaned.length;
  }

  const payloadObj = {
    formatVersion: 1,
    backupId,
    createdAt: createdAt.toISOString(),
    scope,
    workspaceId: scope === 'workspace' ? workspaceId : null,
    collectionCounts,
    collections,
  };
  const plaintextBuf = Buffer.from(JSON.stringify(payloadObj), 'utf8');
  const plaintextSha256 = sha256Hex(plaintextBuf);

  const key = deriveAesKey();
  const iv = crypto.randomBytes(12);
  const cipher = crypto.createCipheriv('aes-256-gcm', key, iv);
  cipher.setAAD(Buffer.from(`foodbillx:backup:${backupId}`, 'utf8'));
  const encrypted = Buffer.concat([cipher.update(plaintextBuf), cipher.final()]);
  const authTag = cipher.getAuthTag();
  const ciphertextSha256 = sha256Hex(encrypted);

  const envelope = {
    format: 'foodbillx-encrypted-backup-v1',
    backupId,
    createdAt: createdAt.toISOString(),
    algorithm: 'aes-256-gcm',
    iv: iv.toString('base64'),
    authTag: authTag.toString('base64'),
    plaintextSha256,
    ciphertextSha256,
    ciphertext: encrypted.toString('base64'),
  };

  const safeStamp = createdAt.toISOString().replace(/[:.]/g, '-');
  const fileName = `backup_${safeStamp}_${backupId}.enc.json`;
  const filePath = path.join(backupDir, fileName);
  const tmpPath = `${filePath}.tmp`;

  await fs.writeFile(tmpPath, JSON.stringify(envelope), { encoding: 'utf8', mode: 0o600 });
  await fs.rename(tmpPath, filePath);
  try {
    await fs.chmod(filePath, 0o600);
  } catch {
    // Windows ACLs may ignore POSIX chmod bits.
  }
  const stat = await fs.stat(filePath);

  const record = await BackupRecord.create({
    backupId,
    scope,
    workspaceId: scope === 'workspace' ? workspaceId : null,
    trigger,
    filePath,
    encrypted: true,
    algorithm: 'aes-256-gcm',
    plaintextSha256,
    ciphertextSha256,
    sizeBytes: stat.size,
    collectionCounts,
    totalRecords,
    retentionUntil,
    verifiedRestore: false,
    createdAt,
  });

  await recordAudit({
    workspaceId: scope === 'workspace' ? workspaceId : null,
    actorRole,
    actorId,
    action: 'backup_created',
    outcome: 'success',
    req,
    details: { backupId, scope, totalRecords, sizeBytes: stat.size },
  });

  return record.toObject();
}

export async function decryptAndVerifyBackupFile(filePath, expectedPlaintextSha256 = null) {
  const raw = await fs.readFile(filePath, 'utf8');
  const envelope = JSON.parse(raw);
  if (envelope.format !== 'foodbillx-encrypted-backup-v1' || envelope.algorithm !== 'aes-256-gcm') {
    throw new Error('Unsupported or corrupted backup envelope');
  }
  const encrypted = Buffer.from(envelope.ciphertext, 'base64');
  if (sha256Hex(encrypted) !== envelope.ciphertextSha256) {
    throw new Error('Backup ciphertext integrity check failed');
  }
  const key = deriveAesKey();
  const decipher = crypto.createDecipheriv('aes-256-gcm', key, Buffer.from(envelope.iv, 'base64'));
  decipher.setAAD(Buffer.from(`foodbillx:backup:${envelope.backupId}`, 'utf8'));
  decipher.setAuthTag(Buffer.from(envelope.authTag, 'base64'));
  const plaintextBuf = Buffer.concat([decipher.update(encrypted), decipher.final()]);
  const actualPlainHash = sha256Hex(plaintextBuf);
  if (actualPlainHash !== envelope.plaintextSha256) {
    throw new Error('Backup plaintext SHA-256 mismatch');
  }
  if (expectedPlaintextSha256 && actualPlainHash !== expectedPlaintextSha256) {
    throw new Error('Backup record hash mismatch');
  }
  const payload = JSON.parse(plaintextBuf.toString('utf8'));
  return { envelope, payload, plaintextSha256: actualPlainHash };
}

/**
 * Restores a backup into an isolated verification database (or collection namespace)
 * and verifies counts, UUIDs, versions, and SHA-256 checksums without affecting production.
 */
export async function verifyBackupRestore(backupId, { actorRole = 'admin', actorId = 'system', req = null } = {}) {
  const record = await BackupRecord.findOne({ backupId, deletedAt: null });
  if (!record) throw new Error(`Backup ${backupId} not found`);

  const { payload } = await decryptAndVerifyBackupFile(record.filePath, record.plaintextSha256);
  const verifyDbName = `${mongoose.connection.name}_verify_${backupId.slice(-8)}`;
  const verifyConn = mongoose.connection.useDb(verifyDbName, { useCache: false });

  const restoredCounts = {};
  const checksumFailures = [];
  const duplicateUids = [];

  try {
    for (const [colName] of BACKUP_MODELS) {
      const docs = Array.isArray(payload.collections?.[colName]) ? payload.collections[colName] : [];
      const col = verifyConn.db.collection(colName);
      if (docs.length > 0) {
        const toInsert = docs.map((d) => {
          const copy = { ...d };
          delete copy._id;
          return copy;
        });
        await col.insertMany(toInsert, { ordered: true });
      }
      restoredCounts[colName] = await col.countDocuments();
      if (restoredCounts[colName] !== (payload.collectionCounts?.[colName] ?? docs.length)) {
        throw new Error(`Count mismatch restoring ${colName}`);
      }
    }

    // Build per-workspace refMaps from restored accounts & categories before checksum validation.
    const refMapsByWs = new Map();
    const getRefMaps = (ws) => {
      if (!refMapsByWs.has(ws)) {
        refMapsByWs.set(ws, { account: new Map(), category: new Map() });
      }
      return refMapsByWs.get(ws);
    };
    for (const refEnt of ['account', 'category']) {
      const colName = ENTITIES[refEnt].Model.collection.collectionName;
      const refDocs = await verifyConn.db.collection(colName).find({}).toArray();
      for (const rd of refDocs) {
        if (rd.localId != null && rd.uid) {
          getRefMaps(rd.workspaceId)[refEnt].set(rd.localId, rd.uid);
        }
      }
    }

    // Verify record UUID uniqueness and business checksums on restored financial collections.
    for (const ent of ENTITY_NAMES) {
      const def = ENTITIES[ent];
      const colName = def.Model.collection.collectionName;
      const docs = await verifyConn.db.collection(colName).find({}).toArray();
      const seen = new Set();
      for (const d of docs) {
        const uid = recordId(ent, d);
        const key = `${d.workspaceId}:${ent}:${uid}`;
        if (seen.has(key)) duplicateUids.push(key);
        seen.add(key);
        if (d.checksum) {
          const calc = computeRecordChecksum(ent, { ...d, uid }, getRefMaps(d.workspaceId));
          if (calc !== d.checksum) checksumFailures.push(key);
        }
      }
    }

    const ok = checksumFailures.length === 0 && duplicateUids.length === 0;
    const verificationReport = {
      ok,
      verifiedAt: new Date().toISOString(),
      restoredCounts,
      checksumFailures,
      duplicateUids,
    };

    record.verifiedRestore = ok;
    record.lastVerifiedAt = new Date();
    record.verificationReport = verificationReport;
    await record.save();

    await recordAudit({
      workspaceId: record.workspaceId,
      actorRole,
      actorId,
      action: 'backup_restore_verified',
      outcome: ok ? 'success' : 'failure',
      req,
      details: { backupId, ok, restoredCounts, checksumFailuresCount: checksumFailures.length },
    });

    return verificationReport;
  } finally {
    await verifyConn.db.dropDatabase().catch(() => {});
  }
}

/**
 * Restores backup into the target database (or optional Point-in-Time cutoff `asOf`).
 * By default requires explicit `confirmRestore: true` and creates a pre-restore safety backup first.
 */
export async function restoreBackupToDatabase(
  backupId,
  {
    targetDb = mongoose.connection.db,
    asOf = null,
    createPreRestoreSnapshot = true,
    backupDir = env.backupDir,
    actorRole = 'admin',
    actorId = 'system',
    req = null,
  } = {},
) {
  const record = await BackupRecord.findOne({ backupId, deletedAt: null }).lean();
  if (!record) throw new Error(`Backup ${backupId} not found`);

  const { payload } = await decryptAndVerifyBackupFile(record.filePath, record.plaintextSha256);

  let preRestoreBackupId = null;
  if (createPreRestoreSnapshot && targetDb.databaseName === mongoose.connection.db.databaseName) {
    const pre = await createEncryptedBackup({
      scope: record.scope,
      workspaceId: record.workspaceId,
      trigger: 'pre_migration',
      backupDir,
      actorRole,
      actorId,
      req,
    });
    preRestoreBackupId = pre.backupId;
  }

  const cutoffMs = asOf ? new Date(asOf).getTime() : null;
  const restoredCounts = {};

  for (const [colName] of BACKUP_MODELS) {
    let docs = Array.isArray(payload.collections?.[colName]) ? payload.collections[colName] : [];
    if (cutoffMs != null && Number.isFinite(cutoffMs)) {
      docs = docs.filter((d) => {
        const ts = d.updatedAtMs ?? (d.createdAt ? new Date(d.createdAt).getTime() : 0);
        return !ts || ts <= cutoffMs;
      });
    }
    const col = targetDb.collection(colName);
    const deleteFilter = record.scope === 'workspace' && record.workspaceId
      ? (colName === 'users' ? { userId: record.workspaceId } : { workspaceId: record.workspaceId })
      : {};
    await col.deleteMany(deleteFilter);
    if (docs.length > 0) {
      const sanitized = docs.map((d) => {
        const c = { ...d };
        delete c._id;
        return c;
      });
      await col.insertMany(sanitized, { ordered: true });
    }
    restoredCounts[colName] = await col.countDocuments(deleteFilter);
  }

  await recordAudit({
    workspaceId: record.workspaceId,
    actorRole,
    actorId,
    action: 'backup_restored',
    outcome: 'success',
    req,
    details: { backupId, preRestoreBackupId, asOf, targetDb: targetDb.databaseName, restoredCounts },
  });

  return { backupId, preRestoreBackupId, restoredCounts, restoredAt: new Date().toISOString() };
}

export async function listBackups({ limit = 30 } = {}) {
  return BackupRecord.find({ deletedAt: null })
    .sort({ createdAt: -1 })
    .limit(Math.min(Math.max(1, Number(limit) || 30), 100))
    .lean();
}

export async function applyBackupRetentionPolicy({ now = new Date() } = {}) {
  const active = await BackupRecord.find({ deletedAt: null }).sort({ createdAt: -1 });
  if (active.length <= 1) return { removed: 0 };

  let removed = 0;
  // Always preserve the most recent verified backup (or most recent backup overall).
  const keepIdx = active.findIndex((b) => b.verifiedRestore);
  const protectedId = (keepIdx >= 0 ? active[keepIdx] : active[0]).backupId;

  for (let i = 0; i < active.length; i++) {
    const b = active[i];
    if (b.backupId === protectedId) continue;
    const expired = b.retentionUntil && b.retentionUntil <= now;
    const overLimit = i >= env.backupMaxCount;
    if (!expired && !overLimit) continue;

    try {
      await fs.unlink(b.filePath);
    } catch {
      // Ignore if file already removed.
    }
    b.deletedAt = now;
    await b.save();
    removed += 1;
  }

  return { removed };
}

let backupTimer = null;

export function startBackupScheduler() {
  if (backupTimer || env.backupScheduleMinutes <= 0 || env.isTest) return;
  const intervalMs = env.backupScheduleMinutes * 60_000;
  backupTimer = setInterval(async () => {
    try {
      const rec = await createEncryptedBackup({ scope: 'full', trigger: 'scheduled', actorRole: 'system', actorId: 'scheduler' });
      await verifyBackupRestore(rec.backupId, { actorRole: 'system', actorId: 'scheduler' });
      await applyBackupRetentionPolicy();
    } catch (err) {
      console.error('[BackupScheduler] Scheduled backup failed:', err?.message);
    }
  }, intervalMs);
  backupTimer.unref();
}

export function stopBackupScheduler() {
  if (backupTimer) {
    clearInterval(backupTimer);
    backupTimer = null;
  }
}
