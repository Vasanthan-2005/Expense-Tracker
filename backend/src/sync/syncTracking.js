/**
 * Mongoose plugin that makes EVERY write to a synced collection visible to the
 * v2 pull protocol, whichever code path performed it (v1 phone sync, snapshot,
 * admin website REST, seeding, v2 sync):
 *
 *  - `uid`            stable UUID per record (assigned on insert if absent)
 *  - `version`        incremented on every write (conflict detection)
 *  - `syncUpdatedAt`  server clock time of the last write (pull cursor)
 *  - deletes leave a tombstone in `sync_tombstones` so other devices learn of them
 *
 * Existing fields and queries are untouched, so old app versions keep working.
 */
import crypto from 'node:crypto';
import { SyncTombstone } from '../models/SyncTombstone.js';

const UPDATE_OPS = ['findOneAndUpdate', 'updateOne', 'updateMany', 'findOneAndReplace', 'replaceOne'];

function isOperatorUpdate(update) {
  return update && Object.keys(update).some((k) => k.startsWith('$'));
}

/** Adds tracking stamps to an update document in place. */
export function stampUpdate(update, { uidFromKey = false } = {}) {
  if (!update || Array.isArray(update)) return update; // pipeline updates are not used here
  const now = new Date();
  if (!isOperatorUpdate(update)) {
    // Replacement document.
    update.syncUpdatedAt = now;
    update.version = (Number(update.version) || 0) + 1;
    if (!update.uid && !uidFromKey) update.uid = crypto.randomUUID();
    return update;
  }
  update.$set = { ...(update.$set || {}), syncUpdatedAt: now };
  const explicitVersion = update.$set.version !== undefined;
  if (!explicitVersion) update.$inc = { ...(update.$inc || {}), version: 1 };
  const setsUid = update.$set.uid !== undefined || update.$setOnInsert?.uid !== undefined;
  if (!setsUid && !uidFromKey) {
    update.$setOnInsert = { ...(update.$setOnInsert || {}), uid: crypto.randomUUID() };
  }
  // A field can't be in both $set and $setOnInsert.
  if (update.$setOnInsert) {
    for (const k of Object.keys(update.$setOnInsert)) if (k in update.$set) delete update.$setOnInsert[k];
  }
  return update;
}

export function syncTracking(schema, { entity, keyField = null } = {}) {
  const uidFromKey = Boolean(keyField); // settings use their key as uid
  schema.add({
    uid: { type: String, default: undefined },
    version: { type: Number, default: 0 },
    syncUpdatedAt: { type: Date, default: undefined },
    lastMutationId: { type: String, default: undefined },
  });
  schema.index({ workspaceId: 1, syncUpdatedAt: 1, _id: 1 });
  if (!uidFromKey) {
    schema.index(
      { workspaceId: 1, uid: 1 },
      { unique: true, partialFilterExpression: { uid: { $type: 'string' } } },
    );
  }

  schema.pre('save', function () {
    this.syncUpdatedAt = new Date();
    this.version = (this.version || 0) + 1;
    if (!this.uid && !uidFromKey) this.uid = crypto.randomUUID();
  });

  schema.pre('insertMany', function (docs) {
    const now = new Date();
    for (const d of Array.isArray(docs) ? docs : [docs]) {
      d.syncUpdatedAt = now;
      d.version = (d.version || 0) + 1;
      if (!d.uid && !uidFromKey) d.uid = crypto.randomUUID();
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
        if (!d.uid && !uidFromKey) d.uid = crypto.randomUUID();
      }
      if (op.deleteOne || op.deleteMany) {
        // Deletes through bulkWrite are not used by this codebase; refuse rather
        // than silently skip a tombstone.
        throw new Error(`bulkWrite deletes are not supported on synced collection ${entity}`);
      }
    }
  });

  // Tombstones: capture what is about to be deleted, record it after success.
  schema.pre(['deleteOne', 'deleteMany', 'findOneAndDelete'], { query: true, document: false }, async function () {
    // Full documents: the tombstone keeps a snapshot so a deletion is recoverable.
    const docs = await this.model.find(this.getFilter()).lean();
    this._myverseDeleted = docs;
  });
  schema.post(['deleteOne', 'deleteMany', 'findOneAndDelete'], { query: true, document: false }, async function () {
    const docs = this._myverseDeleted || [];
    if (docs.length === 0) return;
    const now = new Date();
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
                snapshot: d,
                deletedAt: now,
                syncUpdatedAt: now,
              },
            },
            upsert: true,
          },
        };
      }),
      { ordered: false },
    );
  });
}
