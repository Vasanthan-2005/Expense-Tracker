import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import '../core/database/database_helper.dart';
import '../providers/settings_provider.dart';
import 'local_account_vault.dart';
import 'secure_credential_store.dart';
import 'sync_service.dart';

typedef AuthHttpPost = Future<({int statusCode, String body})> Function(
  Uri uri,
  Map<String, String> headers,
  String body,
);

class AuthResult {
  final bool success;
  final String? message;
  final String? userId;
  final String? email;
  final String? name;
  final String? token;
  final bool queuedOffline;

  const AuthResult({
    required this.success,
    this.message,
    this.userId,
    this.email,
    this.name,
    this.token,
    this.queuedOffline = false,
  });
}

const String _ownerKey = 'auth_owner_user_id';
const String _localDataMessage =
    'The data on this phone could not be prepared for this account. Nothing was lost; please try again.';

/// [signedOut] false: nothing was removed, and [unsynced] records are only on this phone.
typedef SignOutResult = ({bool signedOut, int unsynced, String message});

class AuthService {
  static final AuthService instance = AuthService._internal();
  AuthService._internal();

  @visibleForTesting
  AuthHttpPost? customHttpPost;

  @visibleForTesting
  void resetForTesting() {
    customHttpPost = null;
  }

  static const int _pbkdf2Iterations = 20000;

  /// Salted PBKDF2-HMAC-SHA256 digest stored locally for offline sign-in.
  /// Format: `pbkdf2$<iterations>$<saltHex>$<hashHex>`.
  String hashLocalPassword(String email, String password) {
    final rnd = Random.secure();
    final salt = List<int>.generate(16, (_) => rnd.nextInt(256));
    final derived = _pbkdf2(_localSecret(email, password), salt, _pbkdf2Iterations);
    return 'pbkdf2\$$_pbkdf2Iterations\$${_hex(salt)}\$${_hex(derived)}';
  }

  /// Checks [password] against a stored local hash (current or legacy format).
  bool verifyLocalPassword(String email, String password, String storedHash) {
    final parts = storedHash.split(r'$');
    if (parts.length == 4 && parts[0] == 'pbkdf2') {
      final iterations = int.tryParse(parts[1]);
      if (iterations == null || iterations < 1) return false;
      final derived = _pbkdf2(_localSecret(email, password), _unhex(parts[2]), iterations);
      return _constantTimeEquals(_hex(derived), parts[3]);
    }
    return _constantTimeEquals(_legacyLocalHash(email, password), storedHash);
  }

  bool _isLegacyLocalHash(String storedHash) => !storedHash.startsWith(r'pbkdf2$');

  List<int> _localSecret(String email, String password) =>
      utf8.encode('${email.trim().toLowerCase()}::$password');

  List<int> _pbkdf2(List<int> password, List<int> salt, int iterations) {
    final hmac = Hmac(sha256, password);
    var u = hmac.convert([...salt, 0, 0, 0, 1]).bytes;
    final out = List<int>.from(u);
    for (var i = 1; i < iterations; i++) {
      u = hmac.convert(u).bytes;
      for (var j = 0; j < out.length; j++) {
        out[j] ^= u[j];
      }
    }
    return out;
  }

  String _hex(List<int> bytes) => bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

  List<int> _unhex(String hex) => [
        for (var i = 0; i + 1 < hex.length; i += 2) int.parse(hex.substring(i, i + 2), radix: 16),
      ];

  bool _constantTimeEquals(String a, String b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }

  /// Pre-PBKDF2 format, kept only to verify (and then upgrade) existing installs.
  String _legacyLocalHash(String email, String password) {
    final input = utf8.encode('${email.trim().toLowerCase()}::$password::et_local_v1');
    var h1 = 0x811c9dc5;
    var h2 = 0x9e3779b9;
    for (final byte in input) {
      h1 ^= byte;
      h1 = (h1 * 0x01000193) & 0xffffffff;
      h2 = ((h2 << 5) + h2 + byte) & 0xffffffff;
    }
    return '${h1.toRadixString(16).padLeft(8, '0')}:${h2.toRadixString(16).padLeft(8, '0')}';
  }

