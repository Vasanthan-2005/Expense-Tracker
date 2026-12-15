import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../models/transfer.dart';
import '../../providers/account_provider.dart';
import '../../providers/settings_provider.dart';
import '../../core/database/database_helper.dart';
import '../../core/utils/currency_formatter.dart';
import '../../core/utils/date_formatter.dart';
import '../../widgets/empty_state.dart';
import 'transfer_money_modal.dart';

class TransferHistoryScreen extends StatefulWidget {
  const TransferHistoryScreen({super.key});

  static Future<void> show(BuildContext context) async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (ctx) => const TransferHistoryScreen(),
      ),
    );
  }

  @override
  State<TransferHistoryScreen> createState() => _TransferHistoryScreenState();
}

typedef TransferHistoryModal = TransferHistoryScreen;

class _TransferHistoryScreenState extends State<TransferHistoryScreen> {
  final TextEditingController _searchController = TextEditingController();
  bool _isSearchVisible = false;

  bool _isLoading = true;
  List<Transfer> _transfers = [];

  // Filter mode: by month (default) or all time
  bool _isAllTime = false;
  DateTime _selectedMonth = DateTime(DateTime.now().year, DateTime.now().month, 1);

  @override
  void initState() {
    super.initState();
    _searchController.addListener(() {
      _loadTransfers();
    });
    _loadTransfers();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadTransfers() async {
    if (!mounted) return;
    setState(() {
      _isLoading = true;
    });

    try {
      List<Transfer> results;
      if (_isAllTime) {
        results = await DatabaseHelper.instance.getTransfers();
      } else {
        final year = _selectedMonth.year;
        final month = _selectedMonth.month;
        final lastDay = DateTime(year, month + 1, 0).day;
        final startIso = "${year.toString().padLeft(4, '0')}-${month.toString().padLeft(2, '0')}-01";
        final endIso = "${year.toString().padLeft(4, '0')}-${month.toString().padLeft(2, '0')}-${lastDay.toString().padLeft(2, '0')}";
        results = await DatabaseHelper.instance.getTransfersForDateRange(startIso, endIso);
      }

      final query = _searchController.text.trim().toLowerCase();
      if (query.isNotEmpty) {
        if (!mounted) return;
        final accounts = context.read<AccountProvider>().accounts;
        final accMap = {for (final a in accounts) if (a.id != null) a.id!: a.name.toLowerCase()};

        results = results.where((tr) {
          final fromName = accMap[tr.fromAccountId] ?? '';
          final toName = accMap[tr.toAccountId] ?? '';
          final note = tr.note?.toLowerCase() ?? '';
          return fromName.contains(query) || toName.contains(query) || note.contains(query);
        }).toList();
      }

      if (mounted) {
        setState(() {
          _transfers = results;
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
    _loadTransfers();
  }

  void _nextMonth() {
    final now = DateTime.now();
    final next = DateTime(_selectedMonth.year, _selectedMonth.month + 1, 1);
    if (!next.isAfter(DateTime(now.year, now.month, 1))) {
      setState(() {
        _isAllTime = false;
        _selectedMonth = next;
      });
      _loadTransfers();
    }
  }

  void _toggleAllTime() {
    setState(() {
      _isAllTime = !_isAllTime;
    });
    _loadTransfers();
  }

  Future<void> _deleteTransfer(Transfer transfer) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dCtx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.delete_outline, color: Colors.red),
            SizedBox(width: 8),
            Text('Delete Transfer Record?'),
          ],
        ),
        content: const Text(
          'This will delete the transfer and reverse the live balances between the two accounts automatically.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dCtx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Theme.of(context).colorScheme.error),
            onPressed: () => Navigator.pop(dCtx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );

    if (confirmed == true && mounted) {
      await context.read<AccountProvider>().deleteTransfer(transfer.id!);
      _loadTransfers();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Transfer deleted and account balances reversed.')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final settings = context.watch<SettingsProvider>();
    final accountProvider = context.watch<AccountProvider>();
    final currency = settings.currencySymbol;

    final accounts = accountProvider.accounts;
    final accountMap = {for (final a in accounts) if (a.id != null) a.id!: a};

    final now = DateTime.now();
    final isCurrentMonth = _selectedMonth.year == now.year && _selectedMonth.month == now.month;
    final totalTransferredPaise = _transfers.fold<int>(0, (sum, tr) => sum + tr.amountMinorUnits);

    return Scaffold(
      appBar: AppBar(
        title: _isSearchVisible
            ? TextField(
                controller: _searchController,
                autofocus: true,
                decoration: const InputDecoration(
                  hintText: 'Search account or note...',
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                  fillColor: Colors.transparent,
                ),
              )
            : const Text('Transfer History'),
        actions: [
          IconButton(
            icon: Icon(_isSearchVisible ? Icons.close : Icons.search),
            tooltip: _isSearchVisible ? 'Close Search' : 'Search Transfers',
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
            icon: const Icon(Icons.add),
            tooltip: 'New Transfer',
            onPressed: () async {
              await TransferMoneyModal.show(context);
              _loadTransfers();
            },
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            // Top Summary Card
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
              child: Card(
                elevation: 0,
                color: const Color(0xFF6366F1).withValues(alpha: 0.1),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                  side: BorderSide(color: const Color(0xFF6366F1).withValues(alpha: 0.3)),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: const Color(0xFF6366F1).withValues(alpha: 0.15),
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(Icons.swap_horiz_rounded, color: Color(0xFF6366F1), size: 24),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _isAllTime
                                  ? 'Total Transferred (All Time)'
                                  : 'Transferred in ${DateFormatter.formatMonthYear(_selectedMonth)}',
                              style: const TextStyle(fontSize: 12, color: Color(0xFF6366F1), fontWeight: FontWeight.bold),
                            ),
                            const SizedBox(height: 4),
                            FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.centerLeft,
                              child: Text(
                                CurrencyFormatter.formatPaise(totalTransferredPaise, symbol: currency),
                                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 22, color: Color(0xFF6366F1)),
                              ),
                            ),
                          ],
                        ),
                      ),
                      Text(
                        '${_transfers.length} transfer${_transfers.length == 1 ? "" : "s"}',
                        style: TextStyle(fontSize: 12, color: theme.textTheme.bodySmall?.color),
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
                            fontSize: 11.5,
                            fontWeight: FontWeight.bold,
                            color: _isAllTime ? Colors.white : theme.textTheme.bodySmall?.color,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 6),

            // Transfers List
            Expanded(
              child: _isLoading
                  ? const Center(child: CircularProgressIndicator())
                  : _transfers.isEmpty
                      ? const EmptyStateWidget(
                          title: 'No Transfers Found',
                          description: 'No account transfers found for this period.',
                        )
                      : ListView.builder(
                          padding: const EdgeInsets.fromLTRB(16, 4, 16, 80),
                          itemCount: _transfers.length,
                          itemBuilder: (ctx, idx) {
                            final tr = _transfers[idx];
                            final fromAcc = accountMap[tr.fromAccountId];
                            final toAcc = accountMap[tr.toAccountId];

                            final fromName = fromAcc?.name ?? 'Account #${tr.fromAccountId}';
                            final toName = toAcc?.name ?? 'Account #${tr.toAccountId}';
                            final fromColor = fromAcc != null ? Color(fromAcc.colorValue) : theme.colorScheme.primary;
                            final toColor = toAcc != null ? Color(toAcc.colorValue) : const Color(0xFF10B981);

                            final dateStr = DateFormatter.formatRelativeDate(tr.date);
                            final timeStr = tr.timeString.isNotEmpty ? ' • ${tr.timeString}' : '';
                            final noteStr = (tr.note != null && tr.note!.trim().isNotEmpty) ? tr.note!.trim() : null;

                            return Card(
                              elevation: 0,
                              color: theme.cardColor,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(14),
                                side: BorderSide(color: theme.dividerColor.withValues(alpha: 0.4)),
                              ),
                              margin: const EdgeInsets.only(bottom: 8),
                              child: InkWell(
                                borderRadius: BorderRadius.circular(14),
                                onTap: () async {
                                  await TransferMoneyModal.show(context, existingTransfer: tr);
                                  _loadTransfers();
                                },
                                child: Padding(
                                  padding: const EdgeInsets.all(12),
                                  child: Row(
                                    children: [
                                      // Flow Avatar
                                      Container(
                                        width: 40,
                                        height: 40,
                                        decoration: BoxDecoration(
                                          color: const Color(0xFF6366F1).withValues(alpha: 0.12),
                                          borderRadius: BorderRadius.circular(10),
                                        ),
                                        child: const Icon(Icons.swap_horiz_rounded, color: Color(0xFF6366F1), size: 22),
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Wrap(
                                              crossAxisAlignment: WrapCrossAlignment.center,
                                              spacing: 4,
                                              runSpacing: 2,
                                              children: [
                                                Row(
                                                  mainAxisSize: MainAxisSize.min,
                                                  children: [
                                                    Container(
                                                      width: 8,
                                                      height: 8,
                                                      decoration: BoxDecoration(color: fromColor, shape: BoxShape.circle),
                                                    ),
                                                    const SizedBox(width: 4),
                                                    Text(
                                                      fromName,
                                                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                                                    ),
                                                  ],
                                                ),
                                                const Icon(Icons.arrow_forward_rounded, size: 13, color: Colors.grey),
                                                Row(
                                                  mainAxisSize: MainAxisSize.min,
                                                  children: [
                                                    Container(
                                                      width: 8,
                                                      height: 8,
                                                      decoration: BoxDecoration(color: toColor, shape: BoxShape.circle),
                                                    ),
                                                    const SizedBox(width: 4),
                                                    Text(
                                                      toName,
                                                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                                                    ),
                                                  ],
                                                ),
                                              ],
                                            ),
                                            const SizedBox(height: 3),
                                            Text(
                                              '$dateStr$timeStr${noteStr != null ? " • $noteStr" : ""}',
                                              style: TextStyle(fontSize: 11, color: theme.textTheme.bodySmall?.color),
                                            ),
                                          ],
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Column(
                                        crossAxisAlignment: CrossAxisAlignment.end,
                                        children: [
                                          Text(
                                            CurrencyFormatter.formatPaise(tr.amountMinorUnits, symbol: currency),
                                            style: const TextStyle(
                                              fontWeight: FontWeight.bold,
                                              fontSize: 14,
                                              color: Color(0xFF6366F1),
                                            ),
                                          ),
                                          const SizedBox(height: 2),
                                          Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              InkWell(
                                                onTap: () async {
                                                  await TransferMoneyModal.show(context, existingTransfer: tr);
                                                  _loadTransfers();
                                                },
                                                borderRadius: BorderRadius.circular(4),
                                                child: const Padding(
                                                  padding: EdgeInsets.all(2),
                                                  child: Icon(Icons.edit_outlined, size: 16, color: Colors.grey),
                                                ),
                                              ),
                                              const SizedBox(width: 8),
                                              InkWell(
                                                onTap: () => _deleteTransfer(tr),
                                                borderRadius: BorderRadius.circular(4),
                                                child: Padding(
                                                  padding: const EdgeInsets.all(2),
                                                  child: Icon(Icons.delete_outline, size: 16, color: theme.colorScheme.error),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
            ),
          ],
        ),
      ),
    );
  }
}

