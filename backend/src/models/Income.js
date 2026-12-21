import mongoose from 'mongoose';
import { syncTracking } from '../sync/syncTracking.js';

const incomeSchema = new mongoose.Schema(
  {
    workspaceId: { type: String, required: true, default: 'default', index: true },
    localId: { type: Number, required: true },
    amount: { type: Number, required: true, min: 1 },
    accountId: { type: Number, required: true, index: true },
    categoryId: { type: Number, default: null },
    accountUid: { type: String, default: null, index: true },
    categoryUid: { type: String, default: null, index: true },
    sourceOrNote: { type: String, default: '' },
    date: { type: String, required: true, index: true },
    time: { type: String, required: true, default: '00:00' },
    createdAtMs: { type: Number, default: () => Date.now() },
    updatedAtMs: { type: Number, default: () => Date.now() },
  },
  {
    timestamps: true,
    collection: 'incomes',
  }
);

incomeSchema.index({ workspaceId: 1, localId: 1 }, { unique: true });
incomeSchema.index({ workspaceId: 1, date: -1, time: -1 });

incomeSchema.plugin(syncTracking, { entity: 'income' });

export const Income = mongoose.model('Income', incomeSchema);
