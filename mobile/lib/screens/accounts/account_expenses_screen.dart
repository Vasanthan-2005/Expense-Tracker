import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../models/account.dart';
import '../../models/expense.dart';
import '../../providers/account_provider.dart';
import '../../providers/category_provider.dart';
import '../../providers/expense_provider.dart';
import '../../providers/reports_provider.dart';
import '../../providers/settings_provider.dart';
import '../../core/database/database_helper.dart';
import '../../core/utils/currency_formatter.dart';
import '../../core/utils/date_formatter.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/expense_tile.dart';
import '../expense/add_edit_expense_modal.dart';

abstract class _AccountHistoryListItem {}

class _DateHeaderItem extends _AccountHistoryListItem {
  final String dateHeader;
  final int totalPaise;
  _DateHeaderItem(this.dateHeader, this.totalPaise);
}

class _ExpenseEntryItem extends _AccountHistoryListItem {
  final Expense expense;
  _ExpenseEntryItem(this.expense);
}

class AccountExpensesScreen extends StatefulWidget {
  final Account account;

  const AccountExpensesScreen({
    super.key,
    required this.account,
  });

  static Future<void> show(BuildContext context, Account account) async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (ctx) => AccountExpensesScreen(account: account),
      ),
    );
  }

  @override
  State<AccountExpensesScreen> createState() => _AccountExpensesScreenState();
}

class _AccountExpensesScreenState extends State<AccountExpensesScreen> {
  final TextEditingController _searchController = TextEditingController();
  bool _isSearchVisible = false;

  bool _isLoading = true;
  List<Expense> _expenses = [];

  // Filter mode: by month (default) or all time
  bool _isAllTime = false;
  DateTime _selectedMonth = DateTime(DateTime.now().year, DateTime.now().month, 1);

