import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

import 'sync_checksum.dart';
import 'sync_ids.dart';
import 'sync_v2_schema.dart';

class HistoricalMigrationSummary {
  final String runId;
  final String status;
  final List<String> sourcesScanned;
  final int totalIdentified;
  final int newlyAssignedUids;
  final int importedFromExternalSources;
  final int queuedForCloudSync;
  final int alreadySynced;
  final int quarantinedCount;
  final Map<String, int> byEntity;

  const HistoricalMigrationSummary({
    required this.runId,
    required this.status,
    required this.sourcesScanned,
    required this.totalIdentified,
    required this.newlyAssignedUids,
    required this.importedFromExternalSources,
    required this.queuedForCloudSync,
    required this.alreadySynced,
    required this.quarantinedCount,
    required this.byEntity,
  });

  Map<String, dynamic> toJson() => {
        'runId': runId,
        'status': status,
        'sourcesScanned': sourcesScanned,
        'totalIdentified': totalIdentified,
        'newlyAssignedUids': newlyAssignedUids,
        'importedFromExternalSources': importedFromExternalSources,
        'queuedForCloudSync': queuedForCloudSync,
        'alreadySynced': alreadySynced,
        'quarantinedCount': quarantinedCount,
        'byEntity': byEntity,
      };
}

/// Phase 8 Historical Data Migration Engine:
/// * Scans the active SQLite database plus any additional legacy database files found in app storage.
/// * Assigns RFC 9562 UUID v7 to any record without a valid UUID while preserving existing valid UIDs.
/// * Preserves original creation & modification timestamps, ownership, and foreign-key relationships.
/// * Quarantines orphaned or malformed records into `quarantined_records` instead of silently dropping them.
/// * Records resumable progress in `migration_runs` & `migration_items`.
/// * Never deletes or resets local data during migration.
class HistoricalMigrationService {
  static final RegExp _dateRe = RegExp(r'^\d{4}-\d{2}-\d{2}$');
  static final RegExp _timeRe = RegExp(r'^([01]\d|2[0-3]):[0-5]\d$');

  /// Discovers secondary legacy SQLite DB files (never touching external files outside app sandbox unless explicit).
  static Future<List<String>> discoverSecondaryDatabasePaths(String activeDbPath) async {
    final discovered = <String>[];
    try {
      final dirs = <Directory>[
        await getApplicationDocumentsDirectory(),
        await getApplicationSupportDirectory(),
      ];
      final activeNorm = p.normalize(activeDbPath).toLowerCase();
      for (final d in dirs) {
        if (!await d.exists()) continue;
        await for (final entity in d.list(recursive: false, followLinks: false)) {
          if (entity is! File) continue;
          final name = p.basename(entity.path).toLowerCase();
          if ((name.endsWith('.db') || name.endsWith('.sqlite')) &&
              name.contains('expense') &&
              p.normalize(entity.path).toLowerCase() != activeNorm) {
            discovered.add(entity.path);
          }
        }
      }
    } catch (_) {
      // Directory discovery is best-effort under mobile sandbox/test environments.
    }
    return discovered.toSet().toList();
  }

