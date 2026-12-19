import mongoose from 'mongoose';

/** Records a deletion so v2 clients can remove the record on their devices. */
const syncTombstoneSchema = new mongoose.Schema(
  {
    workspaceId: { type: String, required: true },
    entity: { type: String, required: true },
    uid: { type: String, required: true },
    localId: { type: Number, default: null },
    version: { type: Number, default: 1 },
    deletedAt: { type: Date, required: true },
    syncUpdatedAt: { type: Date, required: true },
    // Full copy of the deleted record, so any deletion can be recovered.
    snapshot: { type: mongoose.Schema.Types.Mixed, default: null },
  },
  { collection: 'sync_tombstones' },
);

syncTombstoneSchema.index({ workspaceId: 1, entity: 1, uid: 1 }, { unique: true });
syncTombstoneSchema.index({ workspaceId: 1, syncUpdatedAt: 1, _id: 1 });

export const SyncTombstone = mongoose.model('SyncTombstone', syncTombstoneSchema);
