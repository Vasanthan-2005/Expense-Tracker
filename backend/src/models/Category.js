import mongoose from 'mongoose';
import { syncTracking } from '../sync/syncTracking.js';

const categorySchema = new mongoose.Schema(
  {
    workspaceId: { type: String, required: true, default: 'default', index: true },
    localId: { type: Number, required: true },
    name: { type: String, required: true, trim: true },
    iconCode: { type: Number, required: true, default: 0xe3f4 },
    iconFontFamily: { type: String, default: 'MaterialIcons' },
    colorValue: { type: Number, required: true, default: 0xff607d8b },
    isDefault: { type: Boolean, required: true, default: false },
    monthlyBudget: { type: Number, default: null },
    sortOrder: { type: Number, required: true, default: 0 },
    type: {
      type: String,
      enum: ['expense', 'income'],
      default: 'expense',
    },
    createdAtMs: { type: Number, default: () => Date.now() },
    updatedAtMs: { type: Number, default: () => Date.now() },
  },
  {
    timestamps: true,
    collection: 'categories',
  }
);

categorySchema.index({ workspaceId: 1, localId: 1 }, { unique: true });

categorySchema.plugin(syncTracking, { entity: 'category' });

export const Category = mongoose.model('Category', categorySchema);
