/**
 * FoodBillX / Expense Tracker sync protocol v2 — zero-data-loss engine:
 *
 *  - Permanent UUID v7 identity (`uid`) per record; never regenerated or reassigned.
 *  - Separate `mutationId` idempotency keys stored in `SyncMutation` inside the same
 *    MongoDB ACID transaction as the data change.
 *  - Optimistic concurrency (`version` + canonical SHA-256 `checksum`): never silently
 *    overwrites competing financial records by timestamp. Preserves both versions in
 *    `SyncConflict` for explicit safe reconciliation.
 *  - Deleted records leave their collection; their `SyncTombstone` keeps a full copy and
 *    prevents stale client resurrection.
 *  - Persistence is verified by reading back committed state before returning `persisted: true`.
 */
import { env } from '../config/env.js';
import { Account } from '../models/Account.js';
import { Category } from '../models/Category.js';
import { Expense } from '../models/Expense.js';
import { Income } from '../models/Income.js';
import { Setting } from '../models/Setting.js';
import { SyncConflict } from '../models/SyncConflict.js';
import { SyncMutation } from '../models/SyncMutation.js';
import { SyncState } from '../models/SyncState.js';
import { SyncTombstone } from '../models/SyncTombstone.js';
import { Transfer } from '../models/Transfer.js';
import { User } from '../models/User.js';
import { nextLocalId, reserveLocalIds } from '../models/SyncCounter.js';
import { recordAudit } from '../services/auditService.js';
import { runInTransaction, sessionOpts } from '../utils/transaction.js';
import { computeRecordChecksum } from './checksum.js';
import { removeDeletedRecords } from './removeDeleted.js';
import { isUuid, uuidv7 } from './uids.js';

export const MAX_PUSH = 200;
export const PULL_OVERLAP_MS = 2 * 60 * 1000;

/** Settings a device may sync (device-local/auth keys are never accepted). */
export const SYNCED_SETTING_KEYS = new Set([
  'theme_mode',
  'currency_symbol',
  'accounts_section_enabled',
  'account_display_mode',
  'last_category_id',
  'overall_monthly_budget',
  'last_celebrated_month',
  'celebration_enabled',
  'celebration_mode',
  'salary_credit_amount',
  'salary_credit_enabled',
  'monthly_expense_amount',
  'monthly_expense_enabled',
]);

/* ------------------------------------------------------------ validation */

class Invalid extends Error {}
class MissingRef extends Error {}

const DATE_RE = /^\d{4}-\d{2}-\d{2}$/;
const TIME_RE = /^([01]\d|2[0-3]):[0-5]\d$/;

function int(d, k, { min = -Number.MAX_SAFE_INTEGER, max = Number.MAX_SAFE_INTEGER, nullable = false } = {}) {
  const v = d[k];
  if (v === null || v === undefined) {
    if (nullable) return null;
    throw new Invalid(`${k} is required`);
  }
  if (typeof v !== 'number' || !Number.isInteger(v) || v < min || v > max) {
    throw new Invalid(`${k} must be an integer in [${min}, ${max}]`);
  }
  return v;
}

function str(d, k, { max = 2000, min = 0, nullable = false } = {}) {
  const v = d[k];
  if (v === null || v === undefined) {
    if (nullable) return null;
    if (min === 0) return '';
    throw new Invalid(`${k} is required`);
  }
  if (typeof v !== 'string' || v.length > max || v.trim().length < min) {
    throw new Invalid(`${k} must be a string of ${min}-${max} characters`);
  }
  return v;
}

function boolean(d, k) {
  const v = d[k];
  if (v === true || v === 1) return true;
  if (v === false || v === 0) return false;
  throw new Invalid(`${k} must be a boolean`);
}

function oneOf(d, k, values) {
  if (!values.includes(d[k])) throw new Invalid(`${k} must be one of ${values.join(', ')}`);
  return d[k];
}

function date(d, k) {
  const v = d[k];
  if (typeof v !== 'string' || !DATE_RE.test(v) || Number.isNaN(Date.parse(`${v}T00:00:00Z`))) {
    throw new Invalid(`${k} must be YYYY-MM-DD`);
  }
  return v;
}

function time(d, k) {
  const v = d[k];
  if (typeof v !== 'string' || !TIME_RE.test(v)) throw new Invalid(`${k} must be HH:MM`);
  return v;
}

const MAX_MS = 4102444800000;
const MONEY = { min: 1, max: 1e13 };

function stamps(d) {
  return {
    createdAtMs: int(d, 'created_at', { min: 1, max: MAX_MS }),
    updatedAtMs: int(d, 'updated_at', { min: 1, max: MAX_MS }),
  };
}

/* ------------------------------------------------------------ entities */

export const ENTITIES = {
  account: {
    Model: Account,
    toDoc: (d) => ({
      name: str(d, 'name', { min: 1, max: 100 }).trim(),
      openingBalance: int(d, 'opening_balance'),
      iconCode: int(d, 'icon_code', { min: 0 }),
      iconFontFamily: str(d, 'icon_font_family', { max: 100, nullable: true }) || 'MaterialIcons',
      colorValue: int(d, 'color_value', { min: 0, max: 0xffffffff }),
      isDefault: boolean(d, 'is_default'),
      balanceMode: oneOf(d, 'balance_mode', ['overall', 'monthly']),
      isCreditCard: boolean(d, 'is_credit_card'),
      ...stamps(d),
    }),
    toWire: (r) => ({
      name: r.name,
      opening_balance: r.openingBalance,
      icon_code: r.iconCode,
      icon_font_family: r.iconFontFamily || 'MaterialIcons',
      color_value: r.colorValue,
      is_default: Boolean(r.isDefault),
      balance_mode: r.balanceMode,
      is_credit_card: Boolean(r.isCreditCard),
      created_at: r.createdAtMs,
      updated_at: r.updatedAtMs,
    }),
  },
  category: {
    Model: Category,
    toDoc: (d) => ({
      name: str(d, 'name', { min: 1, max: 100 }).trim(),
      iconCode: int(d, 'icon_code', { min: 0 }),
      iconFontFamily: str(d, 'icon_font_family', { max: 100, nullable: true }) || 'MaterialIcons',
      colorValue: int(d, 'color_value', { min: 0, max: 0xffffffff }),
      isDefault: boolean(d, 'is_default'),
      monthlyBudget: int(d, 'monthly_budget', { min: 0, max: MONEY.max, nullable: true }),
      sortOrder: int(d, 'sort_order', { min: 0, max: 1e6 }),
      type: oneOf(d, 'type', ['expense', 'income']),
      ...stamps(d),
    }),
    toWire: (r) => ({
      name: r.name,
      icon_code: r.iconCode,
      icon_font_family: r.iconFontFamily || 'MaterialIcons',
      color_value: r.colorValue,
      is_default: Boolean(r.isDefault),
      monthly_budget: r.monthlyBudget ?? null,
      sort_order: r.sortOrder,
      type: r.type,
      created_at: r.createdAtMs,
      updated_at: r.updatedAtMs ?? r.createdAtMs,
    }),
  },
  expense: {
    Model: Expense,
    refs: {
      category_uid: ['category', 'categoryId', 'categoryUid', false],
      account_uid: ['account', 'accountId', 'accountUid', true],
    },
    toDoc: (d) => ({
      amount: int(d, 'amount', MONEY),
      note: str(d, 'note', { max: 2000, nullable: true }) ?? '',
      date: date(d, 'date'),
      time: time(d, 'time'),
      ...stamps(d),
    }),
    toWire: (r) => ({
      amount: r.amount,
      note: r.note ?? '',
      date: r.date,
      time: r.time,
      created_at: r.createdAtMs,
      updated_at: r.updatedAtMs,
    }),
  },
  income: {
    Model: Income,
    refs: {
      account_uid: ['account', 'accountId', 'accountUid', false],
      category_uid: ['category', 'categoryId', 'categoryUid', true],
    },
    toDoc: (d) => ({
      amount: int(d, 'amount', MONEY),
      sourceOrNote: str(d, 'source_or_note', { max: 2000, nullable: true }) ?? '',
      date: date(d, 'date'),
      time: time(d, 'time'),
      ...stamps(d),
    }),
    toWire: (r) => ({
      amount: r.amount,
      source_or_note: r.sourceOrNote ?? '',
      date: r.date,
      time: r.time,
      created_at: r.createdAtMs,
      updated_at: r.updatedAtMs,
    }),
  },
  transfer: {
    Model: Transfer,
    refs: {
      from_account_uid: ['account', 'fromAccountId', 'fromAccountUid', false],
      to_account_uid: ['account', 'toAccountId', 'toAccountUid', false],
    },
    toDoc: (d) => ({
      amount: int(d, 'amount', MONEY),
      note: str(d, 'note', { max: 2000, nullable: true }) ?? '',
      date: date(d, 'date'),
      time: time(d, 'time'),
      ...stamps(d),
    }),
    toWire: (r) => ({
      amount: r.amount,
      note: r.note ?? '',
      date: r.date,
      time: r.time,
      created_at: r.createdAtMs,
      updated_at: r.updatedAtMs,
    }),
  },
  setting: {
    Model: Setting,
    keyed: true,
    toDoc: (d) => ({
      value: str(d, 'value', { max: 10000 }),
      updatedAtMs: int(d, 'updated_at', { min: 1, max: MAX_MS }),
    }),
    toWire: (r) => ({ value: r.value, updated_at: r.updatedAtMs }),
  },
};

