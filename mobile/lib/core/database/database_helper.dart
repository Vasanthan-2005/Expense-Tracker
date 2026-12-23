import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart' hide Category;
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../../models/category.dart';
import '../../models/expense.dart';
import '../../models/account.dart';
import '../../models/income.dart';
import '../../models/transfer.dart';
import '../../models/app_settings.dart';
import '../../services/secure_credential_store.dart';
import '../../sync/historical_migration.dart';
import '../../sync/sync_checksum.dart';
import '../../sync/sync_ids.dart';
import '../../sync/sync_v2_schema.dart';

class DatabaseHelper {
  static final DatabaseHelper instance = DatabaseHelper._internal();
  static Database? _database;
  Future<Database>? _dbInitFuture;

  VoidCallback? onSyncQueueChanged;

  static const Set<String> _localOnlySettingKeys = {
    'cloud_initial_sync_done',
    'cloud_last_sync_at',
    'backend_api_url',
    'backend_url_migrated_v9',
    'cloud_sync_enabled',
    'auth_user_id',
    'auth_email',
    'auth_user_name',
    'auth_token',
    'auth_local_pass_hash',
    'auth_pending_sync',
    'auth_pending_secret',
    'auth_owner_user_id',
    _accountsBackfillKey,
    'sync_v2_cursor',
    'sync_v2_bootstrapped',
    'sync_v1_pending_clear_all',
    'sync_last_success_at',
    'sync_last_verified_at',
    'sync_last_reconciliation_at',
    'sync_last_reconciliation_status',
    'sync_migration_run_id',
  };

  DatabaseHelper._internal();

  static const bool _syncV2Enabled = true;

  /// Tests only: use a real file (to exercise upgrades and app restarts).
  @visibleForTesting
  static String? testDatabasePath;

  Future<void> closeDatabase() async {
    if (_database != null && _database!.isOpen) {
      await _database!.close();
      _database = null;
    }
    _dbInitFuture = null;
  }

  Future<Database> get database async {
    if (_database != null && _database!.isOpen) return _database!;
    _dbInitFuture ??= _initDatabase();
    try {
      _database = await _dbInitFuture;
    } catch (_) {
      // Don't cache a failed open forever; let the next call retry.
      _dbInitFuture = null;
      rethrow;
    }
    return _database!;
  }

  Future<Database> _initDatabase() async {
    // Initialize FFI for Desktop (Windows/Linux/macOS) and test environments
    if (!kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS)) {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
    }

    String dbPath;
    if (testDatabasePath != null) {
      dbPath = testDatabasePath!;
    } else if (kIsWeb) {
      dbPath = 'expense_tracker.db';
    } else {
      try {
        final documentsDirectory = await getApplicationDocumentsDirectory();
        dbPath = p.join(documentsDirectory.path, 'expense_tracker.db');
      } catch (err) {
        // Only tests may fall back to memory. On a device, silently using an
        // in-memory database would lose everything entered this session.
        if (!Platform.environment.containsKey('FLUTTER_TEST')) rethrow;
        dbPath = inMemoryDatabasePath;
      }
    }

