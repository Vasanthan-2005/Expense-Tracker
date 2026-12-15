import mongoose from 'mongoose';

const syncStateSchema = new mongoose.Schema(
  {
    workspaceId: { type: String, required: true, unique: true, default: 'default' },
    lastPushAt: { type: Date, default: null },
    totalBatchesProcessed: { type: Number, default: 0 },
    totalItemsProcessed: { type: Number, default: 0 },
    lastClientPlatform: { type: String, default: 'mobile' },
  },
  {
    timestamps: true,
    collection: 'sync_states',
  }
);

export const SyncState = mongoose.model('SyncState', syncStateSchema);
