import { SyncTombstone } from '../models/SyncTombstone.js';
import { sessionOpts } from '../utils/transaction.js';

/**
 * Takes deleted records out of their collection, so the database shows what the app shows.
 * Each one leaves a tombstone, which tells the other devices about the deletion and keeps
 * a full copy the record can be recovered from. Returns how many records were removed.
 */
export async function removeDeletedRecords(Model, entity, filter, session = null) {
  const docs = await Model.find({ ...filter, isDeleted: true }, null, sessionOpts(session)).lean();
  if (docs.length === 0) return 0;
  await SyncTombstone.bulkWrite(
    docs.flatMap((d) => {
      const key = { workspaceId: d.workspaceId, entity, uid: d.uid || d.key || `legacy:${d.localId}` };
      const deletedAt = d.deletedAt || new Date();
      return [
        {
          updateOne: {
            filter: key,
            update: {
              $setOnInsert: {
                localId: d.localId ?? null,
                version: d.version || 1,
                checksum: d.checksum || '',
                deletedAt,
                deletedBy: d.deletedBy || 'user',
                deletionReason: d.deletionReason || 'user_delete',
                ...(d.retentionUntil ? { retentionUntil: d.retentionUntil } : {}),
                syncUpdatedAt: new Date(),
                snapshot: d,
              },
            },
            upsert: true,
          },
        },
        { updateOne: { filter: { ...key, snapshot: null }, update: { $set: { snapshot: d } } } },
      ];
    }),
    sessionOpts(session),
  );
  // The driver's own call: the model's delete hook would write the tombstone a second time.
  const { deletedCount } = await Model.collection.deleteMany(
    { _id: { $in: docs.map((d) => d._id) }, isDeleted: true },
    sessionOpts(session),
  );
  return deletedCount;
}
