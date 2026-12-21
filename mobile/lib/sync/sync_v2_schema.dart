import 'package:sqflite/sqflite.dart';

import 'sync_checksum.dart';
import 'sync_ids.dart';

/// Synced tables, in dependency order (referenced records first).
const List<({String table, String entity})> kSyncedTables = [
  (table: 'accounts', entity: 'account'),
  (table: 'categories', entity: 'category'),
  (table: 'expenses', entity: 'expense'),
  (table: 'incomes', entity: 'income'),
  (table: 'transfers', entity: 'transfer'),
];

/// Settings that sync across devices. Must match `SYNCED_SETTING_KEYS` in
/// backend/src/sync/v2Engine.js. Device-only and auth keys never leave the phone.
const List<String> kSyncedSettingKeys = [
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
];

const String _remoteGuard = '(SELECT applying_remote FROM sync_runtime WHERE id = 1) = 0';

Future<bool> _hasColumn(DatabaseExecutor db, String table, String column) async {
  final cols = await db.rawQuery('PRAGMA table_info($table)');
  return cols.any((c) => c['name'] == column);
}

/// Installs sync protocol v2 + zero-data-loss hardening (schema version 11). Idempotent.
///
/// * Adds `uid` (permanent UUID v7), `server_version`, `checksum`, `last_synced_checksum`,
///   `is_deleted`, and `deleted_at` columns to every synced table without touching user data.
/// * Creates durable outbox (`sync_changes` with worker lock + dead-letter fields),
///   conflict preservation (`sync_conflicts`), deletion history (`local_tombstones`),
///   quarantine (`quarantined_records`), resumable migration tables (`migration_runs` /
///   `migration_items`), and reconciliation log (`reconciliation_history`).
/// * [enqueueExisting]: on upgrades from pre-v2 schemas, queues existing records immediately.
Future<void> applySyncV2Schema(DatabaseExecutor db, {required bool enqueueExisting}) async {
  await db.execute('''
    CREATE TABLE IF NOT EXISTS sync_runtime (
      id INTEGER PRIMARY KEY CHECK (id = 1),
      applying_remote INTEGER NOT NULL DEFAULT 0
    )
  ''');
  await db.execute('INSERT OR IGNORE INTO sync_runtime (id, applying_remote) VALUES (1, 0)');
  // A crash mid-pull or mid-maintenance must never leave triggers disabled.
  await db.execute('UPDATE sync_runtime SET applying_remote = 0 WHERE id = 1');

  await db.execute('''
    CREATE TABLE IF NOT EXISTS sync_changes (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      entity TEXT NOT NULL,
      uid TEXT NOT NULL,
      op TEXT NOT NULL,
      local_id INTEGER,
      mutation_id TEXT NOT NULL UNIQUE,
      changed_at INTEGER NOT NULL,
      legacy INTEGER NOT NULL DEFAULT 0,
      status TEXT NOT NULL DEFAULT 'pending',
      attempts INTEGER NOT NULL DEFAULT 0,
      next_attempt_at INTEGER NOT NULL DEFAULT 0,
      last_error TEXT,
      worker_id TEXT,
      locked_at INTEGER,
      dead_lettered_at INTEGER,
      last_error_code TEXT
    )
  ''');
  for (final colDef in const [
    ('worker_id', 'TEXT'),
    ('locked_at', 'INTEGER'),
    ('dead_lettered_at', 'INTEGER'),
    ('last_error_code', 'TEXT'),
  ]) {
    if (!await _hasColumn(db, 'sync_changes', colDef.$1)) {
      await db.execute('ALTER TABLE sync_changes ADD COLUMN ${colDef.$1} ${colDef.$2}');
    }
  }
  await db.execute('CREATE INDEX IF NOT EXISTS idx_sync_changes_uid ON sync_changes(entity, uid)');
  await db.execute('CREATE INDEX IF NOT EXISTS idx_sync_changes_due ON sync_changes(status, next_attempt_at, id)');

  await db.execute('''
    CREATE TABLE IF NOT EXISTS sync_conflicts (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      entity TEXT NOT NULL,
      uid TEXT NOT NULL,
      local_json TEXT,
      server_json TEXT,
      created_at INTEGER NOT NULL,
      reviewed INTEGER NOT NULL DEFAULT 0,
      conflict_id TEXT,
      reason TEXT,
      status TEXT NOT NULL DEFAULT 'open',
      local_version INTEGER,
      server_version INTEGER,
      local_checksum TEXT,
      server_checksum TEXT,
      resolved_at INTEGER
    )
  ''');
  for (final colDef in const [
    ('conflict_id', 'TEXT'),
    ('reason', 'TEXT'),
    ('status', "TEXT NOT NULL DEFAULT 'open'"),
    ('local_version', 'INTEGER'),
    ('server_version', 'INTEGER'),
    ('local_checksum', 'TEXT'),
    ('server_checksum', 'TEXT'),
    ('resolved_at', 'INTEGER'),
  ]) {
    if (!await _hasColumn(db, 'sync_conflicts', colDef.$1)) {
      await db.execute('ALTER TABLE sync_conflicts ADD COLUMN ${colDef.$1} ${colDef.$2}');
    }
  }

  await db.execute('''
    CREATE TABLE IF NOT EXISTS local_tombstones (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      entity TEXT NOT NULL,
      uid TEXT NOT NULL,
      local_id INTEGER,
      version INTEGER NOT NULL DEFAULT 0,
      checksum TEXT,
      snapshot_json TEXT NOT NULL,
      deleted_at INTEGER NOT NULL,
      synced INTEGER NOT NULL DEFAULT 0,
      UNIQUE(entity, uid)
    )
  ''');

  await db.execute('''
    CREATE TABLE IF NOT EXISTS quarantined_records (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      source_name TEXT NOT NULL,
      entity TEXT NOT NULL,
      raw_id TEXT,
      reason TEXT NOT NULL,
      payload_json TEXT NOT NULL,
      status TEXT NOT NULL DEFAULT 'quarantined',
      created_at INTEGER NOT NULL
    )
  ''');

  await db.execute('''
    CREATE TABLE IF NOT EXISTS migration_runs (
      run_id TEXT PRIMARY KEY,
      status TEXT NOT NULL,
      sources_json TEXT NOT NULL,
      total_identified INTEGER NOT NULL DEFAULT 0,
      migrated_count INTEGER NOT NULL DEFAULT 0,
      verified_count INTEGER NOT NULL DEFAULT 0,
      quarantined_count INTEGER NOT NULL DEFAULT 0,
      failed_count INTEGER NOT NULL DEFAULT 0,
      started_at INTEGER NOT NULL,
      completed_at INTEGER,
      last_error TEXT
    )
  ''');

  await db.execute('''
    CREATE TABLE IF NOT EXISTS migration_items (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      run_id TEXT NOT NULL,
      source_name TEXT NOT NULL,
      entity TEXT NOT NULL,
      uid TEXT NOT NULL,
      legacy_id INTEGER,
      checksum TEXT NOT NULL,
      status TEXT NOT NULL DEFAULT 'pending',
      error TEXT,
      updated_at INTEGER NOT NULL,
      UNIQUE(run_id, entity, uid)
    )
  ''');

  await db.execute('''
    CREATE TABLE IF NOT EXISTS reconciliation_history (
      reconciliation_id TEXT PRIMARY KEY,
      status TEXT NOT NULL,
      local_count INTEGER NOT NULL DEFAULT 0,
      cloud_count INTEGER NOT NULL DEFAULT 0,
      verified_count INTEGER NOT NULL DEFAULT 0,
      missing_in_cloud_count INTEGER NOT NULL DEFAULT 0,
      missing_locally_count INTEGER NOT NULL DEFAULT 0,
      version_mismatches_count INTEGER NOT NULL DEFAULT 0,
      checksum_mismatches_count INTEGER NOT NULL DEFAULT 0,
      conflicts_count INTEGER NOT NULL DEFAULT 0,
      repaired_count INTEGER NOT NULL DEFAULT 0,
      report_json TEXT NOT NULL,
      created_at INTEGER NOT NULL
    )
  ''');

  for (final t in kSyncedTables) {
    if (!await _hasColumn(db, t.table, 'uid')) {
      await db.execute('ALTER TABLE ${t.table} ADD COLUMN uid TEXT');
    }
    if (!await _hasColumn(db, t.table, 'server_version')) {
      await db.execute('ALTER TABLE ${t.table} ADD COLUMN server_version INTEGER NOT NULL DEFAULT 0');
    }
    if (!await _hasColumn(db, t.table, 'checksum')) {
      await db.execute('ALTER TABLE ${t.table} ADD COLUMN checksum TEXT');
    }
    if (!await _hasColumn(db, t.table, 'last_synced_checksum')) {
      await db.execute('ALTER TABLE ${t.table} ADD COLUMN last_synced_checksum TEXT');
    }
    if (!await _hasColumn(db, t.table, 'is_deleted')) {
      await db.execute('ALTER TABLE ${t.table} ADD COLUMN is_deleted INTEGER NOT NULL DEFAULT 0');
    }
    if (!await _hasColumn(db, t.table, 'deleted_at')) {
      await db.execute('ALTER TABLE ${t.table} ADD COLUMN deleted_at INTEGER');
    }
  }
  if (!await _hasColumn(db, 'categories', 'updated_at')) {
    await db.execute('ALTER TABLE categories ADD COLUMN updated_at INTEGER');
    await db.execute('UPDATE categories SET updated_at = created_at WHERE updated_at IS NULL');
  }

  // Assign RFC 9562 UUID v7 ONLY where uid is missing or invalid; NEVER regenerate existing valid UUIDs.
  await db.execute('UPDATE sync_runtime SET applying_remote = 1 WHERE id = 1');
  try {
    for (final t in kSyncedTables) {
      final rows = await db.query(t.table, columns: ['id', 'uid', 'created_at'], orderBy: 'id ASC');
      for (final r in rows) {
        final existingUid = r['uid'] as String?;
        if (!isUuid(existingUid)) {
          final id = r['id'] as int;
          final createdAt = (r['created_at'] as int?) ?? DateTime.now().millisecondsSinceEpoch;
          await db.update(t.table, {'uid': uuidV7(createdAt)}, where: 'id = ?', whereArgs: [id]);
        }
      }
      await db.execute('CREATE UNIQUE INDEX IF NOT EXISTS idx_${t.table}_uid ON ${t.table}(uid)');
    }

    // Backfill canonical SHA-256 checksums for every row missing one.
    final acctMap = <int, String>{};
    for (final a in await db.query('accounts', columns: ['id', 'uid'])) {
      if (a['uid'] is String) acctMap[a['id'] as int] = a['uid'] as String;
    }
    final catMap = <int, String>{};
    for (final c in await db.query('categories', columns: ['id', 'uid'])) {
      if (c['uid'] is String) catMap[c['id'] as int] = c['uid'] as String;
    }
    for (final t in kSyncedTables) {
      final rows = await db.query(t.table, where: "checksum IS NULL OR checksum = ''");
      for (final row in rows) {
        final sum = SyncChecksum.computeRecordChecksum(
          t.entity,
          row,
          accountUidById: acctMap,
          categoryUidById: catMap,
        );
        await db.update(t.table, {'checksum': sum}, where: 'id = ?', whereArgs: [row['id']]);
      }
    }
  } finally {
    await db.execute('UPDATE sync_runtime SET applying_remote = 0 WHERE id = 1');
  }

  if (enqueueExisting) {
    final already = Sqflite.firstIntValue(await db.rawQuery('SELECT COUNT(*) FROM sync_changes WHERE legacy = 1')) ?? 0;
    if (already == 0) await _enqueueExisting(db);
  }

  await _installTriggers(db);
}