export const ENTITY_NAMES = Object.keys(ENTITIES);

/* ------------------------------------------------------------ helpers */

const locks = new Map();
/** Serialises writes per workspace to avoid hot write conflicts inside one instance. */
export async function withWorkspaceLock(workspaceId, fn) {
  const prev = locks.get(workspaceId) || Promise.resolve();
  let release;
  const mine = new Promise((r) => (release = r));
  const chain = prev.then(() => mine);
  locks.set(workspaceId, chain);
  await prev;
  try {
    return await fn();
  } finally {
    release();
    if (locks.get(workspaceId) === chain) locks.delete(workspaceId);
  }
}

export function recordId(entity, doc) {
  return ENTITIES[entity].keyed ? doc.key : doc.uid;
}

function versionFilter(doc) {
  return doc.version === undefined || doc.version === null
    ? { version: { $exists: false } }
    : { version: doc.version };
}

export function msOf(dateLike) {
  return dateLike instanceof Date ? dateLike.getTime() : Number(dateLike) || 0;
}

export async function buildRefMaps(workspaceId, session = null) {
  const maps = { account: new Map(), category: new Map(), accountByUid: new Map(), categoryByUid: new Map() };
  const load = async (ent) => {
    const docsQuery = ENTITIES[ent].Model.find({ workspaceId }, null, sessionOpts(session))
      .select({ localId: 1, uid: 1, isDeleted: 1 })
      .lean();
    const tombsQuery = SyncTombstone.find({ workspaceId, entity: ent }, null, sessionOpts(session))
      .select({ localId: 1, uid: 1 })
      .lean();
    // A transaction session allows only one operation at a time.
    const [docs, tombs] = session ? [await docsQuery.exec(), await tombsQuery.exec()] : await Promise.all([docsQuery.exec(), tombsQuery.exec()]);
    for (const d of docs) {
      maps[ent].set(d.localId, d.uid);
      if (d.uid) maps[`${ent}ByUid`].set(d.uid, d);
    }
    for (const t of tombs) {
      if (t.localId != null && !maps[ent].has(t.localId)) maps[ent].set(t.localId, t.uid);
    }
  };
  if (session) {
    await load('account');
    await load('category');
  } else {
    await Promise.all([load('account'), load('category')]);
  }
  return maps;
}

export function wireRecord(entity, doc, refMaps) {
  const def = ENTITIES[entity];
  const data = def.toWire(doc);
  for (const [field, [refEntity, docField, uidField]] of Object.entries(def.refs || {})) {
    const directUid = doc[uidField];
    const localId = doc[docField];
    const resolved = directUid || (localId === null || localId === undefined ? null : (refMaps[refEntity].get(localId) ?? null));
    data[field] = resolved;
  }
  const uid = recordId(entity, doc);
  const checksum = doc.checksum || computeRecordChecksum(entity, { ...doc, uid }, refMaps);
  return {
    entity,
    uid,
    version: doc.version || 0,
    checksum,
    deleted: Boolean(doc.isDeleted),
    data,
  };
}

async function resolveRefs(workspaceId, entity, data, session = null) {
  const out = {};
  for (const [field, [refEntity, docField, uidField, nullable]] of Object.entries(ENTITIES[entity].refs || {})) {
    const uid = data[field];
    if (uid === null || uid === undefined) {
      if (!nullable) throw new Invalid(`${field} is required`);
      out[docField] = null;
      out[uidField] = null;
      continue;
    }
    if (!isUuid(uid)) throw new Invalid(`${field} must be a UUID`);
    const ref = await ENTITIES[refEntity].Model.findOne({ workspaceId, uid }, null, sessionOpts(session))
      .select({ localId: 1, isDeleted: 1 })
      .lean();
    if (!ref) {
      const tomb = await SyncTombstone.findOne({ workspaceId, entity: refEntity, uid }, null, sessionOpts(session)).lean();
      if (tomb?.localId != null) {
        out[docField] = tomb.localId;
        out[uidField] = uid;
        continue;
      }
      throw new MissingRef(`${field} ${uid} has not been synced yet`);
    }
    out[docField] = ref.localId;
    out[uidField] = uid;
  }
  return out;
}

async function hasActiveDependentTransactions(workspaceId, entity, doc, session = null) {
  if (entity === 'account') {
    const [exp, inc, tr] = await Promise.all([
      Expense.countDocuments({ workspaceId, isDeleted: { $ne: true }, $or: [{ accountUid: doc.uid }, { accountId: doc.localId }] }, sessionOpts(session)),
      Income.countDocuments({ workspaceId, isDeleted: { $ne: true }, $or: [{ accountUid: doc.uid }, { accountId: doc.localId }] }, sessionOpts(session)),
      Transfer.countDocuments(
        {
          workspaceId,
          isDeleted: { $ne: true },
          $or: [
            { fromAccountUid: doc.uid },
            { toAccountUid: doc.uid },
            { fromAccountId: doc.localId },
            { toAccountId: doc.localId },
          ],
        },
        sessionOpts(session),
      ),
    ]);
    return exp + inc + tr > 0;
  }
  if (entity === 'category') {
    const [exp, inc] = await Promise.all([
      Expense.countDocuments({ workspaceId, isDeleted: { $ne: true }, $or: [{ categoryUid: doc.uid }, { categoryId: doc.localId }] }, sessionOpts(session)),
      Income.countDocuments({ workspaceId, isDeleted: { $ne: true }, $or: [{ categoryUid: doc.uid }, { categoryId: doc.localId }] }, sessionOpts(session)),
    ]);
    return exp + inc > 0;
  }
  return false;
}

function base(m) {
  return { mutationId: m?.mutationId, entity: m?.entity, uid: m?.uid };
}

/* ------------------------------------------------------------ push */

export async function pushMutations(
  workspaceId,
  mutations,
  { batchKey = null, actorRole = 'user', actorId = workspaceId, req = null } = {},
) {
  return withWorkspaceLock(workspaceId, async () => {
    const meta = { batchKey, actorRole, actorId, req };
    const results = [];
    const answered = await priorResults(workspaceId, mutations);
    for (let at = 0; at < mutations.length; ) {
      const prior = answered.get(mutations[at]?.mutationId);
      if (prior) {
        results.push({ ...prior, replayed: true });
        at += 1;
        continue;
      }
      const batched = await applyRunInOneTransaction(workspaceId, mutations.slice(at), meta);
      if (batched.length > 0) {
        results.push(...batched);
        at += batched.length;
      } else {
        results.push(await applyMutation(workspaceId, mutations[at], meta));
        at += 1;
      }
    }

    const appliedCount = results.filter((r) => r.status === 'applied' && !r.replayed).length;
    const conflictCount = results.filter((r) => r.status === 'conflict').length;
    if (appliedCount > 0 || conflictCount > 0) {
      const openConflicts = await SyncConflict.countDocuments({ workspaceId, status: 'open' });
      await SyncState.findOneAndUpdate(
        { workspaceId },
        {
          $set: {
            lastPushAt: new Date(),
            lastClientPlatform: 'mobile',
            openConflictsCount: openConflicts,
          },
          $inc: {
            totalBatchesProcessed: 1,
            totalItemsProcessed: appliedCount,
          },
        },
        { upsert: true },
      );
    }

    return results;
  });
}