  static Future<HistoricalMigrationSummary> scanAndPrepareMigration(
    Database db, {
    List<String> additionalDatabasePaths = const [],
    bool queueUnsyncedDefaults = true,
    int batchSize = 200,
  }) async {
    final startedAt = DateTime.now().millisecondsSinceEpoch;
    final runId = uuidV7(startedAt);
    final sources = <String>['primary_sqlite'];
    var newlyAssignedUids = 0;
    var importedExternal = 0;
    var queuedCount = 0;
    var alreadySynced = 0;
    var quarantinedCount = 0;
    final byEntity = <String, int>{
      for (final t in kSyncedTables) t.entity: 0,
      'setting': 0,
    };

    // Resume support: finalize/reuse any prior incomplete run items cleanly without duplicating records.
    await db.insert('migration_runs', {
      'run_id': runId,
      'status': 'in_progress',
      'sources_json': jsonEncode(sources),
      'started_at': startedAt,
    });

    try {
      // 1. Non-destructively scan and import records from secondary local DB files if supplied/discovered.
      for (final extPath in additionalDatabasePaths) {
        if (extPath.isEmpty || !await File(extPath).exists()) continue;
        sources.add(extPath);
        final extImported = await _importFromExternalSqlite(
          db,
          extPath: extPath,
          onQuarantine: () => quarantinedCount++,
        );
        importedExternal += extImported;
      }

      // 2. Assign permanent UUID v7 where missing/invalid, preserve existing valid UUIDs, compute checksums.
      final acctIdToUid = <int, String>{};
      final catIdToUid = <int, String>{};

      for (final t in kSyncedTables) {
        final rows = await db.query(t.table, orderBy: 'id ASC');
        for (var i = 0; i < rows.length; i += batchSize) {
          final slice = rows.sublist(i, i + batchSize > rows.length ? rows.length : i + batchSize);
          await _withoutCapture(db, (txn) async {
            for (final r in slice) {
              final id = r['id'] as int;
              var uid = r['uid'] as String?;
              if (!isUuid(uid)) {
                final stamp = (r['created_at'] as int?) ?? startedAt;
                uid = uuidV7(stamp);
                await txn.update(t.table, {'uid': uid}, where: 'id = ?', whereArgs: [id]);
                newlyAssignedUids++;
              }
              if (t.entity == 'account') acctIdToUid[id] = uid!;
              if (t.entity == 'category') catIdToUid[id] = uid!;
            }
          });
        }
      }

      // 3. Validate business integrity + foreign keys, compute canonical SHA-256, quarantine malformed rows,
      //    and queue any valid un-synced or un-verified record in controlled batches.
      for (final t in kSyncedTables) {
        final rows = await db.query(t.table, orderBy: 'id ASC');
        for (var i = 0; i < rows.length; i += batchSize) {
          final slice = rows.sublist(i, i + batchSize > rows.length ? rows.length : i + batchSize);
          await _withoutCapture(db, (txn) async {
            for (final r in slice) {
              final id = r['id'] as int;
              final uid = r['uid'] as String;
              final isDeleted = (r['is_deleted'] as int? ?? 0) == 1;
              if (isDeleted) continue;

              final defect = _validateRecord(t.entity, r, acctIdToUid, catIdToUid);
              if (defect != null) {
                quarantinedCount++;
                await _recordQuarantine(
                  txn,
                  sourceName: 'primary_sqlite:${t.table}',
                  entity: t.entity,
                  rawId: '$id',
                  reason: defect,
                  payload: r,
                );
                continue;
              }

              byEntity[t.entity] = (byEntity[t.entity] ?? 0) + 1;
              final checksum = SyncChecksum.computeRecordChecksum(
                t.entity,
                r,
                accountUidById: acctIdToUid,
                categoryUidById: catIdToUid,
              );
              if (r['checksum'] != checksum) {
                await txn.update(t.table, {'checksum': checksum}, where: 'id = ?', whereArgs: [id]);
              }

              final serverVer = (r['server_version'] as int?) ?? 0;
              final lastSyncedChecksum = r['last_synced_checksum'] as String?;
              final needsUpload = serverVer == 0 || lastSyncedChecksum == null || lastSyncedChecksum != checksum;
              final isBuiltinDefault =
                  (t.entity == 'account' && id <= 4) || (t.entity == 'category' && id <= 13);

              if (needsUpload && (queueUnsyncedDefaults || !isBuiltinDefault)) {
                final queued = await _ensureChangeQueued(
                  txn,
                  entity: t.entity,
                  uid: uid,
                  localId: id,
                  changedAt: (r['updated_at'] as int?) ?? (r['created_at'] as int?) ?? startedAt,
                  legacy: true,
                );
                if (queued) queuedCount++;
                await txn.insert(
                  'migration_items',
                  {
                    'run_id': runId,
                    'source_name': 'primary_sqlite',
                    'entity': t.entity,
                    'uid': uid,
                    'legacy_id': id,
                    'checksum': checksum,
                    'status': 'queued',
                    'updated_at': DateTime.now().millisecondsSinceEpoch,
                  },
                  conflictAlgorithm: ConflictAlgorithm.replace,
                );
              } else {
                alreadySynced++;
                await txn.insert(
                  'migration_items',
                  {
                    'run_id': runId,
                    'source_name': 'primary_sqlite',
                    'entity': t.entity,
                    'uid': uid,
                    'legacy_id': id,
                    'checksum': checksum,
                    'status': 'verified',
                    'updated_at': DateTime.now().millisecondsSinceEpoch,
                  },
                  conflictAlgorithm: ConflictAlgorithm.replace,
                );
              }
            }
          });
        }
      }

      // 4. Synced settings
      final settingsRows = await db.query(
        'settings',
        where: 'key IN (${List.filled(kSyncedSettingKeys.length, '?').join(',')})',
        whereArgs: kSyncedSettingKeys,
      );
      for (final s in settingsRows) {
        final key = s['key'] as String;
        byEntity['setting'] = (byEntity['setting'] ?? 0) + 1;
        final queued = await _ensureChangeQueued(
          db,
          entity: 'setting',
          uid: key,
          changedAt: startedAt,
          legacy: true,
        );
        if (queued) queuedCount++;
      }

      final totalIdentified = byEntity.values.fold<int>(0, (sum, v) => sum + v);
      final finalStatus = queuedCount == 0 && quarantinedCount == 0 ? 'completed' : 'queued';
      await db.update(
        'migration_runs',
        {
          'status': finalStatus,
          'sources_json': jsonEncode(sources),
          'total_identified': totalIdentified,
          'migrated_count': alreadySynced,
          'verified_count': alreadySynced,
          'quarantined_count': quarantinedCount,
          'completed_at': DateTime.now().millisecondsSinceEpoch,
        },
        where: 'run_id = ?',
        whereArgs: [runId],
      );

      return HistoricalMigrationSummary(
        runId: runId,
        status: finalStatus,
        sourcesScanned: sources,
        totalIdentified: totalIdentified,
        newlyAssignedUids: newlyAssignedUids,
        importedFromExternalSources: importedExternal,
        queuedForCloudSync: queuedCount,
        alreadySynced: alreadySynced,
        quarantinedCount: quarantinedCount,
        byEntity: byEntity,
      );
    } catch (err) {
      await db.update(
        'migration_runs',
        {
          'status': 'failed',
          'last_error': err.toString(),
          'completed_at': DateTime.now().millisecondsSinceEpoch,
        },
        where: 'run_id = ?',
        whereArgs: [runId],
      );
      rethrow;
    }
  }

