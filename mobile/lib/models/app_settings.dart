enum AppThemeOption {
  dark,
  pitchBlack,
  light,
  emerald,
}

class AppSettings {
  static const String defaultBackendUrl = String.fromEnvironment(
    'API_BASE_URL',
    defaultValue: 'http://10.0.2.2:5000',
  );

  final AppThemeOption themeOption;
  final String currencySymbol;
  final bool isFloatingBubbleEnabled;
  final bool isAccountsSectionEnabled;
  final String accountDisplayMode; // 'balance' or 'spendings'
  final int? lastCategoryId;
  final String exportFolderPath;
  final int? overallMonthlyBudgetPaise;
  final String? lastCelebratedMonth;
  final bool isCelebrationEnabled;
  final String celebrationMode; // 'all_reviews' or 'positive_only'

  // Quick Credit buttons
  final int? salaryCreditAmountPaise;
  final bool isSalaryCreditEnabled;
  final int? monthlyExpenseAmountPaise;
  final bool isMonthlyExpenseEnabled;

  // Offline-first background cloud sync
  final String backendUrl;
  final bool isCloudSyncEnabled;
  final String? lastSyncAt;

  const AppSettings({
    this.themeOption = AppThemeOption.dark,
    this.currencySymbol = '₹',
    this.isFloatingBubbleEnabled = false,
    this.isAccountsSectionEnabled = true,
    this.accountDisplayMode = 'balance',
    this.lastCategoryId,
    this.exportFolderPath = 'Download/expense-reports',
    this.overallMonthlyBudgetPaise,
    this.lastCelebratedMonth,
    this.isCelebrationEnabled = true,
    this.celebrationMode = 'all_reviews',
    this.salaryCreditAmountPaise,
    this.isSalaryCreditEnabled = true,
    this.monthlyExpenseAmountPaise,
    this.isMonthlyExpenseEnabled = true,
    this.backendUrl = defaultBackendUrl,
    this.isCloudSyncEnabled = true,
    this.lastSyncAt,
  });

  double get overallMonthlyBudgetDouble => (overallMonthlyBudgetPaise ?? 0) / 100.0;
  bool get isOverallBudgetSet => overallMonthlyBudgetPaise != null && overallMonthlyBudgetPaise! > 0;
  bool get isPositiveOnlyCelebration => celebrationMode == 'positive_only';
  bool get isAccountSpendingsMode => accountDisplayMode == 'spendings';
  double get salaryCreditAmountDouble => (salaryCreditAmountPaise ?? 0) / 100.0;
  bool get isSalaryCreditAmountSet => salaryCreditAmountPaise != null && salaryCreditAmountPaise! > 0;
  double get monthlyExpenseAmountDouble => (monthlyExpenseAmountPaise ?? 0) / 100.0;
  bool get isMonthlyExpenseAmountSet => monthlyExpenseAmountPaise != null && monthlyExpenseAmountPaise! > 0;

  AppSettings copyWith({
    AppThemeOption? themeOption,
    String? currencySymbol,
    bool? isFloatingBubbleEnabled,
    bool? isAccountsSectionEnabled,
    String? accountDisplayMode,
    int? lastCategoryId,
    String? exportFolderPath,
    int? overallMonthlyBudgetPaise,
    bool resetOverallMonthlyBudget = false,
    String? lastCelebratedMonth,
    bool? isCelebrationEnabled,
    String? celebrationMode,
    int? salaryCreditAmountPaise,
    bool resetSalaryCreditAmount = false,
    bool? isSalaryCreditEnabled,
    int? monthlyExpenseAmountPaise,
    bool resetMonthlyExpenseAmount = false,
    bool? isMonthlyExpenseEnabled,
    String? backendUrl,
    bool? isCloudSyncEnabled,
    String? lastSyncAt,
  }) {
    return AppSettings(
      themeOption: themeOption ?? this.themeOption,
      currencySymbol: currencySymbol ?? this.currencySymbol,
      isFloatingBubbleEnabled: isFloatingBubbleEnabled ?? this.isFloatingBubbleEnabled,
      isAccountsSectionEnabled: isAccountsSectionEnabled ?? this.isAccountsSectionEnabled,
      accountDisplayMode: accountDisplayMode ?? this.accountDisplayMode,
      lastCategoryId: lastCategoryId ?? this.lastCategoryId,
      exportFolderPath: exportFolderPath ?? this.exportFolderPath,
      overallMonthlyBudgetPaise: resetOverallMonthlyBudget
          ? null
          : (overallMonthlyBudgetPaise ?? this.overallMonthlyBudgetPaise),
      lastCelebratedMonth: lastCelebratedMonth ?? this.lastCelebratedMonth,
      isCelebrationEnabled: isCelebrationEnabled ?? this.isCelebrationEnabled,
      celebrationMode: celebrationMode ?? this.celebrationMode,
      salaryCreditAmountPaise: resetSalaryCreditAmount
          ? null
          : (salaryCreditAmountPaise ?? this.salaryCreditAmountPaise),
      isSalaryCreditEnabled: isSalaryCreditEnabled ?? this.isSalaryCreditEnabled,
      monthlyExpenseAmountPaise: resetMonthlyExpenseAmount
          ? null
          : (monthlyExpenseAmountPaise ?? this.monthlyExpenseAmountPaise),
      isMonthlyExpenseEnabled: isMonthlyExpenseEnabled ?? this.isMonthlyExpenseEnabled,
      backendUrl: backendUrl ?? this.backendUrl,
      isCloudSyncEnabled: isCloudSyncEnabled ?? this.isCloudSyncEnabled,
      lastSyncAt: lastSyncAt ?? this.lastSyncAt,
    );
  }

