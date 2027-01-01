import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../../theme/app_theme.dart';
import '../dynamic_component.dart';

/// Contract §2.7 `chart`: bar | line | pie, hand-rolled with CustomPaint
/// (no chart libraries). Real scaled rendering: axes, gridlines, tick labels,
/// unit-aware values, legend, x/y axis labels.
class DynamicChart extends StatelessWidget {
  const DynamicChart({required this.spec, super.key});

  final DynamicComponentSpec spec;

  static const List<Color> palette = <Color>[
    AppColors.accent,
    AppColors.success,
    AppColors.danger,
    Color(0xFF8AB4F8),
    Color(0xFFC58AF9),
    Color(0xFFF2C57C),
  ];

  static Color _colorAt(int index) => palette[index % palette.length];

  List<String> get _labels => spec.data['labels'] is List
      ? (spec.data['labels'] as List).map((e) => e.toString()).toList()
      : const <String>[];

  List<_ChartSeries> get _series {
    if (spec.data['series'] is! List) return const <_ChartSeries>[];
    return (spec.data['series'] as List)
        .whereType<Map>()
        .map((row) {
          final map = Map<String, dynamic>.from(row);
          final values = map['values'] is List
              ? (map['values'] as List)
                  .whereType<num>()
                  .map((e) => e.toDouble())
                  .toList()
              : const <double>[];
          return _ChartSeries(name: (map['name'] ?? '').toString(), values: values);
        })
        .where((series) => series.values.isNotEmpty)
        .toList();
  }

  static String _fmtTick(double value, String? unit) {
    final text = value == value.roundToDouble()
        ? value.toStringAsFixed(0)
        : value.toStringAsFixed(1);
    return unit == null || unit.isEmpty ? text : '$text$unit';
  }

