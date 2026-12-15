import mongoose from 'mongoose';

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

export const Setting = mongoose.model('Setting', settingSchema);
