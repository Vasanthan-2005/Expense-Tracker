import 'package:expense_tracker/core/utils/currency_formatter.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('parseMoneyInput accepts common formats and rejects hostile ones', () {
    expect(parseMoneyInput('250'), 250);
    expect(parseMoneyInput(' 12.50 '), 12.5);
    expect(parseMoneyInput('12,50'), 12.5);
    expect(parseMoneyInput('12,500'), 12500);
    expect(parseMoneyInput('1,00,000'), 100000);
    expect(parseMoneyInput('1,000.75'), 1000.75);
    expect(parseMoneyInput('-300'), -300);
    expect(parseMoneyInput('NaN'), isNull);
    expect(parseMoneyInput('Infinity'), isNull);
    expect(parseMoneyInput('1e5'), isNull);
    expect(parseMoneyInput('12abc'), isNull);
    expect(parseMoneyInput(''), isNull);
    expect(parseMoneyInput('99999999999999999999'), isNull);
  });
}