  @override
  void initState() {
    super.initState();
    _searchController.addListener(() {
      _loadExpenses();
    });
    _loadExpenses();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadExpenses() async {
    if (!mounted) return;
    setState(() {
      _isLoading = true;
    });

    try {
      DateTime? startDate;
      DateTime? endDate;

      if (!_isAllTime) {
        startDate = DateTime(_selectedMonth.year, _selectedMonth.month, 1);
        final lastDay = DateTime(_selectedMonth.year, _selectedMonth.month + 1, 0).day;
        endDate = DateTime(_selectedMonth.year, _selectedMonth.month, lastDay, 23, 59, 59);
      }

      final query = _searchController.text.trim();
      final results = await DatabaseHelper.instance.getExpenses(
        accountId: widget.account.id,
        searchQuery: query.isNotEmpty ? query : null,
        startDate: startDate,
        endDate: endDate,
        oldestFirst: false,
      );

      if (mounted) {
        setState(() {
          _expenses = results;
          _isLoading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isLoading = false;
        });
      }
    }
  }

  void _previousMonth() {
    setState(() {
      _isAllTime = false;
      _selectedMonth = DateTime(_selectedMonth.year, _selectedMonth.month - 1, 1);
    });
    _loadExpenses();
  }

  void _nextMonth() {
    final now = DateTime.now();
    final next = DateTime(_selectedMonth.year, _selectedMonth.month + 1, 1);
    if (!next.isAfter(DateTime(now.year, now.month, 1))) {
      setState(() {
        _isAllTime = false;
        _selectedMonth = next;
      });
      _loadExpenses();
    }
  }

  void _toggleAllTime() {
    setState(() {
      _isAllTime = !_isAllTime;
    });
    _loadExpenses();
  }

  String _formatHeaderDate(DateTime date) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final target = DateTime(date.year, date.month, date.day);
    final diff = today.difference(target).inDays;

    if (diff == 0) {
      return 'Today • ${DateFormatter.formatRelativeDate(date)}';
    } else if (diff == 1) {
      return 'Yesterday • ${DateFormatter.formatRelativeDate(date)}';
    }
    return DateFormatter.formatRelativeDate(date);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final settings = context.watch<SettingsProvider>();
    final accountProvider = context.watch<AccountProvider>();
    final categoryProvider = context.watch<CategoryProvider>();
    final currency = settings.currencySymbol;

    // Get up-to-date account details from provider
    final liveAccount = accountProvider.accounts.cast<Account?>().firstWhere(
      (a) => a?.id == widget.account.id,
      orElse: () => widget.account,
    ) ?? widget.account;

    final liveBalancePaise = accountProvider.getAccountBalancePaise(liveAccount.id!);
    final accountColor = Color(liveAccount.colorValue);

    final now = DateTime.now();
    final isCurrentMonth = _selectedMonth.year == now.year && _selectedMonth.month == now.month;

    // Calculate total spent in currently selected period
    final totalSpentPaise = _expenses.fold<int>(0, (sum, e) => sum + e.amountMinorUnits);

    // Group expenses date-wise for lazy ListView
    final List<_AccountHistoryListItem> flatItems = [];
    final Map<String, List<Expense>> grouped = {};
    for (final exp in _expenses) {
      final dateKey = _formatHeaderDate(exp.date);
      grouped.putIfAbsent(dateKey, () => []).add(exp);
    }

    grouped.forEach((dateHeader, dayExpenses) {
      final dayTotal = dayExpenses.fold<int>(0, (sum, e) => sum + e.amountMinorUnits);
      flatItems.add(_DateHeaderItem(dateHeader, dayTotal));
      for (final exp in dayExpenses) {
        flatItems.add(_ExpenseEntryItem(exp));
      }
    });

    return Scaffold(
      appBar: AppBar(
        title: _isSearchVisible
            ? TextField(
                controller: _searchController,
                autofocus: true,
                decoration: const InputDecoration(
                  hintText: 'Search note or category...',
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                  fillColor: Colors.transparent,
                ),
              )
            : Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(6),
                    decoration: BoxDecoration(
                      color: accountColor.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Icon(liveAccount.iconData, color: accountColor, size: 20),
                  ),
                  const SizedBox(width: 10),
                  Flexible(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          liveAccount.name,
                          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                        ),
                        Text(
                          'Expense History',
                          style: TextStyle(
                            fontSize: 11,
                            color: theme.textTheme.bodySmall?.color?.withValues(alpha: 0.75),
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
        actions: [
          IconButton(
            icon: Icon(_isSearchVisible ? Icons.close : Icons.search),
            tooltip: _isSearchVisible ? 'Close Search' : 'Search Expenses',
            onPressed: () {
              setState(() {
                if (_isSearchVisible) {
                  _searchController.clear();
                  _isSearchVisible = false;
                } else {
                  _isSearchVisible = true;
                }
              });
            },
          ),
          IconButton(
            icon: const Icon(Icons.add_rounded),
            tooltip: 'Add Expense',
            onPressed: () async {
              await AddEditExpenseModal.show(context, initialAccountId: liveAccount.id);
              _loadExpenses();
            },
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            // Top Account Summary Card
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
              child: Card(
                elevation: 0,
                color: accountColor.withValues(alpha: 0.08),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                  side: BorderSide(color: accountColor.withValues(alpha: 0.3)),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  _isAllTime
                                      ? 'Total Spent (All Time)'
                                      : 'Spent in ${DateFormatter.formatMonthYear(_selectedMonth)}',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: theme.textTheme.bodySmall?.color?.withValues(alpha: 0.8),
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  CurrencyFormatter.formatPaise(totalSpentPaise, symbol: currency),
                                  style: TextStyle(
                                    fontSize: 20,
                                    fontWeight: FontWeight.bold,
                                    color: theme.colorScheme.onSurface,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 12),
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Text(
                                liveAccount.isCreditCard ? 'Outstanding Bill' : 'Live Balance',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: theme.textTheme.bodySmall?.color?.withValues(alpha: 0.8),
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                CurrencyFormatter.formatPaise(liveBalancePaise, symbol: currency),
                                style: TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.bold,
                                  color: liveAccount.isCreditCard
                                      ? (liveBalancePaise > 0 ? const Color(0xFFF59E0B) : const Color(0xFF10B981))
                                      : (liveBalancePaise >= 0 ? accountColor : theme.colorScheme.error),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Icon(Icons.receipt_rounded, size: 14, color: accountColor),
                          const SizedBox(width: 6),
                          Text(
                            '${_expenses.length} transaction${_expenses.length == 1 ? "" : "s"} recorded',
                            style: TextStyle(
                              fontSize: 12,
                              color: theme.textTheme.bodySmall?.color,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          const Spacer(),
                          if (liveAccount.isCreditCard)
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                              decoration: BoxDecoration(
                                color: const Color(0xFFF59E0B).withValues(alpha: 0.2),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: const Text(
                                'CREDIT CARD',
                                style: TextStyle(
                                  fontSize: 10,
                                  fontWeight: FontWeight.bold,
                                  color: Color(0xFFF59E0B),
                                ),
                              ),
                            )
                          else if (liveAccount.isDefault)
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                              decoration: BoxDecoration(
                                color: accountColor.withValues(alpha: 0.2),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Text(
                                'DEFAULT',
                                style: TextStyle(
                                  fontSize: 10,
                                  fontWeight: FontWeight.bold,
                                  color: accountColor,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),

            // Period Selector & All-Time Filter Bar
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Container(
                height: 40,
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: theme.cardColor,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: theme.dividerColor.withValues(alpha: 0.5)),
                ),
                child: Row(
                  children: [
                    IconButton(
                      icon: const Icon(Icons.chevron_left_rounded, size: 20),
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                      tooltip: 'Previous Month',
                      onPressed: _previousMonth,
                    ),
                    Expanded(
                      child: Center(
                        child: Text(
                          _isAllTime ? 'All Time' : DateFormatter.formatMonthYear(_selectedMonth),
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 13,
                            color: _isAllTime ? theme.colorScheme.primary : theme.textTheme.titleMedium?.color,
                          ),
                        ),
                      ),
                    ),
                    IconButton(
                      icon: Icon(
                        Icons.chevron_right_rounded,
                        size: 20,
                        color: (!_isAllTime && isCurrentMonth) ? theme.disabledColor : null,
                      ),
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                      tooltip: 'Next Month',
                      onPressed: (!_isAllTime && isCurrentMonth) ? null : _nextMonth,
                    ),
                    const VerticalDivider(width: 16, indent: 8, endIndent: 8),
                    InkWell(
                      onTap: _toggleAllTime,
                      borderRadius: BorderRadius.circular(10),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          color: _isAllTime ? theme.colorScheme.primary : theme.dividerColor.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          'All Time',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                            color: _isAllTime ? Colors.white : theme.textTheme.bodyMedium?.color,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),

            const SizedBox(height: 6),

            // Date-wise Grouped Expenses List
            Expanded(
              child: _isLoading
                  ? const Center(child: CircularProgressIndicator())
                  : flatItems.isEmpty
                      ? EmptyStateWidget(
                          title: 'No Expenses Found',
                          description: _searchController.text.isNotEmpty
                              ? 'No expense matches "${_searchController.text}" for ${liveAccount.name}.'
                              : (_isAllTime
                                  ? 'No expenses have been recorded for ${liveAccount.name}.'
                                  : 'No expenses recorded in ${DateFormatter.formatMonthYear(_selectedMonth)} for ${liveAccount.name}.'),
                          actionLabel: _searchController.text.isNotEmpty ? 'Clear Search' : 'Add Expense',
                          onAction: () {
                            if (_searchController.text.isNotEmpty) {
                              _searchController.clear();
                            } else {
                              AddEditExpenseModal.show(context, initialAccountId: liveAccount.id);
                            }
                          },
                        )
                      : ListView.builder(
                          padding: const EdgeInsets.fromLTRB(16, 4, 16, 80),
                          itemCount: flatItems.length,
                          itemBuilder: (ctx, idx) {
                            final item = flatItems[idx];

                            if (item is _DateHeaderItem) {
                              return Padding(
                                padding: const EdgeInsets.fromLTRB(4, 16, 4, 8),
                                child: Row(
                                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                  children: [
                                    Expanded(
                                      child: Row(
                                        children: [
                                          Icon(
                                            Icons.calendar_today_rounded,
                                            size: 14,
                                            color: theme.colorScheme.primary,
                                          ),
                                          const SizedBox(width: 6),
                                          Expanded(
                                            child: Text(
                                              item.dateHeader,
                                              style: theme.textTheme.titleSmall?.copyWith(
                                                fontWeight: FontWeight.bold,
                                                color: theme.colorScheme.primary,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Text(
                                      CurrencyFormatter.formatPaise(item.totalPaise, symbol: currency),
                                      style: theme.textTheme.bodySmall?.copyWith(
                                        fontWeight: FontWeight.bold,
                                        color: theme.textTheme.bodySmall?.color?.withValues(alpha: 0.8),
                                      ),
                                    ),
                                  ],
                                ),
                              );
                            } else if (item is _ExpenseEntryItem) {
                              final exp = item.expense;
                              final category = categoryProvider.getCategoryById(exp.categoryId);

                              return Padding(
                                padding: const EdgeInsets.only(bottom: 8),
                                child: ExpenseTile(
                                  key: ValueKey('acc_expense_${exp.id}'),
                                  expense: exp,
                                  category: category,
                                  currencySymbol: currency,
                                  onTap: () async {
                                    await AddEditExpenseModal.show(context, existingExpense: exp);
                                    _loadExpenses();
                                  },
                                  onDelete: () async {
                                    final expProv = context.read<ExpenseProvider>();
                                    final accProv = context.read<AccountProvider>();
                                    final catProv = context.read<CategoryProvider>();
                                    final setProv = context.read<SettingsProvider>();
                                    final repProv = context.read<ReportsProvider>();
                                    final messenger = ScaffoldMessenger.of(context);

                                    await expProv.deleteExpense(exp.id!);
                                    await accProv.refreshAccounts();
                                    await catProv.refreshCategorySpent();
                                    repProv.loadReportSummary(
                                      categories: catProv.allCategories.isNotEmpty
                                          ? catProv.allCategories
                                          : catProv.categories,
                                      currencySymbol: setProv.currencySymbol,
                                      showLoadingIndicator: false,
                                    );

                                    if (mounted) {
                                      _loadExpenses();
                                      messenger.showSnackBar(
                                        const SnackBar(
                                          content: Text('Expense deleted successfully.'),
                                          duration: Duration(seconds: 2),
                                        ),
                                      );
                                    }
                                  },
                                ),
                              );
                            }
                            return const SizedBox.shrink();
                          },
                        ),
            ),
          ],
        ),
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () async {
          await AddEditExpenseModal.show(context, initialAccountId: liveAccount.id);
          _loadExpenses();
        },
        icon: const Icon(Icons.add_rounded, size: 24),
        label: const Text(
          'Add Expense',
          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
        ),
      ),
    );
  }
}