async function applyMutation(workspaceId, m, meta) {
  if (!m || typeof m !== 'object' || !isUuid(m.mutationId)) {
    return { ...base(m), status: 'rejected', error: 'mutationId must be a valid UUID' };
  }
  if (m.uid && m.mutationId === m.uid) {
    return { ...base(m), status: 'rejected', error: 'mutationId (idempotency key) must be distinct from record uid' };
  }

  return runInTransaction(async (session) => {
    const prior = await SyncMutation.findOne({ workspaceId, mutationId: m.mutationId }, null, sessionOpts(session)).lean();
    if (prior) {
      return { ...prior.result, replayed: true };
    }

    const result = await decide(workspaceId, m, meta, session);
    if (result.status !== 'retry') {
      await SyncMutation.create(
        [
          {
            workspaceId,
            mutationId: m.mutationId,
            batchKey: meta.batchKey || null,
            entity: m.entity || null,
            uid: m.uid || null,
            op: m.op || null,
            result,
          },
        ],
        sessionOpts(session),
      ).catch((err) => {
        if (err?.code !== 11000) throw err;
      });
    }
    return result;
  });
}

async function recordConflict({
  workspaceId,
  m,
  reason,
  current,
  tomb,
  serverVersion,
  serverUpdatedMs,
  incomingData,
  incomingChecksum,
  refMaps,
  meta,
  session,
}) {
  const existingOpen = await SyncConflict.findOne(
    { workspaceId, entity: m.entity, uid: m.uid, status: 'open' },
    null,
    sessionOpts(session),
  ).lean();

  const serverWire =
    current && !current.isDeleted
      ? wireRecord(m.entity, current, refMaps)
      : {
          entity: m.entity,
          uid: m.uid,
          version: serverVersion,
          checksum: tomb?.checksum || current?.checksum || '',
          deleted: true,
          data: tomb?.snapshot || null,
        };

  const conflictId = existingOpen?.conflictId || uuidv7();
  await SyncConflict.findOneAndUpdate(
    { workspaceId, entity: m.entity, uid: m.uid, status: 'open' },
    {
      $set: {
        conflictId,
        mutationId: m.mutationId,
        reason,
        localVersion: Number.isInteger(m.baseVersion) ? m.baseVersion : 0,
        localChecksum: incomingChecksum || '',
        localUpdatedAtMs: Number(m.clientUpdatedAtMs) || 0,
        localData: incomingData,
        serverVersion,
        serverChecksum: serverWire.checksum || '',
        serverUpdatedAtMs: serverUpdatedMs,
        serverData: serverWire.data,
        serverDeleted: Boolean(serverWire.deleted),
      },
      $setOnInsert: {
        workspaceId,
        entity: m.entity,
        uid: m.uid,
        status: 'open',
      },
    },
    sessionOpts(session, { upsert: true, returnDocument: 'after' }),
  );

  await recordAudit({
    workspaceId,
    actorRole: meta.actorRole,
    actorId: meta.actorId,
    action: 'sync_conflict_preserved',
    outcome: 'conflict',
    entity: m.entity,
    recordUid: m.uid,
    req: meta.req,
    details: { conflictId, reason, baseVersion: m.baseVersion, serverVersion },
    session,
  });

  return {
    ...base(m),
    status: 'conflict',
    conflictId,
    reason,
    version: serverVersion,
    checksum: serverWire.checksum || '',
    server: serverWire,
  };
}

/** Canonical checksum of the record an upsert would store, and whether the payload matches its own. */
function checkUpsert(m, data, fields, refs, current, baseVersion) {
  const firstClaim = Boolean(baseVersion === 0 && current && !current.lastMutationId && !current.isDeleted);
  const createdAtMs = firstClaim
    ? (fields.createdAtMs || current.createdAtMs)
    : (current?.createdAtMs || fields.createdAtMs);
  const asSent = {
    ...fields,
    ...refs,
    uid: m.uid,
    key: m.uid,
    isDeleted: false,
    category_uid: data.category_uid ?? null,
    account_uid: data.account_uid ?? null,
    from_account_uid: data.from_account_uid ?? null,
    to_account_uid: data.to_account_uid ?? null,
  };
  const checksum = computeRecordChecksum(m.entity, { ...asSent, ...(createdAtMs ? { createdAtMs } : {}) });
  // A mismatch is allowed only when the server kept createdAtMs from the first insert.
  const intact =
    typeof m.checksum !== 'string' ||
    m.checksum.length === 0 ||
    m.checksum === checksum ||
    m.checksum === computeRecordChecksum(m.entity, asSent);
  return {
    firstClaim,
    checksum,
    error: intact ? null : 'Checksum mismatch: payload failed SHA-256 content integrity check',
  };
}

/* ------------------------------------------------------------ batched push */

const byKey = (entity, uid) => `${entity}:${uid}`;

/**
 * Stored outcomes of mutations that were already applied: a phone that never got the
 * reply sends the whole batch again. Majority reads, so an outcome that a failover
 * could still undo is never confirmed.
 */
async function priorResults(workspaceId, mutations) {
  const ids = mutations.map((m) => m?.mutationId).filter(isUuid);
  if (ids.length === 0) return new Map();
  const docs = await SyncMutation.find({ workspaceId, mutationId: { $in: ids } }, null, { readConcern: { level: 'majority' } })
    .select({ mutationId: 1, result: 1 })
    .lean();
  return new Map(docs.map((d) => [d.mutationId, d.result]));
}

/** Loads, in parallel, the current state of every record a run of mutations touches. */
async function loadRunState(workspaceId, mutations) {
  const uids = {};
  const refUids = { account: new Set(), category: new Set() };
  const legacyIds = {};
  for (const m of mutations) {
    const def = ENTITIES[m?.entity];
    if (!def || typeof m.uid !== 'string') continue;
    (uids[m.entity] ??= new Set()).add(m.uid);
    if (!def.keyed && Number.isInteger(m.data?.legacy_local_id)) (legacyIds[m.entity] ??= new Set()).add(m.data.legacy_local_id);
    for (const [field, [refEntity]] of Object.entries(def.refs || {})) {
      if (typeof m.data?.[field] === 'string') refUids[refEntity].add(m.data[field]);
    }
  }
  const state = { prior: new Set(), current: new Map(), tombs: new Set(), refs: new Map() };
  const mutationIds = mutations.map((m) => m?.mutationId).filter((id) => typeof id === 'string');
  await Promise.all([
    SyncMutation.find({ workspaceId, mutationId: { $in: mutationIds } }).select({ mutationId: 1 }).lean()
      .then((docs) => docs.forEach((d) => state.prior.add(d.mutationId))),
    SyncTombstone.find({ workspaceId, uid: { $in: Object.values(uids).flatMap((set) => [...set]) } }).select({ entity: 1, uid: 1 }).lean()
      .then((docs) => docs.forEach((d) => state.tombs.add(byKey(d.entity, d.uid)))),
    ...Object.entries(uids).map(async ([entity, set]) => {
      const { Model, keyed } = ENTITIES[entity];
      const docs = await Model.find({ workspaceId, [keyed ? 'key' : 'uid']: { $in: [...set] } }).lean();
      for (const d of docs) state.current.set(byKey(entity, recordId(entity, d)), d);
    }),
    ...Object.entries(legacyIds).map(async ([entity, set]) => {
      const docs = await ENTITIES[entity].Model.find({ workspaceId, localId: { $in: [...set] }, lastMutationId: { $exists: false } }).lean();
      for (const d of docs) state.current.set(byKey(entity, `legacy:${d.localId}`), d);
    }),
    ...Object.entries(refUids).filter(([, set]) => set.size > 0).map(async ([entity, set]) => {
      const docs = await ENTITIES[entity].Model.find({ workspaceId, uid: { $in: [...set] } }).select({ uid: 1, localId: 1 }).lean();
      for (const d of docs) state.refs.set(byKey(entity, d.uid), { localId: d.localId });
    }),
  ]);
  return state;
}

/**
 * Plans a mutation whose outcome is unambiguous: a new record, an edit or delete of
 * exactly the version the device last saw. Returns null for everything else
 * (replays, conflicts, tombstones, invalid data…), which `decide` handles alone.
 */
