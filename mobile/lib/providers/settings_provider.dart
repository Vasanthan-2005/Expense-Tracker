import 'package:flutter/foundation.dart';

import '../models/app_settings.dart';
import '../core/database/database_helper.dart';
import '../services/native_bubble_service.dart';
import '../services/secure_credential_store.dart';
import '../services/sync_service.dart';

class SettingsProvider with ChangeNotifier {
  bool _isDisposed = false;
  AppSettings _settings = const AppSettings();
  bool _isLoading = false;
  bool _hasLoadedOnce = false;

  @override
  void dispose() {
    _isDisposed = true;
    super.dispose();
  }

  @override
  void notifyListeners() {
    if (!_isDisposed) {
      super.notifyListeners();
    }
  }

  AppSettings get settings => _settings;
  AppThemeOption get themeOption => _settings.themeOption;
  String get currencySymbol => _settings.currencySymbol;
  bool get isFloatingBubbleEnabled => _settings.isFloatingBubbleEnabled;
  bool get isAccountsSectionEnabled => _settings.isAccountsSectionEnabled;
  String get accountDisplayMode => _settings.accountDisplayMode;
  bool get isAccountSpendingsMode => _settings.isAccountSpendingsMode;
  int? get lastCategoryId => _settings.lastCategoryId;
  String get exportFolderPath => _settings.exportFolderPath;
  int? get overallMonthlyBudgetPaise => _settings.overallMonthlyBudgetPaise;
  double get overallMonthlyBudgetDouble => _settings.overallMonthlyBudgetDouble;
  bool get isOverallBudgetSet => _settings.isOverallBudgetSet;
  String? get lastCelebratedMonth => _settings.lastCelebratedMonth;
  bool get isCelebrationEnabled => _settings.isCelebrationEnabled;
  String get celebrationMode => _settings.celebrationMode;
  bool get isPositiveOnlyCelebration => _settings.isPositiveOnlyCelebration;
  bool get isLoading => _isLoading;

  // Quick Credit getters
  int? get salaryCreditAmountPaise => _settings.salaryCreditAmountPaise;
  bool get isSalaryCreditEnabled => _settings.isSalaryCreditEnabled;
  bool get isSalaryCreditAmountSet => _settings.isSalaryCreditAmountSet;
  double get salaryCreditAmountDouble => _settings.salaryCreditAmountDouble;
  int? get monthlyExpenseAmountPaise => _settings.monthlyExpenseAmountPaise;
  bool get isMonthlyExpenseEnabled => _settings.isMonthlyExpenseEnabled;
  bool get isMonthlyExpenseAmountSet => _settings.isMonthlyExpenseAmountSet;
  double get monthlyExpenseAmountDouble => _settings.monthlyExpenseAmountDouble;

  // Cloud sync & Auth getters
  String get backendUrl => _settings.backendUrl;
  bool get isCloudSyncEnabled => _settings.isCloudSyncEnabled;
  String? get lastSyncAt => _settings.lastSyncAt;
  bool get hasLoadedOnce => _hasLoadedOnce;
  bool get isAuthenticated => _settings.isAuthenticated;
  String? get authUserId => _settings.authUserId;
  String? get authEmail => _settings.authEmail;
  String? get authUserName => _settings.authUserName;
  String? get authToken => _settings.authToken;

  SettingsProvider() {
    loadSettings();
  }

  Future<void> loadSettings() async {
    _isLoading = true;
    notifyListeners();

    try {
      _settings = await DatabaseHelper.instance.getSettings();
      await NativeBubbleService.updateTheme(_settings.themeOption.name);
      await NativeBubbleService.updateCurrency(_settings.currencySymbol);
      if (_settings.isFloatingBubbleEnabled) {
        final granted = await NativeBubbleService.checkPermission();
        if (granted) {
          await NativeBubbleService.startBubble();
        } else {
          await NativeBubbleService.stopBubble();
        }
      } else {
        await NativeBubbleService.stopBubble();
      }
    } catch (e) {
      debugPrint('Error loading settings: $e');
    } finally {
      _isLoading = false;
      _hasLoadedOnce = true;
      notifyListeners();
    }
  }

  Future<void> checkAndSyncBubbleState() async {
    if (_settings.isFloatingBubbleEnabled) {
      final granted = await NativeBubbleService.checkPermission();
      if (granted) {
        await NativeBubbleService.startBubble();
      } else {
        await NativeBubbleService.stopBubble();
      }
    } else {
      await NativeBubbleService.stopBubble();
    }
  }

