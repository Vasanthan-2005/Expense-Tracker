import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../models/income.dart';
import '../../providers/account_provider.dart';
import '../../providers/category_provider.dart';
import '../../providers/reports_provider.dart';
import '../../providers/settings_provider.dart';
import '../../core/utils/date_formatter.dart';
import '../../core/utils/currency_formatter.dart';

class AddEditIncomeScreen extends StatefulWidget {
  final Income? existingIncome;

  const AddEditIncomeScreen({super.key, this.existingIncome});

  static Future<void> show(BuildContext context, {Income? existingIncome}) async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (ctx) => AddEditIncomeScreen(existingIncome: existingIncome),
      ),
    );
  }

  @override
  State<AddEditIncomeScreen> createState() => _AddEditIncomeScreenState();
}

typedef AddEditIncomeModal = AddEditIncomeScreen;

class _AddEditIncomeScreenState extends State<AddEditIncomeScreen> {
  final _amountController = TextEditingController();
  final _noteController = TextEditingController();
  final FocusNode _amountFocusNode = FocusNode();

  int? _selectedAccountId;
  int? _selectedCategoryId;
  DateTime _selectedDate = DateTime.now();
  bool _isSaving = false;

  @override
  void initState() {
    super.initState();
    if (widget.existingIncome != null) {
      final inc = widget.existingIncome!;
      _amountController.text = inc.amountDouble.toStringAsFixed(2);
      _noteController.text = inc.sourceOrNote ?? '';
      _selectedAccountId = inc.accountId;
      _selectedCategoryId = inc.categoryId;
      _selectedDate = inc.date;
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final accounts = context.read<AccountProvider>().accounts;
        final defaultAccount = context.read<AccountProvider>().defaultAccount;
        final incomeCats = context.read<CategoryProvider>().incomeCategories;
        if (mounted) {
          int? catId;
          if (incomeCats.isNotEmpty) {
            final salary = incomeCats.firstWhere(
              (c) => c.name.toLowerCase() == 'salary',
              orElse: () => incomeCats.first,
            );
            catId = salary.id;
          }
          setState(() {
            _selectedAccountId = defaultAccount?.id ?? (accounts.isNotEmpty ? accounts.first.id : null);
            _selectedCategoryId = catId;
          });
        }
      });
    }

    // Explicitly request focus after transition
    WidgetsBinding.instance.addPostFrameCallback((_) {
      Future.delayed(const Duration(milliseconds: 200), () {
        if (mounted) {
          _amountFocusNode.requestFocus();
        }
      });
    });
  }

  @override
  void dispose() {
    _amountController.dispose();
    _noteController.dispose();
    _amountFocusNode.dispose();
    super.dispose();
  }

  Future<void> _saveIncome() async {
    final amountText = _amountController.text.trim();
    if (amountText.isEmpty) {
      _showSnackBar('Please enter an income amount');
      return;
    }

    final doubleAmount = parseMoneyInput(amountText);
    if (doubleAmount == null || doubleAmount <= 0) {
      _showSnackBar('Please enter a valid positive amount');
      return;
    }

    if (_selectedAccountId == null) {
      _showSnackBar('Please select a target account');
      return;
    }

    setState(() {
      _isSaving = true;
    });

    final now = DateTime.now();
    final timeStr = widget.existingIncome?.timeString ?? "${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}";
    final amountPaise = Income.doubleToMinorUnits(doubleAmount);

    final income = Income(
      id: widget.existingIncome?.id,
      amountMinorUnits: amountPaise,
      accountId: _selectedAccountId!,
      categoryId: _selectedCategoryId,
      sourceOrNote: _noteController.text.trim(),
      date: _selectedDate,
      timeString: timeStr,
      createdAt: widget.existingIncome?.createdAt ?? now,
      updatedAt: now,
    );

    try {
      final accountProvider = context.read<AccountProvider>();
      final categoryProvider = context.read<CategoryProvider>();
      final settings = context.read<SettingsProvider>();

      if (widget.existingIncome == null) {
        await accountProvider.addIncome(income);
      } else {
        await accountProvider.updateIncome(income);
      }

      if (mounted) {
        context.read<ReportsProvider>().loadReportSummary(
          categories: categoryProvider.allCategories.isNotEmpty
              ? categoryProvider.allCategories
              : categoryProvider.categories,
          currencySymbol: settings.currencySymbol,
          showLoadingIndicator: false,
        );
        Navigator.pop(context);
      }
    } catch (e) {
      _showSnackBar('Error saving income: $e');
    } finally {
      if (mounted) {
        setState(() {
          _isSaving = false;
        });
      }
    }
  }

  Future<void> _confirmDelete() async {
    if (widget.existingIncome?.id == null) return;
    final theme = Theme.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete Income Record?'),
        content: const Text(
          'This income transaction will be deleted and your live account balance will be updated automatically.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: theme.colorScheme.error),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );

    if (confirmed == true && mounted) {
      setState(() {
        _isSaving = true;
      });
      try {
        final accountProvider = context.read<AccountProvider>();
        final categoryProvider = context.read<CategoryProvider>();
        final settings = context.read<SettingsProvider>();

        await accountProvider.deleteIncome(widget.existingIncome!.id!);

        if (mounted) {
          context.read<ReportsProvider>().loadReportSummary(
            categories: categoryProvider.allCategories.isNotEmpty
                ? categoryProvider.allCategories
                : categoryProvider.categories,
            currencySymbol: settings.currencySymbol,
            showLoadingIndicator: false,
          );
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Income record deleted successfully.')),
          );
          Navigator.pop(context);
        }
      } catch (e) {
        if (mounted) {
          _showSnackBar('Error deleting income: $e');
        }
      } finally {
        if (mounted) {
          setState(() {
            _isSaving = false;
          });
        }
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
    final accounts = context.watch<AccountProvider>().accounts;
    final incomeCategories = context.watch<CategoryProvider>().incomeCategories;

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.existingIncome == null ? 'Add Income' : 'Edit Income'),
        actions: [
          if (widget.existingIncome != null)
            IconButton(
              icon: Icon(Icons.delete_outline, color: theme.colorScheme.error),
              tooltip: 'Delete Income',
              onPressed: _isSaving ? null : _confirmDelete,
            ),
        ],
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Amount Input Card
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                decoration: BoxDecoration(
                  color: const Color(0xFF10B981).withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: const Color(0xFF10B981).withValues(alpha: 0.3)),
                ),
                child: Row(
                  children: [
                    Text(
                      settings.currencySymbol,
                      style: theme.textTheme.headlineMedium?.copyWith(
                        fontWeight: FontWeight.bold,
                        color: const Color(0xFF10B981),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: TextField(
                        controller: _amountController,
                        focusNode: _amountFocusNode,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        autofocus: widget.existingIncome == null,
                        style: theme.textTheme.headlineLarge?.copyWith(
                          fontWeight: FontWeight.bold,
                          color: const Color(0xFF10B981),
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
              ),
              const SizedBox(height: 20),

              // Target Account Dropdown
              DropdownButtonFormField<int>(
                initialValue: _selectedAccountId,
                decoration: InputDecoration(
                  labelText: 'Target Account',
                  prefixIcon: const Icon(Icons.account_balance),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(16)),
                ),
                items: accounts.map((acc) {
                  return DropdownMenuItem<int>(
                    value: acc.id,
                    child: Row(
                      children: [
                        Icon(acc.iconData, size: 20, color: Color(acc.colorValue)),
                        const SizedBox(width: 10),
                        Text(acc.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                      ],
                    ),
                  );
                }).toList(),
                onChanged: (val) {
                  if (val != null) {
                    setState(() {
                      _selectedAccountId = val;
                    });
                  }
                },
              ),
              const SizedBox(height: 20),

              // Income Category Dropdown
              if (incomeCategories.isNotEmpty) ...[
                DropdownButtonFormField<int>(
                  initialValue: (_selectedCategoryId != null && incomeCategories.any((c) => c.id == _selectedCategoryId))
                      ? _selectedCategoryId
                      : incomeCategories.first.id,
                  decoration: InputDecoration(
                    labelText: 'Income Category',
                    prefixIcon: const Icon(Icons.category_outlined),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(16)),
                  ),
                  items: incomeCategories.map((cat) {
                    final catColor = Color(cat.colorValue);
                    return DropdownMenuItem<int>(
                      value: cat.id,
                      child: Row(
                        children: [
                          Icon(cat.iconData, size: 20, color: catColor),
                          const SizedBox(width: 10),
                          Text(cat.name, style: const TextStyle(fontWeight: FontWeight.w600)),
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
              ],

              // Source / Description Input
              TextField(
                controller: _noteController,
                decoration: const InputDecoration(
                  labelText: 'Income Source / Description',
                  hintText: 'Source or note (optional)',
                  prefixIcon: Icon(Icons.description_outlined),
                ),
              ),
              const SizedBox(height: 16),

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
                      Text(
                        DateFormatter.formatRelativeDate(_selectedDate),
                        style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 28),

              // Save Button
              SizedBox(
                width: double.infinity,
                height: 52,
                child: FilledButton(
                  onPressed: _isSaving ? null : _saveIncome,
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFF10B981),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                  ),
                  child: _isSaving
                      ? const SizedBox(
                          width: 24,
                          height: 24,
                          child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2.5),
                        )
                      : Text(
                          widget.existingIncome == null ? 'Save Income' : 'Update Income',
                          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                        ),
                ),
              ),

              // Delete Button (when editing existing income)
              if (widget.existingIncome != null) ...[
                const SizedBox(height: 14),
                SizedBox(
                  width: double.infinity,
                  height: 52,
                  child: OutlinedButton.icon(
                    onPressed: _isSaving ? null : _confirmDelete,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: theme.colorScheme.error,
                      side: BorderSide(color: theme.colorScheme.error.withValues(alpha: 0.5)),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                    ),
                    icon: const Icon(Icons.delete_outline),
                    label: const Text(
                      'Delete Income',
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
