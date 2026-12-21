// Starts the real backend on an in-memory MongoDB for client integration tests.
// Prints one JSON line {"baseUrl": ...} and runs until stdin closes or it is killed.
process.env.NODE_ENV = 'test';
process.env.AUTH_SECRET ||= 'test-only-auth-secret-0123456789abcdef';
process.env.MASTER_ADMIN_ID ||= 'test-admin@example.com';
process.env.MASTER_ADMIN_PASS ||= 'test-only-master-pass';
process.env.MONGODB_URI = 'mongodb://127.0.0.1:1/unused';
// Use the mongod binary already cached by the backend's own test suite.
const { fileURLToPath } = await import('node:url');
const path = await import('node:path');
process.env.MONGOMS_DOWNLOAD_DIR ||= path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../../node_modules/.cache/mongodb-memory-server');
const { MongoMemoryServer } = await import('mongodb-memory-server');
const { env } = await import('../../src/config/env.js');
const { connectDatabase, disconnectDatabase } = await import('../../src/config/db.js');
const { createApp } = await import('../../src/app.js');
const mongod = await MongoMemoryServer.create({ instance: { launchTimeout: 60000 } });
env.mongodbUri = mongod.getUri();
await connectDatabase();
const server = createApp().listen(0, '127.0.0.1', () => {
  console.log(JSON.stringify({ baseUrl: `http://127.0.0.1:${server.address().port}` }));
});
const stop = async () => {
  server.closeAllConnections?.();
  server.close();
  await disconnectDatabase().catch(() => {});
  await mongod.stop().catch(() => {});
  process.exit(0);
};
process.stdin.on('end', stop);
process.stdin.resume();
process.on('SIGTERM', stop);
process.on('SIGINT', stop);
