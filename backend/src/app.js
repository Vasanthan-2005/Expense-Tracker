import cors from 'cors';
import express from 'express';
import helmet from 'helmet';
import { env } from './config/env.js';
import { errorHandler, notFoundHandler } from './middleware/errorHandler.js';
import { createApiRouter } from './routes/index.js';

export function createApp() {
  const app = express();

  app.disable('x-powered-by');
  // Behind Render / a load balancer the client IP arrives in X-Forwarded-For;
  // rate limiting is per-IP, so this must be configured correctly.
  app.set('trust proxy', env.trustProxy);

  app.use(helmet());

  app.use(
    cors({
      origin: (origin, callback) => {
        // Native mobile clients and server-to-server calls send no Origin header.
        if (!origin || env.corsOrigins.includes('*') || env.corsOrigins.includes(origin)) {
          return callback(null, true);
        }
        return callback(null, false);
      },
      methods: ['GET', 'POST', 'PUT', 'PATCH', 'DELETE'],
      allowedHeaders: ['Content-Type', 'Authorization', 'X-Auth-Token', 'X-Idempotency-Key'],
      maxAge: 600,
    })
  );

  app.use(express.json({ limit: '2mb' }));

  app.get('/', (_req, res) => {
    res.json({ ok: true, service: 'expense-tracker-backend', apiBase: '/api' });
  });

  app.use('/api', createApiRouter());
  app.use(notFoundHandler);
  app.use(errorHandler);

  return app;
}
