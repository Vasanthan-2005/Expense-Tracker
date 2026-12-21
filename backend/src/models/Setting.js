import mongoose from 'mongoose';
import { syncTracking } from '../sync/syncTracking.js';

const settingSchema = new mongoose.Schema(
  {
    workspaceId: { type: String, required: true, default: 'default', index: true },
    key: { type: String, required: true },
    value: { type: String, default: '' },
    updatedAtMs: { type: Number, default: () => Date.now() },
  },
  {
    timestamps: true,
    collection: 'settings',
  }
);

settingSchema.index({ workspaceId: 1, key: 1 }, { unique: true });

settingSchema.plugin(syncTracking, { entity: 'setting', keyField: 'key' });

export const Setting = mongoose.model('Setting', settingSchema);
