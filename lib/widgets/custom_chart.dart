import 'dart:math' as math;
import 'package:flutter/material.dart';

import '../models/report_summary.dart';
import '../core/utils/currency_formatter.dart';
import '../core/utils/icon_data_helper.dart';

class SpendingLineChart extends StatelessWidget {
  final List<TrendDataPoint> trends;
  final String currencySymbol;
  final double height;

  const SpendingLineChart({
    super.key,
    required this.trends,
    required this.currencySymbol,
    this.height = 200,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final lineColor = theme.colorScheme.primary;

    if (trends.isEmpty) {
      return SizedBox(
        height: height,
        child: const Center(child: Text('No trend data available')),
      );
    }

    final maxVal = trends.fold<double>(0.0, (max, item) => math.max(max, item.totalDouble));

    return Column(
      children: [
        SizedBox(
          height: height - 30,
          width: double.infinity,
          child: CustomPaint(
            painter: _LineChartPainter(
              trends: trends,
              maxValue: maxVal == 0 ? 100 : maxVal,
              lineColor: lineColor,
              gridColor: theme.dividerColor.withValues(alpha: 0.2),
              textColor: theme.textTheme.bodySmall?.color?.withValues(alpha: 0.6) ?? Colors.grey,
            ),
          ),
        ),
        const SizedBox(height: 6),
        // Horizontal Labels
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: trends.asMap().entries.map((entry) {
            // Show subset of labels if many points
            final showLabel = trends.length <= 7 || entry.key % (trends.length ~/ 4) == 0;
            return Text(
              showLabel ? entry.value.label : '',
              style: theme.textTheme.bodySmall?.copyWith(fontSize: 11),
            );
          }).toList(),
        ),
      ],
    );
  }
}

class _LineChartPainter extends CustomPainter {
  final List<TrendDataPoint> trends;
  final double maxValue;
  final Color lineColor;
  final Color gridColor;
  final Color textColor;

  _LineChartPainter({
    required this.trends,
    required this.maxValue,
    required this.lineColor,
    required this.gridColor,
    required this.textColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (trends.isEmpty) return;

    final paintLine = Paint()
      ..color = lineColor
      ..strokeWidth = 3
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;

    final paintGrid = Paint()
      ..color = gridColor
      ..strokeWidth = 1
      ..style = PaintingStyle.stroke;

    final paintDot = Paint()
      ..color = lineColor
      ..style = PaintingStyle.fill;

    final paintDotInner = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.fill;

    // Draw horizontal grid lines (3 lines)
    for (int i = 0; i <= 3; i++) {
      final y = size.height - (size.height / 3 * i);
      canvas.drawLine(Offset(0, y), Offset(size.width, y), paintGrid);
    }

    if (trends.length == 1) {
      final pt = Offset(size.width / 2, size.height / 2);
      canvas.drawCircle(pt, 6, paintDot);
      canvas.drawCircle(pt, 3, paintDotInner);
      return;
    }

    final double stepX = size.width / (trends.length - 1);
    final List<Offset> points = [];

    for (int i = 0; i < trends.length; i++) {
      final x = i * stepX;
      final normalizedY = (trends[i].totalDouble / maxValue).clamp(0.0, 1.0);
      final y = size.height - (normalizedY * (size.height - 20)) - 10;
      points.add(Offset(x, y));
    }

    // Path for gradient fill
    final pathArea = Path();
    pathArea.moveTo(points.first.dx, size.height);
    pathArea.lineTo(points.first.dx, points.first.dy);

    final pathLine = Path();
    pathLine.moveTo(points.first.dx, points.first.dy);

    for (int i = 0; i < points.length - 1; i++) {
      final p1 = points[i];
      final p2 = points[i + 1];
      final controlPoint1 = Offset(p1.dx + (p2.dx - p1.dx) / 2, p1.dy);
      final controlPoint2 = Offset(p1.dx + (p2.dx - p1.dx) / 2, p2.dy);

      pathLine.cubicTo(controlPoint1.dx, controlPoint1.dy, controlPoint2.dx, controlPoint2.dy, p2.dx, p2.dy);
      pathArea.cubicTo(controlPoint1.dx, controlPoint1.dy, controlPoint2.dx, controlPoint2.dy, p2.dx, p2.dy);
    }

    pathArea.lineTo(points.last.dx, size.height);
    pathArea.close();

    // Area Gradient
    final gradient = LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [
        lineColor.withValues(alpha: 0.35),
        lineColor.withValues(alpha: 0.0),
      ],
    );

    final paintArea = Paint()
      ..shader = gradient.createShader(Rect.fromLTWH(0, 0, size.width, size.height))
      ..style = PaintingStyle.fill;

    canvas.drawPath(pathArea, paintArea);
    canvas.drawPath(pathLine, paintLine);

    // Draw data dots
    for (final pt in points) {
      canvas.drawCircle(pt, 5, paintDot);
      canvas.drawCircle(pt, 2.5, paintDotInner);
    }
  }

