import mongoose from 'mongoose';
import { sessionOpts } from '../utils/transaction.js';

/** Per-workspace, per-entity counter for server-assigned localIds. */
const syncCounterSchema = new mongoose.Schema(
  {
    workspaceId: { type: String, required: true },
    entity: { type: String, required: true },
    seq: { type: Number, required: true, default: 0 },
  },
  { collection: 'sync_counters' },
);

syncCounterSchema.index({ workspaceId: 1, entity: 1 }, { unique: true });

export const SyncCounter = mongoose.model('SyncCounter', syncCounterSchema);

/**
 * Server-assigned localIds start at 1,000,000 so they can never collide with
 * the small autoincrement ids phone SQLite rows assign.
 */
export const SERVER_LOCAL_ID_BASE = 1_000_000;

export async function nextLocalId(Model, entity, workspaceId, session = null) {
  return reserveLocalIds(Model, entity, workspaceId, 1, session);
}

/** Reserves `count` consecutive localIds and returns the first. */
export async function reserveLocalIds(Model, entity, workspaceId, count, session = null) {
  const existing = await SyncCounter.findOne({ workspaceId, entity }, null, sessionOpts(session)).lean();
  if (!existing) {
    const top = await Model.findOne({ workspaceId }, null, sessionOpts(session))
      .sort({ localId: -1 })
      .select('localId')
      .lean();
    const start = Math.max(SERVER_LOCAL_ID_BASE, (top?.localId ?? 0) + 1) - 1;
    await SyncCounter.updateOne(
      { workspaceId, entity },
      { $max: { seq: start } },
      sessionOpts(session, { upsert: true }),
    ).catch((err) => {
      if (err?.code !== 11000) throw err;
    });
  }
  const doc = await SyncCounter.findOneAndUpdate(
    { workspaceId, entity },
    { $inc: { seq: count } },
    sessionOpts(session, { returnDocument: 'after', upsert: true }),
  ).lean();
  return doc.seq - count + 1;
}
