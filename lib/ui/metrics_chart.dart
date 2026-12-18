import 'dart:math';

import 'package:flutter/material.dart';

import '../mesh/models.dart';
import 'connect_screen.dart' show Segmented;
import 'design/widgets.dart';
import 'theme.dart';

/// One measurement that can be drawn from a node's history.
class MetricKind {
  const MetricKind(this.key, this.label, this.unit, this.color, this.read, {this.decimals = 0});
  final String key;
  final String label;
  final String unit;
  final Color color;
  final double? Function(MetricSample s) read;
  final int decimals;

  String format(double v) => '${v.toStringAsFixed(decimals)}${unit.isEmpty ? '' : ' $unit'}';
}

final metricKinds = <MetricKind>[
  // Above 100 the radio reports mains power: not a battery level.
  MetricKind('battery', 'Batterie', '%', const Color(0xFF34C759),
      (s) => s.battery == null || s.battery! > 100 ? null : s.battery!.toDouble()),
  MetricKind('voltage', 'Tension', 'V', const Color(0xFFFF9500), (s) => s.voltage != null && s.voltage! > 0 ? s.voltage : null,
      decimals: 2),
  MetricKind('channel', 'Canal', '%', const Color(0xFF007AFF), (s) => s.channelUtil, decimals: 1),
  MetricKind('air', 'Émission', '%', const Color(0xFFAF52DE), (s) => s.airUtil, decimals: 2),
  MetricKind('temp', 'Température', '°C', const Color(0xFFFF3B30), (s) => s.temperature, decimals: 1),
  MetricKind('humidity', 'Humidité', '%', const Color(0xFF5AC8FA), (s) => s.humidity),
];

/// The points of [history] for [kind] within [since] (all when null).
List<(DateTime, double)> metricPoints(List<MetricSample> history, MetricKind kind, {DateTime? since}) => [
      for (final s in history)
        if (since == null || !s.at.isBefore(since))
          if (kind.read(s) case final v?) (s.at, v),
    ];

/// Graphs of a node's measurements over time.
class MetricsCharts extends StatefulWidget {
  const MetricsCharts({super.key, required this.history, this.now});
  final List<MetricSample> history;

  /// Injected by tests and screenshots; the clock otherwise.
  final DateTime? now;

  @override
  State<MetricsCharts> createState() => _MetricsChartsState();
}

class _MetricsChartsState extends State<MetricsCharts> {
  String? _kind;
  int _range = 0; // 0: 24 h, 1: 7 days, 2: everything

  static const _ranges = [Duration(hours: 24), Duration(days: 7), null];

  @override
  Widget build(BuildContext context) {
    final available = [for (final k in metricKinds) if (metricPoints(widget.history, k).length >= 2) k];
    if (available.isEmpty) return const SizedBox.shrink();
    final kind = available.firstWhere((k) => k.key == _kind, orElse: () => available.first);
    final now = widget.now ?? DateTime.now();
    final span = _ranges[_range];
    final points = metricPoints(widget.history, kind, since: span == null ? null : now.subtract(span));
    final t = UpTokens.of(context);

    return InsetGroup(
      header: 'Historique',
      footer: 'Chaque point est une mesure reçue de ce nœud. L’historique est gardé sur ce téléphone.',
      children: [
        SizedBox(
          height: 44,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            children: [
              for (final k in available)
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: ChoiceChip(
                    key: Key('metric-${k.key}'),
                    label: Text(k.label),
                    selected: k == kind,
                    showCheckmark: false,
                    onSelected: (_) => setState(() => _kind = k.key),
                  ),
                ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 6, 12, 4),
          child: Segmented(
            index: _range,
            onChanged: (i) => setState(() => _range = i),
            segments: const [
              (Key('range-day'), Icons.today_rounded, '24 h'),
              (Key('range-week'), Icons.date_range_rounded, '7 jours'),
              (Key('range-all'), Icons.all_inclusive_rounded, 'Tout'),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 16, 14),
          child: points.length < 2
              ? SizedBox(
                  height: 160,
                  child: Center(
                    child: Text('Pas assez de mesures sur cette période', style: TextStyle(color: t.textSecondary)),
                  ),
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(kind.format(points.last.$2),
                        style: TextStyle(color: t.text, fontSize: 22, fontWeight: FontWeight.w700)),
                    Text('dernière mesure · ${points.length} points',
                        style: TextStyle(color: t.textSecondary, fontSize: 13)),
                    const SizedBox(height: 10),
                    SizedBox(
                      key: Key('metric-chart-${kind.key}'),
                      height: 160,
                      width: double.infinity,
                      child: CustomPaint(
                        painter: LineChartPainter(
                          points: points,
                          color: kind.color,
                          grid: t.separator,
                          label: t.textSecondary,
                          format: kind.format,
                        ),
                      ),
                    ),
                  ],
                ),
        ),
      ],
    );
  }
}