  Future<AuthResult> register({
    required SettingsProvider settingsProvider,
    required String email,
    required String password,
    String name = '',
  }) async {
    final cleanEmail = email.trim().toLowerCase();
    final cleanName = name.trim();
    if (!cleanEmail.contains('@') || !cleanEmail.contains('.')) {
      return const AuthResult(success: false, message: 'Enter a valid email address.');
    }
    if (password.length < 6) {
      return const AuthResult(
        success: false,
        message: 'Password must be at least 6 characters.',
      );
    }

    final db = DatabaseHelper.instance;
    // Another account's data on this phone is not this new account's.
    final hasExistingData = await _localDataIsFor(null, cleanEmail) && await db.hasExistingLocalUserData();
    final baseUrl = _normalizeBaseUrl(settingsProvider.backendUrl);

    try {
      final res = await _postJson(
        Uri.parse('$baseUrl/api/auth/register'),
        {
          'email': cleanEmail,
          'password': password,
          'name': cleanName,
          'hasExistingData': hasExistingData,
        },
      );

      final decoded = _tryDecode(res.body);
      if (res.statusCode >= 200 && res.statusCode < 300 && decoded['ok'] == true) {
        final user = decoded['user'] as Map<String, dynamic>;
        final token = decoded['token'] as String?;
        final userId = user['userId'] as String;

        final problem = await _prepareLocalData(userId, cleanEmail);
        if (problem != null) return problem;

        await _persistAuthenticatedSession(
          settingsProvider: settingsProvider,
          userId: userId,
          email: cleanEmail,
          name: (user['name'] as String?) ?? cleanName,
          token: token,
          localHash: hashLocalPassword(cleanEmail, password),
        );

        await db.prepareUserMigrationSync();
        SyncService.instance.scheduleBackgroundPush(delay: const Duration(milliseconds: 500));

        return AuthResult(
          success: true,
          userId: userId,
          email: cleanEmail,
          name: cleanName,
          token: token,
          message: hasExistingData
              ? 'Account created! Existing data is syncing in background.'
              : 'Account created successfully.',
        );
      }

      return AuthResult(
        success: false,
        message: (decoded['error'] ?? 'Registration failed (HTTP ${res.statusCode}).').toString(),
      );
    } on SocketException {
      return await _handleOfflineRegistration(
        settingsProvider: settingsProvider,
        email: cleanEmail,
        password: password,
        name: cleanName,
        hasExistingData: hasExistingData,
      );
    } on TimeoutException {
      return await _handleOfflineRegistration(
        settingsProvider: settingsProvider,
        email: cleanEmail,
        password: password,
        name: cleanName,
        hasExistingData: hasExistingData,
      );
    } catch (e) {
      return AuthResult(success: false, message: 'Could not reach server: $e');
    }
  }

  Future<AuthResult> _handleOfflineRegistration({
    required SettingsProvider settingsProvider,
    required String email,
    required String password,
    required String name,
    required bool hasExistingData,
  }) async {
    if (!hasExistingData) {
      return const AuthResult(
        success: false,
        message: 'Server is offline. Connect to your backend server to register a new account.',
      );
    }

    // Existing upgrading users MUST not be blocked offline: store credentials inside
    // encrypted SecureCredentialStore (never plaintext SQLite) and defer signup to SyncService.
    final db = DatabaseHelper.instance;
    final store = SecureCredentialStore.instance;
    final provisionalId = 'pending_${DateTime.now().millisecondsSinceEpoch}';
    await store.writeSecret('auth_local_pass_hash', hashLocalPassword(email, password));
    await store.writeSecret('auth_pending_secret', password);
    await db.setLocalMetaSetting('auth_pending_sync', 'register');
    await db.setLocalMetaSetting('cloud_initial_sync_done', 'false');
    await db.setLocalMetaSetting(_ownerKey, provisionalId);

    await settingsProvider.setUserSession(
      userId: provisionalId,
      email: email,
      name: name,
      token: '',
    );

    return AuthResult(
      success: true,
      queuedOffline: true,
      userId: provisionalId,
      email: email,
      name: name,
      message: 'Account saved offline! Your data will push automatically once connected.',
    );
  }