function planSimpleMutation(m, state) {
  const def = ENTITIES[m?.entity];
  if (!def || !isUuid(m.mutationId) || m.mutationId === m.uid || state.prior.has(m.mutationId)) return null;
  if (def.keyed ? !SYNCED_SETTING_KEYS.has(m.uid) : !isUuid(m.uid)) return null;
  const key = byKey(m.entity, m.uid);
  if (state.tombs.has(key)) return null;
  const data = m.data && typeof m.data === 'object' ? m.data : {};
  const baseVersion = Number.isInteger(m.baseVersion) && m.baseVersion >= 0 ? m.baseVersion : 0;
  const current =
    state.current.get(key) ??
    (!def.keyed && Number.isInteger(data.legacy_local_id) ? state.current.get(byKey(m.entity, `legacy:${data.legacy_local_id}`)) : undefined) ??
    null;
  if (current && (current.isDeleted || current.lastMutationId === m.mutationId)) return null;
  const isParent = m.entity === 'account' || m.entity === 'category';
  const version = current?.version || 0;

  if (m.op === 'delete') {
    // Accounts and categories first need a check for transactions that still use them.
    if (def.keyed || isParent || !current) return null;
    const firstClaim = baseVersion === 0 && !current.lastMutationId;
    if (!firstClaim && baseVersion !== version) return null;
    for (const [, docField, uidField] of Object.values(def.refs)) {
      if (!current[uidField] && current[docField] != null) return null; // needs the reference maps
    }
    const checksum = computeRecordChecksum(m.entity, { ...current, uid: recordId(m.entity, current), isDeleted: true });
    return { m, key, current, op: 'delete', version: version + 1, checksum, resolution: firstClaim ? 'adopted' : undefined };
  }
  if (m.op !== 'upsert') return null;
  if (m.entity === 'transfer' && data.from_account_uid && data.from_account_uid === data.to_account_uid) return null;

  const refs = {};
  for (const [field, [refEntity, docField, uidField, nullable]] of Object.entries(def.refs || {})) {
    const uid = data[field];
    if (uid === null || uid === undefined) {
      if (!nullable) return null;
      refs[docField] = null;
      refs[uidField] = null;
      continue;
    }
    // The object is shared with a parent created earlier in this run, whose localId is assigned later.
    const ref = state.refs.get(byKey(refEntity, uid));
    if (!ref) return null;
    refs[uidField] = uid;
    refs[docField] = ref;
  }
  let fields;
  try {
    fields = def.toDoc(data);
  } catch (err) {
    if (err instanceof Invalid) return null;
    throw err;
  }
  const { firstClaim, checksum, error } = checkUpsert(m, data, fields, refs, current, baseVersion);
  if (error) return null;
  if (firstClaim && isParent) return null; // adopting a parent also relinks its transactions
  if (current && !firstClaim && baseVersion !== version) return null;
  return { m, key, current, op: current ? 'update' : 'insert', fields, refs, version: version + 1, checksum, firstClaim, resolution: firstClaim ? 'adopted' : undefined };
}

class RunChanged extends Error {}

/**
 * Applies the longest leading run of simple mutations in ONE transaction with bulk
 * writes: the same guarantees as one transaction per mutation (idempotency record,
 * optimistic version check, read-back before acknowledging) without a dozen database
 * round trips for each record. Returns [] when nothing can be batched or anything
 * moved underneath, so the caller falls back to the one-by-one path.
 */
async function applyRunInOneTransaction(workspaceId, mutations, meta) {
  if (mutations.length < 2) return [];
  const state = await loadRunState(workspaceId, mutations);
  const plans = [];
  const touched = new Set();
  const mutationIds = new Set();
  for (const m of mutations) {
    const plan = planSimpleMutation(m, state);
    const id = plan && String(plan.current?._id ?? plan.key);
    if (!plan || touched.has(id) || touched.has(plan.key) || mutationIds.has(m.mutationId)) break;
    touched.add(id).add(plan.key);
    mutationIds.add(m.mutationId);
    if (m.entity === 'account' || m.entity === 'category') {
      plan.ref = state.refs.get(plan.key) ?? { localId: plan.current?.localId ?? null };
      state.refs.set(plan.key, plan.ref);
    }
    plans.push(plan);
  }
  if (plans.length < 2) return [];

  try {
    return await runInTransaction((session) => writeRun(workspaceId, plans, meta, session));
  } catch (err) {
    if (err instanceof RunChanged || err?.code === 11000) return [];
    throw err;
  }
}

async function writeRun(workspaceId, plans, meta, session) {
  const now = new Date();
  const retentionUntil = new Date(now.getTime() + env.tombstoneRetentionDays * 86400_000);
  const results = new Map();

  // Parents first, so the localIds they receive are known to the records using them.
  for (const entity of ENTITY_NAMES) {
    const own = plans.filter((p) => p.m.entity === entity);
    if (own.length === 0) continue;
    const { Model, keyed } = ENTITIES[entity];
    const inserts = own.filter((p) => p.op === 'insert');
    if (inserts.length > 0 && !keyed) {
      let localId = await reserveLocalIds(Model, entity, workspaceId, inserts.length, session);
      for (const p of inserts) {
        p.localId = localId++;
        if (p.ref) p.ref.localId = p.localId;
      }
    }
    const resolveIds = (refs) => Object.fromEntries(Object.entries(refs).map(([k, v]) => [k, v && typeof v === 'object' ? v.localId : v]));

    const res = await Model.bulkWrite(
      own.map((p) => {
        const { m, current } = p;
        if (p.op === 'insert') {
          return {
            insertOne: {
              document: {
                ...p.fields,
                ...resolveIds(p.refs),
                workspaceId,
                ...(keyed ? { key: m.uid } : { uid: m.uid, localId: p.localId }),
                version: p.version - 1, // the sync plugin increments it
                checksum: p.checksum,
                lastMutationId: m.mutationId,
                isDeleted: false,
              },
            },
          };
        }
        const set =
          p.op === 'delete'
            ? {
                isDeleted: true,
                deletedAt: now,
                deletedBy: meta.actorId || 'user',
                deletionReason: 'client_delete',
                retentionUntil,
              }
            : {
                ...p.fields,
                ...resolveIds(p.refs),
                isDeleted: false,
                deletedAt: null,
                deletedBy: null,
                deletionReason: null,
                retentionUntil: null,
                ...(!keyed && (!current.uid || p.firstClaim) ? { uid: m.uid } : {}),
                ...(current.createdAtMs && !p.firstClaim ? { createdAtMs: current.createdAtMs } : {}),
              };
        return {
          updateOne: {
            filter: { _id: current._id, ...versionFilter(current) },
            update: { $set: { ...set, version: p.version, checksum: p.checksum, lastMutationId: m.mutationId } },
          },
        };
      }),
      sessionOpts(session, { ordered: true }),
    );
    if (res.insertedCount !== inserts.length || res.matchedCount !== own.length - inserts.length) {
      throw new RunChanged('a record changed while the batch was being applied');
    }

    const deletes = own.filter((p) => p.op === 'delete');
    if (deletes.length > 0) {
      await SyncTombstone.bulkWrite(
        deletes.map((p) => ({
          updateOne: {
            filter: { workspaceId, entity, uid: p.m.uid },
            update: {
              $set: {
                localId: p.current.localId ?? null,
                version: p.version,
                checksum: p.checksum,
                deletedAt: now,
                deletedBy: meta.actorId || 'user',
                deletionReason: 'client_delete',
                retentionUntil,
                syncUpdatedAt: now,
                snapshot: p.current,
              },
            },
            upsert: true,
          },
        })),
        sessionOpts(session),
      );
    }

    // Read back what is stored before acknowledging anything.
    const saved = await Model.find({ workspaceId, lastMutationId: { $in: own.map((p) => p.m.mutationId) } }, null, sessionOpts(session))
      .select({ uid: 1, key: 1, version: 1, checksum: 1, createdAtMs: 1, isDeleted: 1, lastMutationId: 1 })
      .lean();
    const savedBy = new Map(saved.map((d) => [d.lastMutationId, d]));
    for (const p of own) {
      const d = savedBy.get(p.m.mutationId);
      const deleted = p.op === 'delete';
      if (!d || d.version !== p.version || d.checksum !== p.checksum || Boolean(d.isDeleted) !== deleted) {
        throw new Error(`Persistence verification failed for ${p.op} ${p.key}`);
      }
      results.set(p, {
        ...base(p.m),
        status: 'applied',
        resolution: p.resolution,
        version: d.version,
        checksum: d.checksum,
        ...(deleted ? {} : { createdAtMs: d.createdAtMs ?? null }),
        deleted,
        persisted: true,
      });
    }
    if (deletes.length > 0) {
      const removed = await removeDeletedRecords(Model, entity, { _id: { $in: deletes.map((p) => p.current._id) } }, session);
      if (removed !== deletes.length) throw new Error(`Removed ${removed} of ${deletes.length} deleted ${entity} records`);
    }
  }

  const ordered = plans.map((p) => results.get(p));
  await SyncMutation.insertMany(
    plans.map((p, i) => ({
      workspaceId,
      mutationId: p.m.mutationId,
      batchKey: meta.batchKey || null,
      entity: p.m.entity,
      uid: p.m.uid,
      op: p.m.op,
      result: ordered[i],
    })),
    sessionOpts(session),
  );
  return ordered;
}

