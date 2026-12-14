// lib/widgets/gmwf_rail.dart
//
// One rail for the whole app (user, 2026-12-14: "for linking of family and the injections and
// everywhere we can use this one … it will be shared … consistency"): a thin vertical line
// with a dot at each item; the leading item's dot is filled, the others are soft with a ring.
// Used by: the syringe pair (doctor panel, Edit Prescription, dispenser), the reception family
// tree, the patient history timeline. New lists that join items use it; never draw another.

import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart';

enum GmwfRailDot { none, filled, soft }

/// One lane of the rail beside one row: line above the dot, line below it, and the dot.
class GmwfRailPart {
  const GmwfRailPart({required this.tone, this.above = true, this.below = true, this.dot = GmwfRailDot.soft});
  final Color tone;
  final bool above;
  final bool below;
  final GmwfRailDot dot;

  @override
  String toString() => '$tone$above$below$dot';
}

class GmwfRailPainter extends CustomPainter {
  GmwfRailPainter(
    this.parts, {
    required this.ring,
    this.dotY,
    this.topSkip = 0,
    this.rtl = false,
    this.firstX = 9,
    this.laneGap = 9,
  });

  final List<GmwfRailPart> parts;

  /// The colour behind the dots (the ring that separates the dot from the line).
  final Color ring;

  /// Where the dot sits; null = the middle of the row below [topSkip].
  final double? dotY;
  final double topSkip;
  final bool rtl;
  final double firstX, laneGap;

  static const double dotSize = 11;

  @override
  void paint(Canvas canvas, Size size) {
    if (rtl) {
      canvas.translate(size.width, 0);
      canvas.scale(-1, 1);
    }
    final y = dotY ?? (topSkip + (size.height - topSkip) / 2);
    for (final (i, p) in parts.indexed) {
      final x = firstX + i * laneGap;
      final line = Paint()
        ..color = p.tone.withValues(alpha: 0.35)
        ..strokeWidth = 2;
      if (p.above) canvas.drawLine(Offset(x, 0), Offset(x, p.dot == GmwfRailDot.none ? size.height : y), line);
      if (p.below && p.dot != GmwfRailDot.none) canvas.drawLine(Offset(x, y), Offset(x, size.height), line);
      if (p.dot == GmwfRailDot.none) continue;
      final o = Offset(x, y);
      canvas.drawCircle(o, dotSize / 2 + 2, Paint()..color = ring);
      if (p.dot == GmwfRailDot.filled) {
        canvas.drawCircle(o, dotSize / 2 + 2, Paint()..color = p.tone.withValues(alpha: 0.18));
        canvas.drawCircle(o, dotSize / 2, Paint()..color = p.tone);
      } else {
        canvas.drawCircle(o, dotSize / 2, Paint()..color = p.tone.withValues(alpha: 0.30));
      }
    }
  }

  @override
  bool shouldRepaint(GmwfRailPainter old) =>
      old.parts.toString() != parts.toString() ||
      old.ring != ring ||
      old.dotY != dotY ||
      old.topSkip != topSkip ||
      old.rtl != rtl;
}

/// A row with the rail on its leading side.
class GmwfRail extends StatelessWidget {
  const GmwfRail({
    super.key,
    required this.child,
    this.parts,
    this.first = false,
    this.last = false,
    this.filled = false,
    this.tone,
    this.dotY,
    this.topSkip = 0,
    this.width = 26,
    this.railX = 9,
    this.tooltip,
  });

  final Widget child;

  /// Several lanes (e.g. overlapping syringe pairs); else one lane from the fields below.
  final List<GmwfRailPart>? parts;
  final bool first, last, filled;
  final Color? tone;
  final double? dotY;
  final double topSkip;
  final double width;

  /// Where the line runs inside [width] (to line up with something above, e.g. a parent).
  final double railX;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final lanes = parts ??
        [
          GmwfRailPart(
            tone: tone ?? c.brand,
            above: !first,
            below: !last,
            dot: filled ? GmwfRailDot.filled : GmwfRailDot.soft,
          ),
        ];
    Widget rail = CustomPaint(
      painter: GmwfRailPainter(
        lanes,
        ring: c.surface,
        dotY: dotY,
        topSkip: topSkip,
        rtl: Directionality.of(context) == TextDirection.rtl,
        firstX: railX,
      ),
    );
    if (tooltip != null) rail = Tooltip(message: tooltip!, child: rail);
    return Stack(children: [
      Padding(padding: EdgeInsetsDirectional.only(start: width), child: child),
      PositionedDirectional(start: 0, top: 0, bottom: 0, width: width, child: rail),
    ]);
  }
}