  Future<AuthResult> login({
    required SettingsProvider settingsProvider,
    required String email,
    required String password,
  }) async {
    final cleanEmail = email.trim().toLowerCase();
    if (!cleanEmail.contains('@') || password.isEmpty) {
      return const AuthResult(success: false, message: 'Email and password are required.');
    }

    final db = DatabaseHelper.instance;
    final baseUrl = _normalizeBaseUrl(settingsProvider.backendUrl);

    try {
      final res = await _postJson(
        Uri.parse('$baseUrl/api/auth/login'),
        {'email': cleanEmail, 'password': password},
      );
      final decoded = _tryDecode(res.body);

      if (res.statusCode >= 200 && res.statusCode < 300 && decoded['ok'] == true) {
        final user = decoded['user'] as Map<String, dynamic>;
        final token = decoded['token'] as String?;
        final userId = user['userId'] as String;
        final userName = (user['name'] as String?) ?? '';

        final problem = await _prepareLocalData(userId, (user['email'] as String?) ?? cleanEmail);
        if (problem != null) return problem;

        await _persistAuthenticatedSession(
          settingsProvider: settingsProvider,
          userId: userId,
          email: (user['email'] as String?) ?? cleanEmail,
          name: userName,
          token: token,
          localHash: hashLocalPassword(cleanEmail, password),
        );

        final hasExistingData = await db.hasExistingLocalUserData();
        if (hasExistingData) {
          await db.prepareUserMigrationSync();
          SyncService.instance.scheduleBackgroundPush(delay: const Duration(milliseconds: 500));
        }

        return AuthResult(
          success: true,
          userId: userId,
          email: cleanEmail,
          name: userName,
          token: token,
          message: 'Signed in successfully.',
        );
      }

      return AuthResult(
        success: false,
        message: (decoded['error'] ?? 'Invalid email or password.').toString(),
      );
    } on SocketException {
      return await _tryOfflineLogin(settingsProvider, cleanEmail, password);
    } on TimeoutException {
      return await _tryOfflineLogin(settingsProvider, cleanEmail, password);
    } catch (e) {
      return AuthResult(success: false, message: 'Login failed: $e');
    }
  }

  Future<AuthResult> _tryOfflineLogin(
    SettingsProvider settingsProvider,
    String email,
    String password,
  ) async {
    final db = DatabaseHelper.instance;
    final store = SecureCredentialStore.instance;
    final storedEmail = (await db.getSettingValue('auth_email'))?.toLowerCase();
    final storedHash = (await store.readSecret('auth_local_pass_hash')) ??
        await db.getSettingValue('auth_local_pass_hash');
    final storedId = await db.getSettingValue('auth_user_id');

    if (storedEmail == email &&
        storedHash != null &&
        verifyLocalPassword(email, password, storedHash) &&
        storedId != null &&
        storedId.isNotEmpty) {
      if (_isLegacyLocalHash(storedHash)) {
        await store.writeSecret('auth_local_pass_hash', hashLocalPassword(email, password));
      }
      final storedName = (await db.getSettingValue('auth_user_name')) ?? '';
      final storedToken = (await store.readSecret('auth_token')) ??
          await db.getSettingValue('auth_token');
      await settingsProvider.setUserSession(
        userId: storedId,
        email: storedEmail!,
        name: storedName,
        token: storedToken,
      );
      return AuthResult(
        success: true,
        queuedOffline: true,
        userId: storedId,
        email: storedEmail,
        name: storedName,
        token: storedToken,
        message: 'Signed in offline.',
      );
    }

    return const AuthResult(
      success: false,
      message: 'Backend server unreachable. Connect to network to verify credentials.',
    );
  }

  Future<AuthResult> resetWithMaster({
    required SettingsProvider settingsProvider,
    required String masterId,
    required String masterPassword,
    required String currentEmail,
    String? newEmail,
    required String newPassword,
  }) async {
    final cleanCurrentEmail = currentEmail.trim().toLowerCase();
    final cleanNewEmail = newEmail?.trim().toLowerCase() ?? '';
    if (masterId.trim().isEmpty || masterPassword.isEmpty) {
      return const AuthResult(success: false, message: 'Master ID and Master Password are required.');
    }
    if (!cleanCurrentEmail.contains('@')) {
      return const AuthResult(success: false, message: 'Enter your current account email.');
    }
    if (newPassword.length < 6) {
      return const AuthResult(success: false, message: 'New password must be at least 6 characters.');
    }

    final baseUrl = _normalizeBaseUrl(settingsProvider.backendUrl);
    try {
      final res = await _postJson(
        Uri.parse('$baseUrl/api/auth/reset-with-master'),
        {
          'masterId': masterId.trim(),
          'masterPassword': masterPassword,
          'email': cleanCurrentEmail,
          if (cleanNewEmail.isNotEmpty) 'newEmail': cleanNewEmail,
          'newPassword': newPassword,
        },
      );
      final decoded = _tryDecode(res.body);

      if (res.statusCode >= 200 && res.statusCode < 300 && decoded['ok'] == true) {
        final user = decoded['user'] as Map<String, dynamic>;
        final token = decoded['token'] as String?;
        final updatedEmail = (user['email'] as String?) ?? cleanCurrentEmail;
        final userId = user['userId'] as String;
        final userName = (user['name'] as String?) ?? '';

        final problem = await _prepareLocalData(userId, updatedEmail);
        if (problem != null) return problem;

        await _persistAuthenticatedSession(
          settingsProvider: settingsProvider,
          userId: userId,
          email: updatedEmail,
          name: userName,
          token: token,
          localHash: hashLocalPassword(updatedEmail, newPassword),
        );

        SyncService.instance.scheduleBackgroundPush(delay: const Duration(milliseconds: 500));

        return AuthResult(
          success: true,
          userId: userId,
          email: updatedEmail,
          name: userName,
          token: token,
          message: (decoded['message'] ?? 'Credentials reset successfully.').toString(),
        );
      }

      return AuthResult(
        success: false,
        message: (decoded['error'] ?? 'Reset failed (HTTP ${res.statusCode}).').toString(),
      );
    } on SocketException {
      return const AuthResult(
        success: false,
        message: 'Cannot reach backend server to verify Master ID & Password.',
      );
    } on TimeoutException {
      return const AuthResult(
        success: false,
        message: 'Server timed out verifying Master credentials.',
      );
    } catch (e) {
      return AuthResult(success: false, message: 'Reset error: $e');
    }
  }