async function decide(workspaceId, m, meta, session) {
  const def = ENTITIES[m.entity];
  if (!def) return { ...base(m), status: 'rejected', error: 'unknown entity' };
  if (def.keyed ? !SYNCED_SETTING_KEYS.has(m.uid) : !isUuid(m.uid)) {
    return { ...base(m), status: 'rejected', error: def.keyed ? 'setting key is not synced' : 'uid must be a UUID' };
  }
  if (m.op !== 'upsert' && m.op !== 'delete') {
    return { ...base(m), status: 'rejected', error: 'op must be upsert or delete' };
  }
  if (def.keyed && m.op === 'delete') {
    return { ...base(m), status: 'rejected', error: 'settings cannot be deleted' };
  }
  if (m.entity === 'transfer' && m.op === 'upsert') {
    const data = m.data && typeof m.data === 'object' ? m.data : {};
    if (data.from_account_uid && data.from_account_uid === data.to_account_uid) {
      return { ...base(m), status: 'rejected', error: 'from_account_uid and to_account_uid must differ' };
    }
  }

  const baseVersion = Number.isInteger(m.baseVersion) && m.baseVersion >= 0 ? m.baseVersion : 0;
  const data = m.data && typeof m.data === 'object' ? m.data : {};

  for (let attempt = 0; attempt < 4; attempt++) {
    const filter = def.keyed ? { workspaceId, key: m.uid } : { workspaceId, uid: m.uid };
    let current = await def.Model.findOne(filter, null, sessionOpts(session)).lean();
    const tomb = def.keyed
      ? null
      : await SyncTombstone.findOne({ workspaceId, entity: m.entity, uid: m.uid }, null, sessionOpts(session)).lean();

    // First v2 push / upgrade adoption of a pre-v2 legacy record (matched by legacy_local_id
    // ONLY when it has never been claimed by a v2 mutation).
    if (!current && !tomb && !def.keyed && Number.isInteger(data.legacy_local_id)) {
      current = await def.Model.findOne(
        { workspaceId, localId: data.legacy_local_id, lastMutationId: { $exists: false } },
        null,
        sessionOpts(session),
      ).lean();
    }

    if (current && current.lastMutationId === m.mutationId) {
      return {
        ...base(m),
        status: 'applied',
        version: current.version,
        checksum: current.checksum || '',
        deleted: Boolean(current.isDeleted),
        persisted: true,
      };
    }

    const serverVersion = current ? current.version || 0 : tomb ? tomb.version : 0;
    const serverUpdatedMs = current
      ? current.updatedAtMs || msOf(current.syncUpdatedAt)
      : tomb
        ? msOf(tomb.deletedAt)
        : 0;
    const serverIsDeleted = Boolean(current?.isDeleted || (!current && tomb));

    if (m.op === 'delete') {
      if (serverIsDeleted) {
        return {
          ...base(m),
          status: 'applied',
          resolution: 'already_deleted',
          version: serverVersion,
          checksum: current?.checksum || tomb?.checksum || '',
          deleted: true,
          persisted: true,
        };
      }
      if (!current) {
        // Creating a tombstone directly prevents a delayed insert for the same uid from resurrecting it.
        if (!def.keyed) {
          const now = new Date();
          const retentionUntil = new Date(now.getTime() + env.tombstoneRetentionDays * 86400_000);
          await SyncTombstone.findOneAndUpdate(
            { workspaceId, entity: m.entity, uid: m.uid },
            {
              $set: {
                localId: null,
                version: 1,
                checksum: '',
                deletedAt: now,
                deletedBy: meta.actorId || 'user',
                deletionReason: 'client_delete_before_create',
                retentionUntil,
                syncUpdatedAt: now,
                snapshot: null,
              },
            },
            sessionOpts(session, { upsert: true }),
          );
        }
        return { ...base(m), status: 'applied', version: 1, deleted: true, persisted: true };
      }

      const firstClaim = baseVersion === 0 && !current.lastMutationId;
      if (!firstClaim && baseVersion !== serverVersion) {
        const refMaps = await buildRefMaps(workspaceId, session);
        return recordConflict({
          workspaceId,
          m,
          reason: 'delete_version_conflict',
          current,
          tomb,
          serverVersion,
          serverUpdatedMs,
          incomingData: { op: 'delete' },
          incomingChecksum: '',
          refMaps,
          meta,
          session,
        });
      }

      if (await hasActiveDependentTransactions(workspaceId, m.entity, current, session)) {
        return {
          ...base(m),
          status: 'retry',
          error: `Cannot delete ${m.entity} ${m.uid} while active transactions still reference it`,
        };
      }

      const now = new Date();
      const nextVersion = serverVersion + 1;
      const retentionUntil = new Date(now.getTime() + env.tombstoneRetentionDays * 86400_000);
      const refMaps = await buildRefMaps(workspaceId, session);
      const deletedChecksum = computeRecordChecksum(
        m.entity,
        { ...current, uid: recordId(m.entity, current), isDeleted: true },
        refMaps,
      );

      const upd = await def.Model.updateOne(
        { _id: current._id, ...versionFilter(current) },
        {
          $set: {
            isDeleted: true,
            deletedAt: now,
            deletedBy: meta.actorId || 'user',
            deletionReason: 'client_delete',
            retentionUntil,
            version: nextVersion,
            checksum: deletedChecksum,
            lastMutationId: m.mutationId,
          },
        },
        sessionOpts(session),
      );
      if (upd.matchedCount !== 1) continue;

      await SyncTombstone.findOneAndUpdate(
        { workspaceId, entity: m.entity, uid: m.uid },
        {
          $set: {
            localId: current.localId ?? null,
            version: nextVersion,
            checksum: deletedChecksum,
            deletedAt: now,
            deletedBy: meta.actorId || 'user',
            deletionReason: 'client_delete',
            retentionUntil,
            syncUpdatedAt: now,
            snapshot: current,
          },
        },
        sessionOpts(session, { upsert: true }),
      );

      const persisted = await def.Model.findOne({ _id: current._id }, null, sessionOpts(session))
        .select({ version: 1, checksum: 1, isDeleted: 1 })
        .lean();
      if (!persisted?.isDeleted || persisted.version !== nextVersion) {
        throw new Error(`Persistence verification failed for delete ${m.entity}:${m.uid}`);
      }
      if ((await removeDeletedRecords(def.Model, m.entity, { _id: current._id }, session)) !== 1) {
        throw new Error(`Deleted ${m.entity}:${m.uid} could not be removed`);
      }

      return {
        ...base(m),
        status: 'applied',
        resolution: firstClaim ? 'adopted' : undefined,
        version: persisted.version,
        checksum: persisted.checksum,
        deleted: true,
        persisted: true,
      };
    }

    // m.op === 'upsert'
    let fields;
    let refs = {};
    try {
      fields = def.toDoc(data);
      refs = await resolveRefs(workspaceId, m.entity, data, session);
    } catch (err) {
      if (err instanceof MissingRef) return { ...base(m), status: 'retry', error: err.message };
      if (err instanceof Invalid) return { ...base(m), status: 'rejected', error: err.message };
      throw err;
    }

    const { firstClaim: baseFirstClaim, checksum: nextChecksum, error: integrityError } = checkUpsert(m, data, fields, refs, current, baseVersion);
    if (integrityError) return { ...base(m), status: 'rejected', error: integrityError };

    let resolution;
    const firstClaim = baseFirstClaim;
    if (firstClaim) {
      resolution = 'adopted';
    } else if (serverIsDeleted) {
      // Deleted records are NEVER silently resurrected by stale clients.
      const refMaps = await buildRefMaps(workspaceId, session);
      return recordConflict({
        workspaceId,
        m,
        reason: 'deleted_record_conflict',
        current,
        tomb,
        serverVersion,
        serverUpdatedMs,
        incomingData: { ...data, ...fields },
        incomingChecksum: nextChecksum,
        refMaps,
        meta,
        session,
      });
    } else if (current && baseVersion !== serverVersion) {
      const currentChecksum = current.checksum || computeRecordChecksum(m.entity, { ...current, uid: recordId(m.entity, current) }, await buildRefMaps(workspaceId, session));
      if (currentChecksum === nextChecksum) {
        return {
          ...base(m),
          status: 'applied',
          resolution: 'converged',
          version: serverVersion,
          checksum: currentChecksum,
          deleted: false,
          persisted: true,
        };
      }
      // Phase 5: NEVER silently overwrite by newest timestamp. Preserve both versions.
      const refMaps = await buildRefMaps(workspaceId, session);
      return recordConflict({
        workspaceId,
        m,
        reason: 'version_conflict',
        current,
        tomb,
        serverVersion,
        serverUpdatedMs,
        incomingData: { ...data, ...fields },
        incomingChecksum: nextChecksum,
        refMaps,
        meta,
        session,
      });
    }

    const nextVersion = serverVersion + 1;

    if (current) {
      const set = {
        ...fields,
        ...refs,
        version: nextVersion,
        checksum: nextChecksum,
        lastMutationId: m.mutationId,
        isDeleted: false,
        deletedAt: null,
        deletedBy: null,
        deletionReason: null,
        retentionUntil: null,
      };
      if (!def.keyed) {
        // Only adopt uid when current had no uid or was never claimed by v2 yet.
        if (!current.uid || firstClaim) set.uid = m.uid;
      }
      if (current.createdAtMs && !firstClaim) set.createdAtMs = current.createdAtMs;

      const upd = await def.Model.updateOne(
        { _id: current._id, ...versionFilter(current) },
        { $set: set },
        sessionOpts(session),
      );
      if (upd.matchedCount !== 1) continue;

      if (firstClaim && set.uid && set.uid !== current.uid && current.localId != null) {
        if (m.entity === 'account') {
          await Promise.all([
            Expense.updateMany({ workspaceId, accountId: current.localId }, { $set: { accountUid: set.uid } }, sessionOpts(session)),
            Income.updateMany({ workspaceId, accountId: current.localId }, { $set: { accountUid: set.uid } }, sessionOpts(session)),
            Transfer.updateMany({ workspaceId, fromAccountId: current.localId }, { $set: { fromAccountUid: set.uid } }, sessionOpts(session)),
            Transfer.updateMany({ workspaceId, toAccountId: current.localId }, { $set: { toAccountUid: set.uid } }, sessionOpts(session)),
          ]);
        } else if (m.entity === 'category') {
          await Promise.all([
            Expense.updateMany({ workspaceId, categoryId: current.localId }, { $set: { categoryUid: set.uid } }, sessionOpts(session)),
            Income.updateMany({ workspaceId, categoryId: current.localId }, { $set: { categoryUid: set.uid } }, sessionOpts(session)),
          ]);
        }
      }

      const saved = await def.Model.findOne({ _id: current._id }, null, sessionOpts(session)).lean();
      if (!saved || saved.version !== nextVersion || saved.checksum !== nextChecksum) {
        throw new Error(`Persistence verification failed for update ${m.entity}:${m.uid}`);
      }
      return {
        ...base(m),
        status: 'applied',
        resolution,
        version: saved.version,
        checksum: saved.checksum,
        createdAtMs: saved.createdAtMs ?? null,
        deleted: false,
        persisted: true,
      };
    }

    if (def.keyed) {
      try {
        await def.Model.updateOne(
          { workspaceId, key: m.uid },
          {
            $set: {
              ...fields,
              version: nextVersion,
              checksum: nextChecksum,
              lastMutationId: m.mutationId,
              isDeleted: false,
              deletedAt: null,
            },
            $setOnInsert: { workspaceId, key: m.uid },
          },
          sessionOpts(session, { upsert: true }),
        );
      } catch (err) {
        if (err?.code === 11000) continue;
        throw err;
      }
      const saved = await def.Model.findOne({ workspaceId, key: m.uid }, null, sessionOpts(session)).lean();
      if (!saved || saved.checksum !== nextChecksum) {
        throw new Error(`Persistence verification failed for setting ${m.uid}`);
      }
      return {
        ...base(m),
        status: 'applied',
        resolution,
        version: saved.version,
        checksum: saved.checksum,
        createdAtMs: saved.createdAtMs ?? null,
        deleted: false,
        persisted: true,
      };
    }

    const localId = await nextLocalId(def.Model, m.entity, workspaceId, session);
    let createdDoc;
    try {
      const [created] = await def.Model.create(
        [
          {
            ...fields,
            ...refs,
            workspaceId,
            uid: m.uid,
            localId,
            version: serverVersion, // pre('save') increments to nextVersion
            checksum: nextChecksum,
            lastMutationId: m.mutationId,
            isDeleted: false,
          },
        ],
        sessionOpts(session),
      );
      createdDoc = created;
    } catch (err) {
      if (err?.code === 11000) continue;
      throw err;
    }

    const saved = await def.Model.findOne({ _id: createdDoc._id }, null, sessionOpts(session)).lean();
    if (!saved || saved.uid !== m.uid || saved.version !== nextVersion || saved.checksum !== nextChecksum) {
      throw new Error(`Persistence verification failed for create ${m.entity}:${m.uid}`);
    }

    return {
      ...base(m),
      status: 'applied',
      resolution,
      version: saved.version,
      checksum: saved.checksum,
      createdAtMs: saved.createdAtMs ?? null,
      deleted: false,
      persisted: true,
    };
  }
  throw new Error(`Mutation ${m.mutationId} kept conflicting with concurrent writes`);
}

