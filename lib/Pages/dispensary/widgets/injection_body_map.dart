// lib/pages/dispensary/widgets/injection_body_map.dart
//
// A simple body figure in the doctor's "How to give" window (user, 2026-12-12: "the stickman
// patient for visual clearance, and selecting on the figure helps the doctor assign how to
// give"). Tap a spot: shoulder, hip, thigh (left / right), abdomen or forearm. It sets the
// site and side; with no route yet it also sets the usual route for that spot.
// The figure faces the doctor: the patient's LEFT is on the doctor's right (labelled).

import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart';

import '../../../services/vitals/injection_admin.dart';

class InjectionBodyMap extends StatelessWidget {
  const InjectionBodyMap({
    super.key,
    required this.route,
    required this.site,
    required this.side,
    required this.onPick,
  });

  final String? route;
  final String? site;
  final String? side;

  /// (site, side, route to set or null to keep).
  final void Function(String site, String? side, String? route) onPick;

  static const double w = 170, h = 250;

  /// The usual route for a spot when none is chosen yet.
  static String defaultRoute(String site) => switch (site) {
        'abdomen' => 'sc',
        'forearm' => 'id',
        _ => 'im',
      };

  // Spot centres on the 170 × 250 figure. 'r' = patient's right = the doctor's left.
  static const _spots = <(String, String?, double, double)>[
    ('deltoid', 'r', 52, 70),
    ('deltoid', 'l', 118, 70),
    ('forearm', 'r', 34, 128),
    ('forearm', 'l', 136, 128),
    ('abdomen', null, 85, 112),
    ('gluteal', 'r', 64, 146),
    ('gluteal', 'l', 106, 146),
    ('thigh', 'r', 68, 186),
    ('thigh', 'l', 102, 186),
  ];

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final allowed = route == null || route!.isEmpty
        ? InjectionAdmin.sites.map((s) => s.value).toSet()
        : InjectionAdmin.sitesFor(route).map((s) => s.value).toSet();
    final ltr = Directionality.of(context) == TextDirection.ltr;
    return Column(mainAxisSize: MainAxisSize.min, children: [
      SizedBox(
        width: w + 70,
        height: h,
        child: Stack(children: [
          Positioned(
            left: 35,
            top: 0,
            width: w,
            height: h,
            child: CustomPaint(painter: _FigurePainter(c.textMuted.withValues(alpha: 0.55), c.surfaceSunken)),
          ),
          // Which side is which (the figure faces the doctor).
          Positioned(
            left: 0,
            top: 8,
            child: Text("Patient's\nright", textAlign: TextAlign.center, style: GText.caption(c.textMuted)),
          ),
          Positioned(
            right: 0,
            top: 8,
            child: Text("Patient's\nleft", textAlign: TextAlign.center, style: GText.caption(c.textMuted)),
          ),
          for (final s in _spots)
            Positioned(
              left: 35 + (ltr ? s.$3 : s.$3) - 13,
              top: s.$4 - 13,
              child: _Spot(
                active: allowed.contains(s.$1),
                selected: site == s.$1 && (s.$2 == null || side == s.$2),
                tip: '${InjectionAdmin.sites.firstWhere((x) => x.value == s.$1).plain}'
                    '${s.$2 == null ? '' : (s.$2 == 'l' ? ' · left' : ' · right')}',
                onTap: () => onPick(
                  s.$1,
                  s.$2,
                  allowed.contains(s.$1) && route != null && route!.isNotEmpty ? null : defaultRoute(s.$1),
                ),
              ),
            ),
        ]),
      ),
      const SizedBox(height: 4),
      Text(
        site == null
            ? 'Tap where to give it'
            : '${InjectionAdmin.sites.firstWhere((x) => x.value == site, orElse: () => InjectionAdmin.sites.first).plain}'
                '${side == null ? '' : (side == 'l' ? ' · left' : ' · right')}',
        style: GText.caption(site == null ? c.textMuted : c.brand).copyWith(fontWeight: FontWeight.w700),
      ),
    ]);
  }
}

class _Spot extends StatelessWidget {
  const _Spot({required this.active, required this.selected, required this.tip, required this.onTap});
  final bool active, selected;
  final String tip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final tone = selected ? c.brand : (active ? c.info : c.textMuted);
    return Tooltip(
      message: tip,
      child: InkResponse(
        onTap: onTap,
        radius: 18,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          width: 26,
          height: 26,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: tone.withValues(alpha: selected ? 0.22 : (active ? 0.12 : 0.05)),
            border: Border.all(color: tone.withValues(alpha: selected ? 1 : (active ? 0.6 : 0.25)), width: selected ? 2 : 1.2),
          ),
          child: Container(
            width: selected ? 10 : 7,
            height: selected ? 10 : 7,
            decoration: BoxDecoration(shape: BoxShape.circle, color: tone.withValues(alpha: active || selected ? 1 : 0.4)),
          ),
        ),
      ),
    );
  }
}

/// A plain front-facing figure: head, body, arms, legs.
class _FigurePainter extends CustomPainter {
  _FigurePainter(this.line, this.fill);
  final Color line, fill;

  @override
  void paint(Canvas canvas, Size size) {
    final stroke = Paint()
      ..color = line
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final body = Paint()..color = fill;
    // Head
    canvas.drawCircle(const Offset(85, 26), 17, body);
    canvas.drawCircle(const Offset(85, 26), 17, stroke);
    // Neck + torso (rounded)
    canvas.drawLine(const Offset(85, 43), const Offset(85, 52), stroke);
    final torso = Path()
      ..moveTo(58, 60)
      ..quadraticBezierTo(85, 50, 112, 60)
      ..lineTo(108, 130)
      ..quadraticBezierTo(85, 140, 62, 130)
      ..close();
    canvas.drawPath(torso, body);
    canvas.drawPath(torso, stroke);
    // Hips
    final hips = Path()
      ..moveTo(62, 130)
      ..quadraticBezierTo(85, 140, 108, 130)
      ..lineTo(112, 156)
      ..lineTo(58, 156)
      ..close();
    canvas.drawPath(hips, body);
    canvas.drawPath(hips, stroke);
    // Arms
    for (final a in const [
      [Offset(58, 62), Offset(42, 100), Offset(32, 150)],
      [Offset(112, 62), Offset(128, 100), Offset(138, 150)],
    ]) {
      final p = Path()
        ..moveTo(a[0].dx, a[0].dy)
        ..lineTo(a[1].dx, a[1].dy)
        ..lineTo(a[2].dx, a[2].dy);
      canvas.drawPath(p, stroke..strokeWidth = 7..color = fill);
      canvas.drawPath(p, stroke..strokeWidth = 2..color = line);
    }
    // Legs
    for (final l in const [
      [Offset(70, 156), Offset(68, 200), Offset(66, 242)],
      [Offset(100, 156), Offset(102, 200), Offset(104, 242)],
    ]) {
      final p = Path()
        ..moveTo(l[0].dx, l[0].dy)
        ..lineTo(l[1].dx, l[1].dy)
        ..lineTo(l[2].dx, l[2].dy);
      canvas.drawPath(p, stroke..strokeWidth = 11..color = fill);
      canvas.drawPath(p, stroke..strokeWidth = 2..color = line);
    }
  }

  @override
  bool shouldRepaint(_FigurePainter old) => old.line != line || old.fill != fill;
}
