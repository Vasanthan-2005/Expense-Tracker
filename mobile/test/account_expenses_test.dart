import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:expense_tracker/models/expense.dart';
import 'package:expense_tracker/core/database/database_helper.dart';

void main() {
  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  group('Account Expenses Date-wise Tests', () {
    final dbHelper = DatabaseHelper.instance;

    setUp(() async {
      await dbHelper.clearAllData();
      await dbHelper.syncDefaultCategories();
    });

    test('1. getExpenses filters strictly by accountId and sorts date-wise descending', () async {
      final accounts = await dbHelper.getAccounts();
      final acc1 = accounts[0];
      final acc2 = accounts[1];
      final categories = await dbHelper.getCategories(type: 'expense');
      final catId = categories.first.id!;

      final day1 = DateTime(2026, 10, 10);
      final day2 = DateTime(2026, 10, 15);
      final day3 = DateTime(2026, 10, 20);

      // Add expenses for acc1
      await dbHelper.insertExpense(Expense(
        amountMinorUnits: 100000, // ₹1,000
        categoryId: catId,
        accountId: acc1.id!,
        note: 'Fuel for Car',
        date: day1,
        timeString: '09:00',
        createdAt: day1,
        updatedAt: day1,
      ));

      await dbHelper.insertExpense(Expense(
        amountMinorUnits: 250000, // ₹2,500
        categoryId: catId,
        accountId: acc1.id!,
        note: 'Supermarket Groceries',
        date: day3,
        timeString: '18:00',
        createdAt: day3,
        updatedAt: day3,
      ));

      await dbHelper.insertExpense(Expense(
        amountMinorUnits: 50000, // ₹500
        categoryId: catId,
        accountId: acc1.id!,
        note: 'Morning Snacks',
        date: day2,
        timeString: '10:30',
        createdAt: day2,
        updatedAt: day2,
      ));

      // Add expense for acc2
      await dbHelper.insertExpense(Expense(
        amountMinorUnits: 990000, // ₹9,900
        categoryId: catId,
        accountId: acc2.id!,
        note: 'Electronics',
        date: day2,
        timeString: '15:00',
        createdAt: day2,
        updatedAt: day2,
      ));

      // Query expenses for acc1
      final acc1Expenses = await dbHelper.getExpenses(accountId: acc1.id);
      expect(acc1Expenses.length, equals(3));
      // Verify all belong to acc1
      for (final exp in acc1Expenses) {
        expect(exp.accountId, equals(acc1.id));
      }

      // Verify date-wise descending order: day3 (20th) -> day2 (15th) -> day1 (10th)
      expect(acc1Expenses[0].note, equals('Supermarket Groceries'));
      expect(acc1Expenses[0].date.day, equals(20));
      expect(acc1Expenses[1].note, equals('Morning Snacks'));
      expect(acc1Expenses[1].date.day, equals(15));
      expect(acc1Expenses[2].note, equals('Fuel for Car'));
      expect(acc1Expenses[2].date.day, equals(10));

      // Query expenses for acc2
      final acc2Expenses = await dbHelper.getExpenses(accountId: acc2.id);
      expect(acc2Expenses.length, equals(1));
      expect(acc2Expenses[0].note, equals('Electronics'));
    });

    test('2. Expenses on multiple transactions on the same day group cleanly date-wise with daily total', () async {
      final accounts = await dbHelper.getAccounts();
      final acc = accounts.first;
      final categories = await dbHelper.getCategories(type: 'expense');
      final catId = categories.first.id!;

      final today = DateTime(2026, 10, 25);
      final yesterday = DateTime(2026, 10, 24);

      // Two expenses today
      await dbHelper.insertExpense(Expense(
        amountMinorUnits: 30000, // ₹300
        categoryId: catId,
        accountId: acc.id!,
        note: 'Coffee',
        date: today,
        timeString: '08:00',
        createdAt: today,
        updatedAt: today,
      ));

      await dbHelper.insertExpense(Expense(
        amountMinorUnits: 70000, // ₹700
        categoryId: catId,
        accountId: acc.id!,
        note: 'Lunch',
        date: today,
        timeString: '13:00',
        createdAt: today,
        updatedAt: today,
      ));

      // One expense yesterday
      await dbHelper.insertExpense(Expense(
        amountMinorUnits: 50000, // ₹500
        categoryId: catId,
        accountId: acc.id!,
        note: 'Stationery',
        date: yesterday,
        timeString: '11:00',
        createdAt: yesterday,
        updatedAt: yesterday,
      ));

      final expenses = await dbHelper.getExpenses(accountId: acc.id);
      expect(expenses.length, equals(3));

      // Group date-wise
      final Map<String, List<Expense>> grouped = {};
      for (final exp in expenses) {
        final key = "${exp.date.year}-${exp.date.month}-${exp.date.day}";
        grouped.putIfAbsent(key, () => []).add(exp);
      }

      expect(grouped.length, equals(2));

      final todayKey = "${today.year}-${today.month}-${today.day}";
      final todayList = grouped[todayKey]!;
      expect(todayList.length, equals(2));
      final todayTotal = todayList.fold<int>(0, (sum, e) => sum + e.amountMinorUnits);
      expect(todayTotal, equals(100000)); // ₹1,000

      final yestKey = "${yesterday.year}-${yesterday.month}-${yesterday.day}";
      final yestList = grouped[yestKey]!;
      expect(yestList.length, equals(1));
      final yestTotal = yestList.fold<int>(0, (sum, e) => sum + e.amountMinorUnits);
      expect(yestTotal, equals(50000)); // ₹500
    });

    test('3. Month filtering returns only expenses for target month for that account', () async {
      final accounts = await dbHelper.getAccounts();
      final acc = accounts.first;
      final categories = await dbHelper.getCategories(type: 'expense');
      final catId = categories.first.id!;

      final octDate = DateTime(2026, 10, 15);
      final septDate = DateTime(2026, 9, 20);

      await dbHelper.insertExpense(Expense(
        amountMinorUnits: 150000,
        categoryId: catId,
        accountId: acc.id!,
        note: 'Oct Expense',
        date: octDate,
        timeString: '12:00',
        createdAt: octDate,
        updatedAt: octDate,
      ));

      await dbHelper.insertExpense(Expense(
        amountMinorUnits: 250000,
        categoryId: catId,
        accountId: acc.id!,
        note: 'Sept Expense',
        date: septDate,
        timeString: '12:00',
        createdAt: septDate,
        updatedAt: septDate,
      ));

      // Filter for October 2026
      final octStart = DateTime(2026, 10, 1);
      final octEnd = DateTime(2026, 10, 31, 23, 59, 59);
      final octExpenses = await dbHelper.getExpenses(
        accountId: acc.id,
        startDate: octStart,
        endDate: octEnd,
      );
      expect(octExpenses.length, equals(1));
      expect(octExpenses.first.note, equals('Oct Expense'));

      // Filter for September 2026
      final septStart = DateTime(2026, 9, 1);
      final septEnd = DateTime(2026, 9, 30, 23, 59, 59);
      final septExpenses = await dbHelper.getExpenses(
        accountId: acc.id,
        startDate: septStart,
        endDate: septEnd,
      );
      expect(septExpenses.length, equals(1));
      expect(septExpenses.first.note, equals('Sept Expense'));

      // All-time (no date bounds)
      final allExpenses = await dbHelper.getExpenses(accountId: acc.id);
      expect(allExpenses.length, equals(2));
    });
  });
}