    return openFile(dbPath, singleInstance: true);
  }

  /// Opens (creating or upgrading if needed) a database file of this app.
  Future<Database> openFile(String path, {bool singleInstance = false}) {
    return openDatabase(
      path,
      singleInstance: singleInstance,
      version: 11,
      onCreate: _onCreate,
      onUpgrade: _onUpgrade,
      onOpen: (db) async {
        // A crash during a pull must never leave the outbox triggers disabled.
        try {
          await db.execute('UPDATE sync_runtime SET applying_remote = 0 WHERE id = 1');
        } catch (_) {}
        await _ensureSalaryCategoryAssigned(db);
        await _ensureProductionBackendUrl(db);
      },
      onConfigure: (db) async {
        await db.execute('PRAGMA foreign_keys = ON');
      },
    );
  }

  Future<void> _onCreate(Database db, int version) async {
    // 1. Create categories table
    await db.execute('''
      CREATE TABLE categories (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        icon_code INTEGER NOT NULL,
        icon_font_family TEXT,
        color_value INTEGER NOT NULL,
        is_default INTEGER NOT NULL DEFAULT 0,
        created_at INTEGER NOT NULL,
        monthly_budget INTEGER,
        sort_order INTEGER NOT NULL DEFAULT 0,
        type TEXT NOT NULL DEFAULT 'expense'
      )
    ''');

    // 2. Create accounts table
    await db.execute('''
      CREATE TABLE accounts (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        opening_balance INTEGER NOT NULL DEFAULT 0,
        icon_code INTEGER NOT NULL,
        icon_font_family TEXT,
        color_value INTEGER NOT NULL,
        is_default INTEGER NOT NULL DEFAULT 0,
        balance_mode TEXT NOT NULL DEFAULT 'overall',
        is_credit_card INTEGER NOT NULL DEFAULT 0,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL
      )
    ''');

    // 3. Create expenses table
    await db.execute('''
      CREATE TABLE expenses (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        amount INTEGER NOT NULL,
        category_id INTEGER NOT NULL,
        account_id INTEGER,
        note TEXT,
        date TEXT NOT NULL,
        time TEXT NOT NULL,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL,
        FOREIGN KEY (category_id) REFERENCES categories (id) ON DELETE RESTRICT,
        FOREIGN KEY (account_id) REFERENCES accounts (id) ON DELETE RESTRICT
      )
    ''');

    // 4. Create incomes table
    await db.execute('''
      CREATE TABLE incomes (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        amount INTEGER NOT NULL,
        account_id INTEGER NOT NULL,
        category_id INTEGER,
        source_or_note TEXT,
        date TEXT NOT NULL,
        time TEXT NOT NULL,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL,
        FOREIGN KEY (account_id) REFERENCES accounts (id) ON DELETE RESTRICT,
        FOREIGN KEY (category_id) REFERENCES categories (id) ON DELETE RESTRICT
      )
    ''');

    // 5. Create transfers table
    await db.execute('''
      CREATE TABLE transfers (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        amount INTEGER NOT NULL,
        from_account_id INTEGER NOT NULL,
        to_account_id INTEGER NOT NULL,
        note TEXT,
        date TEXT NOT NULL,
        time TEXT NOT NULL,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL,
        FOREIGN KEY (from_account_id) REFERENCES accounts (id) ON DELETE RESTRICT,
        FOREIGN KEY (to_account_id) REFERENCES accounts (id) ON DELETE RESTRICT
      )
    ''');

    // 6. Create settings table
    await db.execute('''
      CREATE TABLE settings (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
      )
    ''');

    // 7. Create persistent offline-first sync queue outbox
    await db.execute('''
      CREATE TABLE sync_queue (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        entity_type TEXT NOT NULL,
        entity_key TEXT NOT NULL,
        operation TEXT NOT NULL,
        payload TEXT,
        status TEXT NOT NULL DEFAULT 'pending',
        attempts INTEGER NOT NULL DEFAULT 0,
        last_error TEXT,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL
      )
    ''');

    // Indexes for high performance queries
    await db.execute('CREATE INDEX idx_expenses_date ON expenses(date)');
    await db.execute('CREATE INDEX idx_expenses_category ON expenses(category_id)');
    await db.execute('CREATE INDEX idx_expenses_account ON expenses(account_id)');
    await db.execute('CREATE INDEX idx_expenses_created_at ON expenses(created_at)');
    await db.execute('CREATE INDEX idx_incomes_account ON incomes(account_id)');
    await db.execute('CREATE INDEX idx_incomes_category ON incomes(category_id)');
    await db.execute('CREATE INDEX idx_transfers_from_account ON transfers(from_account_id)');
    await db.execute('CREATE INDEX idx_transfers_to_account ON transfers(to_account_id)');
    await db.execute('CREATE INDEX idx_transfers_date ON transfers(date)');
    await db.execute('CREATE INDEX idx_sync_queue_status ON sync_queue(status, created_at)');

    // Seed default categories (expense + income)
    final batch = db.batch();
    for (final cat in Category.defaultCategories) {
      batch.insert('categories', cat.toMap());
    }
    for (final cat in Category.defaultIncomeCategories) {
      batch.insert('categories', cat.toMap());
    }

    // Seed default accounts
    for (final acc in Account.defaultAccounts) {
      batch.insert('accounts', acc.toMap());
    }

    // Seed default settings
    final defaultSettings = AppSettings();
    defaultSettings.toMap().forEach((key, value) {
      batch.insert('settings', {'key': key, 'value': value});
    });

    await batch.commit(noResult: true);

    // Sync v2: UIDs + trigger-based outbox. Seeded defaults are not queued; a new
    // device pulls the server's copy before it pushes anything.
    await applySyncV2Schema(db, enqueueExisting: false);
  }

  Future<void> _onUpgrade(Database db, int oldVersion, int newVersion) async {
    if (oldVersion < 2) {
      // 1. Create accounts table
      await db.execute('''
        CREATE TABLE IF NOT EXISTS accounts (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          name TEXT NOT NULL,
          opening_balance INTEGER NOT NULL DEFAULT 0,
          icon_code INTEGER NOT NULL,
          icon_font_family TEXT,
          color_value INTEGER NOT NULL,
          is_default INTEGER NOT NULL DEFAULT 0,
          created_at INTEGER NOT NULL,
          updated_at INTEGER NOT NULL
        )
      ''');

      // Seed default accounts if empty
      final existingAccounts = await db.query('accounts');
      if (existingAccounts.isEmpty) {
        final batch = db.batch();
        for (final acc in Account.defaultAccounts) {
          // Only the columns that exist at schema v2; later migrations add
          // balance_mode / is_credit_card with their defaults.
          final row = acc.toMap()
            ..remove('balance_mode')
            ..remove('is_credit_card');
          batch.insert('accounts', row);
        }
        await batch.commit(noResult: true);
      }

      // 2. Add account_id to expenses table if missing
      try {
        await db.execute('ALTER TABLE expenses ADD COLUMN account_id INTEGER REFERENCES accounts(id)');
      } catch (_) {}

      // Get default expense account id (the one with is_default = 1, or 2, or 1)
      int defaultAccId = 1;
      final defRes = await db.query('accounts', where: 'is_default = 1', limit: 1);
      if (defRes.isNotEmpty) {
        defaultAccId = defRes.first['id'] as int;
      } else {
        final anyRes = await db.query('accounts', limit: 1);
        if (anyRes.isNotEmpty) {
          defaultAccId = anyRes.first['id'] as int;
        }
      }

      await db.update('expenses', {'account_id': defaultAccId}, where: 'account_id IS NULL');

      // 3. Create incomes table
      await db.execute('''
        CREATE TABLE IF NOT EXISTS incomes (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          amount INTEGER NOT NULL,
          account_id INTEGER NOT NULL,
          source_or_note TEXT,
          date TEXT NOT NULL,
          time TEXT NOT NULL,
          created_at INTEGER NOT NULL,
          updated_at INTEGER NOT NULL,
          FOREIGN KEY (account_id) REFERENCES accounts (id) ON DELETE RESTRICT
        )
      ''');

      // 4. Create transfers table
      await db.execute('''
        CREATE TABLE IF NOT EXISTS transfers (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          amount INTEGER NOT NULL,
          from_account_id INTEGER NOT NULL,
          to_account_id INTEGER NOT NULL,
          note TEXT,
          date TEXT NOT NULL,
          time TEXT NOT NULL,
          created_at INTEGER NOT NULL,
          updated_at INTEGER NOT NULL,
          FOREIGN KEY (from_account_id) REFERENCES accounts (id) ON DELETE RESTRICT,
          FOREIGN KEY (to_account_id) REFERENCES accounts (id) ON DELETE RESTRICT
        )
      ''');

      // Indexes
      try {
        await db.execute('CREATE INDEX IF NOT EXISTS idx_expenses_account ON expenses(account_id)');
        await db.execute('CREATE INDEX IF NOT EXISTS idx_incomes_account ON incomes(account_id)');
        await db.execute('CREATE INDEX IF NOT EXISTS idx_transfers_from_account ON transfers(from_account_id)');
        await db.execute('CREATE INDEX IF NOT EXISTS idx_transfers_to_account ON transfers(to_account_id)');
      } catch (_) {}
    }

    if (oldVersion < 3) {
      try {
        await db.execute('ALTER TABLE categories ADD COLUMN monthly_budget INTEGER');
      } catch (_) {}
      try {
        await db.execute('ALTER TABLE categories ADD COLUMN sort_order INTEGER NOT NULL DEFAULT 0');
        final cats = await db.query('categories', orderBy: 'is_default DESC, name ASC');
        for (int i = 0; i < cats.length; i++) {
          final id = cats[i]['id'] as int;
          await db.update('categories', {'sort_order': i}, where: 'id = ?', whereArgs: [id]);
        }
      } catch (_) {}
    }

    if (oldVersion < 4) {
      // Add balance_mode column to existing accounts (defaults to 'overall')
      try {
        await db.execute("ALTER TABLE accounts ADD COLUMN balance_mode TEXT NOT NULL DEFAULT 'overall'");
      } catch (_) {}
    }

    if (oldVersion < 5) {
      // Add is_credit_card column to existing accounts
      try {
        await db.execute("ALTER TABLE accounts ADD COLUMN is_credit_card INTEGER NOT NULL DEFAULT 0");
      } catch (_) {}
      try {
        await db.execute("UPDATE accounts SET is_credit_card = 1 WHERE LOWER(name) LIKE '%credit card%'");
      } catch (_) {}
    }

    if (oldVersion < 6) {
      // 1. Add type column to categories table
      try {
        await db.execute("ALTER TABLE categories ADD COLUMN type TEXT NOT NULL DEFAULT 'expense'");
      } catch (_) {}

      // 2. Add category_id column to incomes table
      try {
        await db.execute("ALTER TABLE incomes ADD COLUMN category_id INTEGER REFERENCES categories(id)");
      } catch (_) {}

      // 3. Seed default income categories if not present
      final existingIncome = await db.query('categories', where: "type = 'income'");
      if (existingIncome.isEmpty) {
        final batch = db.batch();
        for (final cat in Category.defaultIncomeCategories) {
          batch.insert('categories', cat.toMap());
        }
        await batch.commit(noResult: true);
      }

      // 4. Assign existing incomes with null category_id to 'Salary' category
      try {
        final salaryCat = await db.query('categories', where: "type = 'income' AND LOWER(name) = 'salary'", limit: 1);
        if (salaryCat.isNotEmpty) {
          final salaryId = salaryCat.first['id'] as int;
          await db.update('incomes', {'category_id': salaryId}, where: 'category_id IS NULL');
        }
      } catch (_) {}

      // 5. Create indexes
      try {
        await db.execute('CREATE INDEX IF NOT EXISTS idx_incomes_category ON incomes(category_id)');
        await db.execute('CREATE INDEX IF NOT EXISTS idx_transfers_date ON transfers(date)');
      } catch (_) {}
    }

    try {
      await db.update('accounts', {'name': 'Expense Account'}, where: 'name = ? OR LOWER(name) = ?', whereArgs: ['UPI / Bank', 'upi / bank']);
    } catch (_) {}

    if (oldVersion < 7) {
      await _ensureSalaryCategoryAssigned(db);
    }

    if (oldVersion < 8) {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS sync_queue (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          entity_type TEXT NOT NULL,
          entity_key TEXT NOT NULL,
          operation TEXT NOT NULL,
          payload TEXT,
          status TEXT NOT NULL DEFAULT 'pending',
          attempts INTEGER NOT NULL DEFAULT 0,
          last_error TEXT,
          created_at INTEGER NOT NULL,
          updated_at INTEGER NOT NULL
        )
      ''');
      try {
        await db.execute('CREATE INDEX IF NOT EXISTS idx_sync_queue_status ON sync_queue(status, created_at)');
      } catch (_) {}
    }

    if (oldVersion < 9) {
      await _ensureProductionBackendUrl(db);
    }

    if (oldVersion < 10) {
      // Sync v2. Every existing record is queued so anything the old sync never
      // delivered (including rows it gave up on) is guaranteed to be uploaded.
      await applySyncV2Schema(db, enqueueExisting: true);
    } else if (oldVersion < 11) {
      await applySyncV2Schema(db, enqueueExisting: false);
    }
  }

  @visibleForTesting
  Future<void> runBackendUrlMigrationCheck() async {
    final db = await database;
    await _ensureProductionBackendUrl(db);
  }

  Future<void> _ensureProductionBackendUrl(Database db) async {
    try {
      final migratedRows = await db.query(
        'settings',
        columns: ['value'],
        where: 'key = ?',
        whereArgs: ['backend_url_migrated_v9'],
        limit: 1,
      );
      if (migratedRows.isNotEmpty && migratedRows.first['value'] == 'true') {
        return;
      }

      final urlRows = await db.query(
        'settings',
        columns: ['value'],
        where: 'key = ?',
        whereArgs: ['backend_api_url'],
        limit: 1,
      );
      final currentUrl = urlRows.isNotEmpty ? (urlRows.first['value'] as String?) ?? '' : '';
      final normalized = currentUrl.trim().toLowerCase();
      final isLegacyLocal = normalized.isEmpty ||
          normalized.contains('10.0.2.2') ||
          normalized.contains('localhost:5000') ||
          normalized.contains('127.0.0.1:5000');

      if (isLegacyLocal) {
        await db.insert(
          'settings',
          {'key': 'backend_api_url', 'value': AppSettings.defaultBackendUrl},
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        await db.insert(
          'settings',
          {'key': 'cloud_initial_sync_done', 'value': 'false'},
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }

      await db.insert(
        'settings',
        {'key': 'backend_url_migrated_v9', 'value': 'true'},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    } catch (_) {}
  }

  Future<void> _enqueueSync(
    DatabaseExecutor executor, {
    required String entityType,
    required String entityKey,
    required String operation,
    Map<String, dynamic>? payload,
  }) async {
    // Retired by sync v2: database triggers now record every change (in the
    // same statement as the write) into `sync_changes`. Kept so existing call
    // sites compile; the legacy `sync_queue` is no longer written or drained.
    if (_syncV2Enabled) return;
    var nowMs = DateTime.now().millisecondsSinceEpoch;

    final existing = await executor.query(
      'sync_queue',
      columns: ['id', 'operation', 'updated_at'],
      where: 'entity_type = ? AND entity_key = ?',
      whereArgs: [entityType, entityKey],
      limit: 1,
    );

    if (existing.isNotEmpty) {
      final existingOp = existing.first['operation'] as String?;
      // Partial operations (set_default, balance_mode, budget) only update an existing
      // server record. If one would replace a pending create or a different partial
      // change, that earlier change would be lost, so send the full current row instead.
      final table = const {'account': 'accounts', 'category': 'categories'}[entityType];
      final localId = int.tryParse(entityKey);
      if (table != null &&
          localId != null &&
          existingOp != null &&
          existingOp != operation &&
          existingOp != 'delete' &&
          operation != 'delete' &&
          operation != 'upsert') {
        final rows = await executor.query(table, where: 'id = ?', whereArgs: [localId], limit: 1);
        if (rows.isNotEmpty) {
          operation = 'upsert';
          payload = Map<String, dynamic>.from(rows.first);
        }
      }

      // updated_at doubles as a version: it must strictly increase so an in-flight
      // batch can tell that this row changed after it was read (see markSyncItemsProcessed).
      final previousUpdatedAt = (existing.first['updated_at'] as int?) ?? 0;
      if (nowMs <= previousUpdatedAt) nowMs = previousUpdatedAt + 1;
    }

    final payloadJson = payload != null ? jsonEncode(payload) : null;

    if (existing.isNotEmpty) {
      await executor.update(
        'sync_queue',
        {
          'operation': operation,
          'payload': payloadJson,
          'status': 'pending',
          'attempts': 0,
          'last_error': null,
          'updated_at': nowMs,
        },
        where: 'id = ?',
        whereArgs: [existing.first['id']],
      );
    } else {
      await executor.insert('sync_queue', {
        'entity_type': entityType,
        'entity_key': entityKey,
        'operation': operation,
        'payload': payloadJson,
        'status': 'pending',
        'attempts': 0,
        'last_error': null,
        'created_at': nowMs,
        'updated_at': nowMs,
      });
    }
  }

  void _notifySyncQueueChanged() {
    onSyncQueueChanged?.call();
  }

  Future<void> _ensureSalaryCategoryAssigned(Database db) async {
    try {
      final incomeCats = await db.query('categories', where: "type = 'income'");
      if (incomeCats.isNotEmpty) {
        int? salaryId;
        for (final row in incomeCats) {
          final name = (row['name'] as String).toLowerCase();
          final id = row['id'] as int;
          if (name == 'salary') salaryId = id;
          // Parameterised: category names may contain quotes or LIKE wildcards.
          final escaped = name
              .replaceAll('\\', '\\\\')
              .replaceAll('%', '\\%')
              .replaceAll('_', '\\_');
          await db.update(
            'incomes',
            {'category_id': id},
            where: "category_id IS NULL AND LOWER(source_or_note) LIKE ? ESCAPE '\\'",
            whereArgs: ['%$escaped%'],
          );
        }
        salaryId ??= incomeCats.first['id'] as int;
        await db.update(
          'incomes',
          {'category_id': salaryId},
          where: 'category_id IS NULL',
        );
      }
    } catch (_) {}
  }

  // --- ACCOUNTS CRUD & BALANCE CALCULATIONS ---

  static const String _accountsBackfillKey = 'default_accounts_backfilled_v1';

  Future<List<Account>> getAccounts() async {
    final db = await database;
    var maps = await db.query('accounts', orderBy: 'is_default DESC, id ASC');
    if (maps.isEmpty) {
      final batch = db.batch();
      for (final acc in Account.defaultAccounts) {
        batch.insert('accounts', acc.toMap());
      }
      batch.insert(
        'settings',
        {'key': _accountsBackfillKey, 'value': 'true'},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      await batch.commit(noResult: true);
      return (await db.query('accounts', orderBy: 'is_default DESC, id ASC'))
          .map((m) => Account.fromMap(m))
          .toList();
    }

    // One-time backfill for installs created before Cash / Credit Card existed.
    // Runs once only, so accounts the user later deletes or renames stay that way.
    final backfilled = await db.query(
      'settings',
      where: 'key = ?',
      whereArgs: [_accountsBackfillKey],
      limit: 1,
    );
    if (backfilled.isEmpty) {
      var inserted = false;
      await db.transaction((txn) async {
        final current = await txn.query('accounts');
        final now = DateTime.now();
        final toAdd = <Account>[];
        if (!current.any((m) => (m['name'] as String).toLowerCase().contains('cash'))) {
          toAdd.add(Account(
            name: 'Cash',
            openingBalanceMinorUnits: 0,
            iconCodePoint: Icons.payments.codePoint,
            colorValue: 0xFF10B981,
            isDefault: false,
            createdAt: now,
            updatedAt: now,
          ));
        }
        final hasCreditCard = current.any((m) =>
            (m['is_credit_card'] as int?) == 1 ||
            (m['name'] as String).toLowerCase().contains('credit card'));
        if (!hasCreditCard) {
          toAdd.add(Account(
            name: 'Credit Card',
            openingBalanceMinorUnits: 0,
            iconCodePoint: Icons.credit_card.codePoint,
            colorValue: 0xFFF59E0B, // Amber gold
            isDefault: false,
            isCreditCard: true,
            createdAt: now,
            updatedAt: now,
          ));
        }
        for (final acc in toAdd) {
          final id = await txn.insert('accounts', acc.toMap());
          await _enqueueSync(
            txn,
            entityType: 'account',
            entityKey: id.toString(),
            operation: 'upsert',
            payload: {...acc.toMap(), 'id': id},
          );
          inserted = true;
        }
        await txn.insert(
          'settings',
          {'key': _accountsBackfillKey, 'value': 'true'},
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      });
      if (inserted) {
        _notifySyncQueueChanged();
        maps = await db.query('accounts', orderBy: 'is_default DESC, id ASC');
      }
    }
    return maps.map((m) => Account.fromMap(m)).toList();
  }

  Future<Account?> getDefaultAccount() async {
    final db = await database;
    final maps = await db.query('accounts', where: 'is_default = 1', limit: 1);
    if (maps.isNotEmpty) {
      return Account.fromMap(maps.first);
    }
    final all = await db.query('accounts', orderBy: 'id ASC', limit: 1);
    if (all.isNotEmpty) {
      return Account.fromMap(all.first);
    }
    return null;
  }

  Future<int> insertAccount(Account account) async {
    final db = await database;
    final id = await db.transaction((txn) async {
      if (account.isDefault) {
        await txn.update('accounts', {'is_default': 0});
      }
      final insertedId = await txn.insert('accounts', account.toMap());
      await _enqueueSync(
        txn,
        entityType: 'account',
        entityKey: insertedId.toString(),
        operation: 'upsert',
        payload: {...account.toMap(), 'id': insertedId},
      );
      return insertedId;
    });
    _notifySyncQueueChanged();
    return id;
  }

  /// Strips immutable identity/creation metadata before SQL UPDATE so edits can
  /// never reset `created_at`, regenerate `uid`, or overwrite `server_version`.
  Map<String, dynamic> _sanitizeUpdateMap(Map<String, dynamic> raw, {bool includeUpdatedAt = false}) {
    final copy = Map<String, dynamic>.from(raw)
      ..remove('id')
      ..remove('uid')
      ..remove('created_at')
      ..remove('server_version')
      ..remove('checksum')
      ..remove('last_synced_checksum');
    if (includeUpdatedAt && copy['updated_at'] == null) {
      copy['updated_at'] = DateTime.now().millisecondsSinceEpoch;
    }
    return copy;
  }

  Future<int> updateAccount(Account account) async {
    final db = await database;
    if (account.id == null) return 0;
    final updateData = _sanitizeUpdateMap(account.toMap(), includeUpdatedAt: true);
    final count = await db.transaction((txn) async {
      if (account.isDefault) {
        await txn.update('accounts', {'is_default': 0}, where: 'id != ?', whereArgs: [account.id]);
      }
      final updatedCount = await txn.update(
        'accounts',
        updateData,
        where: 'id = ?',
        whereArgs: [account.id],
      );
      if (updatedCount > 0) {
        await _enqueueSync(
          txn,
          entityType: 'account',
          entityKey: account.id.toString(),
          operation: 'upsert',
          payload: account.toMap(),
        );
      }
      return updatedCount;
    });
    if (count > 0) _notifySyncQueueChanged();
    return count;
  }

  Future<void> setDefaultAccount(int accountId) async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.update('accounts', {'is_default': 0});
      await txn.update('accounts', {'is_default': 1}, where: 'id = ?', whereArgs: [accountId]);
      await _enqueueSync(
        txn,
        entityType: 'account',
        entityKey: accountId.toString(),
        operation: 'set_default',
        payload: {'id': accountId},
      );
    });
    _notifySyncQueueChanged();
  }

  Future<void> deleteAccount(int accountId) async {
    final db = await database;
    await db.transaction((txn) async {
      final countRes = await txn.rawQuery('SELECT COUNT(*) as cnt FROM accounts');
      final count = Sqflite.firstIntValue(countRes) ?? 0;
      if (count <= 1) {
        throw Exception('Cannot delete the last remaining account');
      }

      // Check if fallback account exists
      final fallbackRes = await txn.query('accounts', where: 'id != ?', whereArgs: [accountId], limit: 1);
      final fallbackId = fallbackRes.first['id'] as int;

      // Reassign expenses to fallback
      await txn.update('expenses', {'account_id': fallbackId}, where: 'account_id = ?', whereArgs: [accountId]);
      // Reassign incomes to fallback
      await txn.update('incomes', {'account_id': fallbackId}, where: 'account_id = ?', whereArgs: [accountId]);
      // Delete transfers involving this account (capture tombstones safely)
      final trRows = await txn.query('transfers', where: 'from_account_id = ? OR to_account_id = ?', whereArgs: [accountId, accountId]);
      for (final tr in trRows) {
        if (tr['id'] is int) {
          await _captureTombstoneSnapshot(txn, 'transfer', 'transfers', tr['id'] as int);
        }
      }
      await txn.delete('transfers', where: 'from_account_id = ? OR to_account_id = ?', whereArgs: [accountId, accountId]);

      // If deleted account was default, set fallback as default
      final accRes = await txn.query('accounts', where: 'id = ?', whereArgs: [accountId], limit: 1);
      if (accRes.isNotEmpty && (accRes.first['is_default'] == 1)) {
        await txn.update('accounts', {'is_default': 1}, where: 'id = ?', whereArgs: [fallbackId]);
        await _enqueueSync(
          txn,
          entityType: 'account',
          entityKey: fallbackId.toString(),
          operation: 'set_default',
          payload: {'id': fallbackId},
        );
      }

      await _captureTombstoneSnapshot(txn, 'account', 'accounts', accountId);
      await txn.delete('accounts', where: 'id = ?', whereArgs: [accountId]);
      await _enqueueSync(
        txn,
        entityType: 'account',
        entityKey: accountId.toString(),
        operation: 'delete',
        payload: {'id': accountId, 'fallback_account_id': fallbackId},
      );
    });
    _notifySyncQueueChanged();
  }

  /// Reads the balance_mode for each account ('overall' or 'monthly')
  Future<Map<int, String>> getAccountBalanceModes() async {
    final db = await database;
    final rows = await db.query('accounts', columns: ['id', 'balance_mode']);
    final Map<int, String> result = {};
    for (final row in rows) {
      final id = row['id'] as int;
      final mode = (row['balance_mode'] as String?) ?? 'overall';
      result[id] = mode;
    }
    return result;
  }

  /// Persists the balance_mode for a specific account
  Future<void> setAccountBalanceMode(int accountId, String mode) async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.update(
        'accounts',
        {'balance_mode': mode},
        where: 'id = ?',
        whereArgs: [accountId],
      );
      await _enqueueSync(
        txn,
        entityType: 'account',
        entityKey: accountId.toString(),
        operation: 'balance_mode',
        payload: {'id': accountId, 'balance_mode': mode},
      );
    });
    _notifySyncQueueChanged();
  }

  /// Calculates the live dynamic balance for every account (overall — all history):
  /// For asset accounts: Balance = opening_balance + incomes - expenses + transfers_in - transfers_out
  /// For credit card accounts: Credit Due = opening_balance + expenses + transfers_out - incomes - transfers_in
  Future<Map<int, int>> getAccountCalculatedBalances() async {
    final db = await database;
    final res = await db.rawQuery('''
      SELECT 
        a.id,
        CASE 
          WHEN (a.is_credit_card = 1 OR LOWER(a.name) LIKE '%credit card%') THEN
            a.opening_balance 
            + COALESCE((SELECT SUM(amount) FROM expenses WHERE account_id = a.id), 0)
            + COALESCE((SELECT SUM(amount) FROM transfers WHERE from_account_id = a.id), 0)
            - COALESCE((SELECT SUM(amount) FROM incomes WHERE account_id = a.id), 0)
            - COALESCE((SELECT SUM(amount) FROM transfers WHERE to_account_id = a.id), 0)
          ELSE
            a.opening_balance 
            + COALESCE((SELECT SUM(amount) FROM incomes WHERE account_id = a.id), 0)
            - COALESCE((SELECT SUM(amount) FROM expenses WHERE account_id = a.id), 0)
            + COALESCE((SELECT SUM(amount) FROM transfers WHERE to_account_id = a.id), 0)
            - COALESCE((SELECT SUM(amount) FROM transfers WHERE from_account_id = a.id), 0)
        END AS calculated_balance
      FROM accounts a
    ''');

    final Map<int, int> balanceMap = {};
    for (final row in res) {
      final id = row['id'] as int;
      final bal = (row['calculated_balance'] as int?) ?? 0;
      balanceMap[id] = bal;
    }
    return balanceMap;
  }

  /// Calculates the monthly-only balance for every account for a specific month.
  /// For asset accounts: Monthly balance = incomes - expenses + transfers_in - transfers_out
  /// For credit card accounts: Monthly credit due = expenses + transfers_out - incomes - transfers_in
  /// NOTE: Opening balance is intentionally excluded — monthly mode starts from 0 each month.
  Future<Map<int, int>> getAccountMonthlyBalances(int year, int month) async {
    final db = await database;
    final yearStr = year.toString().padLeft(4, '0');
    final monthStr = month.toString().padLeft(2, '0');
    final lastDay = DateTime(year, month + 1, 0).day.toString().padLeft(2, '0');
    final startIso = '$yearStr-$monthStr-01';
    final endIso = '$yearStr-$monthStr-$lastDay';

    final res = await db.rawQuery('''
      SELECT 
        a.id,
        CASE 
          WHEN (a.is_credit_card = 1 OR LOWER(a.name) LIKE '%credit card%') THEN
            COALESCE((SELECT SUM(amount) FROM expenses WHERE account_id = a.id AND date >= ? AND date <= ?), 0)
            + COALESCE((SELECT SUM(amount) FROM transfers WHERE from_account_id = a.id AND date >= ? AND date <= ?), 0)
            - COALESCE((SELECT SUM(amount) FROM incomes WHERE account_id = a.id AND date >= ? AND date <= ?), 0)
            - COALESCE((SELECT SUM(amount) FROM transfers WHERE to_account_id = a.id AND date >= ? AND date <= ?), 0)
          ELSE
            COALESCE((SELECT SUM(amount) FROM incomes WHERE account_id = a.id AND date >= ? AND date <= ?), 0)
            - COALESCE((SELECT SUM(amount) FROM expenses WHERE account_id = a.id AND date >= ? AND date <= ?), 0)
            + COALESCE((SELECT SUM(amount) FROM transfers WHERE to_account_id = a.id AND date >= ? AND date <= ?), 0)
            - COALESCE((SELECT SUM(amount) FROM transfers WHERE from_account_id = a.id AND date >= ? AND date <= ?), 0)
        END AS calculated_balance
      FROM accounts a
    ''', [
      startIso, endIso,
      startIso, endIso,
      startIso, endIso,
      startIso, endIso,
      startIso, endIso,
      startIso, endIso,
      startIso, endIso,
      startIso, endIso,
    ]);

    final Map<int, int> balanceMap = {};
    for (final row in res) {
      final id = row['id'] as int;
      final bal = (row['calculated_balance'] as int?) ?? 0;
      balanceMap[id] = bal;
    }
    return balanceMap;
  }

  /// Calculates the historical closing balance for every account as of the end of a specific month.
  Future<Map<int, int>> getAccountClosingBalancesForMonth(int year, int month) async {
    final db = await database;
    final yearStr = year.toString().padLeft(4, '0');
    final monthStr = month.toString().padLeft(2, '0');
    final lastDay = DateTime(year, month + 1, 0).day.toString().padLeft(2, '0');
    final endIso = '$yearStr-$monthStr-$lastDay';

    final res = await db.rawQuery('''
      SELECT 
        a.id,
        CASE 
          WHEN (a.is_credit_card = 1 OR LOWER(a.name) LIKE '%credit card%') THEN
            a.opening_balance 
            + COALESCE((SELECT SUM(amount) FROM expenses WHERE account_id = a.id AND date <= ?), 0)
            + COALESCE((SELECT SUM(amount) FROM transfers WHERE from_account_id = a.id AND date <= ?), 0)
            - COALESCE((SELECT SUM(amount) FROM incomes WHERE account_id = a.id AND date <= ?), 0)
            - COALESCE((SELECT SUM(amount) FROM transfers WHERE to_account_id = a.id AND date <= ?), 0)
          ELSE
            a.opening_balance 
            + COALESCE((SELECT SUM(amount) FROM incomes WHERE account_id = a.id AND date <= ?), 0)
            - COALESCE((SELECT SUM(amount) FROM expenses WHERE account_id = a.id AND date <= ?), 0)
            + COALESCE((SELECT SUM(amount) FROM transfers WHERE to_account_id = a.id AND date <= ?), 0)
            - COALESCE((SELECT SUM(amount) FROM transfers WHERE from_account_id = a.id AND date <= ?), 0)
        END AS calculated_balance
      FROM accounts a
    ''', [endIso, endIso, endIso, endIso, endIso, endIso, endIso, endIso]);

    final Map<int, int> balanceMap = {};
    for (final row in res) {
      final id = row['id'] as int;
      final bal = (row['calculated_balance'] as int?) ?? 0;
      balanceMap[id] = bal;
    }
    return balanceMap;
  }

  /// Calculates the total balance added (inflows: incomes + incoming transfers)
  /// to each account during a specific month.
  Future<Map<int, int>> getAccountMonthlyAddedBalances(int year, int month) async {
    final db = await database;
    final yearStr = year.toString().padLeft(4, '0');
    final monthStr = month.toString().padLeft(2, '0');
    final lastDay = DateTime(year, month + 1, 0).day.toString().padLeft(2, '0');
    final startIso = '$yearStr-$monthStr-01';
    final endIso = '$yearStr-$monthStr-$lastDay';

    final res = await db.rawQuery('''
      SELECT 
        a.id,
        COALESCE((SELECT SUM(amount) FROM incomes WHERE account_id = a.id AND date >= ? AND date <= ?), 0)
        + COALESCE((SELECT SUM(amount) FROM transfers WHERE to_account_id = a.id AND date >= ? AND date <= ?), 0)
        AS total_added
      FROM accounts a
    ''', [startIso, endIso, startIso, endIso]);

    final Map<int, int> balanceMap = {};
    for (final row in res) {
      final id = row['id'] as int;
      final bal = (row['total_added'] as int?) ?? 0;
      balanceMap[id] = bal;
    }
    return balanceMap;
  }

  /// Calculates the cumulative overall balance added (opening_balance + all incomes + incoming transfers)
  /// to each account up through the end of a specific month.
  Future<Map<int, int>> getAccountCumulativeAddedBalances(int year, int month) async {
    final db = await database;
    final yearStr = year.toString().padLeft(4, '0');
    final monthStr = month.toString().padLeft(2, '0');
    final lastDay = DateTime(year, month + 1, 0).day.toString().padLeft(2, '0');
    final endIso = '$yearStr-$monthStr-$lastDay';

    final res = await db.rawQuery('''
      SELECT 
        a.id,
        a.opening_balance
        + COALESCE((SELECT SUM(amount) FROM incomes WHERE account_id = a.id AND date <= ?), 0)
        + COALESCE((SELECT SUM(amount) FROM transfers WHERE to_account_id = a.id AND date <= ?), 0)
        AS total_added
      FROM accounts a
    ''', [endIso, endIso]);

    final Map<int, int> balanceMap = {};
    for (final row in res) {
      final id = row['id'] as int;
      final bal = (row['total_added'] as int?) ?? 0;
      balanceMap[id] = bal;
    }
    return balanceMap;
  }

  /// Calculates the overall total spendings (expenses) for every account.
  Future<Map<int, int>> getAccountTotalSpendings() async {
    final db = await database;
    final res = await db.rawQuery('''
      SELECT 
        a.id,
        COALESCE((SELECT SUM(amount) FROM expenses WHERE account_id = a.id), 0) AS total_spent
      FROM accounts a
    ''');

    final Map<int, int> spendingMap = {};
    for (final row in res) {
      final id = row['id'] as int;
      final spent = (row['total_spent'] as int?) ?? 0;
      spendingMap[id] = spent;
    }
    return spendingMap;
  }

  /// Calculates the monthly spendings (expenses) for every account for a specific month.
  Future<Map<int, int>> getAccountMonthlySpendings(int year, int month) async {
    final db = await database;
    final yearStr = year.toString().padLeft(4, '0');
    final monthStr = month.toString().padLeft(2, '0');
    final lastDay = DateTime(year, month + 1, 0).day.toString().padLeft(2, '0');
    final startIso = '$yearStr-$monthStr-01';
    final endIso = '$yearStr-$monthStr-$lastDay';

    final res = await db.rawQuery('''
      SELECT 
        a.id,
        COALESCE((SELECT SUM(amount) FROM expenses WHERE account_id = a.id AND date >= ? AND date <= ?), 0) AS total_spent
      FROM accounts a
    ''', [startIso, endIso]);

    final Map<int, int> spendingMap = {};
    for (final row in res) {
      final id = row['id'] as int;
      final spent = (row['total_spent'] as int?) ?? 0;
      spendingMap[id] = spent;
    }
    return spendingMap;
  }

  /// Calculates transaction statistics for every account:
  /// - totalCount: sum of (expenses + incomes + transfers)
  /// - totalVolumePaise: sum of amounts of all related transactions
  /// - expenseCount, incomeCount, transferCount
  Future<Map<int, Map<String, int>>> getAccountTransactionStats() async {
    final db = await database;
    final res = await db.rawQuery('''
      SELECT 
        a.id,
        COALESCE((SELECT COUNT(*) FROM expenses WHERE account_id = a.id), 0) AS exp_count,
        COALESCE((SELECT SUM(amount) FROM expenses WHERE account_id = a.id), 0) AS exp_total,
        COALESCE((SELECT COUNT(*) FROM incomes WHERE account_id = a.id), 0) AS inc_count,
        COALESCE((SELECT SUM(amount) FROM incomes WHERE account_id = a.id), 0) AS inc_total,
        COALESCE((SELECT COUNT(*) FROM transfers WHERE from_account_id = a.id OR to_account_id = a.id), 0) AS tr_count,
        COALESCE((SELECT SUM(amount) FROM transfers WHERE from_account_id = a.id OR to_account_id = a.id), 0) AS tr_total
      FROM accounts a
    ''');

    final Map<int, Map<String, int>> statsMap = {};
    for (final row in res) {
      final id = row['id'] as int;
      final expCount = (row['exp_count'] as int?) ?? 0;
      final expTotal = (row['exp_total'] as int?) ?? 0;
      final incCount = (row['inc_count'] as int?) ?? 0;
      final incTotal = (row['inc_total'] as int?) ?? 0;
      final trCount = (row['tr_count'] as int?) ?? 0;
      final trTotal = (row['tr_total'] as int?) ?? 0;

      final totalCount = expCount + incCount + trCount;
      final totalVolume = expTotal + incTotal + trTotal;

      statsMap[id] = {
        'totalCount': totalCount,
        'totalVolumePaise': totalVolume,
        'expenseCount': expCount,
        'expenseTotalPaise': expTotal,
        'incomeCount': incCount,
        'incomeTotalPaise': incTotal,
        'transferCount': trCount,
        'transferTotalPaise': trTotal,
      };
    }
    return statsMap;
  }

  // --- EXPENSE CRUD ---

  Future<int> insertExpense(Expense expense) async {
    final db = await database;
    var targetAccountId = expense.accountId;

    if (targetAccountId == null) {
      final defaultAcc = await getDefaultAccount();
      targetAccountId = defaultAcc?.id ?? 1;
    }

    final expenseToInsert = expense.copyWith(accountId: targetAccountId);
    final id = await db.transaction((txn) async {
      final insertedId = await txn.insert('expenses', expenseToInsert.toMap());
      await _enqueueSync(
        txn,
        entityType: 'expense',
        entityKey: insertedId.toString(),
        operation: 'upsert',
        payload: {...expenseToInsert.toMap(), 'id': insertedId},
      );
      return insertedId;
    });
    _notifySyncQueueChanged();
    return id;
  }

  Future<List<int>> insertExpenses(List<Expense> expenses) async {
    if (expenses.isEmpty) return [];
    final db = await database;
    final defaultAcc = await getDefaultAccount();
    final fallbackAccountId = defaultAcc?.id ?? 1;

    final ids = await db.transaction((txn) async {
      final insertedIds = <int>[];
      for (final expense in expenses) {
        final targetAccountId = expense.accountId ?? fallbackAccountId;
        final expenseToInsert = expense.copyWith(accountId: targetAccountId);
        final id = await txn.insert('expenses', expenseToInsert.toMap());
        insertedIds.add(id);
        await _enqueueSync(
          txn,
          entityType: 'expense',
          entityKey: id.toString(),
          operation: 'upsert',
          payload: {...expenseToInsert.toMap(), 'id': id},
        );
      }
      return insertedIds;
    });
    _notifySyncQueueChanged();
    return ids;
  }

  Future<int> updateExpense(Expense expense) async {
    final db = await database;
    if (expense.id == null) return 0;
    var targetAccountId = expense.accountId;
    if (targetAccountId == null) {
      final defaultAcc = await getDefaultAccount();
      targetAccountId = defaultAcc?.id ?? 1;
    }
    final expenseToUpdate = expense.copyWith(accountId: targetAccountId);
    final updateData = _sanitizeUpdateMap(expenseToUpdate.toMap(), includeUpdatedAt: true);

    final count = await db.transaction((txn) async {
      final updatedCount = await txn.update(
        'expenses',
        updateData,
        where: 'id = ?',
        whereArgs: [expense.id],
      );
      if (updatedCount > 0) {
        await _enqueueSync(
          txn,
          entityType: 'expense',
          entityKey: expense.id.toString(),
          operation: 'upsert',
          payload: expenseToUpdate.toMap(),
        );
      }
      return updatedCount;
    });
    if (count > 0) _notifySyncQueueChanged();
    return count;
  }

  Future<int> deleteExpense(int id) async {
    final db = await database;
    final count = await db.transaction((txn) async {
      await _captureTombstoneSnapshot(txn, 'expense', 'expenses', id);
      final deletedCount = await txn.delete(
        'expenses',
        where: 'id = ?',
        whereArgs: [id],
      );
      if (deletedCount > 0) {
        await _enqueueSync(
          txn,
          entityType: 'expense',
          entityKey: id.toString(),
          operation: 'delete',
          payload: {'id': id},
        );
      }
      return deletedCount;
    });
    if (count > 0) _notifySyncQueueChanged();
    return count;
  }

  Future<List<Expense>> getExpenses({
    String? searchQuery,
    List<int>? categoryIds,
    int? accountId,
    DateTime? startDate,
    DateTime? endDate,
    int? limit,
    int? offset,
    bool oldestFirst = false,
  }) async {
    final db = await database;

    final whereClauses = <String>[];
    final whereArgs = <dynamic>[];

    if (searchQuery != null && searchQuery.trim().isNotEmpty) {
      whereClauses.add('(note LIKE ? OR category_id IN (SELECT id FROM categories WHERE name LIKE ?))');
      final queryParam = '%${searchQuery.trim()}%';
      whereArgs.add(queryParam);
      whereArgs.add(queryParam);
    }

    if (categoryIds != null && categoryIds.isNotEmpty) {
      final placeholders = List.filled(categoryIds.length, '?').join(',');
      whereClauses.add('category_id IN ($placeholders)');
      whereArgs.addAll(categoryIds);
    }

    if (accountId != null) {
      whereClauses.add('account_id = ?');
      whereArgs.add(accountId);
    }

    if (startDate != null) {
      final startIso = "${startDate.year.toString().padLeft(4, '0')}-${startDate.month.toString().padLeft(2, '0')}-${startDate.day.toString().padLeft(2, '0')}";
      whereClauses.add('date >= ?');
      whereArgs.add(startIso);
    }

    if (endDate != null) {
      final endIso = "${endDate.year.toString().padLeft(4, '0')}-${endDate.month.toString().padLeft(2, '0')}-${endDate.day.toString().padLeft(2, '0')}";
      whereClauses.add('date <= ?');
      whereArgs.add(endIso);
    }

    final whereString = whereClauses.isNotEmpty ? whereClauses.join(' AND ') : null;
    final orderBy = oldestFirst ? 'date ASC, time ASC, id ASC' : 'date DESC, time DESC, id DESC';

    final maps = await db.query(
      'expenses',
      where: whereString,
      whereArgs: whereArgs.isNotEmpty ? whereArgs : null,
      orderBy: orderBy,
      limit: limit,
      offset: offset,
    );

    return maps.map((m) => Expense.fromMap(m)).toList();
  }

  Future<int> getExpenseCount({
    String? searchQuery,
    List<int>? categoryIds,
    DateTime? startDate,
    DateTime? endDate,
  }) async {
    final db = await database;

    final whereClauses = <String>[];
    final whereArgs = <dynamic>[];

    if (searchQuery != null && searchQuery.trim().isNotEmpty) {
      whereClauses.add('(note LIKE ? OR category_id IN (SELECT id FROM categories WHERE name LIKE ?))');
      final queryParam = '%${searchQuery.trim()}%';
      whereArgs.add(queryParam);
      whereArgs.add(queryParam);
    }

    if (categoryIds != null && categoryIds.isNotEmpty) {
      final placeholders = List.filled(categoryIds.length, '?').join(',');
      whereClauses.add('category_id IN ($placeholders)');
      whereArgs.addAll(categoryIds);
    }

    if (startDate != null) {
      final startIso = "${startDate.year.toString().padLeft(4, '0')}-${startDate.month.toString().padLeft(2, '0')}-${startDate.day.toString().padLeft(2, '0')}";
      whereClauses.add('date >= ?');
      whereArgs.add(startIso);
    }

    if (endDate != null) {
      final endIso = "${endDate.year.toString().padLeft(4, '0')}-${endDate.month.toString().padLeft(2, '0')}-${endDate.day.toString().padLeft(2, '0')}";
      whereClauses.add('date <= ?');
      whereArgs.add(endIso);
    }

    final whereString = whereClauses.isNotEmpty ? whereClauses.join(' AND ') : null;

    final result = await db.rawQuery(
      'SELECT COUNT(*) as count FROM expenses ${whereString != null ? "WHERE $whereString" : ""}',
      whereArgs.isNotEmpty ? whereArgs : null,
    );

    return Sqflite.firstIntValue(result) ?? 0;
  }

  // --- INCOMES CRUD ---

  Future<int> insertIncome(Income income) async {
    final db = await database;
    Income toInsert = income;
    if (toInsert.categoryId == null) {
      try {
        final incomeCats = await getCategories(type: 'income');
        if (incomeCats.isNotEmpty) {
          Category? matchedCat;
          if (toInsert.sourceOrNote != null && toInsert.sourceOrNote!.isNotEmpty) {
            final noteLower = toInsert.sourceOrNote!.toLowerCase();
            matchedCat = incomeCats.cast<Category?>().firstWhere(
              (c) => noteLower.contains(c!.name.toLowerCase()) || c.name.toLowerCase().contains(noteLower),
              orElse: () => null,
            );
          }
          matchedCat ??= incomeCats.cast<Category?>().firstWhere(
            (c) => c!.name.toLowerCase() == 'salary',
            orElse: () => incomeCats.first,
          );
          if (matchedCat != null) {
            toInsert = toInsert.copyWith(categoryId: matchedCat.id);
          }
        }
      } catch (_) {}
    }
    final id = await db.transaction((txn) async {
      final insertedId = await txn.insert('incomes', toInsert.toMap());
      await _enqueueSync(
        txn,
        entityType: 'income',
        entityKey: insertedId.toString(),
        operation: 'upsert',
        payload: {...toInsert.toMap(), 'id': insertedId},
      );
      return insertedId;
    });
    _notifySyncQueueChanged();
    return id;
  }

  Future<int> updateIncome(Income income) async {
    final db = await database;
    if (income.id == null) return 0;
    Income toUpdate = income;
    if (toUpdate.categoryId == null) {
      try {
        final incomeCats = await getCategories(type: 'income');
        if (incomeCats.isNotEmpty) {
          Category? matchedCat;
          if (toUpdate.sourceOrNote != null && toUpdate.sourceOrNote!.isNotEmpty) {
            final noteLower = toUpdate.sourceOrNote!.toLowerCase();
            matchedCat = incomeCats.cast<Category?>().firstWhere(
              (c) => noteLower.contains(c!.name.toLowerCase()) || c.name.toLowerCase().contains(noteLower),
              orElse: () => null,
            );
          }
          matchedCat ??= incomeCats.cast<Category?>().firstWhere(
            (c) => c!.name.toLowerCase() == 'salary',
            orElse: () => incomeCats.first,
          );
          if (matchedCat != null) {
            toUpdate = toUpdate.copyWith(categoryId: matchedCat.id);
          }
        }
      } catch (_) {}
    }
    final updateData = _sanitizeUpdateMap(toUpdate.toMap(), includeUpdatedAt: true);
    final count = await db.transaction((txn) async {
      final updatedCount = await txn.update(
        'incomes',
        updateData,
        where: 'id = ?',
        whereArgs: [toUpdate.id],
      );
      if (updatedCount > 0) {
        await _enqueueSync(
          txn,
          entityType: 'income',
          entityKey: toUpdate.id.toString(),
          operation: 'upsert',
          payload: toUpdate.toMap(),
        );
      }
      return updatedCount;
    });
    if (count > 0) _notifySyncQueueChanged();
    return count;
  }

  Future<int> deleteIncome(int id) async {
    final db = await database;
    final count = await db.transaction((txn) async {
      await _captureTombstoneSnapshot(txn, 'income', 'incomes', id);
      final deletedCount = await txn.delete(
        'incomes',
        where: 'id = ?',
        whereArgs: [id],
      );
      if (deletedCount > 0) {
        await _enqueueSync(
          txn,
          entityType: 'income',
          entityKey: id.toString(),
          operation: 'delete',
          payload: {'id': id},
        );
      }
      return deletedCount;
    });
    if (count > 0) _notifySyncQueueChanged();
    return count;
  }

  Future<List<Income>> getIncomes({int? accountId, int? limit}) async {
    final db = await database;
    final maps = await db.query(
      'incomes',
      where: accountId != null ? 'account_id = ?' : null,
      whereArgs: accountId != null ? [accountId] : null,
      orderBy: 'date DESC, time DESC, id DESC',
      limit: limit,
    );
    return maps.map((m) => Income.fromMap(m)).toList();
  }

  Future<List<Income>> getIncomesFiltered({
    int? accountId,
    DateTime? startDate,
    DateTime? endDate,
    String? searchQuery,
    int? limit,
    int? offset,
    bool oldestFirst = false,
  }) async {
    final db = await database;

    final whereClauses = <String>[];
    final whereArgs = <dynamic>[];

    if (accountId != null) {
      whereClauses.add('account_id = ?');
      whereArgs.add(accountId);
    }

    if (searchQuery != null && searchQuery.trim().isNotEmpty) {
      whereClauses.add('(source_or_note LIKE ?)');
      whereArgs.add('%${searchQuery.trim()}%');
    }

    if (startDate != null) {
      final startIso = "${startDate.year.toString().padLeft(4, '0')}-${startDate.month.toString().padLeft(2, '0')}-${startDate.day.toString().padLeft(2, '0')}";
      whereClauses.add('date >= ?');
      whereArgs.add(startIso);
    }

    if (endDate != null) {
      final endIso = "${endDate.year.toString().padLeft(4, '0')}-${endDate.month.toString().padLeft(2, '0')}-${endDate.day.toString().padLeft(2, '0')}";
      whereClauses.add('date <= ?');
      whereArgs.add(endIso);
    }

    final whereString = whereClauses.isNotEmpty ? whereClauses.join(' AND ') : null;
    final orderBy = oldestFirst ? 'date ASC, time ASC, id ASC' : 'date DESC, time DESC, id DESC';

    final maps = await db.query(
      'incomes',
      where: whereString,
      whereArgs: whereArgs.isNotEmpty ? whereArgs : null,
      orderBy: orderBy,
      limit: limit,
      offset: offset,
    );

    return maps.map((m) => Income.fromMap(m)).toList();
  }

  Future<int> getTotalIncomePaiseForMonth(int year, int month, {int? accountId}) async {
    final db = await database;
    final yearStr = year.toString().padLeft(4, '0');
    final monthStr = month.toString().padLeft(2, '0');
    final lastDay = DateTime(year, month + 1, 0).day.toString().padLeft(2, '0');
    final startIso = '$yearStr-$monthStr-01';
    final endIso = '$yearStr-$monthStr-$lastDay';

    final whereClauses = ['date >= ?', 'date <= ?'];
    final whereArgs = <dynamic>[startIso, endIso];

    if (accountId != null) {
      whereClauses.add('account_id = ?');
      whereArgs.add(accountId);
    }

    final res = await db.rawQuery('''
      SELECT SUM(amount) as total 
      FROM incomes 
      WHERE ${whereClauses.join(' AND ')}
    ''', whereArgs);

    return (res.first['total'] as int?) ?? 0;
  }

  Future<Map<int, int>> getAccountIncomeBreakdownForMonth(int year, int month) async {
    final db = await database;
    final yearStr = year.toString().padLeft(4, '0');
    final monthStr = month.toString().padLeft(2, '0');
    final lastDay = DateTime(year, month + 1, 0).day.toString().padLeft(2, '0');
    final startIso = '$yearStr-$monthStr-01';
    final endIso = '$yearStr-$monthStr-$lastDay';

    final res = await db.rawQuery('''
      SELECT account_id, SUM(amount) as total 
      FROM incomes 
      WHERE date >= ? AND date <= ?
      GROUP BY account_id
    ''', [startIso, endIso]);

    final Map<int, int> result = {};
    for (final row in res) {
      final accId = row['account_id'] as int;
      final tot = (row['total'] as int?) ?? 0;
      result[accId] = tot;
    }
    return result;
  }

  Future<Map<String, dynamic>> getMonthBudgetPerformance({
    required int year,
    required int month,
    int? overallBudgetPaise,
  }) async {
    final db = await database;
    final yearStr = year.toString().padLeft(4, '0');
    final monthStr = month.toString().padLeft(2, '0');
    final lastDay = DateTime(year, month + 1, 0).day.toString().padLeft(2, '0');
    final startIso = '$yearStr-$monthStr-01';
    final endIso = '$yearStr-$monthStr-$lastDay';

    // 1. Total spent in month & count of expenses
    final totalSpentRes = await db.rawQuery(
      'SELECT SUM(amount) as total, COUNT(*) as count FROM expenses WHERE date >= ? AND date <= ?',
      [startIso, endIso],
    );
    final totalSpentPaise = (totalSpentRes.first['total'] as int?) ?? 0;
    final expenseCount = (totalSpentRes.first['count'] as int?) ?? 0;
    final bool hasData = expenseCount > 0 && totalSpentPaise > 0;

    // 2. Categories with budget
    final catMaps = await db.query('categories', orderBy: 'sort_order ASC, id ASC');
    final categories = catMaps.map((m) => Category.fromMap(m)).toList();
    final spentMap = await getAllCategorySpentPaiseForMonth(year, month);

    final List<Map<String, dynamic>> categoryBreakdown = [];
    int budgetedCategoriesCount = 0;
    int categoriesWithinBudgetCount = 0;
    bool allCategoriesWithinBudget = true;

    for (final cat in categories) {
      final spent = spentMap[cat.id] ?? 0;
      final hasBudget = cat.isBudgetSet;
      final budget = cat.monthlyBudgetPaise;
      final isWithin = !hasBudget || (spent <= budget!);

      if (hasBudget) {
        budgetedCategoriesCount++;
        if (isWithin) {
          categoriesWithinBudgetCount++;
        } else {
          allCategoriesWithinBudget = false;
        }
      }

      categoryBreakdown.add({
        'category': cat,
        'spentPaise': spent,
        'budgetPaise': budget,
        'isBudgetSet': hasBudget,
        'isWithinBudget': isWithin,
        'savedPaise': (hasData && hasBudget && budget != null) ? (budget - spent) : null,
      });
    }

    final bool isOverallBudgetSet = overallBudgetPaise != null && overallBudgetPaise > 0;
    final bool isOverallWithinBudget = !isOverallBudgetSet || (totalSpentPaise <= overallBudgetPaise);
    final int overallSavedPaise = (hasData && isOverallBudgetSet) ? (overallBudgetPaise - totalSpentPaise) : 0;

    final bool hasAnyBudget = isOverallBudgetSet || budgetedCategoriesCount > 0;
    // Celebration qualification strictly requires proper data in the month (hasData = true)
    final bool isCelebrationQualified = hasData && hasAnyBudget && isOverallWithinBudget && allCategoriesWithinBudget;
    final int exceededCategoriesCount = budgetedCategoriesCount - categoriesWithinBudgetCount;

    return {
      'year': year,
      'month': month,
      'hasData': hasData,
      'expenseCount': expenseCount,
      'totalSpentPaise': totalSpentPaise,
      'overallBudgetPaise': overallBudgetPaise,
      'isOverallBudgetSet': isOverallBudgetSet,
      'isOverallWithinBudget': isOverallWithinBudget,
      'overallSavedPaise': overallSavedPaise,
      'budgetedCategoriesCount': budgetedCategoriesCount,
      'categoriesWithinBudgetCount': categoriesWithinBudgetCount,
      'exceededCategoriesCount': exceededCategoriesCount,
      'allCategoriesWithinBudget': allCategoriesWithinBudget,
      'isCelebrationQualified': isCelebrationQualified,
      'categoryBreakdown': categoryBreakdown,
    };
  }

  Future<List<Map<String, dynamic>>> getAllDistinctYearMonths() async {
    final db = await database;
    final Set<String> distinctKeys = {};
    final List<Map<String, dynamic>> result = [];

    const months = [
      'January', 'February', 'March', 'April', 'May', 'June',
      'July', 'August', 'September', 'October', 'November', 'December'
    ];

    final expRows = await db.query('expenses', columns: ['date'], where: 'date IS NOT NULL');
    final incRows = await db.query('incomes', columns: ['date'], where: 'date IS NOT NULL');

    final allRows = [...expRows, ...incRows];
    for (final row in allRows) {
      final dateStr = row['date'] as String?;
      if (dateStr != null && dateStr.isNotEmpty) {
        final parsed = DateTime.tryParse(dateStr);
        if (parsed != null) {
          final key = '${parsed.year.toString().padLeft(4, '0')}-${parsed.month.toString().padLeft(2, '0')}';
          if (!distinctKeys.contains(key)) {
            distinctKeys.add(key);
            result.add({
              'year': parsed.year,
              'month': parsed.month,
              'key': key,
              'label': '${months[parsed.month - 1]} ${parsed.year}',
            });
          }
        }
      }
    }

    result.sort((a, b) => (b['key'] as String).compareTo(a['key'] as String));
    return result;
  }

  Future<List<Map<String, dynamic>>> getAllMonthsBudgetPerformance({int? overallBudgetPaise}) async {
    final availableMonths = await getAllDistinctYearMonths();
    final List<Map<String, dynamic>> results = [];

    for (final m in availableMonths) {
      final year = m['year'] as int;
      final month = m['month'] as int;
      final perf = await getMonthBudgetPerformance(
        year: year,
        month: month,
        overallBudgetPaise: overallBudgetPaise,
      );
      if (perf['hasData'] == true && (perf['totalSpentPaise'] as int? ?? 0) > 0) {
        results.add(perf);
      }
    }
    return results;
  }

  Future<Map<String, dynamic>> getCelebrationSummaryStats({int? overallBudgetPaise}) async {
    final allHistory = await getAllMonthsBudgetPerformance(overallBudgetPaise: overallBudgetPaise);
    
    int totalSavedAllTimePaise = 0;
    int totalWinningMonths = 0;
    int currentStreak = 0;
    int bestStreak = 0;
    int runningStreak = 0;
    bool streakBroken = false;

    for (int i = 0; i < allHistory.length; i++) {
      final perf = allHistory[i];
      final isWon = perf['isCelebrationQualified'] == true;
      final saved = perf['overallSavedPaise'] as int? ?? 0;
      if (saved > 0) {
        totalSavedAllTimePaise += saved;
      }
      if (isWon) {
        totalWinningMonths++;
        if (!streakBroken) {
          currentStreak++;
        }
      } else {
        streakBroken = true;
      }
    }

    for (int i = allHistory.length - 1; i >= 0; i--) {
      final isWon = allHistory[i]['isCelebrationQualified'] == true;
      if (isWon) {
        runningStreak++;
        if (runningStreak > bestStreak) {
          bestStreak = runningStreak;
        }
      } else {
        runningStreak = 0;
      }
    }

    return {
      'totalSavedAllTimePaise': totalSavedAllTimePaise,
      'totalWinningMonths': totalWinningMonths,
      'totalReviewedMonths': allHistory.length,
      'currentStreak': currentStreak,
      'bestStreak': bestStreak,
      'allHistory': allHistory,
    };
  }

  // --- TRANSFERS CRUD ---

  Future<int> insertTransfer(Transfer transfer) async {
    final db = await database;
    final id = await db.transaction((txn) async {
      final insertedId = await txn.insert('transfers', transfer.toMap());
      await _enqueueSync(
        txn,
        entityType: 'transfer',
        entityKey: insertedId.toString(),
        operation: 'upsert',
        payload: {...transfer.toMap(), 'id': insertedId},
      );
      return insertedId;
    });
    _notifySyncQueueChanged();
    return id;
  }

  Future<int> updateTransfer(Transfer transfer) async {
    final db = await database;
    if (transfer.id == null) return 0;
    final updateData = _sanitizeUpdateMap(transfer.toMap(), includeUpdatedAt: true);
    final count = await db.transaction((txn) async {
      final updatedCount = await txn.update(
        'transfers',
        updateData,
        where: 'id = ?',
        whereArgs: [transfer.id],
      );
      if (updatedCount > 0) {
        await _enqueueSync(
          txn,
          entityType: 'transfer',
          entityKey: transfer.id.toString(),
          operation: 'upsert',
          payload: transfer.toMap(),
        );
      }
      return updatedCount;
    });
    if (count > 0) _notifySyncQueueChanged();
    return count;
  }

  Future<int> deleteTransfer(int id) async {
    final db = await database;
    final count = await db.transaction((txn) async {
      await _captureTombstoneSnapshot(txn, 'transfer', 'transfers', id);
      final deletedCount = await txn.delete(
        'transfers',
        where: 'id = ?',
        whereArgs: [id],
      );
      if (deletedCount > 0) {
        await _enqueueSync(
          txn,
          entityType: 'transfer',
          entityKey: id.toString(),
          operation: 'delete',
          payload: {'id': id},
        );
      }
      return deletedCount;
    });
    if (count > 0) _notifySyncQueueChanged();
    return count;
  }

  Future<List<Transfer>> getTransfers({int? accountId, int? limit}) async {
    final db = await database;
    final String? where = accountId != null ? 'from_account_id = ? OR to_account_id = ?' : null;
    final List<dynamic>? whereArgs = accountId != null ? [accountId, accountId] : null;

    final maps = await db.query(
      'transfers',
      where: where,
      whereArgs: whereArgs,
      orderBy: 'date DESC, time DESC, id DESC',
      limit: limit,
    );
    return maps.map((m) => Transfer.fromMap(m)).toList();
  }

  // --- CATEGORIES CRUD ---

  Future<List<Category>> getCategories({String? type}) async {
    final db = await database;
    final where = type != null ? 'type = ?' : null;
    final whereArgs = type != null ? [type] : null;
    final maps = await db.query(
      'categories',
      where: where,
      whereArgs: whereArgs,
      orderBy: 'sort_order ASC, id ASC',
    );
    return maps.map((m) => Category.fromMap(m)).toList();
  }

  Future<int> insertCategory(Category category) async {
    final db = await database;
    final maxRes = await db.rawQuery(
      'SELECT MAX(sort_order) as max_order FROM categories WHERE type = ?',
      [category.type],
    );
    int nextSortOrder = 0;
    if (maxRes.isNotEmpty && maxRes.first['max_order'] != null) {
      nextSortOrder = (maxRes.first['max_order'] as int) + 1;
    }
    final categoryToInsert = category.copyWith(sortOrder: nextSortOrder);
    final id = await db.transaction((txn) async {
      final insertedId = await txn.insert('categories', categoryToInsert.toMap());
      await _enqueueSync(
        txn,
        entityType: 'category',
        entityKey: insertedId.toString(),
        operation: 'upsert',
        payload: {...categoryToInsert.toMap(), 'id': insertedId},
      );
      return insertedId;
    });
    _notifySyncQueueChanged();
    return id;
  }

  Future<void> updateCategoryOrder(List<Category> categories) async {
    final db = await database;
    await db.transaction((txn) async {
      final orders = <Map<String, dynamic>>[];
      for (int i = 0; i < categories.length; i++) {
        final cat = categories[i];
        if (cat.id != null) {
          await txn.update(
            'categories',
            {'sort_order': i},
            where: 'id = ?',
            whereArgs: [cat.id],
          );
          orders.add({'id': cat.id, 'sort_order': i});
        }
      }
      if (orders.isNotEmpty) {
        final typeKey = categories.first.type;
        await _enqueueSync(
          txn,
          entityType: 'category',
          entityKey: 'order_$typeKey',
          operation: 'reorder',
          payload: {'orders': orders},
        );
      }
    });
    _notifySyncQueueChanged();
  }

  Future<void> updateCategoryBudget(int categoryId, int? monthlyBudgetPaise) async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.update(
        'categories',
        {'monthly_budget': monthlyBudgetPaise},
        where: 'id = ?',
        whereArgs: [categoryId],
      );
      await _enqueueSync(
        txn,
        entityType: 'category',
        entityKey: categoryId.toString(),
        operation: 'budget',
        payload: {'id': categoryId, 'monthly_budget': monthlyBudgetPaise},
      );
    });
    _notifySyncQueueChanged();
  }

  Future<int> getCategorySpentPaiseForMonth(int categoryId, int year, int month) async {
    final db = await database;
    final yearStr = year.toString().padLeft(4, '0');
    final monthStr = month.toString().padLeft(2, '0');
    final lastDay = DateTime(year, month + 1, 0).day.toString().padLeft(2, '0');
    final startIso = '$yearStr-$monthStr-01';
    final endIso = '$yearStr-$monthStr-$lastDay';

    final res = await db.rawQuery('''
      SELECT SUM(amount) as total 
      FROM expenses 
      WHERE category_id = ? AND date >= ? AND date <= ?
    ''', [categoryId, startIso, endIso]);

    return (res.first['total'] as int?) ?? 0;
  }

  Future<Map<int, int>> getAllCategorySpentPaiseForMonth(int year, int month) async {
    final db = await database;
    final yearStr = year.toString().padLeft(4, '0');
    final monthStr = month.toString().padLeft(2, '0');
    final lastDay = DateTime(year, month + 1, 0).day.toString().padLeft(2, '0');
    final startIso = '$yearStr-$monthStr-01';
    final endIso = '$yearStr-$monthStr-$lastDay';

    final res = await db.rawQuery('''
      SELECT category_id, SUM(amount) as total 
      FROM expenses 
      WHERE date >= ? AND date <= ?
      GROUP BY category_id
    ''', [startIso, endIso]);

    final Map<int, int> result = {};
    for (final row in res) {
      final catId = row['category_id'] as int;
      final tot = (row['total'] as int?) ?? 0;
      result[catId] = tot;
    }
    return result;
  }

  Future<int> updateCategory(Category category) async {
    final db = await database;
    if (category.id == null) return 0;
    final updateData = _sanitizeUpdateMap(category.toMap(), includeUpdatedAt: true);
    final count = await db.transaction((txn) async {
      final updatedCount = await txn.update(
        'categories',
        updateData,
        where: 'id = ?',
        whereArgs: [category.id],
      );
      if (updatedCount > 0) {
        await _enqueueSync(
          txn,
          entityType: 'category',
          entityKey: category.id.toString(),
          operation: 'upsert',
          payload: category.toMap(),
        );
      }
      return updatedCount;
    });
    if (count > 0) _notifySyncQueueChanged();
    return count;
  }

  Future<void> deleteCategory(int categoryId, {int? fallbackCategoryId}) async {
    final db = await database;
    await db.transaction((txn) async {
      // Find category to know its type
      final catRes = await txn.query('categories', where: 'id = ?', whereArgs: [categoryId]);
      final catType = catRes.isNotEmpty ? ((catRes.first['type'] as String?) ?? 'expense') : 'expense';

      // Find fallback category of the SAME type
      int targetFallbackId;
      if (fallbackCategoryId != null && fallbackCategoryId != categoryId) {
        targetFallbackId = fallbackCategoryId;
      } else {
        final otherRes = await txn.query(
          'categories',
          where: 'type = ? AND id != ?',
          whereArgs: [catType, categoryId],
          orderBy: 'id ASC',
          limit: 1,
        );
        if (otherRes.isNotEmpty) {
          targetFallbackId = otherRes.first['id'] as int;
        } else {
          throw Exception('Cannot delete the last remaining $catType category');
        }
      }

      // Reassign records using deleted category to fallback
      if (catType == 'expense') {
        await txn.update(
          'expenses',
          {'category_id': targetFallbackId},
          where: 'category_id = ?',
          whereArgs: [categoryId],
        );
      } else {
        await txn.update(
          'incomes',
          {'category_id': targetFallbackId},
          where: 'category_id = ?',
          whereArgs: [categoryId],
        );
      }

      // Delete the category (after capturing recoverable tombstone snapshot)
      await _captureTombstoneSnapshot(txn, 'category', 'categories', categoryId);
      await txn.delete(
        'categories',
        where: 'id = ?',
        whereArgs: [categoryId],
      );
      await _enqueueSync(
        txn,
        entityType: 'category',
        entityKey: categoryId.toString(),
        operation: 'delete',
        payload: {
          'id': categoryId,
          'fallback_category_id': targetFallbackId,
          'category_type': catType,
        },
      );
    });
    _notifySyncQueueChanged();
  }

  Future<void> syncDefaultCategories() async {
    final db = await database;

    // Purge unwanted old categories ('Bills', 'Food', 'Transport')
    final unwanted = ['bills', 'food', 'transport'];
    for (final name in unwanted) {
      final res = await db.query('categories', where: 'LOWER(name) = ?', whereArgs: [name]);
      if (res.isNotEmpty) {
        final catId = res.first['id'] as int;
        final expCount = Sqflite.firstIntValue(
          await db.rawQuery('SELECT COUNT(*) FROM expenses WHERE category_id = ?', [catId]),
        ) ?? 0;

        if (expCount == 0) {
          await db.delete('categories', where: 'id = ?', whereArgs: [catId]);
        } else {
          final fallbackCat = await db.query('categories', where: 'LOWER(name) = ?', whereArgs: ['misc']);
          if (fallbackCat.isNotEmpty) {
            final fallbackId = fallbackCat.first['id'] as int;
            await db.update('expenses', {'category_id': fallbackId}, where: 'category_id = ?', whereArgs: [catId]);
            await db.delete('categories', where: 'id = ?', whereArgs: [catId]);
          }
        }
      }
    }

    // Ensure default income categories exist
    for (final defInc in Category.defaultIncomeCategories) {
      final res = await db.query(
        'categories',
        where: "type = 'income' AND LOWER(name) = ?",
        whereArgs: [defInc.name.toLowerCase()],
      );
      if (res.isEmpty) {
        await db.insert('categories', defInc.toMap());
      }
    }

    // Migrate any uncategorized incomes to Salary category
    await _ensureSalaryCategoryAssigned(db);

    // Purge unwanted old default accounts ('Savings')
    final savingsRes = await db.query('accounts', where: 'LOWER(name) = ?', whereArgs: ['savings']);
    if (savingsRes.isNotEmpty) {
      final accId = savingsRes.first['id'] as int;
      final expCount = Sqflite.firstIntValue(await db.rawQuery('SELECT COUNT(*) FROM expenses WHERE account_id = ?', [accId])) ?? 0;
      final incCount = Sqflite.firstIntValue(await db.rawQuery('SELECT COUNT(*) FROM incomes WHERE account_id = ?', [accId])) ?? 0;
      final trCount = Sqflite.firstIntValue(await db.rawQuery('SELECT COUNT(*) FROM transfers WHERE from_account_id = ? OR to_account_id = ?', [accId, accId])) ?? 0;

      if (expCount == 0 && incCount == 0 && trCount == 0) {
        await db.delete('accounts', where: 'id = ?', whereArgs: [accId]);
      }
    }
  }

  /// Legacy one-off repair for very old corrupted imports. Destructive and not
  /// sync-aware, so it is deliberately not called from the regular import flow.
  Future<void> cleanupCorruptedImportData() async {
    final db = await database;
    await syncDefaultCategories();
    // Remove expenses/incomes with absurd corrupted amounts (> ₹1,000,000) or corrupt imports
    await db.delete('expenses', where: 'amount > ? OR note = ?', whereArgs: [100000000, 'Imported CSV']);
    await db.delete('incomes', where: 'amount > ?', whereArgs: [100000000]);
    // Reset standard 40k seed opening balance on Salary Account to 0
    await db.update('accounts', {'opening_balance': 0}, where: 'name = ? AND opening_balance = ?', whereArgs: ['Salary Account', 4000000]);
  }

  // --- FAST SQL AGGREGATIONS FOR REPORTS & DASHBOARD ---

  Future<int> getTotalPaiseForDateRange(String startIso, String endIso) async {
    final db = await database;
    final res = await db.rawQuery(
      'SELECT SUM(amount) as total FROM expenses WHERE date >= ? AND date <= ?',
      [startIso, endIso],
    );
    return (res.first['total'] as int?) ?? 0;
  }

  Future<Map<String, Map<String, int>>> getMonthlyDailyTotals(int year, int month) async {
    final db = await database;
    final yearStr = year.toString().padLeft(4, '0');
    final monthStr = month.toString().padLeft(2, '0');
    final prefix = '$yearStr-$monthStr%';

    final expRes = await db.rawQuery('''
      SELECT date, SUM(amount) as total FROM expenses WHERE date LIKE ? GROUP BY date
    ''', [prefix]);

    final incRes = await db.rawQuery('''
      SELECT date, SUM(amount) as total FROM incomes WHERE date LIKE ? GROUP BY date
    ''', [prefix]);

    final Map<String, Map<String, int>> result = {};
    for (final row in expRes) {
      final d = row['date'] as String;
      final tot = (row['total'] as int?) ?? 0;
      result.putIfAbsent(d, () => {'expense': 0, 'income': 0})['expense'] = tot;
    }
    for (final row in incRes) {
      final d = row['date'] as String;
      final tot = (row['total'] as int?) ?? 0;
      result.putIfAbsent(d, () => {'expense': 0, 'income': 0})['income'] = tot;
    }

    return result;
  }

  Future<Map<int, int>> getCategoryTotalsForDateRange(String startIso, String endIso) async {
    final db = await database;
    final res = await db.rawQuery('''
      SELECT category_id, SUM(amount) as total 
      FROM expenses 
      WHERE date >= ? AND date <= ?
      GROUP BY category_id
    ''', [startIso, endIso]);

    final Map<int, int> map = {};
    for (final row in res) {
      final catId = row['category_id'] as int;
      final total = (row['total'] as int?) ?? 0;
      map[catId] = total;
    }
    return map;
  }

  Future<List<Map<String, dynamic>>> getDailySpendTotals(String startIso, String endIso) async {
    final db = await database;
    return await db.rawQuery('''
      SELECT date, SUM(amount) as total 
      FROM expenses 
      WHERE date >= ? AND date <= ?
      GROUP BY date
      ORDER BY date ASC
    ''', [startIso, endIso]);
  }

  Future<Map<String, dynamic>?> getHighestSingleExpense(String startIso, String endIso) async {
    final db = await database;
    final res = await db.rawQuery('''
      SELECT amount, note, date 
      FROM expenses 
      WHERE date >= ? AND date <= ?
      ORDER BY amount DESC 
      LIMIT 1
    ''', [startIso, endIso]);

    if (res.isEmpty) return null;
    return res.first;
  }

  Future<int> getTotalIncomePaiseForDateRange(String startIso, String endIso) async {
    final db = await database;
    final result = await db.rawQuery(
      'SELECT SUM(amount) as total FROM incomes WHERE date >= ? AND date <= ?',
      [startIso, endIso],
    );
    final val = result.first['total'];
    return (val as int?) ?? 0;
  }

  Future<Map<int, int>> getIncomeCategoryTotalsForDateRange(String startIso, String endIso) async {
    final db = await database;
    final res = await db.rawQuery('''
      SELECT 
        COALESCE(
          category_id, 
          (SELECT id FROM categories WHERE type = 'income' AND LOWER(name) = 'salary' LIMIT 1),
          0
        ) as cat_id, 
        SUM(amount) as total 
      FROM incomes 
      WHERE date >= ? AND date <= ?
      GROUP BY cat_id
    ''', [startIso, endIso]);

    final Map<int, int> map = {};
    for (final row in res) {
      final catId = row['cat_id'] as int;
      final total = (row['total'] as int?) ?? 0;
      map[catId] = total;
    }
    return map;
  }

  Future<List<Income>> getIncomesByCategory({
    int? categoryId,
    required DateTime startDate,
    required DateTime endDate,
  }) async {
    final db = await database;
    final startIso = "${startDate.year.toString().padLeft(4, '0')}-${startDate.month.toString().padLeft(2, '0')}-${startDate.day.toString().padLeft(2, '0')}";
    final endIso = "${endDate.year.toString().padLeft(4, '0')}-${endDate.month.toString().padLeft(2, '0')}-${endDate.day.toString().padLeft(2, '0')}";

    final salaryCat = await db.query(
      'categories',
      where: "type = 'income' AND LOWER(name) = 'salary'",
      limit: 1,
    );
    final isSalaryCat = salaryCat.isNotEmpty && salaryCat.first['id'] == categoryId;

    final String where;
    final List<dynamic> whereArgs;
    if (categoryId != null && categoryId > 0) {
      if (isSalaryCat) {
        where = '(category_id = ? OR category_id IS NULL OR category_id = 0) AND date >= ? AND date <= ?';
        whereArgs = [categoryId, startIso, endIso];
      } else {
        where = 'category_id = ? AND date >= ? AND date <= ?';
        whereArgs = [categoryId, startIso, endIso];
      }
    } else {
      where = '(category_id IS NULL OR category_id = 0) AND date >= ? AND date <= ?';
      whereArgs = [startIso, endIso];
    }

    final maps = await db.query(
      'incomes',
      where: where,
      whereArgs: whereArgs,
      orderBy: 'date DESC, time DESC, id DESC',
    );
    return maps.map((m) => Income.fromMap(m)).toList();
  }

  Future<List<Transfer>> getTransfersForDateRange(String startIso, String endIso) async {
    final db = await database;
    final maps = await db.query(
      'transfers',
      where: 'date >= ? AND date <= ?',
      whereArgs: [startIso, endIso],
      orderBy: 'date DESC, time DESC, id DESC',
    );
    return maps.map((m) => Transfer.fromMap(m)).toList();
  }

  Future<List<int>> getAvailableYears() async {
    final db = await database;
    final expYears = await db.rawQuery(
      "SELECT DISTINCT CAST(substr(date, 1, 4) AS INTEGER) as yr FROM expenses WHERE date IS NOT NULL AND length(date) >= 4"
    );
    final incYears = await db.rawQuery(
      "SELECT DISTINCT CAST(substr(date, 1, 4) AS INTEGER) as yr FROM incomes WHERE date IS NOT NULL AND length(date) >= 4"
    );

    final Set<int> yearsSet = {};
    for (final row in expYears) {
      final y = row['yr'] as int?;
      if (y != null && y > 2000) yearsSet.add(y);
    }
    for (final row in incYears) {
      final y = row['yr'] as int?;
      if (y != null && y > 2000) yearsSet.add(y);
    }

    yearsSet.add(DateTime.now().year);
    final list = yearsSet.toList()..sort((a, b) => b.compareTo(a));
    return list;
  }

  // --- SETTINGS CRUD ---

  Future<AppSettings> getSettings() async {
    final db = await database;
    final maps = await db.query('settings');
    final Map<String, String> settingsMap = {};
    final store = SecureCredentialStore.instance;
    for (final m in maps) {
      final k = m['key'] as String;
      final v = m['value'] as String;
      if (SecureCredentialStore.sensitiveKeys.contains(k) ||
          SecureCredentialStore.transientSecretKeys.contains(k)) {
        // Migrate any legacy plaintext credential out of SQLite into encrypted store.
        if (SecureCredentialStore.sensitiveKeys.contains(k) && v.isNotEmpty) {
          final existing = await store.readSecret(k);
          if (existing == null || existing.isEmpty) {
            await store.writeSecret(k, v);
          }
        }
        await db.delete('settings', where: 'key = ?', whereArgs: [k]);
        continue;
      }
      settingsMap[k] = v;
    }
    final secToken = await store.readSecret('auth_token');
    if (secToken != null && secToken.isNotEmpty) {
      settingsMap['auth_token'] = secToken;
    }
    return AppSettings.fromMap(settingsMap);
  }

  Future<void> updateSetting(String key, String value) async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.insert(
        'settings',
        {'key': key, 'value': value},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      if (!_localOnlySettingKeys.contains(key)) {
        await _enqueueSync(
          txn,
          entityType: 'setting',
          entityKey: key,
          operation: 'upsert',
          payload: {'key': key, 'value': value},
        );
      }
    });
    if (!_localOnlySettingKeys.contains(key)) {
      _notifySyncQueueChanged();
    }
  }

  Future<String?> getSettingValue(String key) async {
    final db = await database;
    if (SecureCredentialStore.sensitiveKeys.contains(key) ||
        SecureCredentialStore.transientSecretKeys.contains(key)) {
      final secret = await SecureCredentialStore.instance.readSecret(key);
      if (secret != null && secret.isNotEmpty) return secret;
      final rows = await db.query('settings', columns: ['value'], where: 'key = ?', whereArgs: [key], limit: 1);
      if (rows.isNotEmpty) {
        final legacyVal = rows.first['value'] as String?;
        await db.delete('settings', where: 'key = ?', whereArgs: [key]);
        if (legacyVal != null && legacyVal.isNotEmpty) {
          await SecureCredentialStore.instance.writeSecret(key, legacyVal);
          return legacyVal;
        }
      }
      return secret;
    }
    final rows = await db.query('settings', columns: ['value'], where: 'key = ?', whereArgs: [key], limit: 1);
    if (rows.isEmpty) return null;
    return rows.first['value'] as String?;
  }

  Future<void> setLocalMetaSetting(String key, String value) async {
    final db = await database;
    if (SecureCredentialStore.sensitiveKeys.contains(key) ||
        SecureCredentialStore.transientSecretKeys.contains(key)) {
      await SecureCredentialStore.instance.writeSecret(key, value);
      await db.delete('settings', where: 'key = ?', whereArgs: [key]);
      return;
    }
    await db.insert(
      'settings',
      {'key': key, 'value': value},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<Map<String, int>> getExistingLocalDataStats() async {
    final db = await database;
    final expCount = Sqflite.firstIntValue(await db.rawQuery('SELECT COUNT(*) FROM expenses')) ?? 0;
    final incCount = Sqflite.firstIntValue(await db.rawQuery('SELECT COUNT(*) FROM incomes')) ?? 0;
    final trCount = Sqflite.firstIntValue(await db.rawQuery('SELECT COUNT(*) FROM transfers')) ?? 0;
    final accCount = Sqflite.firstIntValue(await db.rawQuery('SELECT COUNT(*) FROM accounts')) ?? 0;
    final nonZeroBalCount = Sqflite.firstIntValue(
          await db.rawQuery('SELECT COUNT(*) FROM accounts WHERE opening_balance != 0'),
        ) ??
        0;
    final customCatCount = Sqflite.firstIntValue(
          await db.rawQuery('SELECT COUNT(*) FROM categories WHERE is_default = 0 OR monthly_budget IS NOT NULL'),
        ) ??
        0;
    return {
      'expenses': expCount,
      'incomes': incCount,
      'transfers': trCount,
      'accounts': accCount,
      'nonZeroOpeningBalances': nonZeroBalCount,
      'customCategories': customCatCount,
    };
  }

  Future<bool> hasExistingLocalUserData() async {
    final stats = await getExistingLocalDataStats();
    return (stats['expenses'] ?? 0) > 0 ||
        (stats['incomes'] ?? 0) > 0 ||
        (stats['transfers'] ?? 0) > 0 ||
        (stats['nonZeroOpeningBalances'] ?? 0) > 0 ||
        (stats['customCategories'] ?? 0) > 0 ||
        (stats['accounts'] ?? 0) > 4;
  }

  Future<void> prepareUserMigrationSync() async {
    await setLocalMetaSetting('cloud_initial_sync_done', 'false');
    _notifySyncQueueChanged();
  }

  // --- OFFLINE-FIRST SYNC QUEUE OPERATIONS ---

  /// Items that keep failing are retried after everything else and given up on
  /// after [maxSyncAttempts], so one bad record can't block the whole queue.
  static const int maxSyncAttempts = 25;

  Future<List<Map<String, dynamic>>> getPendingSyncItems({int limit = 20}) async {
    final db = await database;
    return await db.query(
      'sync_queue',
      where: 'attempts < ?',
      whereArgs: [maxSyncAttempts],
      orderBy: 'attempts ASC, created_at ASC, id ASC',
      limit: limit,
    );
  }

  /// Records with changes not yet acknowledged by the server (sync v2).
  Future<int> getPendingSyncCount() async {
    final db = await database;
    final res = await db.rawQuery(
      "SELECT COUNT(DISTINCT entity || ':' || uid) AS cnt FROM sync_changes WHERE status IN ('pending', 'processing', 'retry', 'failed')",
    );
    return Sqflite.firstIntValue(res) ?? 0;
  }

  /// Every change the server has not stored, including rejected ones.
  Future<int> getOpenChangeCount() async {
    final db = await database;
    return Sqflite.firstIntValue(await db.rawQuery('SELECT COUNT(*) FROM sync_changes')) ?? 0;
  }

  Future<int> getFailedSyncCount() async {
    final db = await database;
    final res = await db.rawQuery(
      "SELECT COUNT(DISTINCT entity || ':' || uid) AS cnt FROM sync_changes WHERE status IN ('failed', 'dead_letter')",
    );
    return Sqflite.firstIntValue(res) ?? 0;
  }

  Future<int> getDeadLetterCount() async {
    final db = await database;
    final res = await db.rawQuery(
      "SELECT COUNT(*) FROM sync_changes WHERE status = 'dead_letter'",
    );
    return Sqflite.firstIntValue(res) ?? 0;
  }

  Future<int> getOpenConflictCount() async {
    final db = await database;
    final res = await db.rawQuery(
      "SELECT COUNT(*) FROM sync_conflicts WHERE status = 'open' AND reviewed = 0",
    );
    return Sqflite.firstIntValue(res) ?? 0;
  }

  Future<int> getQuarantinedCount() async {
    final db = await database;
    final res = await db.rawQuery(
      "SELECT COUNT(*) FROM quarantined_records WHERE status = 'quarantined'",
    );
    return Sqflite.firstIntValue(res) ?? 0;
  }

  /// SQL condition matching the built-in accounts and categories the user never used or
  /// changed. Every install creates them, and they are uploaded only once something
  /// needs them, so they are not "missing" from the cloud. Empty for other entities.
  static String untouchedDefaultCondition(String entity) {
    final lastBuiltInId = switch (entity) { 'account' => 4, 'category' => 13, _ => 0 };
    if (lastBuiltInId == 0) return '0';
    return "(id <= $lastBuiltInId AND COALESCE(server_version, 0) = 0 AND NOT EXISTS "
        "(SELECT 1 FROM sync_changes c WHERE c.entity = '$entity' AND c.uid = ${entity == 'account' ? 'accounts' : 'categories'}.uid))";
  }

  Future<Map<String, int>> getLocalRecordCounts() async {
    final db = await database;
    final counts = <String, int>{};
    var total = 0;
    for (final t in kSyncedTables) {
      final cnt = Sqflite.firstIntValue(
            await db.rawQuery(
              'SELECT COUNT(*) FROM ${t.table} WHERE COALESCE(is_deleted, 0) = 0 AND NOT ${untouchedDefaultCondition(t.entity)}',
            ),
          ) ??
          0;
      counts[t.entity] = cnt;
      total += cnt;
    }
    counts['total'] = total;
    return counts;
  }

  Future<void> _captureTombstoneSnapshot(
    DatabaseExecutor txn,
    String entity,
    String table,
    int id,
  ) async {
    final rows = await txn.query(table, where: 'id = ?', whereArgs: [id], limit: 1);
    if (rows.isEmpty) return;
    final row = rows.first;
    final uid = row['uid'] as String?;
    if (uid == null || uid.isEmpty) return;
    await txn.insert(
      'local_tombstones',
      {
        'entity': entity,
        'uid': uid,
        'local_id': id,
        'version': (row['server_version'] as int?) ?? 0,
        'checksum': row['checksum'],
        'snapshot_json': jsonEncode(row),
        'deleted_at': DateTime.now().millisecondsSinceEpoch,
        'synced': 0,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  /// Deletes processed queue rows. When [sentVersions] (queue id -> updated_at at the
  /// time the row was read) is given, a row edited while its batch was in flight is
  /// kept, so the newer change is pushed on the next pass instead of being lost.
  Future<void> markSyncItemsProcessed(
    List<int> queueIds, {
    Map<int, int>? sentVersions,
  }) async {
    if (queueIds.isEmpty) return;
    final db = await database;
    if (sentVersions == null) {
      final placeholders = List.filled(queueIds.length, '?').join(',');
      await db.delete('sync_queue', where: 'id IN ($placeholders)', whereArgs: queueIds);
      return;
    }
    final batch = db.batch();
    for (final id in queueIds) {
      final version = sentVersions[id];
      if (version == null) continue;
      batch.delete('sync_queue', where: 'id = ? AND updated_at = ?', whereArgs: [id, version]);
    }
    await batch.commit(noResult: true);
  }

  Future<void> markSyncItemFailed(int queueId, String error) async {
    final db = await database;
    await db.rawUpdate(
      'UPDATE sync_queue SET status = ?, attempts = attempts + 1, last_error = ?, updated_at = ? WHERE id = ?',
      ['failed', error, DateTime.now().millisecondsSinceEpoch, queueId],
    );
  }

  Future<Map<String, dynamic>> buildSyncSnapshot() async {
    final db = await database;
    final [categories, accounts, expenses, incomes, transfers, rawSettings] = await Future.wait([
      db.query('categories'),
      db.query('accounts'),
      db.query('expenses'),
      db.query('incomes'),
      db.query('transfers'),
      db.query('settings'),
    ]);

    final filteredSettings = rawSettings
        .where((row) => !_localOnlySettingKeys.contains(row['key']))
        .toList();

    return {
      'categories': categories,
      'accounts': accounts,
      'expenses': expenses,
      'incomes': incomes,
      'transfers': transfers,
      'settings': filteredSettings,
    };
  }

  // --- BACKUP & RESTORE ---

  Future<Map<String, dynamic>> exportDataJson() async {
    final db = await database;
    final categories = await db.query('categories');
    final accounts = await db.query('accounts');
    final expenses = await db.query('expenses');
    final incomes = await db.query('incomes');
    final transfers = await db.query('transfers');
    // Session tokens, password hashes and device-only settings never go into a backup file.
    final settings = (await db.query('settings'))
        .where((row) => !_localOnlySettingKeys.contains(row['key']))
        .toList();

    return {
      'version': 2,
      'exported_at': DateTime.now().toIso8601String(),
      'categories': categories,
      'accounts': accounts,
      'expenses': expenses,
      'incomes': incomes,
      'transfers': transfers,
      'settings': settings,
    };
  }

  Future<void> importDataJson(Map<String, dynamic> data) async {
    if (!data.containsKey('categories') || !data.containsKey('expenses')) {
      throw FormatException('Invalid backup file format');
    }

    final db = await database;
    await db.transaction((txn) async {
      await txn.execute('UPDATE sync_runtime SET applying_remote = 1 WHERE id = 1');
      try {
        // Clear existing data tables without triggering stray delete events
        await txn.delete('expenses');
        await txn.delete('incomes');
        await txn.delete('transfers');
        await txn.delete('categories');
        await txn.delete('accounts');
        await txn.delete('sync_queue');
        await txn.delete('sync_changes');
        await txn.delete('sync_conflicts');
        await txn.delete('local_tombstones');

        final nowMs = DateTime.now().millisecondsSinceEpoch;
        // Insert accounts
        if (data.containsKey('accounts')) {
          final accountsList = List<Map<String, dynamic>>.from(data['accounts']);
          for (final rawAcc in accountsList) {
            final acc = Map<String, dynamic>.from(rawAcc);
            if (!isUuid(acc['uid'] as String?)) {
              acc['uid'] = uuidV7((acc['created_at'] as int?) ?? nowMs);
            }
            acc['server_version'] = 0;
            acc['last_synced_checksum'] = null;
            acc['is_deleted'] = acc['is_deleted'] ?? 0;
            await txn.insert('accounts', acc, conflictAlgorithm: ConflictAlgorithm.replace);
          }
        } else {
          for (final acc in Account.defaultAccounts) {
            final map = Map<String, dynamic>.from(acc.toMap());
            map['uid'] = uuidV7(nowMs);
            map['server_version'] = 0;
            await txn.insert('accounts', map, conflictAlgorithm: ConflictAlgorithm.replace);
          }
        }

        // Insert categories
        final categoriesList = List<Map<String, dynamic>>.from(data['categories']);
        for (final rawCat in categoriesList) {
          final cat = Map<String, dynamic>.from(rawCat);
          if (!isUuid(cat['uid'] as String?)) {
            cat['uid'] = uuidV7((cat['created_at'] as int?) ?? nowMs);
          }
          cat['updated_at'] ??= cat['created_at'] ?? nowMs;
          cat['server_version'] = 0;
          cat['last_synced_checksum'] = null;
          cat['is_deleted'] = cat['is_deleted'] ?? 0;
          await txn.insert('categories', cat, conflictAlgorithm: ConflictAlgorithm.replace);
        }

        // Insert expenses
        final expensesList = List<Map<String, dynamic>>.from(data['expenses']);
        for (final rawExp in expensesList) {
          final exp = Map<String, dynamic>.from(rawExp);
          if (!isUuid(exp['uid'] as String?)) {
            exp['uid'] = uuidV7((exp['created_at'] as int?) ?? nowMs);
          }
          exp['server_version'] = 0;
          exp['last_synced_checksum'] = null;
          exp['is_deleted'] = exp['is_deleted'] ?? 0;
          await txn.insert('expenses', exp, conflictAlgorithm: ConflictAlgorithm.replace);
        }

        // Insert incomes
        if (data.containsKey('incomes')) {
          final incomesList = List<Map<String, dynamic>>.from(data['incomes']);
          for (final rawInc in incomesList) {
            final inc = Map<String, dynamic>.from(rawInc);
            if (!isUuid(inc['uid'] as String?)) {
              inc['uid'] = uuidV7((inc['created_at'] as int?) ?? nowMs);
            }
            inc['server_version'] = 0;
            inc['last_synced_checksum'] = null;
            inc['is_deleted'] = inc['is_deleted'] ?? 0;
            await txn.insert('incomes', inc, conflictAlgorithm: ConflictAlgorithm.replace);
          }
        }

        // Insert transfers
        if (data.containsKey('transfers')) {
          final transfersList = List<Map<String, dynamic>>.from(data['transfers']);
          for (final rawTr in transfersList) {
            final tr = Map<String, dynamic>.from(rawTr);
            if (!isUuid(tr['uid'] as String?)) {
              tr['uid'] = uuidV7((tr['created_at'] as int?) ?? nowMs);
            }
            tr['server_version'] = 0;
            tr['last_synced_checksum'] = null;
            tr['is_deleted'] = tr['is_deleted'] ?? 0;
            await txn.insert('transfers', tr, conflictAlgorithm: ConflictAlgorithm.replace);
          }
        }

        // Insert synced settings ONLY (preserve local-only auth/device keys)
        if (data.containsKey('settings')) {
          final settingsList = List<Map<String, dynamic>>.from(data['settings']);
          for (final st in settingsList) {
            final key = st['key'] as String?;
            if (key != null && !_localOnlySettingKeys.contains(key)) {
              await txn.insert('settings', st, conflictAlgorithm: ConflictAlgorithm.replace);
            }
          }
        }

        await txn.insert(
          'settings',
          {'key': 'cloud_initial_sync_done', 'value': 'false'},
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        await txn.delete('settings', where: "key IN ('sync_v2_cursor', 'sync_v2_bootstrapped')");
      } finally {
        await txn.execute('UPDATE sync_runtime SET applying_remote = 0 WHERE id = 1');
      }
    });

    await HistoricalMigrationService.scanAndPrepareMigration(
      db,
      queueUnsyncedDefaults: true,
    );
    _notifySyncQueueChanged();
  }

  Future<Map<int, List<int>>> getAvailableExportYearsAndMonths() async {
    final db = await database;
    final Map<int, Set<int>> resultMap = {};

    final rows = await db.query(
      'expenses',
      columns: ['date'],
      where: 'date IS NOT NULL',
      orderBy: 'date DESC',
    );

    for (final row in rows) {
      final dateStr = row['date'] as String?;
      if (dateStr != null && dateStr.isNotEmpty) {
        final parsed = DateTime.tryParse(dateStr);
        if (parsed != null) {
          resultMap.putIfAbsent(parsed.year, () => <int>{}).add(parsed.month);
        }
      }
    }

    final Map<int, List<int>> sortedResult = {};
    final years = resultMap.keys.toList()..sort((a, b) => b.compareTo(a));
    for (final y in years) {
      final mList = resultMap[y]!.toList()..sort((a, b) => b.compareTo(a));
      sortedResult[y] = mList;
    }
    return sortedResult;
  }

  Future<List<Map<String, dynamic>>> getAvailableExportMonths() async {
    final db = await database;
    final List<Map<String, dynamic>> result = [];
    final set = <String>{};

    final rows = await db.query(
      'expenses',
      columns: ['date'],
      where: 'date IS NOT NULL',
      orderBy: 'date DESC',
    );

    const months = [
      'January', 'February', 'March', 'April', 'May', 'June',
      'July', 'August', 'September', 'October', 'November', 'December'
    ];

    for (final row in rows) {
      final dateStr = row['date'] as String?;
      if (dateStr != null && dateStr.isNotEmpty) {
        final parsed = DateTime.tryParse(dateStr);
        if (parsed != null) {
          final key = '${parsed.year}-${parsed.month}';
          if (!set.contains(key)) {
            set.add(key);
            result.add({
              'year': parsed.year,
              'month': parsed.month,
              'label': '${months[parsed.month - 1]} ${parsed.year}',
            });
          }
        }
      }
    }
    return result;
  }

  /// Deletes all financial data and re-seeds defaults.
  ///
  /// With [keepSession] (the in-app "Clear All Data" action) the user stays signed in,
  /// device-local settings such as the backend URL are kept, and the user's cloud
  /// workspace is cleared and re-seeded through the sync queue. Without it (a full
  /// reset) the session and data owner are forgotten too, and nothing is queued, so
  /// no later sign-in can receive a stray `clear_all`.
  ///
  /// [check] runs first in the same transaction; if it throws, nothing is removed.
  Future<void> clearAllData({bool keepSession = false, Future<void> Function(DatabaseExecutor txn)? check}) async {
    final db = await database;
    await db.transaction((txn) async {
      await check?.call(txn);
      // Without keepSession this is an account switch / full reset: the data
      // belongs to the previous account, so the wipe must NOT reach any server.
      // With keepSession ("Clear All Data"), the deletions sync like any other
      // change (the server keeps recoverable tombstones of what was removed).
      if (!keepSession) {
        await txn.execute('UPDATE sync_runtime SET applying_remote = 1 WHERE id = 1');
      }
      try {
        final keysToKeep = keepSession
            ? _localOnlySettingKeys.toList()
            : const ['backend_api_url', 'backend_url_migrated_v9', 'cloud_sync_enabled'];
        final preserved = await txn.query(
          'settings',
          where: 'key IN (${List.filled(keysToKeep.length, '?').join(',')})',
          whereArgs: keysToKeep,
        );

        await txn.delete('expenses');
        await txn.delete('incomes');
        await txn.delete('transfers');
        await txn.delete('categories');
        await txn.delete('accounts');
        await txn.delete('settings');
        await txn.delete('sync_queue');
        if (!keepSession) {
          await txn.delete('sync_changes');
          await txn.delete('sync_conflicts');
          await txn.delete('local_tombstones');
          await txn.delete('quarantined_records');
          await txn.delete('migration_runs');
          await txn.delete('migration_items');
          await txn.delete('reconciliation_history');
        }

        final defaultSettings = AppSettings();
        for (final entry in defaultSettings.toMap().entries) {
          await txn.insert('settings', {'key': entry.key, 'value': entry.value});
        }
        for (final row in preserved) {
          await txn.insert('settings', row, conflictAlgorithm: ConflictAlgorithm.replace);
        }
        if (!keepSession) {
          await txn.delete(
            'settings',
            where: "key IN ('sync_v2_cursor', 'sync_v2_bootstrapped', 'sync_v1_pending_clear_all', 'sync_last_verified_at', 'sync_last_reconciliation_at', 'sync_last_reconciliation_status', 'sync_migration_run_id')",
          );
        }

        for (final cat in [...Category.defaultCategories, ...Category.defaultIncomeCategories]) {
          await txn.insert('categories', cat.toMap());
        }
        for (final acc in Account.defaultAccounts) {
          await txn.insert('accounts', acc.toMap());
        }
        if (!keepSession) {
          // Triggers were off, so assign permanent RFC 9562 UUID v7s and SHA-256 checksums.
          final nowMs = DateTime.now().millisecondsSinceEpoch;
          for (final row in await txn.query('categories')) {
            final id = row['id'] as int;
            final uid = uuidV7((row['created_at'] as int?) ?? nowMs);
            final sum = SyncChecksum.computeRecordChecksum('category', {...row, 'uid': uid});
            await txn.update('categories', {'uid': uid, 'checksum': sum}, where: 'id = ?', whereArgs: [id]);
          }
          for (final row in await txn.query('accounts')) {
            final id = row['id'] as int;
            final uid = uuidV7((row['created_at'] as int?) ?? nowMs);
            final sum = SyncChecksum.computeRecordChecksum('account', {...row, 'uid': uid});
            await txn.update('accounts', {'uid': uid, 'checksum': sum}, where: 'id = ?', whereArgs: [id]);
          }
        }
        await txn.insert(
          'settings',
          {'key': _accountsBackfillKey, 'value': 'true'},
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      } finally {
        await txn.execute('UPDATE sync_runtime SET applying_remote = 0 WHERE id = 1');
      }
    });
    if (!keepSession) {
      await SecureCredentialStore.instance.clearAll();
    }
    _notifySyncQueueChanged();
  }
}