  @override
  bool shouldRepaint(covariant _LineChartPainter oldDelegate) {
    return oldDelegate.trends != trends ||
        oldDelegate.maxValue != maxValue ||
        oldDelegate.lineColor != lineColor ||
        oldDelegate.gridColor != gridColor ||
        oldDelegate.textColor != textColor;
  }
}

class CategoryDonutChart extends StatelessWidget {
  final List<CategorySpend> categories;
  final String currencySymbol;
  final double size;

  const CategoryDonutChart({
    super.key,
    required this.categories,
    required this.currencySymbol,
    this.size = 180,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final totalPaise = categories.fold<int>(0, (sum, item) => sum + item.totalMinorUnits);

    if (totalPaise == 0) {
      return SizedBox(
        height: size,
        child: const Center(child: Text('No expense data')),
      );
    }

    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        alignment: Alignment.center,
        children: [
          CustomPaint(
            size: Size(size, size),
            painter: _DonutChartPainter(
              categories: categories,
              totalPaise: totalPaise,
            ),
          ),
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Total',
                style: theme.textTheme.bodySmall?.copyWith(fontSize: 12),
              ),
              const SizedBox(height: 2),
              Text(
                CurrencyFormatter.formatPaise(totalPaise, symbol: currencySymbol),
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.bold,
                  fontSize: 15,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _DonutChartPainter extends CustomPainter {
  final List<CategorySpend> categories;
  final int totalPaise;

  _DonutChartPainter({
    required this.categories,
    required this.totalPaise,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = math.min(size.width, size.height) / 2 - 10;
    const strokeWidth = 20.0;

    double startAngle = -math.pi / 2;

    for (final cat in categories) {
      final sweepAngle = (cat.totalMinorUnits / totalPaise) * 2 * math.pi;

      final paint = Paint()
        ..color = Color(cat.colorValue)
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth
        ..strokeCap = StrokeCap.butt;

      canvas.drawArc(
        Rect.fromCircle(center: center, radius: radius),
        startAngle,
        sweepAngle - 0.04, // slight spacing gap between segments
        false,
        paint,
      );

      startAngle += sweepAngle;
    }
  }

  @override
  bool shouldRepaint(covariant _DonutChartPainter oldDelegate) {
    return oldDelegate.categories != categories || oldDelegate.totalPaise != totalPaise;
  }
}

class CategoryPieChart extends StatelessWidget {
  final List<CategorySpend> categories;
  final String currencySymbol;
  final double size;

  const CategoryPieChart({
    super.key,
    required this.categories,
    required this.currencySymbol,
    this.size = 200,
  });

  @override
  Widget build(BuildContext context) {
    final totalPaise = categories.fold<int>(0, (sum, item) => sum + item.totalMinorUnits);

    if (totalPaise == 0) {
      return SizedBox(
        height: size,
        child: const Center(child: Text('No expense data')),
      );
    }

    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        size: Size(size, size),
        painter: _PieChartPainter(
          categories: categories,
          totalPaise: totalPaise,
        ),
      ),
    );
  }
}

class _PieChartPainter extends CustomPainter {
  final List<CategorySpend> categories;
  final int totalPaise;

  _PieChartPainter({
    required this.categories,
    required this.totalPaise,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = math.min(size.width, size.height) / 2 - 8;

    double startAngle = -math.pi / 2;

    for (final cat in categories) {
      final sweepAngle = (cat.totalMinorUnits / totalPaise) * 2 * math.pi;

      final paintSlice = Paint()
        ..color = Color(cat.colorValue)
        ..style = PaintingStyle.fill;

      canvas.drawArc(
        Rect.fromCircle(center: center, radius: radius),
        startAngle,
        sweepAngle,
        true,
        paintSlice,
      );

      final paintBorder = Paint()
        ..color = Colors.white.withValues(alpha: 0.8)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.0;

      canvas.drawArc(
        Rect.fromCircle(center: center, radius: radius),
        startAngle,
        sweepAngle,
        true,
        paintBorder,
      );

      startAngle += sweepAngle;
    }
  }

  @override
  bool shouldRepaint(covariant _PieChartPainter oldDelegate) {
    return oldDelegate.categories != categories || oldDelegate.totalPaise != totalPaise;
  }
}

class CategoryBarChart extends StatelessWidget {
  final List<CategorySpend> categories;
  final String currencySymbol;
  final double height;

  const CategoryBarChart({
    super.key,
    required this.categories,
    required this.currencySymbol,
    this.height = 220,
  });

  String _formatCompact(int paise, String symbol) {
    final rupees = paise / 100.0;
    if (rupees >= 100000) {
      return '$symbol${(rupees / 100000).toStringAsFixed(1)}L';
    } else if (rupees >= 1000) {
      return '$symbol${(rupees / 1000).toStringAsFixed(1)}k';
    } else {
      return '$symbol${rupees.toStringAsFixed(0)}';
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final totalPaise = categories.fold<int>(0, (sum, item) => sum + item.totalMinorUnits);

    if (totalPaise == 0 || categories.isEmpty) {
      return SizedBox(
        height: height,
        child: const Center(child: Text('No expense data')),
      );
    }

    final maxPaise = categories.fold<int>(0, (max, item) => math.max(max, item.totalMinorUnits));
    final effectiveMax = maxPaise == 0 ? 1 : maxPaise;
    final maxBarHeight = height - 95;

    Widget buildBar(CategorySpend cat) {
      final color = Color(cat.colorValue);
      final barHeight = math.max(6.0, (cat.totalMinorUnits / effectiveMax) * maxBarHeight);
      final iconData = IconDataHelper.getIcon(cat.iconCodePoint);

      return SizedBox(
        width: 58,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            // Amount & Percentage
            Text(
              _formatCompact(cat.totalMinorUnits, currencySymbol),
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.bold,
                color: theme.textTheme.bodySmall?.color,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            Text(
              '${cat.percentage.toStringAsFixed(0)}%',
              style: TextStyle(
                fontSize: 9,
                fontWeight: FontWeight.w600,
                color: theme.textTheme.bodySmall?.color?.withValues(alpha: 0.6),
              ),
            ),
            const SizedBox(height: 6),
            // The Bar
            Container(
              height: barHeight,
              width: 24,
              decoration: BoxDecoration(
                color: color,
                borderRadius: const BorderRadius.vertical(top: Radius.circular(8)),
                boxShadow: [
                  BoxShadow(
                    color: color.withValues(alpha: 0.25),
                    blurRadius: 4,
                    offset: const Offset(0, 2),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            // Category Icon
            Container(
              padding: const EdgeInsets.all(5),
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.15),
                shape: BoxShape.circle,
              ),
              child: Icon(iconData, size: 14, color: color),
            ),
            const SizedBox(height: 4),
            // Category Name
            Text(
              cat.categoryName,
              style: theme.textTheme.bodySmall?.copyWith(fontSize: 10, fontWeight: FontWeight.w500),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
            ),
          ],
        ),
      );
    }

    if (categories.length <= 5) {
      return SizedBox(
        height: height,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: categories.map((cat) => buildBar(cat)).toList(),
        ),
      );
    }

    return SizedBox(
      height: height,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        physics: const BouncingScrollPhysics(),
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: categories.map((cat) {
            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: buildBar(cat),
            );
          }).toList(),
        ),
      ),
    );
  }
}

class CategoryRankBarChart extends StatelessWidget {
  final List<CategorySpend> categories;
  final String currencySymbol;

  const CategoryRankBarChart({
    super.key,
    required this.categories,
    required this.currencySymbol,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final totalPaise = categories.fold<int>(0, (sum, item) => sum + item.totalMinorUnits);

    if (totalPaise == 0 || categories.isEmpty) {
      return const SizedBox(
        height: 140,
        child: Center(child: Text('No expense data')),
      );
    }

    final maxPaise = categories.fold<int>(0, (max, item) => math.max(max, item.totalMinorUnits));
    final effectiveMax = maxPaise == 0 ? 1 : maxPaise;

    return ListView.separated(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      itemCount: categories.length,
      separatorBuilder: (_, __) => const SizedBox(height: 10),
      itemBuilder: (ctx, idx) {
        final cat = categories[idx];
        final color = Color(cat.colorValue);
        final ratio = (cat.totalMinorUnits / effectiveMax).clamp(0.02, 1.0);
        final iconData = IconDataHelper.getIcon(cat.iconCodePoint);

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                // Rank number
                Container(
                  width: 22,
                  height: 22,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: idx < 3
                        ? theme.colorScheme.primary.withValues(alpha: 0.15)
                        : theme.dividerColor.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    '#${idx + 1}',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.bold,
                      color: idx < 3 ? theme.colorScheme.primary : Colors.grey,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                // Icon
                Container(
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Icon(iconData, size: 14, color: color),
                ),
                const SizedBox(width: 8),
                // Name
                Expanded(
                  child: Text(
                    cat.categoryName,
                    style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                // Amount
                Text(
                  CurrencyFormatter.formatPaise(cat.totalMinorUnits, symbol: currencySymbol),
                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                ),
                const SizedBox(width: 6),
                // Percentage badge
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    '${cat.percentage.toStringAsFixed(1)}%',
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.bold,
                      color: color,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            // Progress Bar Track & Fill
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: Stack(
                children: [
                  Container(
                    height: 8,
                    width: double.infinity,
                    color: theme.dividerColor.withValues(alpha: 0.2),
                  ),
                  FractionallySizedBox(
                    widthFactor: ratio,
                    child: Container(
                      height: 8,
                      decoration: BoxDecoration(
                        color: color,
                        borderRadius: BorderRadius.circular(6),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

class CategoryLineGraph extends StatelessWidget {
  final List<CategorySpend> categories;
  final String currencySymbol;
  final double height;

  const CategoryLineGraph({
    super.key,
    required this.categories,
    required this.currencySymbol,
    this.height = 220,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final totalPaise = categories.fold<int>(0, (sum, item) => sum + item.totalMinorUnits);

    if (totalPaise == 0 || categories.isEmpty) {
      return SizedBox(
        height: height,
        child: const Center(child: Text('No expense data')),
      );
    }

    final maxPaise = categories.fold<int>(0, (max, item) => math.max(max, item.totalMinorUnits));
    final effectiveMax = maxPaise == 0 ? 1 : maxPaise;

    return SizedBox(
      height: height,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final chartWidth = math.max(constraints.maxWidth, categories.length * 64.0);
          final chartContent = SizedBox(
            width: chartWidth,
            height: height,
            child: CustomPaint(
              painter: _CategoryLineGraphPainter(
                categories: categories,
                effectiveMax: effectiveMax,
                theme: theme,
                currencySymbol: currencySymbol,
              ),
            ),
          );

          if (categories.length <= 5) {
            return chartContent;
          }

          return SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            physics: const BouncingScrollPhysics(),
            child: chartContent,
          );
        },
      ),
    );
  }
}

class _CategoryLineGraphPainter extends CustomPainter {
  final List<CategorySpend> categories;
  final int effectiveMax;
  final ThemeData theme;
  final String currencySymbol;

  _CategoryLineGraphPainter({
    required this.categories,
    required this.effectiveMax,
    required this.theme,
    required this.currencySymbol,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (categories.isEmpty) return;

    const topPadding = 28.0;
    const bottomPadding = 48.0;
    final drawHeight = size.height - topPadding - bottomPadding;
    final n = categories.length;
    final stepX = n > 1 ? (size.width - 60) / (n - 1) : 0.0;
    const startX = 30.0;

    // Background grid lines (3 subtle horizontal dashes)
    final gridPaint = Paint()
      ..color = theme.dividerColor.withValues(alpha: 0.15)
      ..strokeWidth = 1;
    for (int i = 0; i <= 3; i++) {
      final y = topPadding + (drawHeight / 3 * i);
      canvas.drawLine(Offset(10, y), Offset(size.width - 10, y), gridPaint);
    }

    final points = <Offset>[];
    for (int i = 0; i < n; i++) {
      final x = n > 1 ? startX + i * stepX : size.width / 2;
      final ratio = (categories[i].totalMinorUnits / effectiveMax).clamp(0.05, 1.0);
      final y = topPadding + drawHeight * (1.0 - ratio);
      points.add(Offset(x, y));
    }

    if (points.length >= 2) {
      // Area path
      final areaPath = Path()..moveTo(points.first.dx, topPadding + drawHeight);
      areaPath.lineTo(points.first.dx, points.first.dy);

      final linePath = Path()..moveTo(points.first.dx, points.first.dy);

      for (int i = 0; i < points.length - 1; i++) {
        final p1 = points[i];
        final p2 = points[i + 1];
        final cp1 = Offset(p1.dx + (p2.dx - p1.dx) / 2, p1.dy);
        final cp2 = Offset(p1.dx + (p2.dx - p1.dx) / 2, p2.dy);

        linePath.cubicTo(cp1.dx, cp1.dy, cp2.dx, cp2.dy, p2.dx, p2.dy);
        areaPath.cubicTo(cp1.dx, cp1.dy, cp2.dx, cp2.dy, p2.dx, p2.dy);
      }

      areaPath.lineTo(points.last.dx, topPadding + drawHeight);
      areaPath.close();

      // Area gradient
      final areaPaint = Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            theme.colorScheme.primary.withValues(alpha: 0.28),
            theme.colorScheme.primary.withValues(alpha: 0.0),
          ],
        ).createShader(Rect.fromLTWH(0, topPadding, size.width, drawHeight))
        ..style = PaintingStyle.fill;
      canvas.drawPath(areaPath, areaPaint);

      // Stroke line
      final strokePaint = Paint()
        ..color = theme.colorScheme.primary
        ..strokeWidth = 3.0
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round;
      canvas.drawPath(linePath, strokePaint);
    }

    // Draw point markers and labels
    for (int i = 0; i < n; i++) {
      final pt = points[i];
      final cat = categories[i];
      final color = Color(cat.colorValue);

      // Outer dot & center white
      final dotPaint = Paint()..color = color;
      final whitePaint = Paint()..color = Colors.white;
      canvas.drawCircle(pt, 6, dotPaint);
      canvas.drawCircle(pt, 3, whitePaint);

      // Value label on top
      final amountStr = (cat.totalMinorUnits / 100).toStringAsFixed(0);
      final textPainter = TextPainter(
        text: TextSpan(
          text: '$currencySymbol$amountStr',
          style: TextStyle(
            color: theme.textTheme.bodySmall?.color,
            fontSize: 10,
            fontWeight: FontWeight.bold,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      textPainter.paint(canvas, Offset(pt.dx - textPainter.width / 2, pt.dy - 18));

      // Category name below
      final namePainter = TextPainter(
        text: TextSpan(
          text: cat.categoryName,
          style: TextStyle(
            color: theme.textTheme.bodySmall?.color?.withValues(alpha: 0.75),
            fontSize: 9.5,
            fontWeight: FontWeight.w500,
          ),
        ),
        textDirection: TextDirection.ltr,
        maxLines: 1,
        ellipsis: '..',
      )..layout(maxWidth: 55);
      namePainter.paint(canvas, Offset(pt.dx - namePainter.width / 2, size.height - bottomPadding + 18));
    }
  }

  @override
  bool shouldRepaint(covariant _CategoryLineGraphPainter oldDelegate) {
    return oldDelegate.categories != categories || oldDelegate.effectiveMax != effectiveMax;
  }
}

class Category3DBarChart extends StatelessWidget {
  final List<CategorySpend> categories;
  final String currencySymbol;
  final double height;

  const Category3DBarChart({
    super.key,
    required this.categories,
    required this.currencySymbol,
    this.height = 220,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final totalPaise = categories.fold<int>(0, (sum, item) => sum + item.totalMinorUnits);

    if (totalPaise == 0 || categories.isEmpty) {
      return SizedBox(
        height: height,
        child: const Center(child: Text('No expense data')),
      );
    }

    final maxPaise = categories.fold<int>(0, (max, item) => math.max(max, item.totalMinorUnits));
    final effectiveMax = maxPaise == 0 ? 1 : maxPaise;
    final maxBarHeight = height - 110;

    Widget build3DBar(CategorySpend cat) {
      final color = Color(cat.colorValue);
      final barHeight = math.max(8.0, (cat.totalMinorUnits / effectiveMax) * maxBarHeight);
      final iconData = IconDataHelper.getIcon(cat.iconCodePoint);

      return SizedBox(
        width: 62,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            // Top amount label
            Text(
              '$currencySymbol${(cat.totalMinorUnits / 100).toStringAsFixed(0)}',
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.bold,
                color: theme.textTheme.bodySmall?.color,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            Text(
              '${cat.percentage.toStringAsFixed(0)}%',
              style: TextStyle(
                fontSize: 9,
                fontWeight: FontWeight.w600,
                color: theme.textTheme.bodySmall?.color?.withValues(alpha: 0.6),
              ),
            ),
            const SizedBox(height: 6),
            // The 3D isometric Bar
            SizedBox(
              width: 38,
              height: barHeight + 10,
              child: CustomPaint(
                painter: _Isometric3DBarPainter(
                  color: color,
                  barHeight: barHeight,
                ),
              ),
            ),
            const SizedBox(height: 8),
            // Icon
            Container(
              padding: const EdgeInsets.all(5),
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.15),
                shape: BoxShape.circle,
              ),
              child: Icon(iconData, size: 14, color: color),
            ),
            const SizedBox(height: 4),
            Text(
              cat.categoryName,
              style: theme.textTheme.bodySmall?.copyWith(fontSize: 10, fontWeight: FontWeight.w500),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
            ),
          ],
        ),
      );
    }

    if (categories.length <= 5) {
      return SizedBox(
        height: height,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: categories.map((cat) => build3DBar(cat)).toList(),
        ),
      );
    }

    return SizedBox(
      height: height,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        physics: const BouncingScrollPhysics(),
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: categories.map((cat) {
            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: build3DBar(cat),
            );
          }).toList(),
        ),
      ),
    );
  }
}

class _Isometric3DBarPainter extends CustomPainter {
  final Color color;
  final double barHeight;

  _Isometric3DBarPainter({
    required this.color,
    required this.barHeight,
  });

  @override
  void paint(Canvas canvas, Size size) {
    const w = 22.0;
    const dx = 7.0;
    const dy = 7.0;
    const x0 = 4.0;
    final y0 = size.height - barHeight - dy;

    final topColor = Color.lerp(color, Colors.white, 0.45)!;
    final sideColor = Color.lerp(color, Colors.black, 0.38)!;

    // 1. Drop shadow under base
    final shadowPath = Path()
      ..moveTo(x0, size.height - dy)
      ..lineTo(x0 + dx, size.height - dy * 2)
      ..lineTo(x0 + w + dx, size.height - dy * 2)
      ..lineTo(x0 + w, size.height - dy)
      ..close();
    canvas.drawPath(
      shadowPath,
      Paint()
        ..color = Colors.black.withValues(alpha: 0.12)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2),
    );

    // 2. Right 3D Face (side shadow)
    final rightPath = Path()
      ..moveTo(x0 + w, y0 + dy)
      ..lineTo(x0 + w + dx, y0)
      ..lineTo(x0 + w + dx, y0 + barHeight)
      ..lineTo(x0 + w, y0 + dy + barHeight)
      ..close();
    canvas.drawPath(rightPath, Paint()..color = sideColor);

    // 3. Top 3D Face (top highlight)
    final topPath = Path()
      ..moveTo(x0, y0 + dy)
      ..lineTo(x0 + dx, y0)
      ..lineTo(x0 + w + dx, y0)
      ..lineTo(x0 + w, y0 + dy)
      ..close();
    canvas.drawPath(topPath, Paint()..color = topColor);

    // 4. Front Face (main color)
    final frontPath = Path()
      ..moveTo(x0, y0 + dy)
      ..lineTo(x0 + w, y0 + dy)
      ..lineTo(x0 + w, y0 + dy + barHeight)
      ..lineTo(x0, y0 + dy + barHeight)
      ..close();
    canvas.drawPath(
      frontPath,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [color, Color.lerp(color, Colors.black, 0.15)!],
        ).createShader(Rect.fromLTWH(x0, y0 + dy, w, barHeight)),
    );
  }

  @override
  bool shouldRepaint(covariant _Isometric3DBarPainter oldDelegate) {
    return oldDelegate.color != color || oldDelegate.barHeight != barHeight;
  }
}

class CategoryPyramidChart extends StatelessWidget {
  final List<CategorySpend> categories;
  final String currencySymbol;
  final double height;

  const CategoryPyramidChart({
    super.key,
    required this.categories,
    required this.currencySymbol,
    this.height = 230,
  });

  @override
  Widget build(BuildContext context) {
    final totalPaise = categories.fold<int>(0, (sum, item) => sum + item.totalMinorUnits);

    if (totalPaise == 0 || categories.isEmpty) {
      return SizedBox(
        height: height,
        child: const Center(child: Text('No expense data')),
      );
    }

    final topCategories = categories.take(6).toList();

    return SizedBox(
      height: height,
      child: Row(
        children: [
          // The 3D Pyramid Canvas
          Expanded(
            flex: 5,
            child: CustomPaint(
              size: Size.infinite,
              painter: _PyramidPainter(categories: topCategories),
            ),
          ),
          const SizedBox(width: 8),
          // Legend / Labels beside each tier
          Expanded(
            flex: 6,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: topCategories.map((cat) {
                final color = Color(cat.colorValue);
                final iconData = IconDataHelper.getIcon(cat.iconCodePoint);

                return Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(4),
                      decoration: BoxDecoration(
                        color: color.withValues(alpha: 0.15),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(iconData, size: 12, color: color),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        cat.categoryName,
                        style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 11.5),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    Text(
                      '${cat.percentage.toStringAsFixed(0)}%',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                        color: color,
                      ),
                    ),
                  ],
                );
              }).toList(),
            ),
          ),
        ],
      ),
    );
  }
}

class _PyramidPainter extends CustomPainter {
  final List<CategorySpend> categories;

  _PyramidPainter({required this.categories});

  @override
  void paint(Canvas canvas, Size size) {
    if (categories.isEmpty) return;

    final n = categories.length;
    const padTop = 10.0;
    const padBottom = 10.0;
    final availableHeight = size.height - padTop - padBottom;
    final tierHeight = availableHeight / n;
    final centerX = size.width * 0.45;
    final maxHalfWidth = size.width * 0.40;
    const depthX = 14.0;
    const depthY = 6.0;

    for (int i = 0; i < n; i++) {
      final cat = categories[i];
      final color = Color(cat.colorValue);
      final sideColor = Color.lerp(color, Colors.black, 0.35)!;
      final topHighlight = Color.lerp(color, Colors.white, 0.4)!;

      final yTop = padTop + i * tierHeight;
      final yBottom = yTop + tierHeight - 2.5;

      final ratioTop = i / n;
      final ratioBottom = (i + 1) / n;

      final halfWTop = ratioTop * maxHalfWidth + 6.0;
      final halfWBottom = ratioBottom * maxHalfWidth + 6.0;

      // 1. Front Trapezoid Face
      final frontPath = Path()
        ..moveTo(centerX - halfWTop, yTop)
        ..lineTo(centerX + halfWTop, yTop)
        ..lineTo(centerX + halfWBottom, yBottom)
        ..lineTo(centerX - halfWBottom, yBottom)
        ..close();

      canvas.drawPath(
        frontPath,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [topHighlight, color],
          ).createShader(Rect.fromLTRB(centerX - halfWBottom, yTop, centerX + halfWBottom, yBottom)),
      );

      // 2. 3D Right Bevel
      final rightBevel = Path()
        ..moveTo(centerX + halfWTop, yTop)
        ..lineTo(centerX + halfWTop + depthX, yTop - depthY)
        ..lineTo(centerX + halfWBottom + depthX, yBottom - depthY)
        ..lineTo(centerX + halfWBottom, yBottom)
        ..close();

      canvas.drawPath(rightBevel, Paint()..color = sideColor);
    }
  }

  @override
  bool shouldRepaint(covariant _PyramidPainter oldDelegate) {
    return oldDelegate.categories != categories;
  }
}

class CategoryStackedCubeChart extends StatelessWidget {
  final List<CategorySpend> categories;
  final String currencySymbol;
  final double height;

  const CategoryStackedCubeChart({
    super.key,
    required this.categories,
    required this.currencySymbol,
    this.height = 230,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final totalPaise = categories.fold<int>(0, (sum, item) => sum + item.totalMinorUnits);

    if (totalPaise == 0 || categories.isEmpty) {
      return SizedBox(
        height: height,
        child: const Center(child: Text('No expense data')),
      );
    }

    final topCategories = categories.take(6).toList();

    return SizedBox(
      height: height,
      child: Row(
        children: [
          // 3D Isometric Stacked Cubes Canvas
          Expanded(
            flex: 5,
            child: CustomPaint(
              size: Size.infinite,
              painter: _StackedCubePainter(categories: topCategories),
            ),
          ),
          const SizedBox(width: 8),
          // Legend / Labels
          Expanded(
            flex: 6,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: topCategories.map((cat) {
                final color = Color(cat.colorValue);
                final iconData = IconDataHelper.getIcon(cat.iconCodePoint);

                return Row(
                  children: [
                    Container(
                      width: 14,
                      height: 14,
                      decoration: BoxDecoration(
                        color: color,
                        borderRadius: BorderRadius.circular(3),
                        boxShadow: [
                          BoxShadow(color: color.withValues(alpha: 0.3), blurRadius: 2),
                        ],
                      ),
                      child: Icon(iconData, size: 9, color: Colors.white),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        cat.categoryName,
                        style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 11.5),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    Text(
                      CurrencyFormatter.formatPaise(cat.totalMinorUnits, symbol: currencySymbol),
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                        color: theme.textTheme.bodySmall?.color,
                      ),
                    ),
                  ],
                );
              }).toList(),
            ),
          ),
        ],
      ),
    );
  }
}

class _StackedCubePainter extends CustomPainter {
  final List<CategorySpend> categories;

