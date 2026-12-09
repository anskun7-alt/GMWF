// lib/widgets/server_screen/server_load_chart.dart
//
// Processor / memory chart of the server's Overview (2026-12-09). The look of the old
// server chart the user liked (smooth lines, soft fill, a dot on the newest reading only,
// "5m ago … Now" under it), drawn with the user's theme colours only.

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart';

import 'server_models.dart';

class ServerLoadChart extends StatelessWidget {
  const ServerLoadChart({super.key, required this.points, this.height = 190});

  /// Oldest first; percentages are 0..1.
  final List<ServerTelemetryPoint> points;
  final double height;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final last = points.isEmpty ? null : points.last;
    Widget legend(String label, Color color, double? v) => Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.08),
            borderRadius: Gr.chip,
            border: Border.all(color: color.withValues(alpha: 0.25)),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Container(width: 7, height: 7, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
            const SizedBox(width: 6),
            Text(label, style: GText.caption(c.textSecondary)),
            if (v != null) ...[
              const SizedBox(width: 5),
              Text('${(v * 100).toStringAsFixed(0)}%', style: GText.caption(c.textPrimary).copyWith(fontWeight: FontWeight.w700)),
            ],
          ]),
        );
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Wrap(spacing: Gsp.sp2, runSpacing: Gsp.sp2, children: [
        legend('Processor', c.chart1, last?.cpuPercent),
        legend('Memory', c.chart2, last?.ramPercent),
      ]),
      const SizedBox(height: Gsp.sp3),
      SizedBox(
        height: height,
        child: points.length < 2
            ? Center(child: Text('The chart fills in over the next minutes.', style: GText.caption(c.textMuted)))
            : CustomPaint(
                painter: _LoadPainter(
                  points: points,
                  cpu: c.chart1,
                  ram: c.chart2,
                  grid: c.border,
                  label: GText.caption(c.textMuted).copyWith(fontSize: 10.5),
                  dotRing: c.surface,
                ),
              ),
      ),
    ]);
  }
}

class _LoadPainter extends CustomPainter {
  _LoadPainter({required this.points, required this.cpu, required this.ram, required this.grid, required this.label, required this.dotRing});

  final List<ServerTelemetryPoint> points;
  final Color cpu;
  final Color ram;
  final Color grid;
  final TextStyle label;
  final Color dotRing;

  TextPainter _text(String s) => TextPainter(text: TextSpan(text: s, style: label), textDirection: TextDirection.ltr)..layout();

  @override
  void paint(Canvas canvas, Size size) {
    const left = 38.0;
    const bottom = 22.0;
    final w = size.width - left;
    final h = size.height - bottom;
    final gridPaint = Paint()
      ..color = grid
      ..strokeWidth = 1;

    for (final step in const [1.0, 0.75, 0.5, 0.25, 0.0]) {
      final y = h * (1 - step);
      canvas.drawLine(Offset(left, y), Offset(size.width, y), gridPaint);
      final tp = _text('${(step * 100).toInt()}%');
      tp.paint(canvas, Offset(left - tp.width - 8, y - tp.height / 2));
    }

    final n = points.length;
    List<Offset> line(double Function(ServerTelemetryPoint) v) => [
          for (var i = 0; i < n; i++) Offset(left + i / (n - 1) * w, h * (1 - v(points[i]).clamp(0.0, 1.0))),
        ];
    _series(canvas, line((p) => p.ramPercent), h, left, size.width, ram);
    _series(canvas, line((p) => p.cpuPercent), h, left, size.width, cpu);

    // Time under the chart, from the real span of the readings.
    final spanSec = math.max(1, points.last.timestamp.difference(points.first.timestamp).inSeconds);
    String ago(double frac) {
      final s = (spanSec * frac).round();
      if (s <= 0) return 'Now';
      return s >= 60 ? '${(s / 60).round()}m ago' : '${s}s ago';
    }

    final labels = [ago(1), ago(2 / 3), ago(1 / 3), 'Now'];
    for (var i = 0; i < labels.length; i++) {
      final x = left + i / (labels.length - 1) * w;
      final tp = _text(labels[i]);
      tp.paint(canvas, Offset((x - tp.width / 2).clamp(left, size.width - tp.width), h + 6));
    }
  }

  void _series(Canvas canvas, List<Offset> pts, double h, double left, double right, Color color) {
    Path smooth({required bool closed}) {
      final path = Path();
      if (closed) {
        path.moveTo(pts.first.dx, h);
        path.lineTo(pts.first.dx, pts.first.dy);
      } else {
        path.moveTo(pts.first.dx, pts.first.dy);
      }
      for (var i = 1; i < pts.length; i++) {
        final a = pts[i - 1];
        final b = pts[i];
        final cx = (a.dx + b.dx) / 2;
        path.cubicTo(cx, a.dy, cx, b.dy, b.dx, b.dy);
      }
      if (closed) {
        path.lineTo(pts.last.dx, h);
        path.close();
      }
      return path;
    }

    canvas.drawPath(
      smooth(closed: true),
      Paint()
        ..shader = LinearGradient(
          colors: [color.withValues(alpha: 0.16), color.withValues(alpha: 0)],
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
        ).createShader(Rect.fromLTWH(left, 0, right - left, h)),
    );
    canvas.drawPath(
      smooth(closed: false),
      Paint()
        ..color = color
        ..strokeWidth = 2.2
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round,
    );
    canvas.drawCircle(pts.last, 4.5, Paint()..color = dotRing);
    canvas.drawCircle(pts.last, 3.2, Paint()..color = color);
  }

  @override
  bool shouldRepaint(covariant _LoadPainter old) =>
      old.points.length != points.length ||
      (points.isNotEmpty && old.points.isNotEmpty && old.points.last.timestamp != points.last.timestamp) ||
      old.cpu != cpu ||
      old.ram != ram ||
      old.grid != grid ||
      old.dotRing != dotRing;
}