  Future<void> setThemeOption(AppThemeOption option) async {
    _settings = _settings.copyWith(themeOption: option);
    notifyListeners();
    await DatabaseHelper.instance.updateSetting('theme_mode', option.name);
    await NativeBubbleService.updateTheme(option.name);
  }

  Future<void> setCurrencySymbol(String symbol) async {
    _settings = _settings.copyWith(currencySymbol: symbol);
    notifyListeners();
    await DatabaseHelper.instance.updateSetting('currency_symbol', symbol);
    await NativeBubbleService.updateCurrency(symbol);
  }

  Future<void> setAccountsSectionEnabled(bool enabled) async {
    _settings = _settings.copyWith(isAccountsSectionEnabled: enabled);
    notifyListeners();
    await DatabaseHelper.instance.updateSetting('accounts_section_enabled', enabled ? 'true' : 'false');
  }

  Future<void> setAccountDisplayMode(String mode) async {
    _settings = _settings.copyWith(accountDisplayMode: mode);
    notifyListeners();
    await DatabaseHelper.instance.updateSetting('account_display_mode', mode);
  }

  Future<void> setFloatingBubbleEnabled(bool enabled) async {
    if (enabled) {
      final granted = await NativeBubbleService.checkPermission();
      if (!granted) {
        await NativeBubbleService.requestPermission();
        final recheck = await NativeBubbleService.checkPermission();
        if (!recheck) {
          _settings = _settings.copyWith(isFloatingBubbleEnabled: false);
          notifyListeners();
          await DatabaseHelper.instance.updateSetting('floating_bubble_enabled', 'false');
          await NativeBubbleService.stopBubble();
          return;
        }
      }
      _settings = _settings.copyWith(isFloatingBubbleEnabled: true);
      notifyListeners();
      await DatabaseHelper.instance.updateSetting('floating_bubble_enabled', 'true');
      await NativeBubbleService.startBubble();
    } else {
      _settings = _settings.copyWith(isFloatingBubbleEnabled: false);
      notifyListeners();
      await DatabaseHelper.instance.updateSetting('floating_bubble_enabled', 'false');
      await NativeBubbleService.stopBubble();
    }
  }

  Future<void> setLastCategoryId(int categoryId) async {
    _settings = _settings.copyWith(lastCategoryId: categoryId);
    notifyListeners();
    await DatabaseHelper.instance.updateSetting('last_category_id', categoryId.toString());
  }

  Future<void> setExportFolderPath(String path) async {
    final trimmed = path.trim();
    final cleanPath = (trimmed.isEmpty || trimmed == 'et_app_export') ? 'Download/expense-reports' : trimmed;
    _settings = _settings.copyWith(exportFolderPath: cleanPath);
    notifyListeners();
    await DatabaseHelper.instance.updateSetting('export_folder_path', cleanPath);
  }

  Future<void> setOverallMonthlyBudget(int? budgetPaise) async {
    _settings = _settings.copyWith(
      overallMonthlyBudgetPaise: budgetPaise,
      resetOverallMonthlyBudget: budgetPaise == null,
    );
    notifyListeners();
    await DatabaseHelper.instance.updateSetting('overall_monthly_budget', budgetPaise?.toString() ?? '');
  }

  Future<void> setLastCelebratedMonth(String yearMonth) async {
    _settings = _settings.copyWith(lastCelebratedMonth: yearMonth);
    notifyListeners();
    await DatabaseHelper.instance.updateSetting('last_celebrated_month', yearMonth);
  }

  Future<void> setCelebrationEnabled(bool enabled) async {
    _settings = _settings.copyWith(isCelebrationEnabled: enabled);
    notifyListeners();
    await DatabaseHelper.instance.updateSetting('celebration_enabled', enabled ? 'true' : 'false');
  }

  Future<void> setCelebrationMode(String mode) async {
    _settings = _settings.copyWith(celebrationMode: mode);
    notifyListeners();
    await DatabaseHelper.instance.updateSetting('celebration_mode', mode);
  }

