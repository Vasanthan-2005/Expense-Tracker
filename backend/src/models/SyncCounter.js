import mongoose from 'mongoose';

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
 * the small autoincrement ids older phone app versions still write via v1 sync.
 */
export const SERVER_LOCAL_ID_BASE = 1_000_000;

export async function nextLocalId(Model, entity, workspaceId) {
  const existing = await SyncCounter.findOne({ workspaceId, entity }).lean();
  if (!existing) {
    const top = await Model.findOne({ workspaceId }).sort({ localId: -1 }).select('localId').lean();
    const start = Math.max(SERVER_LOCAL_ID_BASE, (top?.localId ?? 0) + 1) - 1;
    await SyncCounter.updateOne(
      { workspaceId, entity },
      { $max: { seq: start } },
      { upsert: true },
    ).catch((err) => {
      if (err?.code !== 11000) throw err; // concurrent first use: the other insert wins
    });
  }
  const doc = await SyncCounter.findOneAndUpdate(
    { workspaceId, entity },
    { $inc: { seq: 1 } },
    { returnDocument: 'after' },
  ).lean();
  return doc.seq;
}
