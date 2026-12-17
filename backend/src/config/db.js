import dns from 'node:dns';
import mongoose from 'mongoose';
import { env } from './env.js';

let connectPromise = null;

async function connectOnce() {
  const connectOpts = {
    dbName: env.mongodbDb,
    serverSelectionTimeoutMS: 10000,
  };
  try {
    await mongoose.connect(env.mongodbUri, connectOpts);
  } catch (err) {
    // On some Windows networks Node c-ares refuses local SRV queries while public DNS succeeds.
    if (err?.syscall === 'querySrv' && err?.code === 'ECONNREFUSED') {
      dns.setServers(['8.8.8.8', '1.1.1.1']);
      await mongoose.connect(env.mongodbUri, connectOpts);
    } else {
      throw err;
    }
  }
}

export async function connectDatabase() {
  if (mongoose.connection.readyState === 1) {
    return mongoose.connection;
  }
  if (!env.mongodbUri) {
    throw new Error('MONGODB_URI is not configured in backend/.env');
  }
  connectPromise ??= connectOnce().finally(() => {
    connectPromise = null;
  });
  await connectPromise;
  return mongoose.connection;
}

/**
 * Keeps retrying the initial connection with capped exponential backoff.
 * (After the first successful connect the driver reconnects on its own.)
 */
export async function connectDatabaseWithRetry({ maxDelayMs = 30000, onError } = {}) {
  let attempt = 0;
  for (;;) {
    try {
      return await connectDatabase();
    } catch (error) {
      attempt += 1;
      onError?.(error, attempt);
      const delay = Math.min(maxDelayMs, 1000 * 2 ** Math.min(attempt, 5));
      await new Promise((resolve) => setTimeout(resolve, delay));
    }
  }
}

export async function disconnectDatabase() {
  if (mongoose.connection.readyState !== 0) {
    await mongoose.disconnect();
  }
}

export function getDatabaseHealth() {
  const states = {
    0: 'disconnected',
    1: 'connected',
    2: 'connecting',
    3: 'disconnecting',
  };
  const readyState = mongoose.connection.readyState;
  return {
    readyState,
    status: states[readyState] || 'unknown',
    dbName: mongoose.connection.name || env.mongodbDb,
  };
}
