import mongoose from 'mongoose';

/** Persistent history of bidirectional reconciliation runs per workspace. */
const reconciliationLogSchema = new mongoose.Schema(
  {
    reconciliationId: { type: String, required: true, unique: true },
    workspaceId: { type: String, required: true, index: true },
    status: {
      type: String,
      enum: ['healthy', 'repaired', 'attention_required', 'failed'],
      required: true,
    },
    localCount: { type: Number, default: 0 },
    cloudCount: { type: Number, default: 0 },
    verifiedCount: { type: Number, default: 0 },
    missingInCloud: { type: Number, default: 0 },
    missingLocally: { type: Number, default: 0 },
    versionMismatches: { type: Number, default: 0 },
    checksumMismatches: { type: Number, default: 0 },
    ownershipMismatches: { type: Number, default: 0 },
    missingRelationships: { type: Number, default: 0 },
    duplicateRecords: { type: Number, default: 0 },
    pendingCount: { type: Number, default: 0 },
    failedCount: { type: Number, default: 0 },
    openConflicts: { type: Number, default: 0 },
    autoRepairedCount: { type: Number, default: 0 },
    discrepancies: { type: [mongoose.Schema.Types.Mixed], default: [] },
    startedAt: { type: Date, required: true },
    completedAt: { type: Date, required: true },
  },
  {
    collection: 'reconciliation_logs',
  },
);

reconciliationLogSchema.index({ workspaceId: 1, completedAt: -1 });

export const ReconciliationLog = mongoose.model('ReconciliationLog', reconciliationLogSchema);