/* ------------------------------------------------------------ conflict resolution */

export async function listConflicts(workspaceId, { status = 'open' } = {}) {
  const filter = { workspaceId };
  if (status && status !== 'all') filter.status = status;
  return SyncConflict.find(filter).sort({ createdAt: -1 }).lean();
}

export async function resolveConflict(
  workspaceId,
  conflictId,
  { strategy, mergedData = null, resolutionNotes = '', actorId = workspaceId, actorRole = 'user', req = null },
) {
  const allowed = ['keep_local', 'keep_cloud', 'keep_both', 'merge'];
  if (!allowed.includes(strategy)) {
    throw new Invalid(`strategy must be one of ${allowed.join(', ')}`);
  }

  return withWorkspaceLock(workspaceId, async () => {
    return runInTransaction(async (session) => {
      const conflict = await SyncConflict.findOne({ workspaceId, conflictId }, null, sessionOpts(session));
      if (!conflict) return null;
      if (conflict.status !== 'open') {
        return { conflict: conflict.toObject(), alreadyResolved: true };
      }

      const def = ENTITIES[conflict.entity];
      if (!def) throw new Invalid(`Unsupported conflict entity ${conflict.entity}`);
      const filter = def.keyed ? { workspaceId, key: conflict.uid } : { workspaceId, uid: conflict.uid };
      const current = await def.Model.findOne(filter, null, sessionOpts(session)).lean();
      const now = new Date();
      let updatedDoc = current;
      let duplicatedDoc = null;

      if (strategy === 'keep_cloud') {
        conflict.status = 'resolved_keep_cloud';
      } else if (strategy === 'keep_local' || strategy === 'merge') {
        const chosenRaw = strategy === 'merge' && mergedData && typeof mergedData === 'object' ? mergedData : conflict.localData;
        if (chosenRaw?.op === 'delete') {
          if (current && !current.isDeleted) {
            if (await hasActiveDependentTransactions(workspaceId, conflict.entity, current, session)) {
              throw new Invalid(`Cannot delete ${conflict.entity} while active transactions reference it`);
            }
            const nextVer = (current.version || 0) + 1;
            const delCheck = computeRecordChecksum(conflict.entity, { ...current, uid: conflict.uid, isDeleted: true });
            await def.Model.updateOne(
              { _id: current._id },
              {
                $set: {
                  isDeleted: true,
                  deletedAt: now,
                  deletedBy: actorId,
                  deletionReason: 'conflict_resolved_delete',
                  retentionUntil: new Date(now.getTime() + env.tombstoneRetentionDays * 86400_000),
                  version: nextVer,
                  checksum: delCheck,
                },
              },
              sessionOpts(session),
            );
            updatedDoc = await def.Model.findOne({ _id: current._id }, null, sessionOpts(session)).lean();
            await removeDeletedRecords(def.Model, conflict.entity, { _id: current._id }, session);
          }
        } else {
          const fields = def.toDoc(chosenRaw);
          const refs = await resolveRefs(workspaceId, conflict.entity, chosenRaw, session);
          const nextVer = (current?.version || conflict.serverVersion || 0) + 1;
          const checksum = computeRecordChecksum(conflict.entity, {
            ...fields,
            ...refs,
            uid: conflict.uid,
            key: conflict.uid,
            isDeleted: false,
            category_uid: chosenRaw.category_uid ?? null,
            account_uid: chosenRaw.account_uid ?? null,
            from_account_uid: chosenRaw.from_account_uid ?? null,
            to_account_uid: chosenRaw.to_account_uid ?? null,
          });
          if (current) {
            await def.Model.updateOne(
              { _id: current._id },
              {
                $set: {
                  ...fields,
                  ...refs,
                  version: nextVer,
                  checksum,
                  isDeleted: false,
                  deletedAt: null,
                  deletedBy: null,
                  deletionReason: null,
                  retentionUntil: null,
                },
              },
              sessionOpts(session),
            );
            updatedDoc = await def.Model.findOne({ _id: current._id }, null, sessionOpts(session)).lean();
          } else {
            const localId = def.keyed ? undefined : await nextLocalId(def.Model, conflict.entity, workspaceId, session);
            const [created] = await def.Model.create(
              [
                {
                  ...fields,
                  ...refs,
                  workspaceId,
                  ...(def.keyed ? { key: conflict.uid } : { uid: conflict.uid, localId }),
                  version: nextVer - 1,
                  checksum,
                  isDeleted: false,
                },
              ],
              sessionOpts(session),
            );
            updatedDoc = created.toObject();
          }
          await SyncTombstone.deleteOne({ workspaceId, entity: conflict.entity, uid: conflict.uid }, sessionOpts(session));
        }
        conflict.status = strategy === 'merge' ? 'resolved_merged' : 'resolved_keep_local';
      } else if (strategy === 'keep_both') {
        if (def.keyed) throw new Invalid('keep_both is not supported for singleton settings');
        const localRaw = conflict.localData;
        if (!localRaw || localRaw.op === 'delete') {
          throw new Invalid('keep_both requires competing non-deleted local data');
        }
        const fields = def.toDoc(localRaw);
        const refs = await resolveRefs(workspaceId, conflict.entity, localRaw, session);
        const newUid = uuidv7();
        const localId = await nextLocalId(def.Model, conflict.entity, workspaceId, session);
        const checksum = computeRecordChecksum(conflict.entity, {
          ...fields,
          ...refs,
          uid: newUid,
          isDeleted: false,
          category_uid: localRaw.category_uid ?? null,
          account_uid: localRaw.account_uid ?? null,
          from_account_uid: localRaw.from_account_uid ?? null,
          to_account_uid: localRaw.to_account_uid ?? null,
        });
        const [created] = await def.Model.create(
          [
            {
              ...fields,
              ...refs,
              workspaceId,
              uid: newUid,
              localId,
              version: 0,
              checksum,
              isDeleted: false,
            },
          ],
          sessionOpts(session),
        );
        duplicatedDoc = created.toObject();
        conflict.status = 'resolved_keep_both';
      }

      conflict.resolutionNotes = String(resolutionNotes || '').slice(0, 500);
      conflict.resolvedBy = actorId;
      conflict.resolvedAt = now;
      await conflict.save(sessionOpts(session));

      const openConflicts = await SyncConflict.countDocuments({ workspaceId, status: 'open' }, sessionOpts(session));
      await SyncState.updateOne(
        { workspaceId },
        { $set: { openConflictsCount: openConflicts } },
        sessionOpts(session),
      );

      await recordAudit({
        workspaceId,
        actorRole,
        actorId,
        action: 'sync_conflict_resolved',
        outcome: 'success',
        entity: conflict.entity,
        recordUid: conflict.uid,
        req,
        details: { conflictId, strategy, clonedUid: duplicatedDoc?.uid || null },
        session,
      });

      const refMaps = await buildRefMaps(workspaceId, session);
      return {
        conflict: conflict.toObject(),
        record: updatedDoc ? wireRecord(conflict.entity, updatedDoc, refMaps) : null,
        duplicatedRecord: duplicatedDoc ? wireRecord(conflict.entity, duplicatedDoc, refMaps) : null,
      };
    });
  });
}

