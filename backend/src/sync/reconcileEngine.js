import { ReconciliationLog } from '../models/ReconciliationLog.js';
import { SyncConflict } from '../models/SyncConflict.js';
import { SyncState } from '../models/SyncState.js';
import { SyncTombstone } from '../models/SyncTombstone.js';
import { recordAudit } from '../services/auditService.js';
import { computeRecordChecksum } from './checksum.js';
import { uuidv7 } from './uids.js';
import { buildRefMaps, ensureUids, ENTITIES, ENTITY_NAMES, msOf, recordId, wireRecord } from './v2Engine.js';

/**
 * Independent bidirectional reconciliation engine.
 * Compares full local record inventory (by permanent UID, version, SHA-256 checksum,
 * ownership, and relationships) against cloud MongoDB state, auto-repairs safe discrepancies,
 * preserves ambiguous conflicts without silent overwrite, and stores reconciliation history.
 */
export async function reconcileWorkspace(
  workspaceId,
  clientRecords = [],
  { actorId = workspaceId, actorRole = 'user', req = null } = {},
) {
  const startedAt = new Date();
  await ensureUids(workspaceId);
  const refMaps = await buildRefMaps(workspaceId);

  const cloudActive = new Map();
  const cloudDeleted = new Map();
  const duplicateRecords = [];
  const serverMissingRelationships = [];
  const serverChecksumBackfilled = [];
  const serverChecksumCorrupted = [];

  const activeAccountUids = new Set();
  const activeCategoryUids = new Set();

  for (const ent of ENTITY_NAMES) {
    const docs = await ENTITIES[ent].Model.find({ workspaceId }).lean();
    for (const d of docs) {
      const uid = recordId(ent, d);
      const key = `${ent}:${uid}`;
      const expectedChecksum = computeRecordChecksum(ent, { ...d, uid }, refMaps);
      if (!d.checksum) {
        await ENTITIES[ent].Model.updateOne({ _id: d._id }, { $set: { checksum: expectedChecksum } });
        d.checksum = expectedChecksum;
        serverChecksumBackfilled.push(key);
      } else if (d.checksum !== expectedChecksum) {
        // Non-empty stored checksum no longer matches stored content -> flag corruption instead of hiding it!
        serverChecksumCorrupted.push({
          key,
          storedChecksum: d.checksum,
          computedChecksum: expectedChecksum,
        });
      }
      if (d.isDeleted) {
        cloudDeleted.set(key, { entity: ent, uid, doc: d });
      } else {
        if (cloudActive.has(key)) duplicateRecords.push({ side: 'cloud', key });
        cloudActive.set(key, { entity: ent, uid, doc: d, wire: wireRecord(ent, d, refMaps) });
        if (ent === 'account') activeAccountUids.add(uid);
        if (ent === 'category') activeCategoryUids.add(uid);
      }
    }
  }
  for (const t of await SyncTombstone.find({ workspaceId }).lean()) {
    const key = `${t.entity}:${t.uid}`;
    if (cloudActive.has(key) || cloudDeleted.has(key)) continue;
    cloudDeleted.set(key, {
      entity: t.entity,
      uid: t.uid,
      doc: { ...(t.snapshot || {}), uid: t.uid, version: t.version, checksum: t.checksum, deletedAt: t.deletedAt, isDeleted: true },
    });
  }

  for (const [key, item] of cloudActive.entries()) {
    const refs = item.wire.data;
    if (item.entity === 'expense') {
      if (!activeCategoryUids.has(refs.category_uid)) {
        serverMissingRelationships.push({ side: 'cloud', key, ref: 'category_uid', refUid: refs.category_uid });
      }
      if (refs.account_uid && !activeAccountUids.has(refs.account_uid)) {
        serverMissingRelationships.push({ side: 'cloud', key, ref: 'account_uid', refUid: refs.account_uid });
      }
    } else if (item.entity === 'income') {
      if (!activeAccountUids.has(refs.account_uid)) {
        serverMissingRelationships.push({ side: 'cloud', key, ref: 'account_uid', refUid: refs.account_uid });
      }
    } else if (item.entity === 'transfer') {
      if (!activeAccountUids.has(refs.from_account_uid) || !activeAccountUids.has(refs.to_account_uid)) {
        serverMissingRelationships.push({ side: 'cloud', key, ref: 'transfer_accounts' });
      }
    }
  }

  const clientMap = new Map();
  let ownershipMismatches = 0;
  let pendingCount = 0;
  let failedCount = 0;

  for (const c of clientRecords) {
    if (!c || typeof c !== 'object') continue;
    const key = `${c.entity}:${c.uid}`;
    if (c.ownerUserId && c.ownerUserId !== workspaceId) {
      ownershipMismatches += 1;
    }
    if (c.pending) pendingCount += 1;
    if (c.failed) failedCount += 1;
    if (clientMap.has(key)) {
      duplicateRecords.push({ side: 'local', key });
      continue;
    }
    clientMap.set(key, c);
  }

  const missingInCloud = [];
  const missingLocally = [];
  const pullUpdates = [];
  const deleteLocally = [];
  const metadataRepairs = [];
  const pushRequired = [];
  const versionMismatches = [];
  const checksumMismatches = [];
  const newConflicts = [];
  const discrepancies = [];
  let verifiedCount = 0;

  for (const [key, c] of clientMap.entries()) {
    if (c.deleted) continue;
    const srv = cloudActive.get(key);
    const srvDel = cloudDeleted.get(key);

    if (!srv && !srvDel) {
      missingInCloud.push(key);
      pushRequired.push({ entity: c.entity, uid: c.uid, reason: 'missing_in_cloud' });
      discrepancies.push({ type: 'missing_in_cloud', key });
      continue;
    }

    if (srvDel) {
      const localDirty = Boolean(c.pending) || (c.lastSyncedChecksum && c.checksum !== c.lastSyncedChecksum);
      if (!localDirty) {
        deleteLocally.push({ entity: c.entity, uid: c.uid, version: srvDel.doc.version });
        discrepancies.push({ type: 'deleted_in_cloud_safe_repair', key });
      } else {
        const conflictId = uuidv7();
        await SyncConflict.findOneAndUpdate(
          { workspaceId, entity: c.entity, uid: c.uid, status: 'open' },
          {
            $setOnInsert: {
              workspaceId,
              conflictId,
              entity: c.entity,
              uid: c.uid,
              mutationId: uuidv7(),
              reason: 'reconcile_deleted_conflict',
              status: 'open',
              localVersion: Number(c.serverVersion) || 0,
              localChecksum: c.checksum || '',
              localUpdatedAtMs: Number(c.updatedAtMs) || 0,
              localData: c.data || {},
              serverVersion: srvDel.doc.version || 0,
              serverChecksum: srvDel.doc.checksum || '',
              serverUpdatedAtMs: msOf(srvDel.doc.deletedAt),
              serverData: srvDel.doc,
              serverDeleted: true,
            },
          },
          { upsert: true },
        );
        newConflicts.push(key);
        discrepancies.push({ type: 'conflict_deleted_vs_local_edit', key });
      }
      continue;
    }

    const serverVersion = srv.doc.version || 0;
    const serverChecksum = srv.doc.checksum || '';
    const clientServerVersion = Number(c.serverVersion ?? c.version) || 0;
    const clientChecksum = c.checksum || '';
    const clientLastSyncedChecksum = c.lastSyncedChecksum || '';
    const serverContentHealthy = !serverChecksumCorrupted.some((x) => x.key === key);

    const versionMatches = clientServerVersion === serverVersion;
    const checksumMatches = serverContentHealthy && (!clientChecksum || clientChecksum === serverChecksum);

    if (versionMatches && checksumMatches && !c.pending) {
      verifiedCount += 1;
      continue;
    }

    if (!versionMatches) versionMismatches.push(key);
    if (!checksumMatches) checksumMismatches.push(key);

    if (checksumMatches) {
      // Safe metadata repair: content is identical, align local server_version & checksum.
      metadataRepairs.push({ entity: c.entity, uid: c.uid, version: serverVersion, checksum: serverChecksum });
      verifiedCount += 1;
      discrepancies.push({ type: 'version_metadata_repaired', key, serverVersion, clientServerVersion });
      continue;
    }

    const localEditedSinceSync = Boolean(c.pending) || (clientLastSyncedChecksum && clientChecksum !== clientLastSyncedChecksum);
    const cloudEditedSinceSync = serverVersion > clientServerVersion;

    if (localEditedSinceSync && !cloudEditedSinceSync) {
      pushRequired.push({ entity: c.entity, uid: c.uid, reason: 'local_updated' });
      discrepancies.push({ type: 'local_newer_push_required', key });
    } else if (!localEditedSinceSync && cloudEditedSinceSync) {
      pullUpdates.push({ ...srv.wire, localId: srv.doc.localId ?? null });
      discrepancies.push({ type: 'cloud_newer_pull_required', key });
    } else {
      // Ambiguous conflict or checksum corruption: preserve BOTH versions, never guess.
      const conflictId = uuidv7();
      await SyncConflict.findOneAndUpdate(
        { workspaceId, entity: c.entity, uid: c.uid, status: 'open' },
        {
          $setOnInsert: {
            workspaceId,
            conflictId,
            entity: c.entity,
            uid: c.uid,
            mutationId: uuidv7(),
            reason: 'reconcile_mismatch',
            status: 'open',
            localVersion: clientServerVersion,
            localChecksum: clientChecksum,
            localUpdatedAtMs: Number(c.updatedAtMs) || 0,
            localData: c.data || {},
            serverVersion,
            serverChecksum,
            serverUpdatedAtMs: srv.doc.updatedAtMs || msOf(srv.doc.syncUpdatedAt),
            serverData: srv.wire.data,
            serverDeleted: false,
          },
        },
        { upsert: true },
      );
      newConflicts.push(key);
      discrepancies.push({ type: 'ambiguous_conflict_preserved', key, serverVersion, clientServerVersion });
    }
  }

  for (const [key, srv] of cloudActive.entries()) {
    if (srv.entity === 'setting') continue;
    if (!clientMap.has(key)) {
      missingLocally.push(key);
      pullUpdates.push({ ...srv.wire, localId: srv.doc.localId ?? null });
      discrepancies.push({ type: 'missing_locally_pull_required', key });
    }
  }

  for (const c of serverChecksumCorrupted) {
    checksumMismatches.push(c.key);
    discrepancies.push({ type: 'server_checksum_corrupted', ...c });
  }

  const openConflicts = await SyncConflict.countDocuments({ workspaceId, status: 'open' });
  const autoRepairedCount =
    serverChecksumBackfilled.length +
    metadataRepairs.length +
    pushRequired.length +
    pullUpdates.length +
    deleteLocally.length;

  const hasAttention =
    ownershipMismatches > 0 ||
    serverMissingRelationships.length > 0 ||
    serverChecksumCorrupted.length > 0 ||
    checksumMismatches.length > 0 ||
    duplicateRecords.length > 0 ||
    failedCount > 0 ||
    openConflicts > 0 ||
    newConflicts.length > 0;

  const status = hasAttention ? 'attention_required' : discrepancies.length > 0 ? 'repaired' : 'healthy';
  const completedAt = new Date();
  const reconciliationId = uuidv7();

  await ReconciliationLog.create({
    reconciliationId,
    workspaceId,
    status,
    localCount: clientMap.size,
    cloudCount: cloudActive.size,
    verifiedCount,
    missingInCloud: missingInCloud.length,
    missingLocally: missingLocally.length,
    versionMismatches: versionMismatches.length,
    checksumMismatches: checksumMismatches.length,
    ownershipMismatches,
    missingRelationships: serverMissingRelationships.length,
    duplicateRecords: duplicateRecords.length,
    pendingCount,
    failedCount,
    openConflicts,
    autoRepairedCount,
    discrepancies: discrepancies.slice(0, 200),
    startedAt,
    completedAt,
  });

  await SyncState.findOneAndUpdate(
    { workspaceId },
    {
      $set: {
        lastFullReconciliationAt: completedAt,
        lastReconciliationStatus: status,
        verifiedRecordsCount: verifiedCount,
        openConflictsCount: openConflicts,
      },
    },
    { upsert: true },
  );

  await recordAudit({
    workspaceId,
    actorRole,
    actorId,
    action: 'reconciliation_completed',
    outcome: hasAttention ? 'conflict' : 'success',
    req,
    details: {
      reconciliationId,
      status,
      localCount: clientMap.size,
      cloudCount: cloudActive.size,
      verifiedCount,
      missingInCloud: missingInCloud.length,
      missingLocally: missingLocally.length,
      openConflicts,
    },
  });

  return {
    reconciliationId,
    status,
    counts: {
      localRecords: clientMap.size,
      cloudRecords: cloudActive.size,
      verifiedRecords: verifiedCount,
      missingInCloud: missingInCloud.length,
      missingLocally: missingLocally.length,
      versionMismatches: versionMismatches.length,
      checksumMismatches: checksumMismatches.length,
      serverChecksumCorrupted: serverChecksumCorrupted.length,
      ownershipMismatches,
      missingRelationships: serverMissingRelationships.length,
      duplicateRecords: duplicateRecords.length,
      pendingCount,
      failedCount,
      openConflicts,
      autoRepairedCount,
    },
    actions: {
      pushRequired,
      pullUpdates,
      deleteLocally,
      metadataRepairs,
    },
    discrepancies: discrepancies.slice(0, 200),
    completedAt: completedAt.toISOString(),
  };
}

export async function getReconciliationHistory(workspaceId, { limit = 20 } = {}) {
  return ReconciliationLog.find({ workspaceId })
    .sort({ completedAt: -1 })
    .limit(Math.min(Math.max(1, Number(limit) || 20), 100))
    .lean();
}
