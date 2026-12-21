import dotenv from 'dotenv';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);

dotenv.config({ path: path.resolve(__dirname, '../../.env'), quiet: true });

const nodeEnv = process.env.NODE_ENV || 'development';
const isProduction = nodeEnv === 'production';
const isTest = nodeEnv === 'test' || process.env.NODE_TEST_CONTEXT !== undefined;

const DEV_MASTER_ID = 'admin@expensetracker.com';
const DEV_MASTER_PASS = 'Master@1234';
const DEV_AUTH_SECRET = 'dev-only-insecure-auth-secret-change-me';
const DEV_BACKUP_KEY = 'dev-only-backup-encryption-key-change-me-32';
const KNOWN_WEAK_SECRETS = new Set([
  DEV_AUTH_SECRET,
  DEV_BACKUP_KEY,
  'replace-with-strong-random-secret',
  'expense_tracker_auth_secret_key_2026',
]);

function parseTrustProxy(raw) {
  if (raw === undefined || raw === '') return isProduction ? 1 : false;
  if (raw === 'true') return true;
  if (raw === 'false') return false;
  const asNum = Number(raw);
  return Number.isInteger(asNum) ? asNum : raw;
}

export const env = {
  nodeEnv,
  isProduction,
  isTest,
  port: Number(process.env.PORT || 5000),
  mongodbUri: process.env.MONGODB_URI || '',
  mongodbDb: process.env.MONGODB_DB || 'expense_tracker',
  corsOrigins: (process.env.CORS_ORIGINS || (isProduction ? '' : '*'))
    .split(',')
    .map((s) => s.trim().replace(/\/+$/, ''))
    .filter(Boolean),
  trustProxy: parseTrustProxy(process.env.TRUST_PROXY),
  defaultWorkspaceId: process.env.DEFAULT_WORKSPACE_ID || 'default',
  masterAdminId: process.env.MASTER_ADMIN_ID || (isProduction ? '' : DEV_MASTER_ID),
  masterAdminPass: process.env.MASTER_ADMIN_PASS || (isProduction ? '' : DEV_MASTER_PASS),
  authSecret: process.env.AUTH_SECRET || (isProduction ? '' : DEV_AUTH_SECRET),
  backupEncryptionKey: process.env.BACKUP_ENCRYPTION_KEY || (isProduction ? '' : DEV_BACKUP_KEY),
  backupDir: process.env.BACKUP_DIR || path.resolve(__dirname, '../../backups'),
  backupRetentionDays: Math.max(1, Number(process.env.BACKUP_RETENTION_DAYS || 30)),
  backupMaxCount: Math.max(1, Number(process.env.BACKUP_MAX_COUNT || 50)),
  backupScheduleMinutes: Math.max(0, Number(process.env.BACKUP_SCHEDULE_MINUTES || 0)),
  tombstoneRetentionDays: Math.max(7, Number(process.env.TOMBSTONE_RETENTION_DAYS || 90)),
};

/**
 * Throws if the configuration is unsafe for production. Called once at startup
 * so a misconfigured deploy fails loudly instead of running with guessable secrets.
 */
export function validateEnv(config = env) {
  const problems = [];
  if (!config.mongodbUri) problems.push('MONGODB_URI is required.');

  if (config.isProduction) {
    if (!config.authSecret || config.authSecret.length < 32 || KNOWN_WEAK_SECRETS.has(config.authSecret)) {
      problems.push('AUTH_SECRET must be a random string of at least 32 characters (e.g. `openssl rand -hex 32`).');
    }
    if (!config.masterAdminId) problems.push('MASTER_ADMIN_ID is required.');
    if (!config.masterAdminPass || config.masterAdminPass.length < 12 || config.masterAdminPass === DEV_MASTER_PASS) {
      problems.push('MASTER_ADMIN_PASS must be set to a strong password of at least 12 characters (not the example value).');
    }
    if (config.corsOrigins.length === 0) {
      problems.push('CORS_ORIGINS must list the admin website origin(s), e.g. https://admin.example.com.');
    }
    if (
      config.backupEncryptionKey &&
      (config.backupEncryptionKey.length < 32 || KNOWN_WEAK_SECRETS.has(config.backupEncryptionKey))
    ) {
      problems.push('BACKUP_ENCRYPTION_KEY must be at least 32 random characters when configured.');
    }
  }

  if (problems.length > 0) {
    const err = new Error(`Invalid configuration:\n  - ${problems.join('\n  - ')}`);
    err.code = 'INVALID_CONFIG';
    throw err;
  }

  if (!config.isProduction && !config.isTest && config.authSecret === DEV_AUTH_SECRET) {
    console.warn('[Config] Using development AUTH_SECRET / master credentials. Never use these in production.');
  }
}