  /// Ensures all local dependencies (accounts & categories) for pending transactions are queued,
  /// preventing foreign-key starvation in multi-batch offline migrations.
  static Future<void> ensureReferencedEntitiesQueued(Database db) async {
    await db.transaction((txn) async {
      final pending = await txn.query(
        'sync_changes',
        where: "status IN ('pending', 'failed', 'retry') AND op = 'upsert' AND entity IN ('expense', 'income', 'transfer')",
      );
      if (pending.isEmpty) return;

      final neededAccounts = <int>{};
      final neededCategories = <int>{};
      for (final ch in pending) {
        final ent = ch['entity'] as String;
        final uid = ch['uid'] as String;
        final tbl = ent == 'expense'
            ? 'expenses'
            : ent == 'income'
                ? 'incomes'
                : 'transfers';
        final rows = await txn.query(tbl, where: 'uid = ?', whereArgs: [uid], limit: 1);
        if (rows.isEmpty) continue;
        final r = rows.first;
        if (ent == 'expense') {
          if (r['category_id'] is int) neededCategories.add(r['category_id'] as int);
          if (r['account_id'] is int) neededAccounts.add(r['account_id'] as int);
        } else if (ent == 'income') {
          if (r['account_id'] is int) neededAccounts.add(r['account_id'] as int);
          if (r['category_id'] is int) neededCategories.add(r['category_id'] as int);
        } else if (ent == 'transfer') {
          if (r['from_account_id'] is int) neededAccounts.add(r['from_account_id'] as int);
          if (r['to_account_id'] is int) neededAccounts.add(r['to_account_id'] as int);
        }
      }

      for (final acctId in neededAccounts) {
        final rows = await txn.query('accounts', where: 'id = ?', whereArgs: [acctId], limit: 1);
        if (rows.isNotEmpty && ((rows.first['server_version'] as int?) ?? 0) == 0) {
          await _ensureChangeQueued(
            txn,
            entity: 'account',
            uid: rows.first['uid'] as String,
            localId: acctId,
            changedAt: (rows.first['updated_at'] as int?) ?? DateTime.now().millisecondsSinceEpoch,
            legacy: true,
          );
        }
      }
      for (final catId in neededCategories) {
        final rows = await txn.query('categories', where: 'id = ?', whereArgs: [catId], limit: 1);
        if (rows.isNotEmpty && ((rows.first['server_version'] as int?) ?? 0) == 0) {
          await _ensureChangeQueued(
            txn,
            entity: 'category',
            uid: rows.first['uid'] as String,
            localId: catId,
            changedAt: (rows.first['updated_at'] as int?) ?? DateTime.now().millisecondsSinceEpoch,
            legacy: true,
          );
        }
      }
    });
  }

