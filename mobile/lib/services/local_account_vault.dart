import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import '../core/database/database_helper.dart';
import '../sync/historical_migration.dart';
import '../sync/sync_v2_schema.dart';

/// Moves an account's data out of the app database when the account leaves the
/// phone with changes that are not in the cloud, and back when it returns.
///
/// This phone may hold the only copy of someone's records, so data is never
/// moved: a copy is written, read back and compared, and only then does one
/// transaction remove the original. The setting [_copyMarker] names a file that
/// repeats what the app database still holds; it disappears in the same
/// transaction that removes the data. After a crash at any point there is
/// therefore at least one complete copy, and it is known which one is current.
///
/// A locked file is an ordinary app database, so a later app version upgrades it
/// when it is opened. The folder and extension keep it out of the search for old
/// databases to import, which must never find another account's data.
class LocalAccountVault {
  LocalAccountVault._();
  static final LocalAccountVault instance = LocalAccountVault._();

  static const _copyMarker = 'vault_copy';
  static const _extension = '.locked';

  /// Session and device settings stay with the phone, not with the data.
  static const _notRestored = {
    _copyMarker,
    'auth_user_id',
    'auth_email',
    'auth_user_name',
    'auth_pending_sync',
    'backend_api_url',
    'backend_url_migrated_v9',
  };

  @visibleForTesting
  Directory? testDirectory;

  DatabaseHelper get _helper => DatabaseHelper.instance;

  Future<Directory> _directory() async {
    final dir = testDirectory ?? Directory(p.join(p.dirname((await _helper.database).path), 'locked_accounts'));
    return dir.create(recursive: true);
  }

  static String _key(String value) => value.isEmpty ? 'none' : sha256.convert(utf8.encode(value.trim().toLowerCase())).toString().substring(0, 24);

  /// Whether the app database holds anything a person entered.
  Future<bool> hasData() async => await _helper.hasExistingLocalUserData() || await _count('SELECT COUNT(*) FROM sync_changes') > 0;

  Future<int> _count(String sql) async => Sqflite.firstIntValue(await (await _helper.database).rawQuery(sql)) ?? 0;

  /// Locks everything in the app database away for its owner and leaves the
  /// database as on a new install. Throws, having removed nothing, if the copy
  /// cannot be made and verified.
  Future<void> lock({required String ownerId, required String email}) async {
    if (ownerId.isEmpty && email.isEmpty) throw StateError('Data without an owner cannot be locked.');
    await _discardRepeatedCopy();
    final db = await _helper.database;
    final name = '${_key(ownerId)}_${_key(email)}_${DateTime.now().microsecondsSinceEpoch}$_extension';
    final path = p.join((await _directory()).path, name);
    await _helper.setLocalMetaSetting(_copyMarker, name);
    try {
      final data = await _read(db);
      final copy = await _helper.openFile(path);
      try {
        await copy.transaction((txn) => _write(txn, data));
      } finally {
        await copy.close();
      }
      final check = await openDatabase(path, readOnly: true, singleInstance: false);
      try {
        final sound = (await check.rawQuery('PRAGMA integrity_check')).first.values.first == 'ok';
        if (!sound || !_same(await _read(check), data)) throw StateError('The locked copy could not be verified.');
      } finally {
        await check.close();
      }
      await _helper.clearAllData(check: (txn) async {
        // The floating bubble writes to the database on its own.
        if (!_same(await _read(txn), data)) throw StateError('Something was added while signing out. Try again.');
      });
    } catch (_) {
      await _discardRepeatedCopy(); // the app database still has everything
      rethrow;
    }
    await _helper.setLocalMetaSetting('cloud_sync_enabled', 'true');
  }