/// A simple time line chart with its minimum and maximum labelled.
class LineChartPainter extends CustomPainter {
  LineChartPainter({required this.points, required this.color, required this.grid, required this.label, required this.format});
  final List<(DateTime, double)> points;
  final Color color;
  final Color grid;
  final Color label;
  final String Function(double) format;

  @override
  void paint(Canvas canvas, Size size) {
    if (points.length < 2) return;
    final t0 = points.first.$1.millisecondsSinceEpoch.toDouble();
    final t1 = max(points.last.$1.millisecondsSinceEpoch.toDouble(), t0 + 1);
    var lo = points.map((p) => p.$2).reduce(min);
    var hi = points.map((p) => p.$2).reduce(max);
    if (hi - lo < 1e-9) {
      lo -= 1;
      hi += 1;
    }
    const labelW = 64.0;
    const bottom = 18.0;
    final w = size.width - labelW;
    final h = size.height - bottom;
    Offset at((DateTime, double) p) => Offset(
          (p.$1.millisecondsSinceEpoch - t0) / (t1 - t0) * w,
          h - (p.$2 - lo) / (hi - lo) * h,
        );

    final gridPaint = Paint()
      ..color = grid
      ..strokeWidth = 1;
    for (var i = 0; i <= 2; i++) {
      final y = h * i / 2;
      canvas.drawLine(Offset(0, y), Offset(w, y), gridPaint);
    }

    final path = Path()..moveTo(at(points.first).dx, at(points.first).dy);
    for (final p in points.skip(1)) {
      final o = at(p);
      path.lineTo(o.dx, o.dy);
    }
    final fill = Path.from(path)
      ..lineTo(at(points.last).dx, h)
      ..lineTo(at(points.first).dx, h)
      ..close();
    canvas.drawPath(
      fill,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [color.withValues(alpha: 0.28), color.withValues(alpha: 0)],
        ).createShader(Offset.zero & Size(w, h)),
    );
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.2
        ..strokeJoin = StrokeJoin.round,
    );
    canvas.drawCircle(at(points.last), 3.5, Paint()..color = color);

    void text(String s, Offset o, {TextAlign align = TextAlign.left}) {
      final tp = TextPainter(
        text: TextSpan(text: s, style: TextStyle(color: label, fontSize: 11)),
        textDirection: TextDirection.ltr,
        textAlign: align,
      )..layout(maxWidth: labelW);
      canvas.drawPainter(tp, o, align);
    }

    text(format(hi), Offset(w + 6, -6));
    text(format(lo), Offset(w + 6, h - 8));
    text(_time(points.first.$1, points.last.$1, points.first.$1), Offset(0, h + 4));
    text(_time(points.first.$1, points.last.$1, points.last.$1), Offset(w, h + 4), align: TextAlign.right);
  }

  static String _time(DateTime from, DateTime to, DateTime d) {
    String two(int v) => v.toString().padLeft(2, '0');
    return to.difference(from) > const Duration(hours: 24)
        ? '${two(d.day)}/${two(d.month)}'
        : '${two(d.hour)}:${two(d.minute)}';
  }

  @override
  bool shouldRepaint(LineChartPainter old) =>
      old.points != points || old.color != color || old.grid != grid || old.label != label;
}

extension on Canvas {
  void drawPainter(TextPainter tp, Offset o, TextAlign align) =>
      tp.paint(this, align == TextAlign.right ? o.translate(-tp.width, 0) : o);
}
