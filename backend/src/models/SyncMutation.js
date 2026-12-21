import mongoose from 'mongoose';

/**
 * Stored outcome of every v2 mutation, keyed by the client-generated mutationId
 * (idempotency key, distinct from record uid). Retried submissions return the same result.
 */
const syncMutationSchema = new mongoose.Schema(
  {
    workspaceId: { type: String, required: true },
    mutationId: { type: String, required: true },
    batchKey: { type: String, default: null },
    entity: { type: String, default: null },
    uid: { type: String, default: null },
    op: { type: String, default: null },
    result: { type: mongoose.Schema.Types.Mixed, required: true },
    createdAt: { type: Date, default: () => new Date() },
  },
  { collection: 'sync_mutations' },
);

syncMutationSchema.index({ workspaceId: 1, mutationId: 1 }, { unique: true });
syncMutationSchema.index({ workspaceId: 1, batchKey: 1 }, { sparse: true });
syncMutationSchema.index({ createdAt: 1 }, { expireAfterSeconds: 365 * 86400 });

export const SyncMutation = mongoose.model('SyncMutation', syncMutationSchema);