  /// Brings back what was locked for this account. The caller has made sure the
  /// app database holds no other account's data. Throws, having lost nothing, on failure.
  Future<bool> unlock({required String ownerId, required String email}) async {
    await _discardRepeatedCopy();
    var files = await _filesFor(ownerId, email);
    if (files.isEmpty) return false;
    if (await hasData()) {
      // Entered while nobody was signed in: set aside, then added to what comes back.
      await lock(ownerId: ownerId, email: email);
      final all = await _filesFor(ownerId, email);
      files = [...files, ...all.where((f) => !files.any((o) => o.path == f.path))];
    }
    final db = await _helper.database;

    // Read-only first: opened for writing, Android may delete a file it finds damaged.
    await _requireSound(files.first.path);
    final source = await _helper.openFile(files.first.path);
    final Map<String, List<Map<String, Object?>>> data;
    try {
      data = await _read(source);
    } finally {
      await source.close();
    }
    final kept = await db.query('settings', where: 'key IN (${List.filled(_notRestored.length, '?').join(',')})', whereArgs: _notRestored.toList());
    data['settings'] = [
      ...data['settings']!.where((r) => !_notRestored.contains(r['key'])),
      ...kept.where((r) => r['key'] != _copyMarker),
      {'key': _copyMarker, 'value': p.basename(files.first.path)},
    ];
    await db.transaction((txn) => _write(txn, data));
    await _discardRepeatedCopy();

    for (final file in files.skip(1)) {
      await HistoricalMigrationService.scanAndPrepareMigration(db, additionalDatabasePaths: [file.path], queueUnsyncedDefaults: false);
      if (await _allPresent(db, file.path)) await _delete(file.path); // otherwise kept, and tried again next time
    }
    return true;
  }

  Future<List<File>> _filesFor(String ownerId, String email) async {
    final id = _key(ownerId), mail = _key(email);
    final files = [
      await for (final f in (await _directory()).list())
        if (f is File && f.path.endsWith(_extension)) f,
    ];
    // By id, or by email: an account created offline had no real id yet when it was
    // locked, and emails are unique among accounts.
    bool matches(File f) {
      final parts = p.basename(f.path).split('_');
      return (id != 'none' && parts[0] == id) || (mail != 'none' && parts[1] == mail);
    }

    return files.where(matches).toList()..sort((a, b) => _stamp(b).compareTo(_stamp(a)));
  }

  static int _stamp(File f) => int.tryParse(p.basenameWithoutExtension(f.path).split('_').last) ?? 0;

  Future<void> _discardRepeatedCopy() async {
    final name = await _helper.getSettingValue(_copyMarker);
    if (name == null || name.isEmpty) return;
    await _delete(p.join((await _directory()).path, name));
    await (await _helper.database).delete('settings', where: 'key = ?', whereArgs: [_copyMarker]);
  }

  static Future<void> _requireSound(String path) async {
    final file = await openDatabase(path, readOnly: true, singleInstance: false);
    try {
      if ((await file.rawQuery('PRAGMA integrity_check')).first.values.first != 'ok') throw StateError('The locked copy is damaged.');
    } finally {
      await file.close();
    }
  }

  static Future<void> _delete(String path) async {
    for (final suffix in ['', '-wal', '-shm', '-journal']) {
      final f = File('$path$suffix');
      if (await f.exists()) await f.delete();
    }
  }

  static Future<bool> _allPresent(Database db, String path) async {
    final other = await openDatabase(path, readOnly: true, singleInstance: false);
    try {
      for (final table in ['expenses', 'incomes', 'transfers']) {
        final here = {for (final r in await db.query(table, columns: ['uid'])) r['uid']};
        if ((await other.query(table, columns: ['uid'])).any((r) => !here.contains(r['uid']))) return false;
      }
      return true;
    } finally {
      await other.close();
    }
  }

  /// Every row of every table, except the bookkeeping SQLite and the triggers own.
  static Future<Map<String, List<Map<String, Object?>>>> _read(DatabaseExecutor db) async {
    final tables = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' AND name NOT IN ('android_metadata', 'sync_runtime') ORDER BY name",
    );
    return {
      for (final t in tables)
        t['name'] as String: [
          for (final r in await db.query(t['name'] as String, orderBy: 'rowid'))
            if (r['key'] != _copyMarker) Map.of(r),
        ],
    };
  }

  static bool _same(Map<String, Object?> a, Map<String, Object?> b) => jsonEncode(a) == jsonEncode(b);

  static Future<void> _write(Transaction txn, Map<String, List<Map<String, Object?>>> data) async {
    await txn.execute('PRAGMA defer_foreign_keys = ON');
    await txn.execute('UPDATE sync_runtime SET applying_remote = 1 WHERE id = 1'); // these are not new changes
    // Records before the accounts and categories they refer to.
    final synced = kSyncedTables.map((t) => t.table).toList().reversed;
    for (final table in {...synced, ...data.keys}) {
      await txn.delete(table);
    }
    for (final entry in data.entries) {
      for (final row in entry.value) {
        await txn.insert(entry.key, row);
      }
    }
    await txn.execute('UPDATE sync_runtime SET applying_remote = 0 WHERE id = 1');
  }
}