  /// Called silently by SyncService if an existing offline user created credentials without internet.
  /// Returns `(done: true, statusCode: 200/201, message: null)` on success, or details explaining why it paused.
  Future<({bool done, int? statusCode, bool authRejected, String? message})> completePendingRegistrationDetailed(
    String baseUrl,
  ) async {
    final db = DatabaseHelper.instance;
    final store = SecureCredentialStore.instance;
    final pendingSync = await db.getSettingValue('auth_pending_sync');
    if (pendingSync != 'register') return (done: true, statusCode: 200, authRejected: false, message: null);

    final email = await db.getSettingValue('auth_email');
    final secret = (await store.readSecret('auth_pending_secret')) ??
        await db.getSettingValue('auth_pending_secret');
    final name = (await db.getSettingValue('auth_user_name')) ?? '';
    if (email == null || email.isEmpty || secret == null || secret.isEmpty) {
      return (
        done: false,
        statusCode: 401,
        authRejected: true,
        message: 'Saved sign-in credentials are incomplete. Sign in again to finish syncing.',
      );
    }

    try {
      var res = await _postJson(
        Uri.parse('$baseUrl/api/auth/register'),
        {
          'email': email,
          'password': secret,
          'name': name,
          'hasExistingData': true,
        },
      );
      // If registration already completed server-side during a prior timeout (HTTP 409),
      // seamlessly sign in with the pending credentials to obtain the workspace & token.
      if (res.statusCode == 409) {
        res = await _postJson(
          Uri.parse('$baseUrl/api/auth/login'),
          {'email': email, 'password': secret},
        );
      }
      final decoded = _tryDecode(res.body);
      if (res.statusCode >= 200 && res.statusCode < 300 && decoded['ok'] == true) {
        final user = decoded['user'] as Map<String, dynamic>;
        final token = decoded['token'] as String? ?? '';
        final userId = user['userId'] as String;
        await db.setLocalMetaSetting('auth_user_id', userId);
        await db.setLocalMetaSetting(_ownerKey, userId);
        await store.writeSecret('auth_token', token);
        await store.deleteSecret('auth_pending_secret');
        await db.setLocalMetaSetting('auth_pending_sync', '');
        return (done: true, statusCode: res.statusCode, authRejected: false, message: null);
      }
      final err = (decoded['error'] ?? 'Could not complete account setup (HTTP ${res.statusCode}).').toString();
      final authRejected = res.statusCode == 400 || res.statusCode == 401 || res.statusCode == 403;
      return (done: false, statusCode: res.statusCode, authRejected: authRejected, message: err);
    } on TimeoutException {
      return (done: false, statusCode: null, authRejected: false, message: 'Server timed out while completing registration.');
    } on SocketException catch (e) {
      return (done: false, statusCode: null, authRejected: false, message: 'Network unreachable: ${e.message}');
    } catch (e) {
      return (done: false, statusCode: null, authRejected: false, message: 'Could not complete registration: $e');
    }
  }

  Future<bool> completePendingRegistration(String baseUrl) async {
    final r = await completePendingRegistrationDetailed(baseUrl);
    return r.done;
  }

  /// Whose data this phone holds; installs from before owners were recorded only
  /// know who is signed in. Empty: nobody's yet.
  Future<String> _dataOwner() async {
    final db = DatabaseHelper.instance;
    final owner = (await db.getSettingValue(_ownerKey)) ?? '';
    return owner.isNotEmpty ? owner : (await db.getSettingValue('auth_user_id')) ?? '';
  }