  Map<String, String> toMap() {
    return {
      'theme_mode': themeOption.name,
      'currency_symbol': currencySymbol,
      'floating_bubble_enabled': isFloatingBubbleEnabled ? 'true' : 'false',
      'accounts_section_enabled': isAccountsSectionEnabled ? 'true' : 'false',
      'account_display_mode': accountDisplayMode,
      'last_category_id': lastCategoryId?.toString() ?? '',
      'export_folder_path': exportFolderPath,
      'overall_monthly_budget': overallMonthlyBudgetPaise?.toString() ?? '',
      'last_celebrated_month': lastCelebratedMonth ?? '',
      'celebration_enabled': isCelebrationEnabled ? 'true' : 'false',
      'celebration_mode': celebrationMode,
      'salary_credit_amount': salaryCreditAmountPaise?.toString() ?? '',
      'salary_credit_enabled': isSalaryCreditEnabled ? 'true' : 'false',
      'monthly_expense_amount': monthlyExpenseAmountPaise?.toString() ?? '',
      'monthly_expense_enabled': isMonthlyExpenseEnabled ? 'true' : 'false',
      'backend_api_url': backendUrl,
      'cloud_sync_enabled': isCloudSyncEnabled ? 'true' : 'false',
    };
  }

  factory AppSettings.fromMap(Map<String, String> map) {
    AppThemeOption option;
    switch (map['theme_mode']) {
      case 'pitchBlack':
      case 'pitch_black':
        option = AppThemeOption.pitchBlack;
        break;
      case 'light':
        option = AppThemeOption.light;
        break;
      case 'emerald':
        option = AppThemeOption.emerald;
        break;
      case 'dark':
      default:
        option = AppThemeOption.dark;
    }

    final categoryIdStr = map['last_category_id'];
    final categoryId = (categoryIdStr != null && categoryIdStr.isNotEmpty)
        ? int.tryParse(categoryIdStr)
        : null;

    final overallBudgetStr = map['overall_monthly_budget'];
    final overallBudgetPaise = (overallBudgetStr != null && overallBudgetStr.isNotEmpty)
        ? int.tryParse(overallBudgetStr)
        : null;

    final lastCelebrated = map['last_celebrated_month'];
    final accountsEnabled = map['accounts_section_enabled'] != 'false';
    final celebrationEnabled = map['celebration_enabled'] != 'false';
    final celebrationMode = map['celebration_mode'] ?? 'all_reviews';

    final salaryCreditStr = map['salary_credit_amount'];
    final salaryCreditPaise = (salaryCreditStr != null && salaryCreditStr.isNotEmpty)
        ? int.tryParse(salaryCreditStr)
        : null;

    final monthlyExpenseStr = map['monthly_expense_amount'];
    final monthlyExpensePaise = (monthlyExpenseStr != null && monthlyExpenseStr.isNotEmpty)
        ? int.tryParse(monthlyExpenseStr)
        : null;

    final rawExportPath = map['export_folder_path'];
    final exportPath = (rawExportPath == null || rawExportPath.isEmpty || rawExportPath == 'et_app_export')
        ? 'Download/expense-reports'
        : rawExportPath;

    final rawBackendUrl = map['backend_api_url'];
    final backendUrl = (rawBackendUrl == null || rawBackendUrl.trim().isEmpty)
        ? defaultBackendUrl
        : rawBackendUrl.trim();
    final cloudSyncEnabled = map['cloud_sync_enabled'] != 'false';
    final lastSync = map['cloud_last_sync_at'];

    return AppSettings(
      themeOption: option,
      currencySymbol: map['currency_symbol'] ?? '₹',
      isFloatingBubbleEnabled: map['floating_bubble_enabled'] == 'true',
      isAccountsSectionEnabled: accountsEnabled,
      accountDisplayMode: map['account_display_mode'] ?? 'balance',
      lastCategoryId: categoryId,
      exportFolderPath: exportPath,
      overallMonthlyBudgetPaise: overallBudgetPaise,
      lastCelebratedMonth: (lastCelebrated != null && lastCelebrated.isNotEmpty) ? lastCelebrated : null,
      isCelebrationEnabled: celebrationEnabled,
      celebrationMode: celebrationMode,
      salaryCreditAmountPaise: salaryCreditPaise,
      isSalaryCreditEnabled: map['salary_credit_enabled'] != 'false',
      monthlyExpenseAmountPaise: monthlyExpensePaise,
      isMonthlyExpenseEnabled: map['monthly_expense_enabled'] != 'false',
      backendUrl: backendUrl,
      isCloudSyncEnabled: cloudSyncEnabled,
      lastSyncAt: (lastSync != null && lastSync.isNotEmpty) ? lastSync : null,
    );
  }
}