  _StackedCubePainter({required this.categories});

  @override
  void paint(Canvas canvas, Size size) {
    if (categories.isEmpty) return;

    final totalPaise = categories.fold<int>(0, (s, c) => s + c.totalMinorUnits);
    if (totalPaise == 0) return;

    final n = categories.length;
    const padTop = 15.0;
    const padBottom = 20.0;
    final availableHeight = size.height - padTop - padBottom;
    final centerX = size.width * 0.45;
    const cubeW = 42.0;
    const cubeD = 12.0;

    double currentY = padTop;

    // Draw from top to bottom
    for (int i = 0; i < n; i++) {
      final cat = categories[i];
      final color = Color(cat.colorValue);
      final topColor = Color.lerp(color, Colors.white, 0.45)!;
      final rightColor = Color.lerp(color, Colors.black, 0.35)!;

      final sliceHeight = math.max(14.0, (cat.totalMinorUnits / totalPaise) * availableHeight);

      // Top Diamond Face
      if (i == 0) {
        final topFace = Path()
          ..moveTo(centerX, currentY)
          ..lineTo(centerX + cubeW / 2, currentY + cubeD / 2)
          ..lineTo(centerX, currentY + cubeD)
          ..lineTo(centerX - cubeW / 2, currentY + cubeD / 2)
          ..close();
        canvas.drawPath(topFace, Paint()..color = topColor);
      }

      // Left Front Face
      final leftFace = Path()
        ..moveTo(centerX - cubeW / 2, currentY + cubeD / 2)
        ..lineTo(centerX, currentY + cubeD)
        ..lineTo(centerX, currentY + cubeD + sliceHeight)
        ..lineTo(centerX - cubeW / 2, currentY + cubeD / 2 + sliceHeight)
        ..close();
      canvas.drawPath(
        leftFace,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [color, Color.lerp(color, Colors.black, 0.15)!],
          ).createShader(Rect.fromLTWH(centerX - cubeW / 2, currentY, cubeW / 2, sliceHeight + cubeD)),
      );

      // Right Front Face (shaded)
      final rightFace = Path()
        ..moveTo(centerX, currentY + cubeD)
        ..lineTo(centerX + cubeW / 2, currentY + cubeD / 2)
        ..lineTo(centerX + cubeW / 2, currentY + cubeD / 2 + sliceHeight)
        ..lineTo(centerX, currentY + cubeD + sliceHeight)
        ..close();
      canvas.drawPath(rightFace, Paint()..color = rightColor);

      // Separator groove between cubes
      final groovePaint = Paint()
        ..color = Colors.black.withValues(alpha: 0.25)
        ..strokeWidth = 1.0
        ..style = PaintingStyle.stroke;
      canvas.drawLine(
        Offset(centerX - cubeW / 2, currentY + cubeD / 2 + sliceHeight),
        Offset(centerX, currentY + cubeD + sliceHeight),
        groovePaint,
      );
      canvas.drawLine(
        Offset(centerX, currentY + cubeD + sliceHeight),
        Offset(centerX + cubeW / 2, currentY + cubeD / 2 + sliceHeight),
        groovePaint,
      );

      currentY += sliceHeight;
    }
  }

  @override
  bool shouldRepaint(covariant _StackedCubePainter oldDelegate) {
    return oldDelegate.categories != categories;
  }
}
