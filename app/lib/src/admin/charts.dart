import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// A small time-series line chart (Activity Monitor's Overview graphs).
class LineChart extends StatelessWidget {
  const LineChart({
    super.key,
    required this.title,
    required this.values,
    this.capacity = 60,
    this.maxValue,
    this.unit = '',
    this.color,
    this.width = 280,
    this.height = 150,
  });

  final String title;

  /// Oldest first; `null` gaps are skipped.
  final List<double?> values;

  /// Points shown across the chart (older values scroll off).
  final int capacity;

  /// Fixed scale (e.g. 100 for percentages); otherwise from the data.
  final double? maxValue;
  final String unit;
  final Color? color;
  final double width;
  final double height;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final lineColor = color ?? scheme.primary;
    final last = values.lastWhere((v) => v != null, orElse: () => null);
    final dataMax = values.whereType<double>().fold<double>(0, math.max);
    final scale = maxValue ?? _niceCeiling(dataMax);
    return SizedBox(
      width: width,
      height: height,
      child: Container(
        padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
        decoration: BoxDecoration(
          border: Border.all(color: scheme.outlineVariant),
          borderRadius: BorderRadius.circular(4),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    style: theme.textTheme.labelMedium,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                Text(
                  last == null ? '—' : '${_format(last)}$unit',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: lineColor,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Expanded(
              child: CustomPaint(
                painter: _LinePainter(
                  values: values,
                  capacity: capacity,
                  maxValue: scale,
                  line: lineColor,
                  grid: scheme.outlineVariant,
                  label: scheme.onSurfaceVariant,
                  scaleText: _format(scale),
                ),
                child: const SizedBox.expand(),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

String _format(double v) {
  if (v == v.roundToDouble() && v.abs() < 1e9) return v.toStringAsFixed(0);
  if (v.abs() >= 100) return v.toStringAsFixed(0);
  if (v.abs() >= 10) return v.toStringAsFixed(1);
  return v.toStringAsFixed(2);
}

/// Rounds up to 1, 2 or 5 × 10^n (minimum 1).
double _niceCeiling(double v) {
  if (v <= 1) return 1;
  final exp = math.pow(10, (math.log(v) / math.ln10).floor()).toDouble();
  for (final m in const [1, 2, 5, 10]) {
    if (v <= m * exp) return m * exp;
  }
  return 10 * exp;
}

class _LinePainter extends CustomPainter {
  _LinePainter({
    required this.values,
    required this.capacity,
    required this.maxValue,
    required this.line,
    required this.grid,
    required this.label,
    required this.scaleText,
  });

  final List<double?> values;
  final int capacity;
  final double maxValue;
  final Color line;
  final Color grid;
  final Color label;
  final String scaleText;

  @override
  void paint(Canvas canvas, Size size) {
    final gridPaint = Paint()
      ..color = grid
      ..strokeWidth = 1;
    for (var i = 0; i <= 4; i++) {
      final y = size.height * i / 4;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), gridPaint);
    }
    final tp = TextPainter(
      text: TextSpan(
        text: scaleText,
        style: TextStyle(color: label, fontSize: 9),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, const Offset(2, 1));

    if (values.isEmpty || maxValue <= 0) return;
    final shown = values.length > capacity
        ? values.sublist(values.length - capacity)
        : values;
    final dx = size.width / math.max(1, capacity - 1);
    // Newest point on the right edge.
    final x0 = size.width - (shown.length - 1) * dx;
    final path = Path();
    final fill = Path();
    var started = false;
    double? lastX;
    for (var i = 0; i < shown.length; i++) {
      final v = shown[i];
      if (v == null) {
        started = false;
        continue;
      }
      final x = x0 + i * dx;
      final y = size.height - (v.clamp(0, maxValue) / maxValue) * size.height;
      if (!started) {
        path.moveTo(x, y);
        if (lastX == null) {
          fill.moveTo(x, size.height);
        }
        fill.lineTo(x, y);
        started = true;
      } else {
        path.lineTo(x, y);
        fill.lineTo(x, y);
      }
      lastX = x;
    }
    if (lastX != null) {
      fill
        ..lineTo(lastX, size.height)
        ..close();
      canvas.drawPath(fill, Paint()..color = line.withValues(alpha: 0.12));
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = line
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(_LinePainter old) =>
      old.values != values ||
      old.values.length != values.length ||
      old.maxValue != maxValue ||
      old.line != line;
}

/// Vertical bar chart with a selectable bar (Query Store reports).
class BarChart extends StatelessWidget {
  const BarChart({
    super.key,
    required this.values,
    required this.labels,
    this.selected,
    this.onSelect,
    this.height = 180,
    this.valueLabel = '',
  });

  final List<double> values;

  /// One label per bar (shown under the bar, e.g. a query id).
  final List<String> labels;
  final int? selected;
  final ValueChanged<int>? onSelect;
  final double height;

  /// Axis caption, e.g. "Total duration (ms)".
  final String valueLabel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final max = values.fold<double>(0, math.max);
    final scale = _niceCeiling(max);
    return SizedBox(
      height: height,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '$valueLabel  (max ${_format(max)})',
            style: theme.textTheme.labelSmall,
          ),
          const SizedBox(height: 4),
          Expanded(
            child: values.isEmpty
                ? const Center(child: Text('No data for this period.'))
                : LayoutBuilder(
                    builder: (context, c) {
                      final barWidth = math.max(
                        6.0,
                        math.min(40.0, c.maxWidth / values.length - 4),
                      );
                      final row = Row(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          for (var i = 0; i < values.length; i++)
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 2,
                              ),
                              child: Tooltip(
                                message: '${labels[i]}: ${_format(values[i])}',
                                child: InkWell(
                                  key: Key('bar.$i'),
                                  onTap: onSelect == null
                                      ? null
                                      : () => onSelect!(i),
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.end,
                                    children: [
                                      Container(
                                        width: barWidth,
                                        height: scale <= 0
                                            ? 0
                                            : (c.maxHeight - 16) *
                                                  (values[i] / scale),
                                        color: i == selected
                                            ? scheme.tertiary
                                            : scheme.primary,
                                      ),
                                      SizedBox(
                                        width: barWidth,
                                        height: 16,
                                        child: Text(
                                          labels[i],
                                          maxLines: 1,
                                          overflow: TextOverflow.clip,
                                          textAlign: TextAlign.center,
                                          style: const TextStyle(fontSize: 9),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                        ],
                      );
                      return SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: row,
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
