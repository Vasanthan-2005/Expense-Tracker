import 'package:intl/intl.dart';

/// Largest amount (in major units) accepted from user input: ₹1,000 crore.
/// Keeps minor-unit sums far below SQLite's 64-bit integer limit.
const double maxMoneyInput = 10000000000;

final RegExp _groupingComma = RegExp(r',\d{3}$');

/// Parses a money amount typed by the user. Unlike [double.tryParse] it rejects
/// NaN/Infinity and absurd magnitudes, ignores thousands separators ("1,000") and
/// accepts a comma decimal separator ("12,50"). Returns null if invalid.
double? parseMoneyInput(String raw) {
  var text = raw.trim().replaceAll(' ', '').replaceAll('\u00A0', '');
  if (text.isEmpty) return null;
  final commaCount = ','.allMatches(text).length;
  if (text.contains('.') || commaCount > 1 || _groupingComma.hasMatch(text)) {
    // "1,000.50", "1,00,000" (Indian grouping) or "12,500": commas are separators.
    text = text.replaceAll(',', '');
  } else if (commaCount == 1) {
    text = text.replaceAll(',', '.'); // "12,50" -> 12.50
  }
  if (!RegExp(r'^[+-]?(\d+\.?\d*|\.\d+)$').hasMatch(text)) return null;
  final value = double.tryParse(text);
  if (value == null || !value.isFinite || value.abs() > maxMoneyInput) return null;
  return value;
}

class CurrencyFormatter {
  static String formatPaise(int paise, {String symbol = '₹'}) {
    final double amount = paise / 100.0;
    final formatter = NumberFormat.currency(
      symbol: '$symbol ',
      decimalDigits: 2,
    );
    return formatter.format(amount);
  }

  static String formatDouble(double amount, {String symbol = '₹'}) {
    final formatter = NumberFormat.currency(
      symbol: '$symbol ',
      decimalDigits: 2,
    );
    return formatter.format(amount);
  }

  /// Compact format for charts and small metric cards (e.g. 1.2k, 5M)
  static String formatCompact(int paise, {String symbol = '₹'}) {
    final double amount = paise / 100.0;
    if (amount >= 1000000) {
      return '$symbol${(amount / 1000000).toStringAsFixed(1)}M';
    } else if (amount >= 10000) {
      return '$symbol${(amount / 1000).toStringAsFixed(1)}k';
    } else {
      return '$symbol${amount.toStringAsFixed(0)}';
    }
  }
}