/* ------------------------------------------------------------ pull & migration helpers */

/** Assigns permanent UUID v7s and canonical checksums to any legacy rows lacking them. Idempotent. */
export async function ensureUids(workspaceId, session = null) {
  // Runs on every pull, almost always with nothing to do: ask once, in parallel.
  if (!session) {
    const incomplete = await Promise.all(
      ENTITY_NAMES.map((ent) =>
        ENTITIES[ent].Model.exists({
          workspaceId,
          $or: [
            { syncUpdatedAt: { $exists: false } },
            { checksum: { $exists: false } },
            { checksum: '' },
            ...(ENTITIES[ent].keyed ? [] : [{ uid: { $exists: false } }]),
          ],
        }),
      ),
    );
    if (!incomplete.some(Boolean)) return;
  }
  for (const ent of ENTITY_NAMES) {
    await ENTITIES[ent].Model.updateMany(
      { workspaceId, syncUpdatedAt: { $exists: false } },
      { $set: { isDeleted: false } },
      sessionOpts(session),
    );
  }
  for (const ent of ['account', 'category', 'expense', 'income', 'transfer']) {
    const { Model } = ENTITIES[ent];
    const missing = await Model.find({ workspaceId, uid: { $exists: false } }, null, sessionOpts(session))
      .select({ _id: 1 })
      .lean();
    for (const d of missing) {
      await Model.updateOne(
        { _id: d._id, uid: { $exists: false } },
        { $set: { uid: uuidv7() } },
        sessionOpts(session),
      );
    }
  }

  const refMaps = await buildRefMaps(workspaceId, session);
  for (const ent of ENTITY_NAMES) {
    const def = ENTITIES[ent];
    const needChecksum = await def.Model.find(
      { workspaceId, $or: [{ checksum: { $exists: false } }, { checksum: '' }] },
      null,
      sessionOpts(session),
    ).lean();
    for (const d of needChecksum) {
      const uid = recordId(ent, d);
      const patch = { checksum: computeRecordChecksum(ent, { ...d, uid }, refMaps) };
      for (const [, [refEnt, docField, uidField]] of Object.entries(def.refs || {})) {
        if (!d[uidField] && d[docField] != null) {
          patch[uidField] = refMaps[refEnt].get(d[docField]) ?? null;
        }
      }
      await def.Model.updateOne({ _id: d._id }, { $set: patch }, sessionOpts(session));
    }
  }
}

function encodeCursor(t, id) {
  return Buffer.from(JSON.stringify({ t, id: String(id) })).toString('base64url');
}

function decodeCursor(c) {
  try {
    const v = JSON.parse(Buffer.from(String(c), 'base64url').toString('utf8'));
    if (typeof v.t === 'number' && typeof v.id === 'string') return v;
  } catch {}
  return null;
}

function toObjectId(id) {
  return new Account.base.Types.ObjectId(id);
}

export async function pullChanges(workspaceId, { cursor, resume = false, limit = 500 } = {}) {
  await ensureUids(workspaceId);
  const lim = Math.min(Math.max(1, Number(limit) || 500), 1000);
  const c = cursor ? decodeCursor(cursor) : null;
  let filterFor;
  if (!c) filterFor = () => ({ workspaceId });
  else if (resume) filterFor = () => ({ workspaceId, syncUpdatedAt: { $gte: new Date(c.t - PULL_OVERLAP_MS) } });
  else {
    filterFor = () => ({
      workspaceId,
      $or: [{ syncUpdatedAt: { $gt: new Date(c.t) } }, { syncUpdatedAt: new Date(c.t), _id: { $gt: toObjectId(c.id) } }],
    });
  }

  const sources = [
    ...ENTITY_NAMES.map((ent) => ({ ent, Model: ENTITIES[ent].Model })),
    { ent: '__tombstone', Model: SyncTombstone },
  ];
  const rows = [];
  const [refMaps, ...found] = await Promise.all([
    buildRefMaps(workspaceId),
    ...sources.map(({ Model }) => Model.find(filterFor()).sort({ syncUpdatedAt: 1, _id: 1 }).limit(lim + 1).lean()),
  ]);
  for (const [i, { ent }] of sources.entries()) {
    for (const d of found[i]) rows.push({ ent, d, t: msOf(d.syncUpdatedAt), id: String(d._id) });
  }
  rows.sort((a, b) => a.t - b.t || (a.id < b.id ? -1 : a.id > b.id ? 1 : 0));
  const page = rows.slice(0, lim);
  const seenKeys = new Set();
  const changes = [];
  for (const { ent, d } of page) {
    if (ent === '__tombstone') {
      const key = `${d.entity}:${d.uid}`;
      if (seenKeys.has(key)) continue;
      seenKeys.add(key);
      changes.push({
        entity: d.entity,
        uid: d.uid,
        version: d.version,
        checksum: d.checksum || '',
        deleted: true,
        localId: d.localId ?? null,
      });
    } else {
      const uid = recordId(ent, d);
      const key = `${ent}:${uid}`;
      if (seenKeys.has(key) && d.isDeleted) continue;
      seenKeys.add(key);
      changes.push({ ...wireRecord(ent, d, refMaps), localId: d.localId ?? null });
    }
  }
  const last = page[page.length - 1];
  return {
    changes,
    cursor: last ? encodeCursor(last.t, last.id) : cursor || null,
    hasMore: rows.length > lim,
    serverTime: Date.now(),
  };
}