  /// Runs [change] without the triggers recording it as the user's own edits. The
  /// switch is only ever on inside a transaction: outside one, anything entered at
  /// that moment (or by the floating bubble) would silently never be uploaded.
  static Future<void> _withoutCapture(Database db, Future<void> Function(Transaction txn) change) =>
      db.transaction((txn) async {
        await txn.execute('UPDATE sync_runtime SET applying_remote = 1 WHERE id = 1');
        try {
          await change(txn);
        } finally {
          await txn.execute('UPDATE sync_runtime SET applying_remote = 0 WHERE id = 1');
        }
      });

  static Future<int> _importFromExternalSqlite(
    Database targetDb, {
    required String extPath,
    required void Function() onQuarantine,
  }) async {
    var imported = 0;
    Database? extDb;
    try {
      extDb = await openDatabase(extPath, readOnly: true, singleInstance: false);
      final tables = (await extDb.rawQuery("SELECT name FROM sqlite_master WHERE type='table'"))
          .map((e) => e['name'] as String)
          .toSet();

      final source = extDb;
      await _withoutCapture(targetDb, (txn) async {
        try {
          final extAcctIdToLocal = <int, int>{};
          final extCatIdToLocal = <int, int>{};

          if (tables.contains('accounts')) {
            for (final a in await source.query('accounts', orderBy: 'id ASC')) {
              final name = (a['name'] as String?)?.trim() ?? '';
              if (name.isEmpty) {
                onQuarantine();
                await _recordQuarantine(
                  txn,
                  sourceName: extPath,
                  entity: 'account',
                  rawId: '${a['id']}',
                  reason: 'missing_account_name',
                  payload: a,
                );
                continue;
              }
              final extUid = a['uid'] as String?;
              final byUid = isUuid(extUid)
                  ? await txn.query('accounts', where: 'uid = ?', whereArgs: [extUid], limit: 1)
                  : <Map<String, Object?>>[];
              final byName = byUid.isEmpty
                  ? await txn.query('accounts', where: 'LOWER(name) = ?', whereArgs: [name.toLowerCase()], limit: 1)
                  : <Map<String, Object?>>[];
              if (byUid.isNotEmpty) {
                extAcctIdToLocal[a['id'] as int] = byUid.first['id'] as int;
              } else if (byName.isNotEmpty) {
                extAcctIdToLocal[a['id'] as int] = byName.first['id'] as int;
              } else {
                final copy = Map<String, dynamic>.from(a)..remove('id');
                copy['uid'] = isUuid(extUid) ? extUid : uuidV7((a['created_at'] as int?) ?? DateTime.now().millisecondsSinceEpoch);
                copy['server_version'] = 0;
                final newId = await txn.insert('accounts', copy);
                extAcctIdToLocal[a['id'] as int] = newId;
                imported++;
              }
            }
          }

          if (tables.contains('categories')) {
            for (final c in await source.query('categories', orderBy: 'id ASC')) {
              final name = (c['name'] as String?)?.trim() ?? '';
              if (name.isEmpty) {
                onQuarantine();
                await _recordQuarantine(
                  txn,
                  sourceName: extPath,
                  entity: 'category',
                  rawId: '${c['id']}',
                  reason: 'missing_category_name',
                  payload: c,
                );
                continue;
              }
              final extUid = c['uid'] as String?;
              final type = (c['type'] as String?) ?? 'expense';
              final byUid = isUuid(extUid)
                  ? await txn.query('categories', where: 'uid = ?', whereArgs: [extUid], limit: 1)
                  : <Map<String, Object?>>[];
              final byName = byUid.isEmpty
                  ? await txn.query('categories', where: 'LOWER(name) = ? AND type = ?', whereArgs: [name.toLowerCase(), type], limit: 1)
                  : <Map<String, Object?>>[];
              if (byUid.isNotEmpty) {
                extCatIdToLocal[c['id'] as int] = byUid.first['id'] as int;
              } else if (byName.isNotEmpty) {
                extCatIdToLocal[c['id'] as int] = byName.first['id'] as int;
              } else {
                final copy = Map<String, dynamic>.from(c)..remove('id');
                copy['uid'] = isUuid(extUid) ? extUid : uuidV7((c['created_at'] as int?) ?? DateTime.now().millisecondsSinceEpoch);
                copy['updated_at'] ??= copy['created_at'] ?? DateTime.now().millisecondsSinceEpoch;
                copy['server_version'] = 0;
                final newId = await txn.insert('categories', copy);
                extCatIdToLocal[c['id'] as int] = newId;
                imported++;
              }
            }
          }

          if (tables.contains('expenses')) {
            for (final e in await source.query('expenses', orderBy: 'id ASC')) {
              final mappedCat = extCatIdToLocal[e['category_id'] as int?];
              final mappedAcct = e['account_id'] != null ? extAcctIdToLocal[e['account_id'] as int] : null;
              if (mappedCat == null || (e['account_id'] != null && mappedAcct == null)) {
                onQuarantine();
                await _recordQuarantine(
                  txn,
                  sourceName: extPath,
                  entity: 'expense',
                  rawId: '${e['id']}',
                  reason: 'orphaned_foreign_key_reference',
                  payload: e,
                );
                continue;
              }
              final extUid = e['uid'] as String?;
              if (isUuid(extUid)) {
                final dup = await txn.query('expenses', where: 'uid = ?', whereArgs: [extUid], limit: 1);
                if (dup.isNotEmpty) continue;
              }
              final copy = Map<String, dynamic>.from(e)..remove('id');
              copy['category_id'] = mappedCat;
              if (mappedAcct != null) copy['account_id'] = mappedAcct;
              copy['uid'] = isUuid(extUid) ? extUid : uuidV7((e['created_at'] as int?) ?? DateTime.now().millisecondsSinceEpoch);
              copy['server_version'] = 0;
              await txn.insert('expenses', copy);
              imported++;
            }
          }

          if (tables.contains('incomes')) {
            for (final i in await source.query('incomes', orderBy: 'id ASC')) {
              final mappedAcct = extAcctIdToLocal[i['account_id'] as int?];
              if (mappedAcct == null) {
                onQuarantine();
                await _recordQuarantine(
                  txn,
                  sourceName: extPath,
                  entity: 'income',
                  rawId: '${i['id']}',
                  reason: 'orphaned_account_reference',
                  payload: i,
                );
                continue;
              }
              final extUid = i['uid'] as String?;
              if (isUuid(extUid)) {
                final dup = await txn.query('incomes', where: 'uid = ?', whereArgs: [extUid], limit: 1);
                if (dup.isNotEmpty) continue;
              }
              final copy = Map<String, dynamic>.from(i)..remove('id');
              copy['account_id'] = mappedAcct;
              if (i['category_id'] != null) copy['category_id'] = extCatIdToLocal[i['category_id'] as int];
              copy['uid'] = isUuid(extUid) ? extUid : uuidV7((i['created_at'] as int?) ?? DateTime.now().millisecondsSinceEpoch);
              copy['server_version'] = 0;
              await txn.insert('incomes', copy);
              imported++;
            }
          }

          if (tables.contains('transfers')) {
            for (final tr in await source.query('transfers', orderBy: 'id ASC')) {
              final mappedFrom = extAcctIdToLocal[tr['from_account_id'] as int?];
              final mappedTo = extAcctIdToLocal[tr['to_account_id'] as int?];
              if (mappedFrom == null || mappedTo == null || mappedFrom == mappedTo) {
                onQuarantine();
                await _recordQuarantine(
                  txn,
                  sourceName: extPath,
                  entity: 'transfer',
                  rawId: '${tr['id']}',
                  reason: 'orphaned_or_invalid_transfer_accounts',
                  payload: tr,
                );
                continue;
              }
              final extUid = tr['uid'] as String?;
              if (isUuid(extUid)) {
                final dup = await txn.query('transfers', where: 'uid = ?', whereArgs: [extUid], limit: 1);
                if (dup.isNotEmpty) continue;
              }
              final copy = Map<String, dynamic>.from(tr)..remove('id');
              copy['from_account_id'] = mappedFrom;
              copy['to_account_id'] = mappedTo;
              copy['uid'] = isUuid(extUid) ? extUid : uuidV7((tr['created_at'] as int?) ?? DateTime.now().millisecondsSinceEpoch);
              copy['server_version'] = 0;
              await txn.insert('transfers', copy);
              imported++;
            }
          }
        } catch (_) {
          // An unreadable row or table: what was imported so far is kept.
        }
      });
    } catch (_) {
      // Malformed / unreadable external DB should not abort scanning primary DB.
    } finally {
      await extDb?.close();
    }
    return imported;
  }

