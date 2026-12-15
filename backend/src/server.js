import { createApp } from './app.js';
import { connectDatabase } from './config/db.js';
import { env } from './config/env.js';

async function bootstrap() {
  try {
    await connectDatabase();
    console.log(`[MongoDB] Connected to database "${env.mongodbDb}"`);
  } catch (error) {
    console.error('[MongoDB] Initial connection failed:', error.message);
    if (error?.code === 8000 || String(error?.message).includes('bad auth')) {
      console.error(
        '[MongoDB] Atlas rejected the username/password in backend/.env. ' +
          'Check Security -> Database Access in MongoDB Atlas (and URL-encode special password characters like @, #, $, :) then update MONGODB_URI.'
      );
    }
  }

  const app = createApp();
  const server = app.listen(env.port, '0.0.0.0', () => {
    console.log(`[Server] Expense Tracker API listening on http://0.0.0.0:${env.port}`);
  });

  const shutdown = async () => {
    server.close(() => process.exit(0));
  };

  process.on('SIGINT', shutdown);
  process.on('SIGTERM', shutdown);
}

bootstrap();
