import mongoose from 'mongoose';

const syncStateSchema = new mongoose.Schema(
  {
    workspaceId: { type: String, required: true, unique: true, default: 'default' },
    lastPushAt: { type: Date, default: null },
    lastVerifiedAt: { type: Date, default: null },
    lastFullReconciliationAt: { type: Date, default: null },
    lastReconciliationStatus: { type: String, default: 'unverified' },
    totalBatchesProcessed: { type: Number, default: 0 },
    totalItemsProcessed: { type: Number, default: 0 },
    verifiedRecordsCount: { type: Number, default: 0 },
    openConflictsCount: { type: Number, default: 0 },
    lastClientPlatform: { type: String, default: 'mobile' },
    migrationStatus: { type: String, default: 'not_started' },
    migrationTotalIdentified: { type: Number, default: 0 },
    migrationMigratedCount: { type: Number, default: 0 },
    migrationVerifiedCount: { type: Number, default: 0 },
  },
  {
    timestamps: true,
    collection: 'sync_states',
  }
);

export const SyncState = mongoose.model('SyncState', syncStateSchema);