Future<void> _enqueueExisting(DatabaseExecutor db) async {
  for (final t in kSyncedTables) {
    final rows = await db.rawQuery('SELECT id, uid, COALESCE(updated_at, created_at) AS stamp FROM ${t.table} ORDER BY id');
    for (final r in rows) {
      final uid = r['uid'] as String?;
      if (uid == null) continue;
      final exists = Sqflite.firstIntValue(
            await db.rawQuery(
              "SELECT COUNT(*) FROM sync_changes WHERE entity = ? AND uid = ? AND status IN ('pending', 'dead_letter')",
              [t.entity, uid],
            ),
          ) ??
          0;
      if (exists > 0) continue;
      await db.insert('sync_changes', {
        'entity': t.entity,
        'uid': uid,
        'op': 'upsert',
        'local_id': r['id'],
        'mutation_id': uuidV7(),
        'changed_at': (r['stamp'] as int?) ?? DateTime.now().millisecondsSinceEpoch,
        'legacy': 1,
      });
    }
  }
  final settings = await db.query(
    'settings',
    where: 'key IN (${List.filled(kSyncedSettingKeys.length, '?').join(',')})',
    whereArgs: kSyncedSettingKeys,
  );
  for (final s in settings) {
    final key = s['key'] as String;
    final exists = Sqflite.firstIntValue(
          await db.rawQuery(
            "SELECT COUNT(*) FROM sync_changes WHERE entity = 'setting' AND uid = ? AND status IN ('pending', 'dead_letter')",
            [key],
          ),
        ) ??
        0;
    if (exists > 0) continue;
    await db.insert('sync_changes', {
      'entity': 'setting',
      'uid': key,
      'op': 'upsert',
      'mutation_id': uuidV7(),
      'changed_at': DateTime.now().millisecondsSinceEpoch,
      'legacy': 1,
    });
  }

  // Deletes the old sync never delivered: the server may still hold those rows.
  final legacyQueue = await db.rawQuery("SELECT name FROM sqlite_master WHERE type='table' AND name='sync_queue'");
  if (legacyQueue.isNotEmpty) {
    final pendingDeletes = await db.query('sync_queue', where: "operation = 'delete'");
    for (final d in pendingDeletes) {
      final entity = d['entity_type'] as String?;
      final localId = int.tryParse('${d['entity_key']}');
      if (localId == null || !kSyncedTables.any((t) => t.entity == entity)) continue;
      await db.insert('sync_changes', {
        'entity': entity,
        'uid': uuidV7(), // server row's uid unknown; matched by legacy_local_id
        'op': 'delete',
        'local_id': localId,
        'mutation_id': uuidV7(),
        'changed_at': (d['updated_at'] as int?) ?? DateTime.now().millisecondsSinceEpoch,
        'legacy': 1,
      });
    }
    final clearAll = await db.query('sync_queue', where: "operation = 'clear_all'", limit: 1);
    if (clearAll.isNotEmpty) {
      await db.insert(
        'settings',
        {'key': 'sync_v1_pending_clear_all', 'value': 'true'},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
  }
}

Future<void> _installTriggers(DatabaseExecutor db) async {
  for (final t in kSyncedTables) {
    final tbl = t.table;
    final ent = t.entity;
    for (final suffix in ['ai', 'au', 'ad']) {
      await db.execute('DROP TRIGGER IF EXISTS sync_${tbl}_$suffix');
    }
    await db.execute('''
      CREATE TRIGGER sync_${tbl}_ai AFTER INSERT ON $tbl WHEN $_remoteGuard
      BEGIN
        UPDATE $tbl SET uid = $kSqlUuid WHERE id = NEW.id AND (uid IS NULL OR uid = '');
        INSERT INTO sync_changes (entity, uid, op, local_id, mutation_id, changed_at)
        VALUES ('$ent', (SELECT uid FROM $tbl WHERE id = NEW.id), 'upsert', NEW.id, $kSqlUuid, $kSqlNowMs);
      END
    ''');
    await db.execute('''
      CREATE TRIGGER sync_${tbl}_au AFTER UPDATE ON $tbl WHEN $_remoteGuard AND OLD.uid IS NOT NULL
      BEGIN
        INSERT INTO sync_changes (entity, uid, op, local_id, mutation_id, changed_at)
        VALUES (
          '$ent',
          NEW.uid,
          CASE WHEN COALESCE(NEW.is_deleted, 0) = 1 THEN 'delete' ELSE 'upsert' END,
          NEW.id,
          $kSqlUuid,
          $kSqlNowMs
        );
      END
    ''');
    await db.execute('''
      CREATE TRIGGER sync_${tbl}_ad AFTER DELETE ON $tbl WHEN $_remoteGuard AND OLD.uid IS NOT NULL
      BEGIN
        INSERT OR IGNORE INTO local_tombstones (entity, uid, local_id, version, checksum, snapshot_json, deleted_at, synced)
        VALUES ('$ent', OLD.uid, OLD.id, COALESCE(OLD.server_version, 0), OLD.checksum, '{}', $kSqlNowMs, 0);
        INSERT INTO sync_changes (entity, uid, op, local_id, mutation_id, changed_at)
        VALUES ('$ent', OLD.uid, 'delete', OLD.id, $kSqlUuid, $kSqlNowMs);
      END
    ''');
  }

  final keyList = kSyncedSettingKeys.map((k) => "'$k'").join(', ');
  await db.execute('DROP TRIGGER IF EXISTS sync_settings_ai');
  await db.execute('DROP TRIGGER IF EXISTS sync_settings_au');
  await db.execute('''
    CREATE TRIGGER sync_settings_ai AFTER INSERT ON settings WHEN $_remoteGuard AND NEW.key IN ($keyList)
    BEGIN
      INSERT INTO sync_changes (entity, uid, op, mutation_id, changed_at)
      VALUES ('setting', NEW.key, 'upsert', $kSqlUuid, $kSqlNowMs);
    END
  ''');
  await db.execute('''
    CREATE TRIGGER sync_settings_au AFTER UPDATE ON settings WHEN $_remoteGuard AND NEW.key IN ($keyList) AND OLD.value IS NOT NEW.value
    BEGIN
      INSERT INTO sync_changes (entity, uid, op, mutation_id, changed_at)
      VALUES ('setting', NEW.key, 'upsert', $kSqlUuid, $kSqlNowMs);
    END
  ''');
}
