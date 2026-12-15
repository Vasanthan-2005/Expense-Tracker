import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../core/database/database_helper.dart';
import '../providers/settings_provider.dart';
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

class AuthService {
  static final AuthService instance = AuthService._internal();
  AuthService._internal();

  @visibleForTesting
  AuthHttpPost? customHttpPost;

  @visibleForTesting
  void resetForTesting() {
    customHttpPost = null;
  }

  /// Simple deterministic salted digest for offline credential fallback
  /// without adding extra external dependencies.
  String hashLocalPassword(String email, String password) {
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
    final hasExistingData = await db.hasExistingLocalUserData();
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

    // Existing upgrading users MUST not be blocked offline: save credentials locally
    // and defer backend registration + full migration push to SyncService.
    final db = DatabaseHelper.instance;
    final provisionalId = 'pending_${DateTime.now().millisecondsSinceEpoch}';
    await db.setLocalMetaSetting('auth_local_pass_hash', hashLocalPassword(email, password));
    await db.setLocalMetaSetting('auth_pending_sync', 'register');
    await db.setLocalMetaSetting('auth_pending_secret', password);
    await db.setLocalMetaSetting('cloud_initial_sync_done', 'false');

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
    final storedEmail = (await db.getSettingValue('auth_email'))?.toLowerCase();
    final storedHash = await db.getSettingValue('auth_local_pass_hash');
    final storedId = await db.getSettingValue('auth_user_id');

    if (storedEmail == email &&
        storedHash != null &&
        storedHash == hashLocalPassword(email, password) &&
        storedId != null &&
        storedId.isNotEmpty) {
      final storedName = (await db.getSettingValue('auth_user_name')) ?? '';
      final storedToken = await db.getSettingValue('auth_token');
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
  Future<bool> completePendingRegistration(String baseUrl) async {
    final db = DatabaseHelper.instance;
    final pendingSync = await db.getSettingValue('auth_pending_sync');
    if (pendingSync != 'register') return true;

    final email = await db.getSettingValue('auth_email');
    final secret = await db.getSettingValue('auth_pending_secret');
    final name = (await db.getSettingValue('auth_user_name')) ?? '';
    if (email == null || email.isEmpty || secret == null || secret.isEmpty) {
      return false;
    }

    final res = await _postJson(
      Uri.parse('$baseUrl/api/auth/register'),
      {
        'email': email,
        'password': secret,
        'name': name,
        'hasExistingData': true,
      },
    );
    final decoded = _tryDecode(res.body);
    if (res.statusCode >= 200 && res.statusCode < 300 && decoded['ok'] == true) {
      final user = decoded['user'] as Map<String, dynamic>;
      final token = decoded['token'] as String? ?? '';
      final userId = user['userId'] as String;
      await db.setLocalMetaSetting('auth_user_id', userId);
      await db.setLocalMetaSetting('auth_token', token);
      await db.setLocalMetaSetting('auth_pending_sync', '');
      await db.setLocalMetaSetting('auth_pending_secret', '');
      return true;
    }

    return false;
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
    await db.setLocalMetaSetting('auth_local_pass_hash', localHash);
    await db.setLocalMetaSetting('auth_pending_sync', '');
    await db.setLocalMetaSetting('auth_pending_secret', '');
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
    client.connectionTimeout = const Duration(seconds: 20);
    try {
      final req = await client.postUrl(uri);
      req.headers.set(HttpHeaders.contentTypeHeader, 'application/json; charset=utf-8');
      req.add(utf8.encode(encoded));
      final res = await req.close().timeout(const Duration(seconds: 45));
      final body = await res.transform(utf8.decoder).join();
      return (statusCode: res.statusCode, body: body);
    } finally {
      client.close(force: true);
    }
  }
}
