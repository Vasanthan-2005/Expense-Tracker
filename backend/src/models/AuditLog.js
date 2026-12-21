import mongoose from 'mongoose';

/** Immutable security, auth, sync, and data-governance audit trail. Never stores tokens or secrets. */
const auditLogSchema = new mongoose.Schema(
  {
    auditId: { type: String, required: true, unique: true },
    workspaceId: { type: String, default: null, index: true },
    actorRole: { type: String, enum: ['user', 'admin', 'system', 'anonymous'], required: true },
    actorId: { type: String, default: null },
    action: { type: String, required: true, index: true },
    outcome: { type: String, enum: ['success', 'failure', 'denied', 'conflict'], required: true },
    entity: { type: String, default: null },
    recordUid: { type: String, default: null },
    ipAddress: { type: String, default: null },
    details: { type: mongoose.Schema.Types.Mixed, default: {} },
    createdAt: { type: Date, default: () => new Date(), index: true },
  },
  {
    collection: 'audit_logs',
  },
);

auditLogSchema.index({ workspaceId: 1, createdAt: -1 });
auditLogSchema.index({ action: 1, createdAt: -1 });

export const AuditLog = mongoose.model('AuditLog', auditLogSchema);
