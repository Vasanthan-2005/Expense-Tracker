import 'package:sqflite/sqflite.dart';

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

/// Installs sync protocol v2 (schema version 10). Idempotent.
///
/// * Adds `uid` (stable UUID) and `server_version` to every synced table.
/// * Creates the durable outbox `sync_changes`, written ONLY by triggers, so
///   every write — any Dart code path, the native quick-add bubble, migrations —
///   is captured in the same SQL statement that changes the data.
/// * [enqueueExisting]: on an upgrade, queues every existing record so data the
///   old sync never delivered is guaranteed to reach the server. On a fresh
///   install the seeded defaults are NOT queued (the server's copy is pulled).
Future<void> applySyncV2Schema(DatabaseExecutor db, {required bool enqueueExisting}) async {
  await db.execute('''
    CREATE TABLE IF NOT EXISTS sync_runtime (
      id INTEGER PRIMARY KEY CHECK (id = 1),
      applying_remote INTEGER NOT NULL DEFAULT 0
    )
  ''');
  await db.execute('INSERT OR IGNORE INTO sync_runtime (id, applying_remote) VALUES (1, 0)');
  // A crash mid-pull must not leave triggers disabled.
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
      last_error TEXT
    )
  ''');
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
      reviewed INTEGER NOT NULL DEFAULT 0
    )
  ''');

  for (final t in kSyncedTables) {
    if (!await _hasColumn(db, t.table, 'uid')) {
      await db.execute('ALTER TABLE ${t.table} ADD COLUMN uid TEXT');
    }
    if (!await _hasColumn(db, t.table, 'server_version')) {
      await db.execute('ALTER TABLE ${t.table} ADD COLUMN server_version INTEGER NOT NULL DEFAULT 0');
    }
  }
  if (!await _hasColumn(db, 'categories', 'updated_at')) {
    await db.execute('ALTER TABLE categories ADD COLUMN updated_at INTEGER');
    await db.execute('UPDATE categories SET updated_at = created_at WHERE updated_at IS NULL');
  }

  // Backfill UIDs. Built-in defaults (fixed ids) get deterministic UIDs.
  for (final t in kSyncedTables) {
    final rows = await db.query(t.table, columns: ['id'], where: 'uid IS NULL');
    for (final r in rows) {
      final id = r['id'] as int;
      final isDefault = (t.entity == 'account' && id >= 1 && id <= 4) || (t.entity == 'category' && id >= 1 && id <= 13);
      await db.update(t.table, {'uid': isDefault ? defaultUid(t.entity, id) : uuidV4()}, where: 'id = ?', whereArgs: [id]);
    }
    await db.execute('CREATE UNIQUE INDEX IF NOT EXISTS idx_${t.table}_uid ON ${t.table}(uid)');
  }

  if (enqueueExisting) {
    final already = Sqflite.firstIntValue(await db.rawQuery('SELECT COUNT(*) FROM sync_changes WHERE legacy = 1')) ?? 0;
    if (already == 0) await _enqueueExisting(db);
  }

  await _installTriggers(db);
}

Future<void> _enqueueExisting(DatabaseExecutor db) async {
  for (final t in kSyncedTables) {
    final stampCol = t.table == 'categories' ? 'COALESCE(updated_at, created_at)' : 'COALESCE(updated_at, created_at)';
    final rows = await db.rawQuery('SELECT id, uid, $stampCol AS stamp FROM ${t.table} ORDER BY id');
    for (final r in rows) {
      await db.insert('sync_changes', {
        'entity': t.entity,
        'uid': r['uid'],
        'op': 'upsert',
        'local_id': r['id'],
        'mutation_id': uuidV4(),
        'changed_at': (r['stamp'] as int?) ?? DateTime.now().millisecondsSinceEpoch,
        'legacy': 1,
      });
    }
  }
  final settings = await db.query('settings', where: 'key IN (${List.filled(kSyncedSettingKeys.length, '?').join(',')})', whereArgs: kSyncedSettingKeys);
  for (final s in settings) {
    await db.insert('sync_changes', {
      'entity': 'setting',
      'uid': s['key'],
      'op': 'upsert',
      'mutation_id': uuidV4(),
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
        'uid': uuidV4(), // the server row's uid is unknown; matched by legacy_local_id
        'op': 'delete',
        'local_id': localId,
        'mutation_id': uuidV4(),
        'changed_at': (d['updated_at'] as int?) ?? DateTime.now().millisecondsSinceEpoch,
        'legacy': 1,
      });
    }
    final clearAll = await db.query('sync_queue', where: "operation = 'clear_all'", limit: 1);
    if (clearAll.isNotEmpty) {
      // Never wipe the server automatically; surface it in the integrity report.
      await db.insert('settings', {'key': 'sync_v1_pending_clear_all', 'value': 'true'}, conflictAlgorithm: ConflictAlgorithm.replace);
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
        UPDATE $tbl SET uid = $kSqlUuid WHERE id = NEW.id AND uid IS NULL;
        INSERT INTO sync_changes (entity, uid, op, local_id, mutation_id, changed_at)
        VALUES ('$ent', (SELECT uid FROM $tbl WHERE id = NEW.id), 'upsert', NEW.id, $kSqlUuid, $kSqlNowMs);
      END
    ''');
    await db.execute('''
      CREATE TRIGGER sync_${tbl}_au AFTER UPDATE ON $tbl WHEN $_remoteGuard AND OLD.uid IS NOT NULL
      BEGIN
        INSERT INTO sync_changes (entity, uid, op, local_id, mutation_id, changed_at)
        VALUES ('$ent', NEW.uid, 'upsert', NEW.id, $kSqlUuid, $kSqlNowMs);
      END
    ''');
    await db.execute('''
      CREATE TRIGGER sync_${tbl}_ad AFTER DELETE ON $tbl WHEN $_remoteGuard AND OLD.uid IS NOT NULL
      BEGIN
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