  @override
  Widget build(BuildContext context) {
    final data = spec.data;
    final chartType = (data['chartType'] ?? 'bar').toString().toLowerCase();
    final labels = _labels;
    final series = _series;
    final title = data['title']?.toString();
    final xLabel = data['xLabel']?.toString();
    final yLabel = data['yLabel']?.toString();
    final unit = data['unit']?.toString();
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;

    final hasData = labels.isNotEmpty &&
        series.isNotEmpty &&
        series.any((item) => item.values.isNotEmpty);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(AppTheme.spacing),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (title != null && title.isNotEmpty) ...[
              Text(title, style: Theme.of(context).textTheme.titleSmall),
              const SizedBox(height: 10),
            ],
            if (!hasData)
              Text(
                'No chart data available.',
                style: TextStyle(fontSize: 12, color: muted),
              )
            else if (chartType == 'pie')
              _buildPie(context, labels, series, muted)
            else
              _buildCartesian(context, chartType, labels, series, xLabel, yLabel, unit),
            if (hasData) ...[
              const SizedBox(height: 12),
              _buildLegend(context, labels, series, chartType),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildCartesian(
    BuildContext context,
    String chartType,
    List<String> labels,
    List<_ChartSeries> series,
    String? xLabel,
    String? yLabel,
    String? unit,
  ) {
    var minValue = 0.0;
    var maxValue = 0.0;
    for (final item in series) {
      for (final value in item.values) {
        if (value < minValue) minValue = value;
        if (value > maxValue) maxValue = value;
      }
    }
    if (maxValue == minValue) maxValue = minValue + 1;

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = math.max(constraints.maxWidth, 72 + labels.length * 58.0);
        const height = 250.0;
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: SizedBox(
            width: width,
            height: height,
            child: CustomPaint(
              painter: _CartesianChartPainter(
                chartType: chartType,
                labels: labels,
                series: series,
                minValue: minValue,
                maxValue: maxValue,
                unit: unit,
                xLabel: xLabel,
                yLabel: yLabel,
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildPie(
    BuildContext context,
    List<String> labels,
    List<_ChartSeries> series,
    Color muted,
  ) {
    final length = math.max(
      labels.length,
      series.fold<int>(0, (max, item) => math.max(max, item.values.length)),
    );
    final totals = List<double>.filled(length, 0);
    for (final item in series) {
      for (var i = 0; i < item.values.length && i < length; i++) {
        if (item.values[i] > 0) totals[i] += item.values[i];
      }
    }
    final total = totals.fold<double>(0, (sum, value) => sum + value);
    final pieLabels = <String>[
      for (var i = 0; i < length; i++)
        if (i < labels.length) labels[i] else 'Item ${i + 1}',
    ];

    if (total <= 0) {
      return Text('No chart data available.', style: TextStyle(fontSize: 12, color: muted));
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final size = math.min(constraints.maxWidth, 230.0);
        return Center(
          child: SizedBox(
            width: size,
            height: size,
            child: CustomPaint(painter: _PieChartPainter(totals: totals, labels: pieLabels)),
          ),
        );
      },
    );
  }

  Widget _buildLegend(
      BuildContext context, List<String> labels, List<_ChartSeries> series, String chartType) {
    final entries = chartType == 'pie'
        ? <MapEntry<Color, String>>[
            for (var i = 0; i < labels.length; i++)
              MapEntry<Color, String>(_colorAt(i), labels[i]),
          ]
        : <MapEntry<Color, String>>[
            for (var i = 0; i < series.length; i++)
              MapEntry<Color, String>(
                _colorAt(i),
                series[i].name.isEmpty ? 'Series ${i + 1}' : series[i].name,
              ),
          ];
    return Wrap(
      spacing: 14,
      runSpacing: 6,
      children: entries
          .map((entry) => Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      color: entry.key,
                      borderRadius: BorderRadius.circular(3),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    entry.value,
                    style: TextStyle(
                      fontSize: 11,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ))
          .toList(),
    );
  }
}

class _ChartSeries {
  const _ChartSeries({required this.name, required this.values});

  final String name;
  final List<double> values;
}

void _paintLabel(
  Canvas canvas,
  String text,
  Offset anchor,
  TextStyle style, {
  bool centered = false,
  bool rightAligned = false,
  bool middleBaseline = false,
  double maxWidth = 220,
}) {
  final painter = TextPainter(
    text: TextSpan(text: text, style: style),
    textDirection: TextDirection.ltr,
    maxLines: 1,
    ellipsis: '…',
  )..layout(maxWidth: maxWidth);
  var dx = anchor.dx;
  if (centered) dx -= painter.size.width / 2;
  if (rightAligned) dx -= painter.size.width;
  var dy = anchor.dy;
  if (middleBaseline) dy -= painter.size.height / 2;
  painter.paint(canvas, Offset(dx, dy));
}

class _CartesianChartPainter extends CustomPainter {
  _CartesianChartPainter({
    required this.chartType,
    required this.labels,
    required this.series,
    required this.minValue,
    required this.maxValue,
    required this.unit,
    required this.xLabel,
    required this.yLabel,
  });

  final String chartType;
  final List<String> labels;
  final List<_ChartSeries> series;
  final double minValue;
  final double maxValue;
  final String? unit;
  final String? xLabel;
  final String? yLabel;

  static const double _left = 48;
  static const double _bottom = 34;
  static const double _top = 16;
  static const double _right = 14;

  double _yFor(double value, Rect plot) {
    final t = ((value - minValue) / (maxValue - minValue)).clamp(0.0, 1.0);
    return plot.bottom - plot.height * t;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final plot = Rect.fromLTRB(_left, _top, size.width - _right, size.height - _bottom);
    if (plot.width <= 4 || plot.height <= 4) return;

    final gridPaint = Paint()
      ..color = AppColors.border.withOpacity(0.65)
      ..strokeWidth = 1;
    final axisPaint = Paint()
      ..color = AppColors.border
      ..strokeWidth = 1.2;
    final tickStyle = TextStyle(color: AppColors.muted, fontSize: 10);
    final axisStyle = TextStyle(color: AppColors.muted, fontSize: 10);
    final valueStyle = TextStyle(color: AppColors.muted, fontSize: 9);

    const ticks = 4;
    for (var i = 0; i <= ticks; i++) {
      final value = minValue + (maxValue - minValue) * i / ticks;
      final y = _yFor(value, plot);
      canvas.drawLine(Offset(plot.left, y), Offset(plot.right, y), gridPaint);
      _paintLabel(
        canvas,
        DynamicChart._fmtTick(value, unit),
        Offset(plot.left - 6, y),
        tickStyle,
        rightAligned: true,
        middleBaseline: true,
        maxWidth: _left - 10,
      );
    }

    canvas.drawLine(Offset(plot.left, plot.top), Offset(plot.left, plot.bottom), axisPaint);
    canvas.drawLine(Offset(plot.left, plot.bottom), Offset(plot.right, plot.bottom), axisPaint);

    final groupWidth = plot.width / math.max(labels.length, 1);
    for (var i = 0; i < labels.length; i++) {
      _paintLabel(
        canvas,
        labels[i],
        Offset(plot.left + groupWidth * (i + 0.5), plot.bottom + 7),
        tickStyle,
        centered: true,
        maxWidth: groupWidth - 4,
      );
    }

    if (xLabel != null && xLabel!.isNotEmpty) {
      _paintLabel(
        canvas,
        xLabel!,
        Offset((plot.left + plot.right) / 2, size.height - 13),
        axisStyle,
        centered: true,
      );
    }
    if (yLabel != null && yLabel!.isNotEmpty) {
      canvas.save();
      canvas.translate(11, (plot.top + plot.bottom) / 2);
      canvas.rotate(-math.pi / 2);
      _paintLabel(canvas, yLabel!, Offset.zero, axisStyle, centered: true, middleBaseline: true);
      canvas.restore();
    }

    if (chartType == 'line') {
      final showValues = labels.length <= 12;
      for (var s = 0; s < series.length; s++) {
        final color = DynamicChart._colorAt(s);
        final values = series[s].values;
        final path = Path();
        for (var i = 0; i < values.length && i < labels.length; i++) {
          final x = plot.left + groupWidth * (i + 0.5);
          final y = _yFor(values[i], plot);
          if (i == 0) {
            path.moveTo(x, y);
          } else {
            path.lineTo(x, y);
          }
        }
        canvas.drawPath(
          path,
          Paint()
            ..color = color
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2
            ..strokeJoin = StrokeJoin.round,
        );
        for (var i = 0; i < values.length && i < labels.length; i++) {
          final x = plot.left + groupWidth * (i + 0.5);
          final y = _yFor(values[i], plot);
          canvas.drawCircle(Offset(x, y), 3, Paint()..color = color);
          if (showValues) {
            _paintLabel(
              canvas,
              DynamicChart._fmtTick(values[i], unit),
              Offset(x, y - 14),
              valueStyle,
              centered: true,
              maxWidth: groupWidth,
            );
          }
        }
      }
    } else {
      final barCount = series.length;
      final groupPad = groupWidth * 0.16;
      final barWidth = (groupWidth - groupPad * 2) / math.max(barCount, 1);
      final showValues = labels.length <= 16;
      for (var s = 0; s < barCount; s++) {
        final color = DynamicChart._colorAt(s);
        final values = series[s].values;
        for (var i = 0; i < values.length && i < labels.length; i++) {
          final clamped = values[i].clamp(minValue, maxValue);
          final y = _yFor(clamped, plot);
          final x = plot.left + groupWidth * i + groupPad + barWidth * s;
          final rect = Rect.fromLTRB(x, y, x + math.max(barWidth - 2, 1), plot.bottom);
          if (rect.height <= 0) continue;
          canvas.drawRRect(
            RRect.fromRectAndCorners(
              rect,
              topLeft: const Radius.circular(3),
              topRight: const Radius.circular(3),
            ),
            Paint()..color = color,
          );
          if (showValues) {
            _paintLabel(
              canvas,
              DynamicChart._fmtTick(values[i], unit),
              Offset(x + barWidth / 2 - 1, y - 12),
              valueStyle,
              centered: true,
              maxWidth: barWidth + 8,
            );
          }
        }
      }
    }
  }

  @override
  bool shouldRepaint(_CartesianChartPainter oldDelegate) =>
      oldDelegate.chartType != chartType ||
      oldDelegate.labels != labels ||
      oldDelegate.series != series ||
      oldDelegate.minValue != minValue ||
      oldDelegate.maxValue != maxValue ||
      oldDelegate.unit != unit ||
      oldDelegate.xLabel != xLabel ||
      oldDelegate.yLabel != yLabel;
}

class _PieChartPainter extends CustomPainter {
  _PieChartPainter({required this.totals, required this.labels});

  final List<double> totals;
  final List<String> labels;

  @override
  void paint(Canvas canvas, Size size) {
    final total = totals.fold<double>(0, (sum, value) => sum + value);
    if (total <= 0) return;
    final center = Offset(size.width / 2, size.height / 2);
    final radius = math.min(size.width, size.height) / 2 - 4;
    final rect = Rect.fromCircle(center: center, radius: radius);
    var start = -math.pi / 2;
    for (var i = 0; i < totals.length; i++) {
      final value = totals[i];
      if (value <= 0) continue;
      final sweep = 2 * math.pi * value / total;
      canvas.drawArc(
        rect,
        start,
        sweep,
        true,
        Paint()..color = DynamicChart._colorAt(i),
      );
      canvas.drawArc(
        rect,
        start,
        sweep,
        true,
        Paint()
          ..color = AppColors.surface
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2,
      );
      if (value / total >= 0.06) {
        final angle = start + sweep / 2;
        final position = center +
            Offset(math.cos(angle), math.sin(angle)) * radius * 0.62;
        _paintLabel(
          canvas,
          '${(value / total * 100).toStringAsFixed(0)}%',
          position,
          const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.w700),
          centered: true,
          middleBaseline: true,
        );
      }
      start += sweep;
    }
  }

  @override
  bool shouldRepaint(_PieChartPainter oldDelegate) =>
      oldDelegate.totals != totals || oldDelegate.labels != labels;
}