  Future<void> setSalaryCreditAmount(int? amountPaise) async {
    _settings = _settings.copyWith(
      salaryCreditAmountPaise: amountPaise,
      resetSalaryCreditAmount: amountPaise == null,
    );
    notifyListeners();
    await DatabaseHelper.instance.updateSetting('salary_credit_amount', amountPaise?.toString() ?? '');
  }

  Future<void> setSalaryCreditEnabled(bool enabled) async {
    _settings = _settings.copyWith(isSalaryCreditEnabled: enabled);
    notifyListeners();
    await DatabaseHelper.instance.updateSetting('salary_credit_enabled', enabled ? 'true' : 'false');
  }

  Future<void> setMonthlyExpenseAmount(int? amountPaise) async {
    _settings = _settings.copyWith(
      monthlyExpenseAmountPaise: amountPaise,
      resetMonthlyExpenseAmount: amountPaise == null,
    );
    notifyListeners();
    await DatabaseHelper.instance.updateSetting('monthly_expense_amount', amountPaise?.toString() ?? '');
  }

  Future<void> setMonthlyExpenseEnabled(bool enabled) async {
    _settings = _settings.copyWith(isMonthlyExpenseEnabled: enabled);
    notifyListeners();
    await DatabaseHelper.instance.updateSetting('monthly_expense_enabled', enabled ? 'true' : 'false');
  }

  /// Validates a backend URL; returns an error message or null when acceptable.
  /// Release builds require HTTPS (cleartext traffic is disabled on Android).
  static String? validateBackendUrl(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
      return 'Enter a full URL, e.g. https://api.example.com';
    }
    if (uri.scheme == 'https') return null;
    if (uri.scheme == 'http' && !kReleaseMode) return null;
    return 'The server URL must start with https://';
  }

  /// Saves the backend URL. Returns an error message (and saves nothing) if invalid.
  Future<String?> setBackendUrl(String url) async {
    final trimmed = url.trim().replaceAll(RegExp(r'/+$'), '').replaceFirst(RegExp(r'/api$'), '');
    final cleanUrl = trimmed.isEmpty ? AppSettings.defaultBackendUrl : trimmed;
    final error = validateBackendUrl(cleanUrl);
    if (error != null) return error;
    _settings = _settings.copyWith(backendUrl: cleanUrl);
    notifyListeners();
    await DatabaseHelper.instance.setLocalMetaSetting('backend_api_url', cleanUrl);
    return null;
  }

  Future<void> setCloudSyncEnabled(bool enabled) async {
    _settings = _settings.copyWith(isCloudSyncEnabled: enabled);
    notifyListeners();
    await DatabaseHelper.instance.setLocalMetaSetting('cloud_sync_enabled', enabled ? 'true' : 'false');
  }

  Future<void> setUserSession({
    required String userId,
    required String email,
    String name = '',
    String? token,
  }) async {
    _settings = _settings.copyWith(
      authUserId: userId,
      authEmail: email,
      authUserName: name,
      authToken: token,
    );
    _hasLoadedOnce = true;
    notifyListeners();
    final db = DatabaseHelper.instance;
    await db.setLocalMetaSetting('auth_user_id', userId);
    await db.setLocalMetaSetting('auth_email', email);
    await db.setLocalMetaSetting('auth_user_name', name);
    await SecureCredentialStore.instance.writeSecret('auth_token', token);
    SyncService.instance.onSessionUpdated();
  }

  Future<void> clearUserSession() async {
    final db = DatabaseHelper.instance;
    // Remember who owns the local data (installs from before ownership tracking
    // may not have it yet) so another account can't sign in and absorb it.
    final currentUserId = _settings.authUserId;
    final owner = await db.getSettingValue('auth_owner_user_id');
    if ((owner == null || owner.isEmpty) && currentUserId != null && currentUserId.isNotEmpty) {
      await db.setLocalMetaSetting('auth_owner_user_id', currentUserId);
    }
    _settings = _settings.copyWith(clearAuth: true);
    notifyListeners();
    await db.setLocalMetaSetting('auth_user_id', '');
    await db.setLocalMetaSetting('auth_email', '');
    await db.setLocalMetaSetting('auth_user_name', '');
    await SecureCredentialStore.instance.deleteSecret('auth_token');
    await SecureCredentialStore.instance.deleteSecret('auth_pending_secret');
    await db.setLocalMetaSetting('auth_pending_sync', '');
  }

  Future<void> reloadSettings() async {
    await loadSettings();
  }
}