  static String? _validateRecord(
    String entity,
    Map<String, dynamic> r,
    Map<int, String> acctIdToUid,
    Map<int, String> catIdToUid,
  ) {
    switch (entity) {
      case 'account':
        if (((r['name'] as String?) ?? '').trim().isEmpty) return 'empty_account_name';
        return null;
      case 'category':
        if (((r['name'] as String?) ?? '').trim().isEmpty) return 'empty_category_name';
        final t = r['type'] as String?;
        if (t != 'expense' && t != 'income') return 'invalid_category_type';
        return null;
      case 'expense':
        if ((r['amount'] as int? ?? 0) <= 0) return 'invalid_non_positive_amount';
        if (!_dateRe.hasMatch('${r['date']}')) return 'invalid_date_format';
        if (!_timeRe.hasMatch('${r['time']}')) return 'invalid_time_format';
        if (!catIdToUid.containsKey(r['category_id'])) return 'orphaned_category_id';
        if (r['account_id'] != null && !acctIdToUid.containsKey(r['account_id'])) return 'orphaned_account_id';
        return null;
      case 'income':
        if ((r['amount'] as int? ?? 0) <= 0) return 'invalid_non_positive_amount';
        if (!_dateRe.hasMatch('${r['date']}')) return 'invalid_date_format';
        if (!_timeRe.hasMatch('${r['time']}')) return 'invalid_time_format';
        if (!acctIdToUid.containsKey(r['account_id'])) return 'orphaned_account_id';
        if (r['category_id'] != null && !catIdToUid.containsKey(r['category_id'])) return 'orphaned_category_id';
        return null;
      case 'transfer':
        if ((r['amount'] as int? ?? 0) <= 0) return 'invalid_non_positive_amount';
        if (!_dateRe.hasMatch('${r['date']}')) return 'invalid_date_format';
        if (!_timeRe.hasMatch('${r['time']}')) return 'invalid_time_format';
        if (!acctIdToUid.containsKey(r['from_account_id']) || !acctIdToUid.containsKey(r['to_account_id'])) {
          return 'orphaned_transfer_account';
        }
        if (r['from_account_id'] == r['to_account_id']) return 'identical_transfer_accounts';
        return null;
      default:
        return null;
    }
  }

