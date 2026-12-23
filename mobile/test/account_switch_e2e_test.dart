// Signing out, signing in and switching accounts, against the REAL backend
// (in-memory MongoDB). This phone may hold the only copy of someone's records:
// every way of leaving an account must keep them, for that account only.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart' show Sqflite;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:expense_tracker/core/database/database_helper.dart';
import 'package:expense_tracker/models/category.dart';
import 'package:expense_tracker/models/expense.dart';
import 'package:expense_tracker/models/income.dart';
import 'package:expense_tracker/models/transfer.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/services/auth_service.dart';
import 'package:expense_tracker/services/local_account_vault.dart';
import 'package:expense_tracker/services/secure_credential_store.dart';
import 'package:expense_tracker/services/sync_service.dart';
import 'package:expense_tracker/sync/historical_migration.dart';
import 'package:expense_tracker/widgets/sign_out_flow.dart';

late Process backend;
late String baseUrl;
late Directory tmp;
final h = DatabaseHelper.instance;
final sync = SyncService.instance;

Future<({int status, dynamic body})> rest(String method, String path, {String? token, Object? body}) async {
  final client = HttpClient();
  try {
    final req = await client.openUrl(method, Uri.parse('$baseUrl/api$path'));
    req.headers.contentType = ContentType.json;
    req.headers.set('X-Forwarded-For', '10.0.0.$_users'); // sign-ups are limited per network
    if (token != null) req.headers.set('Authorization', 'Bearer $token');
    if (body != null) req.add(utf8.encode(jsonEncode(body)));
    final res = await req.close();
    final text = await res.transform(utf8.decoder).join();
    return (status: res.statusCode, body: text.isEmpty ? null : jsonDecode(text));
  } finally {
    client.close(force: true);
  }
}

var _users = 0;

/// A new account, and a token of its own for looking into its cloud data.
Future<({String email, String token})> newUser() async {
  final email = 'switch${_users++}@example.com';
  final r = await rest('POST', '/auth/register', body: {'email': email, 'password': 'Secret123', 'name': 'T', 'hasExistingData': false});
  expect(r.status, 201, reason: '${r.body}');
  return (email: email, token: r.body['token'] as String);
}

Future<List<String>> cloudNotes(({String email, String token}) u, [String kind = 'expenses']) async =>
    [for (final x in (await rest('GET', '/$kind', token: u.token)).body['data'] as List) '${x['note']}']..sort();

/// Every phone has a folder of its own, as on a real device.
Future<SettingsProvider> openPhone(String name) async {
  final dir = await Directory('${tmp.path}/$name').create();
  await sync.whilePaused(() async {
    await h.closeDatabase();
    DatabaseHelper.testDatabasePath = '${dir.path}${Platform.pathSeparator}expense_tracker.db';
    await h.database;
  });
  await SecureCredentialStore.instance.clearAll();
  await h.setLocalMetaSetting('backend_api_url', baseUrl);
  final settings = SettingsProvider();
  await settings.loadSettings();
  return settings;
}

Future<AuthResult> login(SettingsProvider s, ({String email, String token}) u) =>
    AuthService.instance.login(settingsProvider: s, email: u.email, password: 'Secret123');

Future<void> loginOk(SettingsProvider s, ({String email, String token}) u) async {
  final r = await login(s, u);
  expect(r.success, isTrue, reason: r.message);
}

Future<void> syncOk() async => expect(await sync.flushPending(ignoreBackoff: true), isTrue, reason: sync.lastError);

Future<int> count(String sql, [List<Object?>? args]) async => Sqflite.firstIntValue(await (await h.database).rawQuery(sql, args)) ?? 0;

Future<List<String>> phoneNotes() async => [for (final r in await (await h.database).query('expenses')) '${r['note']}']..sort();

Future<int> addExpense(String note, {int amount = 1500, int? category, int? id}) async {
  final now = DateTime.now();
  final e = Expense(id: id, amountMinorUnits: amount, categoryId: category ?? 2, accountId: 2, note: note, date: now, timeString: '12:30', createdAt: now, updatedAt: now);
  if (id == null) return h.insertExpense(e);
  await h.updateExpense(e);
  return id;
}

List<File> lockedFiles(String phone) {
  final dir = Directory('${tmp.path}/$phone/locked_accounts');
  return dir.existsSync() ? dir.listSync().whereType<File>().where((f) => f.path.endsWith('.locked')).toList() : [];
}

Future<({int statusCode, String body})> _offline(String m, Uri u, Map<String, String> hd, String? b) async => throw const SocketException('offline');

