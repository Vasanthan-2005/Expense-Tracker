import mongoose from 'mongoose';
import { syncTracking } from '../sync/syncTracking.js';

const transferSchema = new mongoose.Schema(
  {
    workspaceId: { type: String, required: true, default: 'default', index: true },
    localId: { type: Number, required: true },
    amount: { type: Number, required: true, min: 1 },
    fromAccountId: { type: Number, required: true, index: true },
    toAccountId: { type: Number, required: true, index: true },
    fromAccountUid: { type: String, default: null, index: true },
    toAccountUid: { type: String, default: null, index: true },
    note: { type: String, default: '' },
    date: { type: String, required: true, index: true },
    time: { type: String, required: true, default: '00:00' },
    createdAtMs: { type: Number, default: () => Date.now() },
    updatedAtMs: { type: Number, default: () => Date.now() },
  },
  {
    timestamps: true,
    collection: 'transfers',
  }
);

transferSchema.index({ workspaceId: 1, localId: 1 }, { unique: true });
transferSchema.index({ workspaceId: 1, date: -1, time: -1 });

transferSchema.plugin(syncTracking, { entity: 'transfer' });

export const Transfer = mongoose.model('Transfer', transferSchema);