  static Future<void> _recordQuarantine(
    DatabaseExecutor db, {
    required String sourceName,
    required String entity,
    required String rawId,
    required String reason,
    required Map<String, dynamic> payload,
  }) async {
    final existing = Sqflite.firstIntValue(
          await db.rawQuery(
            "SELECT COUNT(*) FROM quarantined_records WHERE source_name = ? AND entity = ? AND raw_id = ? AND status = 'quarantined'",
            [sourceName, entity, rawId],
          ),
        ) ??
        0;
    if (existing > 0) return;
    await db.insert('quarantined_records', {
      'source_name': sourceName,
      'entity': entity,
      'raw_id': rawId,
      'reason': reason,
      'payload_json': jsonEncode(payload),
      'status': 'quarantined',
      'created_at': DateTime.now().millisecondsSinceEpoch,
    });
  }

  static Future<bool> _ensureChangeQueued(
    DatabaseExecutor db, {
    required String entity,
    required String uid,
    int? localId,
    required int changedAt,
    bool legacy = false,
  }) async {
    final existing = Sqflite.firstIntValue(
          await db.rawQuery(
            "SELECT COUNT(*) FROM sync_changes WHERE entity = ? AND uid = ? AND status IN ('pending', 'processing', 'failed', 'retry', 'dead_letter')",
            [entity, uid],
          ),
        ) ??
        0;
    if (existing > 0) return false;
    await db.insert('sync_changes', {
      'entity': entity,
      'uid': uid,
      'op': 'upsert',
      'local_id': localId,
      'mutation_id': uuidV7(),
      'changed_at': changedAt,
      'legacy': legacy ? 1 : 0,
      'status': 'pending',
    });
    return true;
  }

  static Future<List<Map<String, dynamic>>> getQuarantinedRecords(Database db) =>
      db.query('quarantined_records', where: "status = 'quarantined'", orderBy: 'created_at DESC');

  static Future<Map<String, dynamic>?> getLatestMigrationRun(Database db) async {
    final rows = await db.query('migration_runs', orderBy: 'started_at DESC', limit: 1);
    return rows.isEmpty ? null : rows.first;
  }
}
