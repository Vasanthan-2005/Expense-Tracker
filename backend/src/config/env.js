import dotenv from 'dotenv';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);

dotenv.config({ path: path.resolve(__dirname, '../../.env') });

export const env = {
  port: Number(process.env.PORT || 5000),
  mongodbUri: process.env.MONGODB_URI || '',
  mongodbDb: process.env.MONGODB_DB || 'expense_tracker',
  corsOrigins: (process.env.CORS_ORIGINS || '*')
    .split(',')
    .map((s) => s.trim())
    .filter(Boolean),
  defaultWorkspaceId: process.env.DEFAULT_WORKSPACE_ID || 'default',
  masterAdminId: process.env.MASTER_ADMIN_ID || 'admin@expensetracker.com',
  masterAdminPass: process.env.MASTER_ADMIN_PASS || 'Master@1234',
  authSecret: process.env.AUTH_SECRET || 'expense_tracker_auth_secret_key_2026',
};
