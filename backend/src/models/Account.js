import mongoose from 'mongoose';
import { syncTracking } from '../sync/syncTracking.js';

const accountSchema = new mongoose.Schema(
  {
    workspaceId: { type: String, required: true, default: 'default', index: true },
    localId: { type: Number, required: true },
    name: { type: String, required: true, trim: true },
    openingBalance: { type: Number, required: true, default: 0 },
    iconCode: { type: Number, required: true, default: 0xe040 },
    iconFontFamily: { type: String, default: 'MaterialIcons' },
    colorValue: { type: Number, required: true, default: 0xff6366f1 },
    isDefault: { type: Boolean, required: true, default: false },
    balanceMode: {
      type: String,
      enum: ['overall', 'monthly'],
      default: 'overall',
    },
    isCreditCard: { type: Boolean, required: true, default: false },
    createdAtMs: { type: Number, default: () => Date.now() },
    updatedAtMs: { type: Number, default: () => Date.now() },
  },
  {
    timestamps: true,
    collection: 'accounts',
  }
);

accountSchema.index({ workspaceId: 1, localId: 1 }, { unique: true });

accountSchema.plugin(syncTracking, { entity: 'account' });

export const Account = mongoose.model('Account', accountSchema);
