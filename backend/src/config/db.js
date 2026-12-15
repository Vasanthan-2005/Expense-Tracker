import dns from 'node:dns';
import mongoose from 'mongoose';
import { env } from './env.js';

let isConnecting = false;

export async function connectDatabase() {
  if (mongoose.connection.readyState === 1) {
    return mongoose.connection;
  }
  if (!env.mongodbUri) {
    throw new Error('MONGODB_URI is not configured in backend/.env');
  }
  if (isConnecting) {
    return mongoose.connection;
  }

  isConnecting = true;
  const connectOpts = {
    dbName: env.mongodbDb,
    serverSelectionTimeoutMS: 10000,
  };

  try {
    try {
      await mongoose.connect(env.mongodbUri, connectOpts);
    } catch (err) {
      // On some Windows networks Node c-ares refuses local SRV queries while public DNS succeeds
      if (err?.syscall === 'querySrv' && err?.code === 'ECONNREFUSED') {
        dns.setServers(['8.8.8.8', '1.1.1.1']);
        await mongoose.connect(env.mongodbUri, connectOpts);
      } else {
        throw err;
      }
    }
    return mongoose.connection;
  } finally {
    isConnecting = false;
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
    host: mongoose.connection.host || null,
  };
}
