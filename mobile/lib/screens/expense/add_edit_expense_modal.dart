import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../models/expense.dart';
import '../../providers/expense_provider.dart';
import '../../providers/category_provider.dart';
import '../../providers/settings_provider.dart';
import '../../providers/reports_provider.dart';
import '../../providers/account_provider.dart';
import '../../core/utils/currency_formatter.dart';
import '../../core/utils/date_formatter.dart';

class _ExpenseEntryDraft {
  final TextEditingController amountController = TextEditingController();
  final TextEditingController noteController = TextEditingController();
  int? categoryId;

  _ExpenseEntryDraft({
    String initialAmount = '',
    String initialNote = '',
    this.categoryId,
  }) {
    if (initialAmount.isNotEmpty) {
      amountController.text = initialAmount;
    }
    if (initialNote.isNotEmpty) {
      noteController.text = initialNote;
    }
  }

  void dispose() {
    amountController.dispose();
    noteController.dispose();
  }
}

class AddEditExpenseModal extends StatefulWidget {
  final Expense? existingExpense;
  final int? initialAccountId;

  const AddEditExpenseModal({super.key, this.existingExpense, this.initialAccountId});

  static Future<void> show(
    BuildContext context, {
    Expense? existingExpense,
    int? initialAccountId,
  }) async {
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => AddEditExpenseModal(
        existingExpense: existingExpense,
        initialAccountId: initialAccountId,
      ),
    );
  }

  @override
  State<AddEditExpenseModal> createState() => _AddEditExpenseModalState();
}

class _AddEditExpenseModalState extends State<AddEditExpenseModal> {
  final _amountController = TextEditingController();
  final _noteController = TextEditingController();
  final FocusNode _amountFocusNode = FocusNode();

  // Multiple entry mode state (only available when adding a new expense)
  bool _isMultipleMode = false;
  final _totalValueController = TextEditingController();
  final FocusNode _totalValueFocusNode = FocusNode();
  final List<_ExpenseEntryDraft> _entries = [];

  int? _selectedCategoryId;
  int? _selectedAccountId;
  DateTime _selectedDate = DateTime.now();
  bool _isSaving = false;

