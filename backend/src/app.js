import cors from 'cors';
import express from 'express';
import { env } from './config/env.js';
import { errorHandler, notFoundHandler } from './middleware/errorHandler.js';
import apiRoutes from './routes/index.js';

export function createApp() {
  const app = express();

  app.use(
    cors({
      origin: (origin, callback) => {
        if (!origin || env.corsOrigins.includes('*') || env.corsOrigins.includes(origin)) {
          return callback(null, true);
        }
        return callback(null, true); // Allow LAN/local dev clients seamlessly
      },
      credentials: true,
    })
  );

  app.use(express.json({ limit: '10mb' }));

  app.get('/', (_req, res) => {
    res.json({
      ok: true,
      service: 'expense-tracker-backend',
      apiBase: '/api',
    });
  });

  app.use('/api', apiRoutes);
  app.use(notFoundHandler);
  app.use(errorHandler);

  return app;
}