/* ------------------------------------------------------------ inventory & verification */

export async function inventory(workspaceId) {
  await ensureUids(workspaceId);
  const [refMaps, tombstones, ...docsByEntity] = await Promise.all([
    buildRefMaps(workspaceId),
    SyncTombstone.find({ workspaceId }).select({ snapshot: 0 }).lean(),
    ...ENTITY_NAMES.map((ent) => ENTITIES[ent].Model.find({ workspaceId }).lean()),
  ]);
  const items = [];
  const seen = new Set();

  for (const [i, ent] of ENTITY_NAMES.entries()) {
    const def = ENTITIES[ent];
    for (const d of docsByEntity[i]) {
      const uid = recordId(ent, d);
      const key = `${ent}:${uid}`;
      seen.add(key);
      const checksum = d.checksum || computeRecordChecksum(ent, { ...d, uid }, refMaps);
      const refs = {};
      for (const [wireField, [refEnt, docField, uidField]] of Object.entries(def.refs || {})) {
        refs[wireField] = d[uidField] || (d[docField] != null ? refMaps[refEnt].get(d[docField]) ?? null : null);
      }
      items.push({
        entity: ent,
        uid,
        version: d.version || 0,
        checksum,
        deleted: Boolean(d.isDeleted),
        updatedAtMs: d.updatedAtMs ?? msOf(d.syncUpdatedAt),
        refs,
      });
    }
  }

  for (const t of tombstones) {
    const key = `${t.entity}:${t.uid}`;
    if (seen.has(key)) continue;
    items.push({
      entity: t.entity,
      uid: t.uid,
      version: t.version,
      checksum: t.checksum || '',
      deleted: true,
      updatedAtMs: msOf(t.deletedAt),
      refs: {},
    });
  }
  return items;
}

export async function verifyWorkspaceRecords(workspaceId, clientRecords = [], { markVerified = true } = {}) {
  const cloudItems = await inventory(workspaceId);
  const cloudMap = new Map();
  const duplicateServer = [];

  for (const item of cloudItems) {
    const key = `${item.entity}:${item.uid}`;
    if (cloudMap.has(key)) duplicateServer.push(key);
    cloudMap.set(key, item);
  }

  const verified = [];
  const missingOnServer = [];
  const versionMismatch = [];
  const checksumMismatch = [];
  const relationshipErrors = [];
  const clientSeen = new Set();
  const duplicateClient = [];

  const activeAccounts = new Set(
    cloudItems.filter((i) => i.entity === 'account' && !i.deleted).map((i) => i.uid),
  );
  const activeCategories = new Set(
    cloudItems.filter((i) => i.entity === 'category' && !i.deleted).map((i) => i.uid),
  );

  for (const c of clientRecords) {
    if (!c || typeof c !== 'object') continue;
    const key = `${c.entity}:${c.uid}`;
    if (clientSeen.has(key)) {
      duplicateClient.push(key);
      continue;
    }
    clientSeen.add(key);

    const srv = cloudMap.get(key);
    if (!srv || (srv.deleted && !c.deleted)) {
      missingOnServer.push(key);
      continue;
    }
    if (srv.version !== Number(c.version)) {
      versionMismatch.push({ key, clientVersion: c.version, serverVersion: srv.version });
      continue;
    }
    if (c.checksum && srv.checksum !== c.checksum) {
      checksumMismatch.push({ key, clientChecksum: c.checksum, serverChecksum: srv.checksum });
      continue;
    }
    // Verify relationship integrity on server
    if (!srv.deleted) {
      if (srv.entity === 'expense') {
        if (!activeCategories.has(srv.refs.category_uid)) {
          relationshipErrors.push({ key, missingRef: 'category_uid', refUid: srv.refs.category_uid });
          continue;
        }
        if (srv.refs.account_uid && !activeAccounts.has(srv.refs.account_uid)) {
          relationshipErrors.push({ key, missingRef: 'account_uid', refUid: srv.refs.account_uid });
          continue;
        }
      } else if (srv.entity === 'income') {
        if (!activeAccounts.has(srv.refs.account_uid)) {
          relationshipErrors.push({ key, missingRef: 'account_uid', refUid: srv.refs.account_uid });
          continue;
        }
      } else if (srv.entity === 'transfer') {
        if (!activeAccounts.has(srv.refs.from_account_uid) || !activeAccounts.has(srv.refs.to_account_uid)) {
          relationshipErrors.push({ key, missingRef: 'transfer_accounts', refs: srv.refs });
          continue;
        }
      }
    }
    verified.push(key);
  }

  const missingOnClient = [];
  for (const [key, srv] of cloudMap.entries()) {
    if (!srv.deleted && !key.startsWith('setting:') && !clientSeen.has(key)) {
      missingOnClient.push(key);
    }
  }

  const openConflicts = await SyncConflict.find({ workspaceId, status: 'open' })
    .select({ conflictId: 1, entity: 1, uid: 1, reason: 1, localVersion: 1, serverVersion: 1, createdAt: 1 })
    .lean();

  const activeCloudCount = cloudItems.filter((i) => !i.deleted).length;
  const fullyVerified =
    missingOnServer.length === 0 &&
    missingOnClient.length === 0 &&
    versionMismatch.length === 0 &&
    checksumMismatch.length === 0 &&
    relationshipErrors.length === 0 &&
    duplicateServer.length === 0 &&
    duplicateClient.length === 0 &&
    openConflicts.length === 0 &&
    verified.length === clientSeen.size;

  if (markVerified) {
    const now = new Date();
    await SyncState.findOneAndUpdate(
      { workspaceId },
      {
        $set: {
          verifiedRecordsCount: verified.length,
          openConflictsCount: openConflicts.length,
          ...(fullyVerified ? { lastVerifiedAt: now } : {}),
        },
      },
      { upsert: true },
    );
    if (fullyVerified) {
      await User.updateOne({ userId: workspaceId }, { $set: { lastVerifiedSyncAt: now } });
    }
  }

  return {
    verifiedCount: verified.length,
    cloudActiveCount: activeCloudCount,
    missingOnServer,
    missingOnClient,
    versionMismatch,
    checksumMismatch,
    relationshipErrors,
    duplicates: [...duplicateServer, ...duplicateClient],
    openConflicts,
    fullyVerified,
    verifiedAt: new Date().toISOString(),
  };
}

export async function getSyncDashboard(workspaceId) {
  const [syncState, activeCounts, tombstoneCount, openConflicts, recentReconciliation] = await Promise.all([
    SyncState.findOne({ workspaceId }).lean(),
    Promise.all(
      ENTITY_NAMES.map(async (ent) => [
        ent,
        await ENTITIES[ent].Model.countDocuments({ workspaceId, isDeleted: { $ne: true } }),
      ]),
    ),
    SyncTombstone.countDocuments({ workspaceId }),
    SyncConflict.countDocuments({ workspaceId, status: 'open' }),
    import('../models/ReconciliationLog.js').then(({ ReconciliationLog }) =>
      ReconciliationLog.findOne({ workspaceId }).sort({ completedAt: -1 }).lean(),
    ),
  ]);

  const byEntity = Object.fromEntries(activeCounts);
  const cloudRecords = Object.values(byEntity).reduce((s, n) => s + n, 0);

  return {
    workspaceId,
    cloudRecords,
    byEntity,
    tombstonesCount: tombstoneCount,
    openConflicts,
    syncState: syncState || null,
    lastReconciliation: recentReconciliation || null,
    serverTime: Date.now(),
  };
}

/** Records deleted by an earlier version were only flagged; this takes them out as well. */
export async function removeAllDeletedRecords() {
  let removed = 0;
  for (const [entity, { Model }] of Object.entries(ENTITIES)) removed += await removeDeletedRecords(Model, entity, {});
  return removed;
}

/**
 * Controlled retention policy purge: deletes tombstones and soft-deleted documents
 * ONLY after their explicit retention window has expired.
 */
export async function purgeExpiredTombstones({ now = new Date(), workspaceId = null } = {}) {
  const tombFilter = { retentionUntil: { $lte: now }, ...(workspaceId ? { workspaceId } : {}) };
  const expired = await SyncTombstone.find(tombFilter).lean();
  let purged = 0;
  for (const t of expired) {
    const def = ENTITIES[t.entity];
    if (def) {
      await def.Model.collection.deleteOne({
        workspaceId: t.workspaceId,
        ...(def.keyed ? { key: t.uid } : { uid: t.uid }),
        isDeleted: true,
      });
    }
    await SyncTombstone.deleteOne({ _id: t._id });
    purged += 1;
  }
  return { purged };
}
