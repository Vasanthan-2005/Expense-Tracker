/**
 * Expense Tracker sync protocol v2 — zero-data-loss rules:
 *
 *  - Records are identified by client-generated UUIDs (`uid`); references between
 *    records use UUIDs too. Server `localId`s are assigned here and never collide
 *    with phone autoincrement ids.
 *  - Every mutation carries a `mutationId` UUID reused on every retry; its result
 *    is stored, so retries never apply twice.
 *  - Optimistic concurrency: `baseVersion` must match, otherwise the newer change
 *    (by client time) wins and older data never overwrites newer.
 *  - Invalid data is rejected with a reason, never silently rewritten.
 *  - A mutation whose referenced record hasn't arrived yet gets `retry`, so the
 *    device keeps it queued instead of dropping it.
 *  - Deletes leave tombstones (see syncTracking.js); pull returns them.
 */
import crypto from 'node:crypto';
import { Account } from '../models/Account.js';
import { Category } from '../models/Category.js';
import { Expense } from '../models/Expense.js';
import { Income } from '../models/Income.js';
import { Setting } from '../models/Setting.js';
import { SyncMutation } from '../models/SyncMutation.js';
import { SyncTombstone } from '../models/SyncTombstone.js';
import { Transfer } from '../models/Transfer.js';
import { nextLocalId } from '../models/SyncCounter.js';
import { defaultUid, isUuid } from './uids.js';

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
  if (typeof v !== 'number' || !Number.isInteger(v) || v < min || v > max) throw new Invalid(`${k} must be an integer in [${min}, ${max}]`);
  return v;
}
function str(d, k, { max = 2000, min = 0, nullable = false } = {}) {
  const v = d[k];
  if (v === null || v === undefined) {
    if (nullable) return null;
    if (min === 0) return '';
    throw new Invalid(`${k} is required`);
  }
  if (typeof v !== 'string' || v.length > max || v.trim().length < min) throw new Invalid(`${k} must be a string of ${min}-${max} characters`);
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
  if (typeof v !== 'string' || !DATE_RE.test(v) || Number.isNaN(Date.parse(`${v}T00:00:00Z`))) throw new Invalid(`${k} must be YYYY-MM-DD`);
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

const ENTITIES = {
  account: {
    Model: Account,
    toDoc: (d) => ({
      name: str(d, 'name', { min: 1, max: 100 }).trim(),
      openingBalance: int(d, 'opening_balance'),
      iconCode: int(d, 'icon_code', { min: 0 }),
      iconFontFamily: str(d, 'icon_font_family', { max: 100, nullable: true }) ?? 'MaterialIcons',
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
      icon_font_family: r.iconFontFamily ?? null,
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
      iconFontFamily: str(d, 'icon_font_family', { max: 100, nullable: true }) ?? 'MaterialIcons',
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
      icon_font_family: r.iconFontFamily ?? null,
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
    refs: { category_uid: ['category', 'categoryId', false], account_uid: ['account', 'accountId', true] },
    toDoc: (d) => ({
      amount: int(d, 'amount', MONEY),
      note: str(d, 'note', { max: 2000, nullable: true }) ?? '',
      date: date(d, 'date'),
      time: time(d, 'time'),
      ...stamps(d),
    }),
    toWire: (r) => ({ amount: r.amount, note: r.note ?? '', date: r.date, time: r.time, created_at: r.createdAtMs, updated_at: r.updatedAtMs }),
  },
  income: {
    Model: Income,
    refs: { account_uid: ['account', 'accountId', false], category_uid: ['category', 'categoryId', true] },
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
    refs: { from_account_uid: ['account', 'fromAccountId', false], to_account_uid: ['account', 'toAccountId', false] },
    toDoc: (d) => ({
      amount: int(d, 'amount', MONEY),
      note: str(d, 'note', { max: 2000, nullable: true }) ?? '',
      date: date(d, 'date'),
      time: time(d, 'time'),
      ...stamps(d),
    }),
    toWire: (r) => ({ amount: r.amount, note: r.note ?? '', date: r.date, time: r.time, created_at: r.createdAtMs, updated_at: r.updatedAtMs }),
  },
  setting: {
    Model: Setting,
    keyed: true,
    toDoc: (d) => ({ value: str(d, 'value', { max: 10000 }), updatedAtMs: int(d, 'updated_at', { min: 1, max: MAX_MS }) }),
    toWire: (r) => ({ value: r.value, updated_at: r.updatedAtMs }),
  },
};

export const ENTITY_NAMES = Object.keys(ENTITIES);

/* ------------------------------------------------------------ helpers */

const locks = new Map();
/** Serialises writes per workspace (one API instance per deployment). */
async function withWorkspaceLock(workspaceId, fn) {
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

function recordId(entity, doc) {
  return ENTITIES[entity].keyed ? doc.key : doc.uid;
}

/** Matches the exact version we read (legacy rows have no version field). */
function versionFilter(doc) {
  return doc.version === undefined || doc.version === null ? { version: { $exists: false } } : { version: doc.version };
}

function msOf(dateLike) {
  return dateLike instanceof Date ? dateLike.getTime() : Number(dateLike) || 0;
}

/** Converts a stored doc to the wire format, resolving localId references to UIDs. */
function wireRecord(entity, doc, refMaps) {
  const def = ENTITIES[entity];
  const data = def.toWire(doc);
  for (const [field, [refEntity, docField]] of Object.entries(def.refs || {})) {
    const localId = doc[docField];
    data[field] = localId === null || localId === undefined ? null : (refMaps[refEntity].get(localId) ?? null);
  }
  return { entity, uid: recordId(entity, doc), version: doc.version || 0, deleted: false, data };
}

async function resolveRefs(workspaceId, entity, data) {
  const out = {};
  for (const [field, [refEntity, docField, nullable]] of Object.entries(ENTITIES[entity].refs || {})) {
    const uid = data[field];
    if (uid === null || uid === undefined) {
      if (!nullable) throw new Invalid(`${field} is required`);
      out[docField] = null;
      continue;
    }
    if (!isUuid(uid)) throw new Invalid(`${field} must be a UUID`);
    const ref = await ENTITIES[refEntity].Model.findOne({ workspaceId, uid }).select({ localId: 1 }).lean();
    if (!ref) {
      const tomb = await SyncTombstone.findOne({ workspaceId, entity: refEntity, uid }).lean();
      if (tomb?.localId != null) {
        out[docField] = tomb.localId; // referencing a deleted record keeps its old id
        continue;
      }
      throw new MissingRef(`${field} ${uid} has not been synced yet`);
    }
    out[docField] = ref.localId;
  }
  return out;
}

/* ------------------------------------------------------------ push */

export async function pushMutations(workspaceId, mutations) {
  return withWorkspaceLock(workspaceId, async () => {
    const results = [];
    for (const m of mutations) results.push(await applyMutation(workspaceId, m));
    return results;
  });
}

function base(m) {
  return { mutationId: m?.mutationId, entity: m?.entity, uid: m?.uid };
}

async function applyMutation(workspaceId, m) {
  if (!m || typeof m !== 'object' || !isUuid(m.mutationId)) {
    return { ...base(m), status: 'rejected', error: 'mutationId must be a UUID' };
  }
  const prior = await SyncMutation.findOne({ workspaceId, mutationId: m.mutationId }).lean();
  if (prior) return { ...prior.result, replayed: true };

  const result = await decide(workspaceId, m);
  // 'retry' is transient (a referenced record is still in flight): don't pin it.
  if (result.status !== 'retry') {
    await SyncMutation.create({ workspaceId, mutationId: m.mutationId, result }).catch((err) => {
      if (err?.code !== 11000) throw err;
    });
  }
  return result;
}

async function decide(workspaceId, m) {
  const def = ENTITIES[m.entity];
  if (!def) return { ...base(m), status: 'rejected', error: 'unknown entity' };
  if (def.keyed ? !SYNCED_SETTING_KEYS.has(m.uid) : !isUuid(m.uid)) {
    return { ...base(m), status: 'rejected', error: def.keyed ? 'setting key is not synced' : 'uid must be a UUID' };
  }
  if (m.op !== 'upsert' && m.op !== 'delete') return { ...base(m), status: 'rejected', error: 'op must be upsert or delete' };
  if (def.keyed && m.op === 'delete') return { ...base(m), status: 'rejected', error: 'settings cannot be deleted' };
  const baseVersion = Number.isInteger(m.baseVersion) && m.baseVersion >= 0 ? m.baseVersion : 0;
  const clientMs = Number(m.clientUpdatedAtMs) || 0;
  const data = m.data && typeof m.data === 'object' ? m.data : {};

  for (let attempt = 0; attempt < 4; attempt++) {
    const filter = def.keyed ? { workspaceId, key: m.uid } : { workspaceId, uid: m.uid };
    let current = await def.Model.findOne(filter).lean();
    const tomb = def.keyed ? null : await SyncTombstone.findOne({ workspaceId, entity: m.entity, uid: m.uid }).lean();

    // First v2 push (or a delete queued under v1) of a record this phone created
    // through the older v1 sync: adopt it (keep its server localId) instead of
    // creating a duplicate, or delete the right legacy row.
    if (!current && !tomb && !def.keyed && Number.isInteger(data.legacy_local_id)) {
      current = await def.Model.findOne({ workspaceId, localId: data.legacy_local_id, lastMutationId: { $exists: false } }).lean();
    }

    if (current && current.lastMutationId === m.mutationId) {
      return { ...base(m), status: 'applied', version: current.version };
    }

    const serverVersion = current ? current.version || 0 : tomb ? tomb.version : 0;
    const serverUpdatedMs = current ? current.updatedAtMs || msOf(current.syncUpdatedAt) : tomb ? msOf(tomb.deletedAt) : 0;
    let resolution;
    // A record no v2 client has ever written (seeded default, v1 upload, legacy
    // row) is this device's own data the first time it pushes it: adopt it.
    const firstClaim = baseVersion === 0 && current && !current.lastMutationId;
    if (firstClaim) resolution = 'adopted';
    else if ((current || tomb) && baseVersion !== serverVersion) {
      if (clientMs <= serverUpdatedMs) {
        const refMaps = await buildRefMaps(workspaceId);
        return {
          ...base(m),
          status: 'conflict',
          version: serverVersion,
          server: current ? wireRecord(m.entity, current, refMaps) : { entity: m.entity, uid: m.uid, version: tomb.version, deleted: true },
        };
      }
      resolution = 'client-newer';
    }

    if (m.op === 'delete') {
      if (!current) return { ...base(m), status: 'applied', version: serverVersion };
      const del = await def.Model.deleteOne({ _id: current._id, ...versionFilter(current) });
      if (del.deletedCount === 1) return { ...base(m), status: 'applied', resolution, version: serverVersion + 1 };
      continue; // changed underneath us: re-evaluate
    }

    let fields;
    try {
      fields = { ...def.toDoc(data), ...(await resolveRefs(workspaceId, m.entity, data)) };
    } catch (err) {
      if (err instanceof MissingRef) return { ...base(m), status: 'retry', error: err.message };
      if (err instanceof Invalid) return { ...base(m), status: 'rejected', error: err.message };
      throw err;
    }
    const nextVersion = serverVersion + 1;

    if (current) {
      const set = { ...fields, version: nextVersion, lastMutationId: m.mutationId };
      if (!def.keyed) set.uid = m.uid;
      if (current.createdAtMs) set.createdAtMs = current.createdAtMs; // immutable once stored
      const upd = await def.Model.updateOne({ _id: current._id, ...versionFilter(current) }, { $set: set });
      if (upd.matchedCount === 1) return { ...base(m), status: 'applied', resolution, version: nextVersion };
      continue;
    }

    if (def.keyed) {
      try {
        await def.Model.updateOne(
          { workspaceId, key: m.uid },
          { $set: { ...fields, version: nextVersion, lastMutationId: m.mutationId }, $setOnInsert: { workspaceId, key: m.uid } },
          { upsert: true },
        );
      } catch (err) {
        if (err?.code === 11000) continue;
        throw err;
      }
      return { ...base(m), status: 'applied', resolution, version: nextVersion };
    }

    const localId = await nextLocalId(def.Model, m.entity, workspaceId);
    try {
      // The save hook adds 1, landing on nextVersion.
      await def.Model.create({ ...fields, workspaceId, uid: m.uid, localId, version: serverVersion, lastMutationId: m.mutationId });
    } catch (err) {
      if (err?.code === 11000) continue; // raced: re-evaluate against the winner
      throw err;
    }
    if (tomb) await SyncTombstone.deleteOne({ _id: tomb._id });
    return { ...base(m), status: 'applied', resolution, version: nextVersion };
  }
  throw new Error(`Mutation ${m.mutationId} kept conflicting with concurrent writes`);
}

/* ------------------------------------------------------------ pull */

async function buildRefMaps(workspaceId) {
  const maps = { account: new Map(), category: new Map() };
  for (const ent of ['account', 'category']) {
    for (const d of await ENTITIES[ent].Model.find({ workspaceId }).select({ localId: 1, uid: 1 }).lean()) maps[ent].set(d.localId, d.uid);
    for (const t of await SyncTombstone.find({ workspaceId, entity: ent }).select({ localId: 1, uid: 1 }).lean()) {
      if (t.localId != null && !maps[ent].has(t.localId)) maps[ent].set(t.localId, t.uid);
    }
  }
  return maps;
}

/** Gives every legacy record (written before v2 existed) a UID. Idempotent. */
export async function ensureUids(workspaceId) {
  // Stamp any legacy row that predates sync tracking so cursors can see it.
  for (const ent of ENTITY_NAMES) {
    await ENTITIES[ent].Model.updateMany({ workspaceId, syncUpdatedAt: { $exists: false } }, { $set: {} });
  }
  for (const ent of ['account', 'category', 'expense', 'income', 'transfer']) {
    const { Model } = ENTITIES[ent];
    const missing = await Model.find({ workspaceId, uid: { $exists: false } }).select({ localId: 1, isDefault: 1 }).lean();
    for (const d of missing) {
      const deterministic =
        (ent === 'account' && d.isDefault !== undefined && d.localId >= 1 && d.localId <= 4) ||
        (ent === 'category' && d.localId >= 1 && d.localId <= 13);
      const uid = deterministic ? defaultUid(ent, d.localId) : crypto.randomUUID();
      await Model.updateOne({ _id: d._id, uid: { $exists: false } }, { $set: { uid } }).catch(async (err) => {
        if (err?.code !== 11000) throw err;
        await Model.updateOne({ _id: d._id, uid: { $exists: false } }, { $set: { uid: crypto.randomUUID() } });
      });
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

/**
 * Changes after `cursor`. With `resume`, the window starts PULL_OVERLAP_MS
 * earlier so a write that committed late is never skipped; re-delivered
 * records are harmless because clients apply by uid + version.
 */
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
  for (const { ent, Model } of sources) {
    // Legacy docs without syncUpdatedAt are included only in a full (cursor-less) pull.
    const docs = await Model.find(filterFor()).sort({ syncUpdatedAt: 1, _id: 1 }).limit(lim + 1).lean();
    for (const d of docs) rows.push({ ent, d, t: msOf(d.syncUpdatedAt), id: String(d._id) });
  }
  rows.sort((a, b) => a.t - b.t || (a.id < b.id ? -1 : a.id > b.id ? 1 : 0));
  const page = rows.slice(0, lim);
  const refMaps = await buildRefMaps(workspaceId);
  const changes = page.map(({ ent, d }) =>
    ent === '__tombstone'
      ? { entity: d.entity, uid: d.uid, version: d.version, deleted: true, localId: d.localId ?? null }
      : { ...wireRecord(ent, d, refMaps), localId: d.localId ?? null },
  );
  const last = page[page.length - 1];
  return {
    changes,
    cursor: last ? encodeCursor(last.t, last.id) : cursor || null,
    hasMore: rows.length > lim,
    serverTime: Date.now(),
  };
}

function toObjectId(id) {
  return new Account.base.Types.ObjectId(id);
}

/* ------------------------------------------------------------ inventory */

export async function inventory(workspaceId) {
  await ensureUids(workspaceId);
  const items = [];
  for (const ent of ENTITY_NAMES) {
    const def = ENTITIES[ent];
    const docs = await def.Model.find({ workspaceId }).select({ uid: 1, key: 1, version: 1, updatedAtMs: 1 }).lean();
    for (const d of docs) items.push({ entity: ent, uid: recordId(ent, d), version: d.version || 0, deleted: false, updatedAtMs: d.updatedAtMs ?? null });
  }
  for (const t of await SyncTombstone.find({ workspaceId }).lean()) {
    items.push({ entity: t.entity, uid: t.uid, version: t.version, deleted: true, updatedAtMs: msOf(t.deletedAt) });
  }
  return items;
}