  @override
  void initState() {
    super.initState();
    if (widget.existingExpense != null) {
      final exp = widget.existingExpense!;
      _amountController.text = exp.amountDouble.toStringAsFixed(2);
      _noteController.text = exp.note ?? '';
      _selectedCategoryId = exp.categoryId;
      _selectedAccountId = exp.accountId;
      _selectedDate = exp.date;
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final categories = context.read<CategoryProvider>().categories;
        final accountProvider = context.read<AccountProvider>();

        if (categories.isNotEmpty) {
          _selectedCategoryId = categories.first.id;
          for (final entry in _entries) {
            entry.categoryId ??= _selectedCategoryId;
          }
        }

        final accounts = accountProvider.accounts;
        final defaultAccount = accountProvider.defaultAccount;
        if (widget.initialAccountId != null) {
          _selectedAccountId = widget.initialAccountId;
        } else if (defaultAccount != null) {
          _selectedAccountId = defaultAccount.id;
        } else if (accounts.isNotEmpty) {
          _selectedAccountId = accounts.first.id;
        }

        if (mounted) setState(() {});
      });
    }

    // Explicitly request focus after bottom sheet animation to ensure keyboard always opens
    WidgetsBinding.instance.addPostFrameCallback((_) {
      Future.delayed(const Duration(milliseconds: 150), () {
        if (mounted) {
          if (_isMultipleMode) {
            _totalValueFocusNode.requestFocus();
          } else {
            _amountFocusNode.requestFocus();
          }
        }
      });
    });
  }

  @override
  void dispose() {
    _amountController.dispose();
    _noteController.dispose();
    _amountFocusNode.dispose();
    _totalValueController.dispose();
    _totalValueFocusNode.dispose();
    for (final entry in _entries) {
      entry.dispose();
    }
    super.dispose();
  }

  void _toggleEntryMode(bool multiple) {
    if (_isMultipleMode == multiple) return;
    final categories = context.read<CategoryProvider>().categories;
    final fallbackCatId = _selectedCategoryId ?? (categories.isNotEmpty ? categories.first.id : null);

    setState(() {
      _isMultipleMode = multiple;
      if (multiple) {
        if (_totalValueController.text.trim().isEmpty && _amountController.text.trim().isNotEmpty) {
          _totalValueController.text = _amountController.text.trim();
        }
        if (_entries.isEmpty) {
          _entries.add(
            _ExpenseEntryDraft(
              initialNote: _noteController.text.trim(),
              categoryId: fallbackCatId,
            ),
          );
          _entries.add(
            _ExpenseEntryDraft(
              categoryId: fallbackCatId,
            ),
          );
        }
      } else {
        if (_amountController.text.trim().isEmpty && _totalValueController.text.trim().isNotEmpty) {
          _amountController.text = _totalValueController.text.trim();
        }
      }
    });
  }

  void _addEntryRow() {
    final categories = context.read<CategoryProvider>().categories;
    final fallbackCatId = _selectedCategoryId ?? (categories.isNotEmpty ? categories.first.id : null);
    setState(() {
      _entries.add(_ExpenseEntryDraft(categoryId: fallbackCatId));
    });
  }

  void _removeEntryRow(int index) {
    if (_entries.length <= 1) return;
    setState(() {
      final removed = _entries.removeAt(index);
      removed.dispose();
    });
  }

  int _parsePaiseOrZero(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return 0;
    final val = parseMoneyInput(trimmed);
    if (val == null || val <= 0) return 0;
    return Expense.doubleToMinorUnits(val);
  }

  int get _enteredSumPaise {
    var total = 0;
    for (final entry in _entries) {
      total += _parsePaiseOrZero(entry.amountController.text);
    }
    return total;
  }

  int get _targetTotalPaise => _parsePaiseOrZero(_totalValueController.text);

  Future<void> _saveExpense() async {
    if (_isMultipleMode && widget.existingExpense == null) {
      await _saveMultipleExpenses();
      return;
    }

    final amountText = _amountController.text.trim();
    if (amountText.isEmpty) {
      _showSnackBar('Please enter an expense amount');
      return;
    }

    final doubleAmount = parseMoneyInput(amountText);
    if (doubleAmount == null || doubleAmount <= 0) {
      _showSnackBar('Please enter a valid positive amount');
      return;
    }

    if (_selectedCategoryId == null) {
      _showSnackBar('Please select a category');
      return;
    }

    setState(() {
      _isSaving = true;
    });

    final now = DateTime.now();
    final timeStr = widget.existingExpense?.timeString ?? "${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}";
    final amountPaise = Expense.doubleToMinorUnits(doubleAmount);

    final expense = Expense(
      id: widget.existingExpense?.id,
      amountMinorUnits: amountPaise,
      categoryId: _selectedCategoryId!,
      accountId: _selectedAccountId,
      note: _noteController.text.trim(),
      date: _selectedDate,
      timeString: timeStr,
      createdAt: widget.existingExpense?.createdAt ?? now,
      updatedAt: now,
    );

    try {
      final expenseProvider = context.read<ExpenseProvider>();
      final settingsProvider = context.read<SettingsProvider>();
      final categoryProvider = context.read<CategoryProvider>();
      final reportsProvider = context.read<ReportsProvider>();
      final accountProvider = context.read<AccountProvider>();

      if (widget.existingExpense == null) {
        await expenseProvider.addExpense(expense);
        await settingsProvider.setLastCategoryId(_selectedCategoryId!);
      } else {
        await expenseProvider.updateExpense(expense);
      }

      await accountProvider.refreshAccounts();
      await categoryProvider.refreshCategorySpent();

      final currency = settingsProvider.currencySymbol;
      final selectedCat = categoryProvider.getCategoryById(_selectedCategoryId!);
      String? budgetWarningTitle;
      String? budgetWarningBody;

      if (selectedCat != null && selectedCat.isBudgetSet) {
        final spentPaise = categoryProvider.getCategorySpentPaise(_selectedCategoryId!);
        final budgetPaise = selectedCat.monthlyBudgetPaise!;
        if (budgetPaise > 0 && spentPaise >= budgetPaise) {
          final spentStr = (spentPaise / 100.0).toStringAsFixed(0);
          final budgetStr = (budgetPaise / 100.0).toStringAsFixed(0);
          budgetWarningTitle = 'Monthly Budget Exceeded!';
          budgetWarningBody = 'Spending for "${selectedCat.name}" has reached or exceeded your monthly limit.\n\nCurrent Month Spent: $currency$spentStr\nMonthly Budget Limit: $currency$budgetStr';
        } else if (budgetPaise == 0 && spentPaise > 0) {
          final spentStr = (spentPaise / 100.0).toStringAsFixed(0);
          budgetWarningTitle = 'Zero Budget Alert!';
          budgetWarningBody = 'Spending logged for "${selectedCat.name}" which is configured with a ${currency}0 monthly budget limit.\n\nCurrent Month Spent: $currency$spentStr';
        }
      }

      await reportsProvider.loadReportSummary(
        categories: categoryProvider.allCategories.isNotEmpty
            ? categoryProvider.allCategories
            : categoryProvider.categories,
        currencySymbol: currency,
        showLoadingIndicator: false,
      );

      if (mounted) {
        final navigator = Navigator.of(context);
        navigator.pop();

        if (budgetWarningTitle != null && budgetWarningBody != null) {
          showDialog(
            context: navigator.context,
            builder: (dialogCtx) => AlertDialog(
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
              title: Row(
                children: [
                  const Icon(Icons.warning_amber_rounded, color: Colors.orange, size: 28),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      budgetWarningTitle!,
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ),
                ],
              ),
              content: Text(
                budgetWarningBody!,
                style: const TextStyle(fontSize: 15, height: 1.4),
              ),
              actions: [
                FilledButton(
                  onPressed: () => Navigator.pop(dialogCtx),
                  child: const Text('OK'),
                ),
              ],
            ),
          );
        }
      }
    } catch (e) {
      _showSnackBar('Error saving expense: $e');
    } finally {
      if (mounted) {
        setState(() {
          _isSaving = false;
        });
      }
    }
  }

  Future<void> _saveMultipleExpenses() async {
    final totalText = _totalValueController.text.trim();
    int? targetTotalPaise;
    if (totalText.isNotEmpty) {
      final parsedTotal = parseMoneyInput(totalText);
      if (parsedTotal == null || parsedTotal <= 0) {
        _showSnackBar('Please enter a valid positive Total Value or leave it empty');
        return;
      }
      targetTotalPaise = Expense.doubleToMinorUnits(parsedTotal);
    }

    final categories = context.read<CategoryProvider>().categories;
    final defaultCatId = _selectedCategoryId ?? (categories.isNotEmpty ? categories.first.id : null);

    final parsedItems = <({int amountPaise, int categoryId, String note})>[];
    for (int i = 0; i < _entries.length; i++) {
      final entry = _entries[i];
      final amtText = entry.amountController.text.trim();
      final noteText = entry.noteController.text.trim();

      if (amtText.isEmpty && noteText.isEmpty) {
        continue;
      }

      if (amtText.isEmpty) {
        _showSnackBar('Please enter an amount for Entry #${i + 1}');
        return;
      }

      final parsedAmt = parseMoneyInput(amtText);
      if (parsedAmt == null || parsedAmt <= 0) {
        _showSnackBar('Please enter a valid positive amount for Entry #${i + 1}');
        return;
      }

      final catId = entry.categoryId ?? defaultCatId;
      if (catId == null) {
        _showSnackBar('Please select a category for Entry #${i + 1}');
        return;
      }

      parsedItems.add((
        amountPaise: Expense.doubleToMinorUnits(parsedAmt),
        categoryId: catId,
        note: noteText,
      ));
    }

    if (parsedItems.isEmpty) {
      _showSnackBar('Please enter at least one expense entry');
      return;
    }

    final enteredTotalPaise = parsedItems.fold<int>(0, (sum, item) => sum + item.amountPaise);
    final currency = context.read<SettingsProvider>().currencySymbol;

    if (targetTotalPaise != null && enteredTotalPaise != targetTotalPaise) {
      final diffPaise = targetTotalPaise - enteredTotalPaise;
      final diffLabel = diffPaise > 0
          ? 'Remaining: ${CurrencyFormatter.formatPaise(diffPaise, symbol: currency)}'
          : 'Over by: ${CurrencyFormatter.formatPaise(-diffPaise, symbol: currency)}';

      final proceed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: const Row(
            children: [
              Icon(Icons.balance_rounded, color: Color(0xFFF59E0B)),
              SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Total Value Mismatch',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
          content: Text(
            'Entered entries total ${CurrencyFormatter.formatPaise(enteredTotalPaise, symbol: currency)}, '
            'while Total Value is ${CurrencyFormatter.formatPaise(targetTotalPaise!, symbol: currency)} ($diffLabel).\n\n'
            'Save these ${parsedItems.length} separate entries anyway?',
            style: const TextStyle(fontSize: 14, height: 1.4),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Adjust'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Save Anyway'),
            ),
          ],
        ),
      );
      if (proceed != true || !mounted) return;
    }

    setState(() {
      _isSaving = true;
    });

    final now = DateTime.now();
    final timeStr = "${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}";

    final expensesToSave = <Expense>[];
    for (int i = 0; i < parsedItems.length; i++) {
      final item = parsedItems[i];
      final stamp = now.add(Duration(milliseconds: i));
      expensesToSave.add(
        Expense(
          amountMinorUnits: item.amountPaise,
          categoryId: item.categoryId,
          accountId: _selectedAccountId,
          note: item.note,
          date: _selectedDate,
          timeString: timeStr,
          createdAt: stamp,
          updatedAt: stamp,
        ),
      );
    }

    try {
      final expenseProvider = context.read<ExpenseProvider>();
      final settingsProvider = context.read<SettingsProvider>();
      final categoryProvider = context.read<CategoryProvider>();
      final reportsProvider = context.read<ReportsProvider>();
      final accountProvider = context.read<AccountProvider>();

      await expenseProvider.addExpenses(expensesToSave);
      await settingsProvider.setLastCategoryId(expensesToSave.last.categoryId);
      await accountProvider.refreshAccounts();
      await categoryProvider.refreshCategorySpent();

      String? budgetWarningTitle;
      String? budgetWarningBody;
      final checkedCatIds = <int>{};
      for (final exp in expensesToSave) {
        if (!checkedCatIds.add(exp.categoryId)) continue;
        final cat = categoryProvider.getCategoryById(exp.categoryId);
        if (cat != null && cat.isBudgetSet) {
          final spentPaise = categoryProvider.getCategorySpentPaise(exp.categoryId);
          final budgetPaise = cat.monthlyBudgetPaise!;
          if (budgetPaise > 0 && spentPaise >= budgetPaise) {
            final spentStr = (spentPaise / 100.0).toStringAsFixed(0);
            final budgetStr = (budgetPaise / 100.0).toStringAsFixed(0);
            budgetWarningTitle = 'Monthly Budget Exceeded!';
            budgetWarningBody = 'Spending for "${cat.name}" has reached or exceeded your monthly limit.\n\nCurrent Month Spent: $currency$spentStr\nMonthly Budget Limit: $currency$budgetStr';
            break;
          } else if (budgetPaise == 0 && spentPaise > 0) {
            final spentStr = (spentPaise / 100.0).toStringAsFixed(0);
            budgetWarningTitle = 'Zero Budget Alert!';
            budgetWarningBody = 'Spending logged for "${cat.name}" which is configured with a ${currency}0 monthly budget limit.\n\nCurrent Month Spent: $currency$spentStr';
            break;
          }
        }
      }

      await reportsProvider.loadReportSummary(
        categories: categoryProvider.allCategories.isNotEmpty
            ? categoryProvider.allCategories
            : categoryProvider.categories,
        currencySymbol: currency,
        showLoadingIndicator: false,
      );

      if (mounted) {
        final messenger = ScaffoldMessenger.of(context);
        final navigator = Navigator.of(context);
        navigator.pop();
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              'Saved ${expensesToSave.length} separate expense${expensesToSave.length == 1 ? '' : 's'} (${CurrencyFormatter.formatPaise(enteredTotalPaise, symbol: currency)})',
            ),
            duration: const Duration(seconds: 3),
          ),
        );

        if (budgetWarningTitle != null && budgetWarningBody != null) {
          showDialog(
            context: navigator.context,
            builder: (dialogCtx) => AlertDialog(
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
              title: Row(
                children: [
                  const Icon(Icons.warning_amber_rounded, color: Colors.orange, size: 28),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      budgetWarningTitle!,
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ),
                ],
              ),
              content: Text(
                budgetWarningBody!,
                style: const TextStyle(fontSize: 15, height: 1.4),
              ),
              actions: [
                FilledButton(
                  onPressed: () => Navigator.pop(dialogCtx),
                  child: const Text('OK'),
                ),
              ],
            ),
          );
        }
      }
    } catch (e) {
      _showSnackBar('Error saving expenses: $e');
    } finally {
      if (mounted) {
        setState(() {
          _isSaving = false;
        });
      }
    }
  }

  void _showSnackBar(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), duration: const Duration(seconds: 2)),
    );
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _selectedDate,
      firstDate: DateTime(2000),
      lastDate: DateTime.now(),
    );
    if (picked != null) {
      setState(() {
        _selectedDate = picked;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final settings = context.watch<SettingsProvider>();
    final categories = context.watch<CategoryProvider>().categories;
    final accountProvider = context.watch<AccountProvider>();
    final accounts = accountProvider.accounts;
    final currency = settings.currencySymbol;
    final isAddingNew = widget.existingExpense == null;

    final enteredSumPaise = _enteredSumPaise;
    final targetTotalPaise = _targetTotalPaise;
    final remainingPaise = targetTotalPaise - enteredSumPaise;

    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
        left: 20,
        right: 20,
        top: 20,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Modal Header
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Text(
                    isAddingNew ? 'Add Expense' : 'Edit Expense',
                    style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold),
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),

            // Single / Multiple Entry Switcher inside the card
            if (isAddingNew) ...[
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                child: SegmentedButton<bool>(
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment<bool>(
                      value: false,
                      icon: Icon(Icons.looks_one_outlined, size: 18),
                      label: Text(
                        'Single Entry',
                        style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                      ),
                    ),
                    ButtonSegment<bool>(
                      value: true,
                      icon: Icon(Icons.format_list_numbered_rounded, size: 18),
                      label: Text(
                        'Multiple Entry',
                        style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                      ),
                    ),
                  ],
                  selected: {_isMultipleMode},
                  onSelectionChanged: (val) => _toggleEntryMode(val.first),
                  style: SegmentedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
                    visualDensity: VisualDensity.compact,
                  ),
                ),
              ),
            ],
            const SizedBox(height: 16),

            // Amount Input Card (Single Entry) OR Total Value Card (Multiple Entry)
            if (!_isMultipleMode || !isAddingNew)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                decoration: BoxDecoration(
                  color: theme.colorScheme.primary.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: theme.colorScheme.primary.withValues(alpha: 0.2)),
                ),
                child: Row(
                  children: [
                    Text(
                      currency,
                      style: theme.textTheme.headlineMedium?.copyWith(
                        fontWeight: FontWeight.bold,
                        color: theme.colorScheme.primary,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: TextField(
                        controller: _amountController,
                        focusNode: _amountFocusNode,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        autofocus: isAddingNew,
                        style: theme.textTheme.headlineLarge?.copyWith(
                          fontWeight: FontWeight.bold,
                          color: theme.colorScheme.primary,
                        ),
                        decoration: const InputDecoration(
                          hintText: '0.00',
                          border: InputBorder.none,
                          focusedBorder: InputBorder.none,
                          enabledBorder: InputBorder.none,
                          fillColor: Colors.transparent,
                          contentPadding: EdgeInsets.zero,
                        ),
                      ),
                    ),
                  ],
                ),
              )
            else
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                decoration: BoxDecoration(
                  color: theme.colorScheme.primary.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: theme.colorScheme.primary.withValues(alpha: 0.25)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: double.infinity,
                      child: Wrap(
                        alignment: WrapAlignment.spaceBetween,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 8,
                        runSpacing: 2,
                        children: [
                          Text(
                            'Total Value',
                            style: theme.textTheme.labelMedium?.copyWith(
                              fontWeight: FontWeight.bold,
                              color: theme.colorScheme.primary,
                            ),
                          ),
                          Text(
                            'Saved as separate entries',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: theme.textTheme.bodySmall?.color?.withValues(alpha: 0.7),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Text(
                          currency,
                          style: theme.textTheme.headlineMedium?.copyWith(
                            fontWeight: FontWeight.bold,
                            color: theme.colorScheme.primary,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: TextField(
                            controller: _totalValueController,
                            focusNode: _totalValueFocusNode,
                            keyboardType: const TextInputType.numberWithOptions(decimal: true),
                            onChanged: (_) => setState(() {}),
                            style: theme.textTheme.headlineLarge?.copyWith(
                              fontWeight: FontWeight.bold,
                              color: theme.colorScheme.primary,
                            ),
                            decoration: const InputDecoration(
                              hintText: '0.00',
                              border: InputBorder.none,
                              focusedBorder: InputBorder.none,
                              enabledBorder: InputBorder.none,
                              fillColor: Colors.transparent,
                              contentPadding: EdgeInsets.zero,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const Divider(height: 16),
                    Wrap(
                      spacing: 10,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          'Entered: ${CurrencyFormatter.formatPaise(enteredSumPaise, symbol: currency)}',
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontWeight: FontWeight.bold,
                            color: theme.colorScheme.onSurface,
                          ),
                        ),
                        if (targetTotalPaise > 0)
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(
                              color: remainingPaise == 0
                                  ? const Color(0xFF10B981).withValues(alpha: 0.16)
                                  : (remainingPaise > 0
                                      ? const Color(0xFFF59E0B).withValues(alpha: 0.16)
                                      : theme.colorScheme.error.withValues(alpha: 0.16)),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              remainingPaise == 0
                                  ? 'Matched Total ✓'
                                  : (remainingPaise > 0
                                      ? 'Remaining: ${CurrencyFormatter.formatPaise(remainingPaise, symbol: currency)}'
                                      : 'Over by: ${CurrencyFormatter.formatPaise(-remainingPaise, symbol: currency)}'),
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.bold,
                                color: remainingPaise == 0
                                    ? const Color(0xFF10B981)
                                    : (remainingPaise > 0
                                        ? const Color(0xFFF59E0B)
                                        : theme.colorScheme.error),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 20),

            // Account Selection (All accounts created in Account Management)
            if (accounts.isNotEmpty) ...[
              Builder(
                builder: (context) {
                  final displayAccounts = accounts;
                  final defaultAccId = accountProvider.defaultAccount?.id ?? displayAccounts.first.id;
                  final currentSelectedId = (_selectedAccountId != null && displayAccounts.any((a) => a.id == _selectedAccountId))
                      ? _selectedAccountId
                      : defaultAccId;

                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Payment Account',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                          color: theme.textTheme.bodySmall?.color?.withValues(alpha: 0.8),
                        ),
                      ),
                      const SizedBox(height: 8),
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: displayAccounts.map((acc) {
                            final isSelected = currentSelectedId == acc.id;
                            final accColor = Color(acc.colorValue);

                            return Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: ChoiceChip(
                                selected: isSelected,
                                showCheckmark: false,
                                avatar: Icon(
                                  acc.iconData,
                                  size: 18,
                                  color: isSelected ? Colors.white : accColor,
                                ),
                                label: Text(
                                  acc.name,
                                  style: TextStyle(
                                    fontWeight: isSelected ? FontWeight.bold : FontWeight.w600,
                                    color: isSelected ? Colors.white : theme.textTheme.bodyMedium?.color,
                                  ),
                                ),
                                selectedColor: accColor,
                                backgroundColor: theme.cardColor,
                                side: BorderSide(
                                  color: isSelected ? accColor : theme.dividerColor.withValues(alpha: 0.5),
                                ),
                                onSelected: (selected) {
                                  if (selected) {
                                    setState(() {
                                      _selectedAccountId = acc.id;
                                    });
                                  }
                                },
                              ),
                            );
                          }).toList(),
                        ),
                      ),
                      const SizedBox(height: 20),
                    ],
                  );
                },
              ),
            ],

            if (!_isMultipleMode || !isAddingNew) ...[
              // Category Dropdown Menu (Single Entry)
              DropdownButtonFormField<int>(
                isExpanded: true,
                initialValue: (_selectedCategoryId != null && categories.any((c) => c.id == _selectedCategoryId))
                    ? _selectedCategoryId
                    : (categories.isNotEmpty ? categories.first.id : null),
                decoration: InputDecoration(
                  labelText: 'Category',
                  prefixIcon: const Icon(Icons.category_outlined),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(16)),
                ),
                items: categories.map((cat) {
                  final catColor = Color(cat.colorValue);
                  return DropdownMenuItem<int>(
                    value: cat.id,
                    child: Row(
                      children: [
                        Icon(cat.iconData, size: 20, color: catColor),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(cat.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                        ),
                      ],
                    ),
                  );
                }).toList(),
                onChanged: (val) {
                  if (val != null) {
                    setState(() {
                      _selectedCategoryId = val;
                    });
                  }
                },
              ),
              const SizedBox(height: 20),

              // Description Input (Single Entry)
              TextField(
                controller: _noteController,
                decoration: const InputDecoration(
                  labelText: 'Description',
                  hintText: 'Expense note (optional)',
                  prefixIcon: Icon(Icons.notes),
                ),
              ),
              const SizedBox(height: 16),
            ] else ...[
              // Multiple Entry Cards
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'Entries (${_entries.length})',
                    style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.bold),
                  ),
                  TextButton.icon(
                    onPressed: _addEntryRow,
                    icon: const Icon(Icons.add_rounded, size: 18),
                    label: const Text('Add Entry', style: TextStyle(fontWeight: FontWeight.bold)),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              ...List.generate(_entries.length, (idx) {
                final entry = _entries[idx];
                final selectedCatId = (entry.categoryId != null && categories.any((c) => c.id == entry.categoryId))
                    ? entry.categoryId
                    : (categories.isNotEmpty ? categories.first.id : null);
                final showFillRemaining = targetTotalPaise > 0 &&
                    remainingPaise > 0 &&
                    entry.amountController.text.trim().isEmpty;

                return Container(
                  margin: const EdgeInsets.only(bottom: 12),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: theme.cardColor,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: theme.dividerColor.withValues(alpha: 0.6)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(
                              color: theme.colorScheme.primary.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              'Entry #${idx + 1}',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.bold,
                                color: theme.colorScheme.primary,
                              ),
                            ),
                          ),
                          const Spacer(),
                          if (showFillRemaining)
                            Padding(
                              padding: const EdgeInsets.only(right: 4),
                              child: InkWell(
                                borderRadius: BorderRadius.circular(8),
                                onTap: () {
                                  setState(() {
                                    entry.amountController.text = (remainingPaise / 100.0).toStringAsFixed(2);
                                  });
                                },
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFF10B981).withValues(alpha: 0.14),
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: Text(
                                    'Use ${CurrencyFormatter.formatPaise(remainingPaise, symbol: currency)}',
                                    style: const TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.bold,
                                      color: Color(0xFF10B981),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          if (_entries.length > 1)
                            IconButton(
                              onPressed: () => _removeEntryRow(idx),
                              icon: Icon(Icons.delete_outline_rounded, size: 19, color: theme.colorScheme.error),
                              tooltip: 'Remove Entry',
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                            ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: entry.amountController,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        onChanged: (_) => setState(() {}),
                        decoration: InputDecoration(
                          labelText: 'Amount',
                          hintText: '0.00',
                          prefixText: '$currency ',
                          prefixStyle: TextStyle(
                            fontWeight: FontWeight.bold,
                            color: theme.colorScheme.primary,
                          ),
                        ),
                      ),
                      const SizedBox(height: 10),
                      DropdownButtonFormField<int>(
                        isExpanded: true,
                        initialValue: selectedCatId,
                        decoration: InputDecoration(
                          labelText: 'Category',
                          prefixIcon: const Icon(Icons.category_outlined),
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                        ),
                        items: categories.map((cat) {
                          final catColor = Color(cat.colorValue);
                          return DropdownMenuItem<int>(
                            value: cat.id,
                            child: Row(
                              children: [
                                Icon(cat.iconData, size: 18, color: catColor),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(cat.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                                ),
                              ],
                            ),
                          );
                        }).toList(),
                        onChanged: (val) {
                          if (val != null) {
                            setState(() {
                              entry.categoryId = val;
                            });
                          }
                        },
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: entry.noteController,
                        decoration: const InputDecoration(
                          labelText: 'Description',
                          hintText: 'Entry note (optional)',
                          prefixIcon: Icon(Icons.notes),
                        ),
                      ),
                    ],
                  ),
                );
              }),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: _addEntryRow,
                  icon: const Icon(Icons.add_circle_outline_rounded, size: 18),
                  label: const Text('Add Another Entry', style: TextStyle(fontWeight: FontWeight.bold)),
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                ),
              ),
              const SizedBox(height: 16),
            ],

            // Date Picker Field
            InkWell(
              onTap: _pickDate,
              borderRadius: BorderRadius.circular(12),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
                decoration: BoxDecoration(
                  border: Border.all(color: theme.dividerColor),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.calendar_today, size: 18),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        DateFormatter.formatRelativeDate(_selectedDate),
                        style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 24),

            // Save Action Button
            SizedBox(
              width: double.infinity,
              height: 52,
              child: FilledButton(
                onPressed: _isSaving ? null : _saveExpense,
                style: FilledButton.styleFrom(
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                ),
                child: _isSaving
                    ? const SizedBox(
                        width: 24,
                        height: 24,
                        child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2.5),
                      )
                    : Text(
                        !isAddingNew
                            ? 'Update Expense'
                            : (_isMultipleMode ? 'Save Separate Expenses' : 'Save Expense'),
                        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                      ),
              ),
            ),
            const SizedBox(height: 20),
          ],
        ),
      ),
    );
  }
}