  /// Whether the data on this phone may become [userId]'s: it is theirs already, or
  /// nobody's (entered before the first sign-in).
  Future<bool> _localDataIsFor(String? userId, String email) async {
    final db = DatabaseHelper.instance;
    final owner = await _dataOwner();
    if (owner.isEmpty || owner == userId) return true;
    // Created offline: the account has only just received its real id.
    final localEmail = ((await db.getSettingValue('auth_email')) ?? '').toLowerCase();
    return owner.startsWith('pending_') && localEmail == email.trim().toLowerCase();
  }

  /// Makes the data on this phone the signing-in account's. Another account's data
  /// is locked away for that account (never erased, shown or uploaded), and what
  /// was locked earlier for this one comes back.
  Future<AuthResult?> _prepareLocalData(String userId, String email) async {
    final db = DatabaseHelper.instance;
    final vault = LocalAccountVault.instance;
    try {
      await SyncService.instance.whilePaused(() async {
        if (!await _localDataIsFor(userId, email)) {
          if (await vault.hasData()) {
            await vault.lock(
              ownerId: await _dataOwner(),
              email: (await db.getSettingValue('auth_email')) ?? '',
            );
          } else {
            await db.clearAllData();
          }
        }
        await vault.unlock(ownerId: userId, email: email);
      });
      return null;
    } catch (e) {
      debugPrint('Preparing local data failed: $e');
      return const AuthResult(success: false, message: _localDataMessage);
    }
  }

  /// Uploads and verifies everything, then removes this account's data from the
  /// phone (the cloud copy is untouched). If something is not in the cloud, nothing
  /// is removed, unless [keepLocked]: then it is locked away for this account.
  Future<SignOutResult> signOut({required SettingsProvider settingsProvider, bool keepLocked = false}) async {
    final db = DatabaseHelper.instance;
    if (!keepLocked) {
      final sent = await SyncService.instance.uploadAndVerify();
      if (!sent.ok) return (signedOut: false, unsynced: sent.remainingCount, message: sent.message);
    }
    try {
      await SyncService.instance.whilePaused(() async {
        if (keepLocked && await LocalAccountVault.instance.hasData()) {
          await LocalAccountVault.instance.lock(
            ownerId: await _dataOwner(),
            email: settingsProvider.authEmail ?? '',
          );
        } else {
          await db.clearAllData(check: (txn) async {
            if ((await txn.query('sync_changes', limit: 1)).isNotEmpty) throw StateError('changed while signing out');
          });
          await db.setLocalMetaSetting('cloud_sync_enabled', 'true');
        }
      });
    } catch (e) {
      debugPrint('Sign-out stopped: $e');
      return (
        signedOut: false,
        unsynced: max(1, await db.getPendingSyncCount()),
        message: 'Signing out stopped before anything was removed. Try again.',
      );
    }
    await settingsProvider.loadSettings();
    return (signedOut: true, unsynced: 0, message: 'Signed out.');
  }

  String _normalizeBaseUrl(String raw) {
    return raw.trim().replaceAll(RegExp(r'/+$'), '').replaceFirst(RegExp(r'/api$'), '');
  }

  Future<void> _persistAuthenticatedSession({
    required SettingsProvider settingsProvider,
    required String userId,
    required String email,
    required String name,
    required String? token,
    required String localHash,
  }) async {
    final db = DatabaseHelper.instance;
    final store = SecureCredentialStore.instance;
    await db.setLocalMetaSetting(_ownerKey, userId);
    await store.writeSecret('auth_local_pass_hash', localHash);
    await store.deleteSecret('auth_pending_secret');
    await db.setLocalMetaSetting('auth_pending_sync', '');
    await settingsProvider.setUserSession(
      userId: userId,
      email: email,
      name: name,
      token: token,
    );
  }

  Map<String, dynamic> _tryDecode(String body) {
    try {
      final res = jsonDecode(body);
      if (res is Map<String, dynamic>) return res;
    } catch (_) {}
    return {};
  }

  Future<({int statusCode, String body})> _postJson(
    Uri uri,
    Map<String, dynamic> payload,
  ) async {
    const headers = {'Content-Type': 'application/json'};
    final encoded = jsonEncode(payload);

    if (customHttpPost != null) {
      return await customHttpPost!(uri, headers, encoded);
    }

    final client = HttpClient();
    client.connectionTimeout = const Duration(seconds: 25);
    try {
      final req = await client.postUrl(uri);
      req.headers.set(HttpHeaders.contentTypeHeader, 'application/json; charset=utf-8');
      req.add(utf8.encode(encoded));
      final res = await req.close().timeout(const Duration(seconds: 60));
      final body = await res.transform(utf8.decoder).join();
      return (statusCode: res.statusCode, body: body);
    } finally {
      client.close(force: true);
    }
  }
}