void goOffline() => sync.customHttp = _offline;
void goOnline() => sync.customHttp = null;

/// The real server, except where [change] answers for it.
void intercept(({int statusCode, String body})? Function(String method, Uri uri) change) {
  sync.customHttp = (m, u, hd, b) async {
    final answer = change(m, u);
    if (answer != null) return answer;
    final client = HttpClient();
    try {
      final req = await client.openUrl(m, u);
      hd.forEach(req.headers.set);
      if (b != null) req.add(utf8.encode(b));
      final res = await req.close();
      return (statusCode: res.statusCode, body: await res.transform(utf8.decoder).join());
    } finally {
      client.close(force: true);
    }
  };
}

final bool _backendAvailable = File('../backend/node_modules/mongodb-memory-server/package.json').existsSync();

void main() {
  if (!_backendAvailable) {
    test('account switching end-to-end (skipped: run `npm install` in ../backend to enable)', () {}, skip: true);
    return;
  }
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    HttpOverrides.global = null;
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    tmp = await Directory.systemTemp.createTemp('et_switch_');
    backend = await Process.start('node', ['test/support/start-test-server.mjs'], workingDirectory: '../backend', environment: {'TRUST_PROXY': '1'});
    final line = await backend.stdout.transform(utf8.decoder).transform(const LineSplitter()).firstWhere((l) => l.startsWith('{')).timeout(const Duration(minutes: 2));
    baseUrl = jsonDecode(line)['baseUrl'] as String;
  });

  setUp(() {
    sync.resetForTesting();
    sync.allowInTests = true;
    AuthService.instance.resetForTesting();
  });

  tearDownAll(() async {
    sync.resetForTesting();
    await h.closeDatabase();
    DatabaseHelper.testDatabasePath = null;
    backend.stdin.close();
    backend.kill();
    try {
      await tmp.delete(recursive: true);
    } catch (_) {}
  });

  test('create, update and delete reach the cloud; syncing again adds nothing', () async {
    final u = await newUser();
    await loginOk(await openPhone('crud'), u);
    final id = await addExpense('lunch');
    final gone = await addExpense('mistake');
    await syncOk();
    expect(await cloudNotes(u), ['lunch', 'mistake']);
    await addExpense('lunch with Sam', amount: 2500, id: id);
    await h.deleteExpense(gone);
    await syncOk();
    await syncOk();
    await syncOk();
    final rows = (await rest('GET', '/expenses', token: u.token)).body['data'] as List;
    expect(rows.map((r) => (r['note'], r['amount'])), [('lunch with Sam', 2500)]);
    expect(sync.status.statusText, 'Synced');
  });

  test('a clean sign-out empties the phone, not the cloud; signing in brings everything back', () async {
    final u = await newUser();
    var s = await openPhone('clean');
    await loginOk(s, u);
    final now = DateTime.now();
    final coffee = await h.insertCategory(Category(name: 'Coffee', iconCodePoint: 1, colorValue: 0xff000000, createdAt: now, sortOrder: 20));
    await addExpense('latte', category: coffee);
    await h.insertIncome(Income(amountMinorUnits: 990000, accountId: 3, categoryId: 11, sourceOrNote: 'salary', date: now, timeString: '09:00', createdAt: now, updatedAt: now));
    await h.insertTransfer(Transfer(amountMinorUnits: 50000, fromAccountId: 3, toAccountId: 2, note: 'move', date: now, timeString: '10:00', createdAt: now, updatedAt: now));
    await h.updateSetting('currency_symbol', r'$');

    // Never synced by hand: signing out uploads it.
    final out = await AuthService.instance.signOut(settingsProvider: s);
    expect(out.signedOut, isTrue, reason: out.message);
    expect(s.isAuthenticated, isFalse);
    expect(await h.hasExistingLocalUserData(), isFalse);
    expect(await count('SELECT COUNT(*) FROM sync_changes'), 0);
    expect(await count("SELECT COUNT(*) FROM categories WHERE name = 'Coffee'"), 0);
    expect(await SecureCredentialStore.instance.readSecret('auth_token'), anyOf(isNull, isEmpty));
    expect(lockedFiles('clean'), isEmpty);
    expect(await cloudNotes(u), ['latte']);

    Future<void> expectAll() async {
      expect(await phoneNotes(), ['latte']);
      expect(await count("SELECT COUNT(*) FROM incomes WHERE source_or_note = 'salary' AND amount = 990000"), 1);
      expect(await count("SELECT COUNT(*) FROM transfers WHERE note = 'move' AND from_account_id != to_account_id"), 1);
      expect(await count("SELECT COUNT(*) FROM expenses e JOIN categories c ON c.id = e.category_id WHERE c.name = 'Coffee'"), 1);
      expect(await count('SELECT COUNT(*) FROM categories'), 14, reason: 'defaults merged, not duplicated');
      expect(await h.getSettingValue('currency_symbol'), r'$', reason: 'defaults do not overwrite the cloud');
      expect(sync.status.restored, isTrue);
      expect(sync.status.statusText, 'Synced');
    }

    final before = sync.dataRevision.value;
    await loginOk(s, u);
    await syncOk();
    await expectAll();
    expect(sync.dataRevision.value, greaterThan(before), reason: 'open screens reload');

    s = await openPhone('clean-new-phone');
    await loginOk(s, u);
    await syncOk();
    await expectAll();
  });

  test('offline sign-out is refused; kept locked it is invisible to others and returns to its owner', () async {
    final alice = await newUser(), bob = await newUser();
    final s = await openPhone('locked');
    await loginOk(s, alice);
    await addExpense('in the cloud');
    await syncOk();
    goOffline();
    await addExpense('only on this phone');

    final refused = await AuthService.instance.signOut(settingsProvider: s);
    expect(refused.signedOut, isFalse);
    expect(refused.unsynced, greaterThan(0));
    expect(s.isAuthenticated, isTrue);
    expect(await phoneNotes(), ['in the cloud', 'only on this phone']);

    expect((await AuthService.instance.signOut(settingsProvider: s, keepLocked: true)).signedOut, isTrue);
    expect(s.isAuthenticated, isFalse);
    expect(await phoneNotes(), isEmpty);
    expect(lockedFiles('locked'), hasLength(1));

    // The import of older databases must not find the locked file.
    final found = await HistoricalMigrationService.discoverSecondaryDatabasePaths(DatabaseHelper.testDatabasePath!);
    expect(found.where((p) => p.contains('locked')), isEmpty);

    goOnline();
    await loginOk(s, bob);
    await addExpense('bob');
    await syncOk();
    expect(await phoneNotes(), ['bob']);
    expect(await cloudNotes(bob), ['bob']);
    expect(await cloudNotes(alice), ['in the cloud']);
    expect((await AuthService.instance.signOut(settingsProvider: s)).signedOut, isTrue);
    expect(lockedFiles('locked'), hasLength(1), reason: "still Alice's");

    await loginOk(s, alice);
    expect(await phoneNotes(), ['in the cloud', 'only on this phone'], reason: 'back before any network use');
    await syncOk();
    await syncOk();
    expect(await cloudNotes(alice), ['in the cloud', 'only on this phone']);
    expect(await cloudNotes(bob), ['bob']);
    expect(lockedFiles('locked'), isEmpty);
    expect(sync.status.statusText, 'Synced');
  });

  test('retrying the sign-out once the connection is back completes it', () async {
    final u = await newUser();
    final s = await openPhone('retry');
    await loginOk(s, u);
    await syncOk();
    await addExpense('written offline');
    goOffline();
    expect((await AuthService.instance.signOut(settingsProvider: s)).signedOut, isFalse);
    goOnline();
    expect((await AuthService.instance.signOut(settingsProvider: s)).signedOut, isTrue);
    expect(await cloudNotes(u), ['written offline']);
    expect(await phoneNotes(), isEmpty);
  });

  test('a server that fails is not success: the change stays Failed until it is stored', () async {
    final u = await newUser();
    await loginOk(await openPhone('failing'), u);
    await syncOk();
    await addExpense('hard to send');
    intercept((m, uri) => uri.path.endsWith('/push') ? (statusCode: 500, body: '{"ok":false,"error":"boom"}') : null);
    expect(await sync.flushPending(ignoreBackoff: true), isFalse);
    expect(sync.status.statusText, isNot('Synced'));
    expect(await count('SELECT COUNT(*) FROM sync_changes'), greaterThan(0));
    expect(await cloudNotes(u), isEmpty);
    goOnline();
    await syncOk();
    expect(await cloudNotes(u), ['hard to send']);
    expect(sync.status.statusText, 'Synced');
  });

  test('a failed restore is reported, retried, and defaults never overwrite the cloud', () async {
    final u = await newUser();
    await loginOk(await openPhone('restore-a'), u);
    await addExpense('precious');
    await h.updateSetting('currency_symbol', '€');
    await syncOk();

    final s = await openPhone('restore-b');
    await loginOk(s, u);
    var pushes = 0;
    intercept((m, uri) {
      if (uri.path.endsWith('/push')) pushes++;
      return uri.path.endsWith('/pull') ? (statusCode: 500, body: '{"ok":false,"error":"boom"}') : null;
    });
    expect(await sync.flushPending(ignoreBackoff: true), isFalse);
    await sync.refreshStatus();
    expect(sync.status.restored, isFalse);
    expect(sync.status.statusText, 'Failed');
    expect(sync.status.label, contains("isn't restored yet"));
    expect(pushes, 0, reason: 'nothing is sent before the cloud data is here');

    goOnline();
    await syncOk();
    expect(await phoneNotes(), ['precious']);
    expect(await h.getSettingValue('currency_symbol'), '€');
    expect(sync.status.statusText, 'Synced');
  });

  test('a record that vanished from the phone\'s upload list is found missing and sent again', () async {
    final u = await newUser();
    final s = await openPhone('missing');
    await loginOk(s, u);
    await syncOk();
    await addExpense('never queued');
    await (await h.database).delete('sync_changes'); // e.g. lost by an older version
    final out = await AuthService.instance.signOut(settingsProvider: s);
    expect(out.signedOut, isTrue, reason: out.message);
    expect(await cloudNotes(u), ['never queued']);
  });

  test('edits and deletes made at any moment of a running sync are recorded', () async {
    final u = await newUser();
    await loginOk(await openPhone('busy'), u);
    final ids = [for (var i = 0; i < 12; i++) await addExpense('n$i')];
    await syncOk();
    var running = true;
    final syncing = () async {
      while (running) {
        await sync.flushPending(ignoreBackoff: true);
      }
    }();
    for (final (i, id) in ids.indexed) {
      i.isEven ? await addExpense('edited$i', id: id) : await h.deleteExpense(id);
      await Future<void>.delayed(Duration(milliseconds: 7 * i));
    }
    running = false;
    await syncing;
    await syncOk();
    expect(await cloudNotes(u), ['edited0', 'edited10', 'edited2', 'edited4', 'edited6', 'edited8']);
    expect(await phoneNotes(), await cloudNotes(u));
  });

  test('an edit an earlier version failed to record is noticed and uploaded', () async {
    final u = await newUser();
    await loginOk(await openPhone('unrecorded'), u);
    final id = await addExpense('old text');
    await syncOk();
    await sync.whilePaused(() async {
      await addExpense('new text', id: id);
      await (await h.database).delete('sync_changes');
    });
    await syncOk();
    expect(await cloudNotes(u), ['new text']);
    expect(sync.status.statusText, 'Synced');
  });

  test('a lock that fails removes nothing and leaves no half copy', () async {
    final u = await newUser(), other = await newUser();
    final s = await openPhone('lockfail');
    await loginOk(s, u);
    goOffline();
    await addExpense('keep me');
    final blocker = File('${tmp.path}/not_a_folder');
    await blocker.writeAsString('x');
    LocalAccountVault.instance.testDirectory = Directory(blocker.path);
    addTearDown(() => LocalAccountVault.instance.testDirectory = null);

    final out = await AuthService.instance.signOut(settingsProvider: s, keepLocked: true);
    expect(out.signedOut, isFalse);
    expect(s.isAuthenticated, isTrue);
    expect(await phoneNotes(), ['keep me']);

    // Nor can another account take the phone over while the data cannot be set aside.
    final r = await login(s, other);
    expect(r.success, isFalse);
    expect(r.message, contains('Nothing was lost'));
    expect(await phoneNotes(), ['keep me']);

    LocalAccountVault.instance.testDirectory = null;
    goOnline();
    expect((await AuthService.instance.signOut(settingsProvider: s)).signedOut, isTrue);
    expect(await cloudNotes(u), ['keep me']);
    expect(await cloudNotes(other), isEmpty);
  });

  test('an unlock that fails keeps the locked file; the next sign-in restores it', () async {
    final u = await newUser();
    final s = await openPhone('unlockfail');
    await loginOk(s, u);
    goOffline();
    await addExpense('locked away');
    expect((await AuthService.instance.signOut(settingsProvider: s, keepLocked: true)).signedOut, isTrue);
    final file = lockedFiles('unlockfail').single;
    final good = await file.readAsBytes();
    await file.writeAsBytes(List.filled(good.length, 7)); // unreadable for now
    goOnline();
    expect((await login(s, u)).success, isFalse);
    expect(s.isAuthenticated, isFalse);
    expect(file.existsSync(), isTrue);

    await file.writeAsBytes(good);
    await loginOk(s, u);
    expect(await phoneNotes(), ['locked away']);
    await syncOk();
    expect(await cloudNotes(u), ['locked away']);
  });

  test('a crash between copying and clearing leaves one current version', () async {
    final u = await newUser();
    final s = await openPhone('crash');
    await loginOk(s, u);
    goOffline();
    await addExpense('before the crash');
    // The app died after writing the copy: the database still has everything.
    final dir = await Directory('${tmp.path}/crash/locked_accounts').create();
    await File('${dir.path}/aaa_bbb_1.locked').writeAsString('half a copy');
    await h.setLocalMetaSetting('vault_copy', 'aaa_bbb_1.locked');
    await addExpense('after the crash');

    expect((await AuthService.instance.signOut(settingsProvider: s, keepLocked: true)).signedOut, isTrue);
    expect(lockedFiles('crash'), hasLength(1));
    goOnline();
    await loginOk(s, u);
    expect(await phoneNotes(), ['after the crash', 'before the crash']);
    await syncOk();
    expect(await cloudNotes(u), ['after the crash', 'before the crash']);
    expect(await count("SELECT COUNT(*) FROM settings WHERE key = 'vault_copy' AND value != ''"), 0);
  });

  test('expenses entered while signed out join what comes back', () async {
    final u = await newUser();
    final s = await openPhone('merge');
    await loginOk(s, u);
    goOffline();
    await addExpense('locked');
    expect((await AuthService.instance.signOut(settingsProvider: s, keepLocked: true)).signedOut, isTrue);
    await addExpense('while signed out');
    goOnline();
    await loginOk(s, u);
    expect(await phoneNotes(), ['locked', 'while signed out']);
    await syncOk();
    await syncOk();
    expect(await cloudNotes(u), ['locked', 'while signed out']);
    expect(await count('SELECT COUNT(*) FROM categories'), 13);
    expect(lockedFiles('merge'), isEmpty);
  });

  test('data nobody owns is claimed by the first account; a new account never claims another\'s', () async {
    final s = await openPhone('claim');
    final first = await newUser();
    await addExpense('before any account');
    await loginOk(s, first);
    await syncOk();
    expect(await cloudNotes(first), ['before any account']);

    goOffline();
    await addExpense('private');
    goOnline();
    final email = 'switch${_users++}@example.com';
    final r = await AuthService.instance.register(settingsProvider: s, email: email, password: 'Secret123', name: 'New');
    expect(r.success, isTrue, reason: r.message);
    expect(await phoneNotes(), isEmpty);
    await syncOk();
    expect(await cloudNotes((email: email, token: r.token!)), isEmpty);
    expect(lockedFiles('claim'), hasLength(1));
    await loginOk(s, first);
    expect(await phoneNotes(), ['before any account', 'private']);
  });

  test('an expired session keeps the data and uploads it after signing in again', () async {
    final u = await newUser();
    final s = await openPhone('expired');
    await loginOk(s, u);
    await syncOk();
    await addExpense('kept');
    intercept((m, uri) => (statusCode: 401, body: '{"ok":false,"code":"SESSION_REVOKED"}'));
    expect(await sync.flushPending(ignoreBackoff: true), isFalse);
    expect(sync.status.statusText, 'Failed');
    expect(await phoneNotes(), ['kept']);
    goOnline();
    await loginOk(s, u);
    await syncOk();
    expect(await cloudNotes(u), ['kept']);
  });

  group('sign-out dialog', () {
    Future<List<bool>> open(WidgetTester tester, List<bool> calls, SignOutResult Function(bool keepLocked) answer) async {
      final results = <bool>[];
      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => results.add(await signOutSafely(context, ({bool keepLocked = false}) async {
              calls.add(keepLocked);
              return answer(keepLocked);
            }, pending: 2)),
            child: const Text('go'),
          ),
        ),
      ));
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sign out'));
      await tester.pumpAndSettle();
      return results;
    }

    testWidgets('offers stay, retry and keep locked when something is not uploaded', (tester) async {
      final calls = <bool>[];
      final results = await open(tester, calls, (locked) => (signedOut: locked, unsynced: 2, message: 'Offline.'));
      expect(find.textContaining('2 records may be only on this phone'), findsOneWidget);
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(calls, [false, false]);
      await tester.tap(find.text('Sign out, keep locked'));
      await tester.pumpAndSettle();
      expect(calls, [false, false, true]);
      expect(results, [true]);
    });

    testWidgets('staying changes nothing', (tester) async {
      final calls = <bool>[];
      final results = await open(tester, calls, (_) => (signedOut: false, unsynced: 1, message: 'Offline.'));
      await tester.tap(find.text('Stay signed in'));
      await tester.pumpAndSettle();
      expect(calls, [false]);
      expect(results, [false]);
    });
  });
}
