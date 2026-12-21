import mongoose from 'mongoose';

/** Tracks encrypted automated/manual backups and restoration verification status. */
const backupRecordSchema = new mongoose.Schema(
  {
    backupId: { type: String, required: true, unique: true },
    scope: { type: String, enum: ['full', 'workspace'], default: 'full' },
    workspaceId: { type: String, default: null, index: true },
    trigger: { type: String, enum: ['scheduled', 'manual', 'pre_migration'], default: 'manual' },
    filePath: { type: String, required: true },
    encrypted: { type: Boolean, default: true },
    algorithm: { type: String, default: 'aes-256-gcm' },
    plaintextSha256: { type: String, required: true },
    ciphertextSha256: { type: String, required: true },
    sizeBytes: { type: Number, required: true },
    collectionCounts: { type: mongoose.Schema.Types.Mixed, default: {} },
    totalRecords: { type: Number, default: 0 },
    retentionUntil: { type: Date, required: true, index: true },
    verifiedRestore: { type: Boolean, default: false },
    lastVerifiedAt: { type: Date, default: null },
    verificationReport: { type: mongoose.Schema.Types.Mixed, default: null },
    deletedAt: { type: Date, default: null },
    createdAt: { type: Date, default: () => new Date(), index: true },
  },
  {
    collection: 'backup_records',
  },
);

export const BackupRecord = mongoose.model('BackupRecord', backupRecordSchema);
