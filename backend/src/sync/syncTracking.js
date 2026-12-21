import { SyncTombstone } from '../models/SyncTombstone.js';
import { uuidv7 } from './uids.js';
import { sessionOpts } from '../utils/transaction.js';

const UPDATE_OPS = ['findOneAndUpdate', 'updateOne', 'updateMany', 'findOneAndReplace', 'replaceOne'];

function isOperatorUpdate(update) {
  return update && Object.keys(update).some((k) => k.startsWith('$'));
}

/** Adds tracking stamps to an update document in place. */
export function stampUpdate(update, { uidFromKey = false } = {}) {
  if (!update || Array.isArray(update)) return update;
  const now = new Date();
  if (!isOperatorUpdate(update)) {
    update.syncUpdatedAt = now;
    update.version = (Number(update.version) || 0) + 1;
    if (!update.uid && !uidFromKey) update.uid = uuidv7();
    if (update.isDeleted === undefined) update.isDeleted = false;
    return update;
  }
  update.$set = { ...(update.$set || {}), syncUpdatedAt: now };
  const explicitVersion = update.$set.version !== undefined;
  if (!explicitVersion) update.$inc = { ...(update.$inc || {}), version: 1 };
  const setsUid = update.$set.uid !== undefined || update.$setOnInsert?.uid !== undefined;
  if (!setsUid && !uidFromKey) {
    update.$setOnInsert = { ...(update.$setOnInsert || {}), uid: uuidv7() };
  }
  if (update.$set.isDeleted === undefined && update.$setOnInsert?.isDeleted === undefined) {
    update.$setOnInsert = { ...(update.$setOnInsert || {}), isDeleted: false };
  }
  if (update.$setOnInsert) {
    for (const k of Object.keys(update.$setOnInsert)) {
      if (k in update.$set) delete update.$setOnInsert[k];
    }
  }
  return update;
}

export function syncTracking(schema, { entity, keyField = null } = {}) {
  const uidFromKey = Boolean(keyField);
  schema.add({
    uid: { type: String, default: undefined },
    version: { type: Number, default: 0 },
    checksum: { type: String, default: '' },
    syncUpdatedAt: { type: Date, default: undefined },
    lastMutationId: { type: String, default: undefined },
    isDeleted: { type: Boolean, default: false, index: true },
    deletedAt: { type: Date, default: null },
    deletedBy: { type: String, default: null },
    deletionReason: { type: String, default: null },
    retentionUntil: { type: Date, default: null },
  });
  schema.index({ workspaceId: 1, syncUpdatedAt: 1, _id: 1 });
  schema.index({ workspaceId: 1, isDeleted: 1 });
  if (!uidFromKey) {
    schema.index(
      { workspaceId: 1, uid: 1 },
      { unique: true, partialFilterExpression: { uid: { $type: 'string' } } },
    );
  }

  schema.pre('save', function () {
    this.syncUpdatedAt = new Date();
    this.version = (this.version || 0) + 1;
    if (!this.uid && !uidFromKey) this.uid = uuidv7();
    if (this.isDeleted === undefined) this.isDeleted = false;
  });

  schema.pre('insertMany', function (docs) {
    const now = new Date();
    for (const d of Array.isArray(docs) ? docs : [docs]) {
      d.syncUpdatedAt = now;
      d.version = (d.version || 0) + 1;
      if (!d.uid && !uidFromKey) d.uid = uuidv7();
      if (d.isDeleted === undefined) d.isDeleted = false;
    }
  });

  schema.pre(UPDATE_OPS, { query: true, document: false }, function () {
    const update = this.getUpdate();
    this.setUpdate(stampUpdate(update, { uidFromKey }));
  });

  schema.pre('bulkWrite', function (ops) {
    for (const op of ops || []) {
      if (op.updateOne) op.updateOne.update = stampUpdate(op.updateOne.update, { uidFromKey });
      if (op.updateMany) op.updateMany.update = stampUpdate(op.updateMany.update, { uidFromKey });
      if (op.replaceOne) op.replaceOne.replacement = stampUpdate(op.replaceOne.replacement, { uidFromKey });
      if (op.insertOne) {
        const d = op.insertOne.document;
        d.syncUpdatedAt = new Date();
        d.version = (d.version || 0) + 1;
        if (!d.uid && !uidFromKey) d.uid = uuidv7();
        if (d.isDeleted === undefined) d.isDeleted = false;
      }
      if (op.deleteOne || op.deleteMany) {
        throw new Error(`bulkWrite deletes are not supported on synced collection ${entity}`);
      }
    }
  });

  // Preserve recoverable tombstone snapshots on any hard delete as a safety net.
  schema.pre(['deleteOne', 'deleteMany', 'findOneAndDelete'], { query: true, document: false }, async function () {
    const session = this.getOptions()?.session;
    const docs = await this.model.find(this.getFilter(), null, sessionOpts(session)).lean();
    this._myverseDeleted = docs;
    this._myverseSession = session || null;
  });

  schema.post(['deleteOne', 'deleteMany', 'findOneAndDelete'], { query: true, document: false }, async function () {
    const docs = this._myverseDeleted || [];
    if (docs.length === 0) return;
    const now = new Date();
    const session = this._myverseSession;
    await SyncTombstone.bulkWrite(
      docs.map((d) => {
        const uid = uidFromKey ? d[keyField] : d.uid;
        return {
          updateOne: {
            filter: { workspaceId: d.workspaceId, entity, uid: uid || `legacy:${d.localId}` },
            update: {
              $set: {
                localId: d.localId ?? null,
                version: (d.version || 0) + 1,
                checksum: d.checksum || '',
                snapshot: d,
                deletedAt: d.deletedAt || now,
                deletedBy: d.deletedBy || 'system',
                deletionReason: d.deletionReason || 'hard_delete',
                retentionUntil: d.retentionUntil || new Date(now.getTime() + 90 * 86400_000),
                syncUpdatedAt: now,
              },
            },
            upsert: true,
          },
        };
      }),
      sessionOpts(session, { ordered: false }),
    );
  });
}
