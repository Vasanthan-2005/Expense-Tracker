import mongoose from 'mongoose';

/**
 * Stores competing financial record versions when optimistic concurrency detects
 * concurrent modifications. Never silently overwrites either version.
 */
const syncConflictSchema = new mongoose.Schema(
  {
    workspaceId: { type: String, required: true, index: true },
    conflictId: { type: String, required: true },
    entity: { type: String, required: true },
    uid: { type: String, required: true },
    mutationId: { type: String, required: true },
    reason: { type: String, required: true, default: 'version_conflict' },
    status: {
      type: String,
      enum: ['open', 'resolved_keep_local', 'resolved_keep_cloud', 'resolved_keep_both', 'resolved_merged'],
      default: 'open',
      index: true,
    },
    localVersion: { type: Number, required: true },
    localChecksum: { type: String, default: '' },
    localUpdatedAtMs: { type: Number, default: 0 },
    localData: { type: mongoose.Schema.Types.Mixed, required: true },
    serverVersion: { type: Number, required: true },
    serverChecksum: { type: String, default: '' },
    serverUpdatedAtMs: { type: Number, default: 0 },
    serverData: { type: mongoose.Schema.Types.Mixed, required: true },
    serverDeleted: { type: Boolean, default: false },
    resolutionNotes: { type: String, default: '' },
    resolvedBy: { type: String, default: null },
    resolvedAt: { type: Date, default: null },
  },
  {
    timestamps: true,
    collection: 'sync_conflicts',
  },
);

syncConflictSchema.index({ workspaceId: 1, conflictId: 1 }, { unique: true });
syncConflictSchema.index({ workspaceId: 1, entity: 1, uid: 1, status: 1 });

export const SyncConflict = mongoose.model('SyncConflict', syncConflictSchema);
