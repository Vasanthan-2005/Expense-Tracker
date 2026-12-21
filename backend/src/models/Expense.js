import mongoose from 'mongoose';
import { syncTracking } from '../sync/syncTracking.js';

const expenseSchema = new mongoose.Schema(
  {
    workspaceId: { type: String, required: true, default: 'default', index: true },
    localId: { type: Number, required: true },
    amount: { type: Number, required: true, min: 1 },
    categoryId: { type: Number, required: true, index: true },
    accountId: { type: Number, default: 2, index: true },
    categoryUid: { type: String, default: null, index: true },
    accountUid: { type: String, default: null, index: true },
    note: { type: String, default: '' },
    date: { type: String, required: true, index: true },
    time: { type: String, required: true, default: '00:00' },
    createdAtMs: { type: Number, default: () => Date.now() },
    updatedAtMs: { type: Number, default: () => Date.now() },
  },
  {
    timestamps: true,
    collection: 'expenses',
  }
);

expenseSchema.index({ workspaceId: 1, localId: 1 }, { unique: true });
expenseSchema.index({ workspaceId: 1, date: -1, time: -1 });

expenseSchema.plugin(syncTracking, { entity: 'expense' });

export const Expense = mongoose.model('Expense', expenseSchema);
