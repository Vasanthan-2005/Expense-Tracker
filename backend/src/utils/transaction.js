import mongoose from 'mongoose';

let topologySupportsTransactions = null;

export function resetTransactionSupportCache() {
  topologySupportsTransactions = null;
}

function isStandaloneError(err) {
  const msg = String(err?.message || '');
  return (
    err?.code === 20 ||
    err?.codeName === 'IllegalOperation' ||
    msg.includes('Transaction numbers are only allowed on a replica set member or mongos')
  );
}

/**
 * Executes `fn(session)` inside a MongoDB ACID transaction when supported by the
 * connected cluster (Atlas, ReplicaSet, MongoMemoryReplSet). Falls back to
 * non-transactional execution only on standalone single-node MongoDB.
 */
export async function runInTransaction(fn) {
  if (topologySupportsTransactions === false) {
    return fn(null);
  }

  const session = await mongoose.startSession();
  try {
    let result;
    await session.withTransaction(
      async () => {
        result = await fn(session);
      },
      {
        readConcern: { level: 'majority' },
        writeConcern: { w: 'majority' },
      },
    );
    topologySupportsTransactions = true;
    return result;
  } catch (err) {
    if (isStandaloneError(err)) {
      topologySupportsTransactions = false;
      return fn(null);
    }
    throw err;
  } finally {
    await session.endSession();
  }
}

export function sessionOpts(session, extra = {}) {
  return session ? { ...extra, session } : extra;
}
