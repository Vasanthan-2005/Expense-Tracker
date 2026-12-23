import { createApp } from './app.js';
import { connectDatabaseWithRetry, disconnectDatabase } from './config/db.js';
import { env, validateEnv } from './config/env.js';
import { startBackupScheduler, stopBackupScheduler } from './services/backupService.js';
import { removeAllDeletedRecords } from './sync/v2Engine.js';

function logDbError(error, attempt) {
  console.error(`[MongoDB] Connection attempt ${attempt} failed: ${error.message}`);
  if (error?.code === 8000 || String(error?.message).includes('bad auth')) {
    console.error(
      '[MongoDB] Atlas rejected the username/password. Check Security -> Database Access in MongoDB Atlas ' +
        '(URL-encode special password characters like @, #, $, :) then update MONGODB_URI.'
    );
  }
}

function bootstrap() {
  try {
    validateEnv();
  } catch (error) {
    console.error(`[Config] ${error.message}`);
    process.exit(1);
  }

  const app = createApp();
  const server = app.listen(env.port, '0.0.0.0', () => {
    console.log(`[Server] Expense Tracker API listening on port ${env.port} (${env.nodeEnv})`);
  });
  // Slightly above typical load-balancer idle timeouts to avoid spurious 502s.
  server.keepAliveTimeout = 65_000;
  server.headersTimeout = 66_000;

  // Start serving immediately (health checks pass, DB routes answer 503) while the DB connects.
  connectDatabaseWithRetry({ onError: logDbError }).then(() => {
    console.log(`[MongoDB] Connected to database "${env.mongodbDb}"`);
    startBackupScheduler();
    removeAllDeletedRecords()
      .then((n) => n > 0 && console.log(`[Sync] Moved ${n} deleted record(s) to sync_tombstones`))
      .catch((error) => console.error(`[Sync] Could not move deleted records: ${error.message}`));
  });

  let shuttingDown = false;
  const shutdown = (signal) => {
    if (shuttingDown) return;
    shuttingDown = true;
    console.log(`[Server] ${signal} received, shutting down gracefully...`);
    stopBackupScheduler();
    const forceExit = setTimeout(() => process.exit(1), 10_000);
    forceExit.unref();
    server.close(async () => {
      try {
        await disconnectDatabase();
      } finally {
        process.exit(0);
      }
    });
  };

  process.on('SIGINT', () => shutdown('SIGINT'));
  process.on('SIGTERM', () => shutdown('SIGTERM'));
  process.on('unhandledRejection', (reason) => {
    console.error('[Process] Unhandled promise rejection:', reason);
  });
  process.on('uncaughtException', (error) => {
    console.error('[Process] Uncaught exception, exiting:', error);
    process.exit(1);
  });
}

bootstrap();
