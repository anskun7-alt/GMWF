// lib/pages/dispensary/widgets/injection_body_map.dart
//
// Where to give an injection, as a picture (user, 2026-12-12 / 2026-12-14):
//   • "Whole body": the patient from the FRONT (shoulder, forearm, abdomen, thigh) and from
//     the BACK (hip / gluteal: the injection goes in the back, so it is drawn there);
//   • "Body parts": one close-up per place showing exactly where on that part (upper outer
//     quarter of the hip, three fingers under the shoulder bone, outer middle third of the
//     thigh, two inches beside the navel, inner forearm).
// The two views switch with one control; the choice is kept on this PC.
// Doctor (How to give window): tap a place = site + side (+ the usual route when none is set).
// Dispenser: the same pictures, read only ([onPick] null), with the chosen place marked.
// Sides are the PATIENT'S: front view = the patient's right on the viewer's left; back view =
// the patient's left on the viewer's left (labelled under each figure).

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart';
import 'package:hive_flutter/hive_flutter.dart';

import '../../../services/vitals/injection_admin.dart';
import '../../../widgets/gmwf_dialog.dart';
import 'body_outline.dart';

enum BodyView { whole, parts }

class InjectionBodyMap extends StatefulWidget {
  const InjectionBodyMap({
    super.key,
    required this.route,
    required this.site,
    required this.side,
    this.onPick,
    this.partsColumns,
  });

  final String? route;
  final String? site;
  final String? side;

  /// (site, side, route to set or null to keep). Null = read only (dispenser).
  final void Function(String site, String? side, String? route)? onPick;

  /// Close-ups per row in "Body parts" (null = as many as fit).
  final int? partsColumns;

  /// The usual route for a place when none is chosen yet.
  static String defaultRoute(String site) => switch (site) {
        'abdomen' => 'sc',
        'forearm' => 'id',
        _ => 'im',
      };

  static const String _viewKey = 'injection_body_view';

  static BodyView savedView() {
    if (!Hive.isBoxOpen('app_settings')) return BodyView.whole;
    return Hive.box('app_settings').get(_viewKey) == 'parts' ? BodyView.parts : BodyView.whole;
  }

  static void saveView(BodyView v) {
    if (Hive.isBoxOpen('app_settings')) Hive.box('app_settings').put(_viewKey, v.name);
  }

  /// "Hip (gluteal) · left" for a site + side ('' when no site).
  static String placeText(String? site, String? side) {
    if (site == null || site.isEmpty) return '';
    final s = InjectionAdmin.sites.where((x) => x.value == site);
    final name = s.isEmpty ? site : s.first.plain;
    return '$name${side == 'l' ? ' · left' : (side == 'r' ? ' · right' : '')}';
  }

  /// A short "how to find it" for a site.
  static String findHint(String site) => switch (site) {
        'deltoid' => '3 fingers below the shoulder bone',
        'gluteal' => 'Upper outer quarter of the buttock',
        'thigh' => 'Outer side, middle third',
        'abdomen' => '2 inches (5 cm) away from the navel',
        'forearm' => 'Inner forearm, middle',
        _ => '',
      };

  @override
  State<InjectionBodyMap> createState() => _InjectionBodyMapState();
}

class _InjectionBodyMapState extends State<InjectionBodyMap> {
  BodyView _view = InjectionBodyMap.savedView();

  bool get _readOnly => widget.onPick == null;

  Set<String> get _allowed {
    final r = widget.route;
    return (r == null || r.isEmpty ? InjectionAdmin.sites : InjectionAdmin.sitesFor(r)).map((s) => s.value).toSet();
  }

  void _pick(String site, String? side) {
    final cb = widget.onPick;
    if (cb == null) return;
    final r = widget.route;
    final keepRoute = _allowed.contains(site) && r != null && r.isNotEmpty;
    cb(site, side, keepRoute ? null : InjectionBodyMap.defaultRoute(site));
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final place = InjectionBodyMap.placeText(widget.site, widget.side);
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Center(
        child: SegmentedButton<BodyView>(
          showSelectedIcon: false,
          style: const ButtonStyle(visualDensity: VisualDensity.compact),
          segments: const [
            ButtonSegment(value: BodyView.whole, icon: Icon(Icons.accessibility_new_rounded, size: 16), label: Text('Whole body')),
            ButtonSegment(value: BodyView.parts, icon: Icon(Icons.grid_view_rounded, size: 16), label: Text('Body parts')),
          ],
          selected: {_view},
          onSelectionChanged: (s) {
            setState(() => _view = s.first);
            InjectionBodyMap.saveView(s.first);
          },
        ),
      ),
      const SizedBox(height: 10),
      AnimatedSwitcher(
        duration: const Duration(milliseconds: 180),
        child: _view == BodyView.whole ? _whole(context) : _parts(context),
      ),
      const SizedBox(height: 8),
      // What is chosen, in words.
      Center(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: place.isEmpty ? c.surfaceSunken : c.brand.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(20),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(place.isEmpty ? Icons.touch_app_rounded : Icons.place_rounded,
                size: 15, color: place.isEmpty ? c.textMuted : c.brand),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                place.isEmpty
                    ? (_readOnly ? 'Place not set by the doctor' : 'Tap where to give it')
                    : '$place${InjectionBodyMap.findHint(widget.site!).isEmpty ? '' : ' — ${InjectionBodyMap.findHint(widget.site!)}'}',
                textAlign: TextAlign.center,
                style: GText.caption(place.isEmpty ? c.textMuted : c.brand).copyWith(fontWeight: FontWeight.w700),
              ),
            ),
          ]),
        ),
      ),
    ]);
  }

  // ── Whole body: front + back ───────────────────────────────────────────────

  Widget _whole(BuildContext context) {
    return Row(
      key: const ValueKey('whole'),
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _figure(context, back: false),
        const SizedBox(width: 18),
        _figure(context, back: true),
      ],
    );
  }

  // Spots on the outline's 1000 × 1000 grid (x is the VIEWER's x). Front: patient's right =
  // viewer's left; back: patient's left = viewer's left.
  static const _front = <(String, String?, double, double)>[
    ('deltoid', 'r', 245, 255),
    ('deltoid', 'l', 755, 255),
    ('forearm', 'r', 208, 410),
    ('forearm', 'l', 792, 410),
    ('abdomen', null, 500, 430),
    ('thigh', 'r', 370, 680),
    ('thigh', 'l', 630, 680),
  ];
  static const _back = <(String, String?, double, double)>[
    ('deltoid', 'l', 245, 255),
    ('deltoid', 'r', 755, 255),
    ('gluteal', 'l', 405, 500),
    ('gluteal', 'r', 595, 500),
  ];

  Widget _figure(BuildContext context, {required bool back}) {
    final c = context.comfort;
    const h = 250.0;
    const w = h * BodyOutline.aspect;
    final allowed = _allowed;
    final spots = back ? _back : _front;
    String sideLabel(bool viewerLeft) => back ? (viewerLeft ? 'L' : 'R') : (viewerLeft ? 'R' : 'L');
    return Column(mainAxisSize: MainAxisSize.min, children: [
      Text(back ? 'Back' : 'Front', style: GText.caption(c.textSecondary).copyWith(fontWeight: FontWeight.w700)),
      const SizedBox(height: 4),
      SizedBox(
        width: w,
        height: h,
        child: Stack(clipBehavior: Clip.none, children: [
          Positioned.fill(
            child: CustomPaint(
              painter: _BodyPainter(
                fill: c.brand.withValues(alpha: 0.10),
                line: c.brand.withValues(alpha: 0.45),
                back: back,
              ),
            ),
          ),
          for (final s in spots)
            if (!(_readOnly && !(widget.site == s.$1 && (s.$2 == null || widget.side == null || widget.side == s.$2))))
              Positioned(
                left: s.$3 / 1000 * w - 14,
                top: s.$4 / 1000 * h - 14,
                child: _Spot(
                  active: allowed.contains(s.$1),
                  selected: widget.site == s.$1 && (s.$2 == null || widget.side == null || widget.side == s.$2),
                  readOnly: _readOnly,
                  tip: InjectionBodyMap.placeText(s.$1, s.$2),
                  onTap: () => _pick(s.$1, s.$2),
                ),
              ),
        ]),
      ),
      const SizedBox(height: 2),
      SizedBox(
        width: w,
        child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          Text(sideLabel(true), style: GText.caption(c.textMuted).copyWith(fontWeight: FontWeight.w800)),
          Flexible(
            child: Text("patient's side",
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: GText.caption(c.textMuted).copyWith(fontSize: 10)),
          ),
          Text(sideLabel(false), style: GText.caption(c.textMuted).copyWith(fontWeight: FontWeight.w800)),
        ]),
      ),
    ]);
  }

  // ── Body parts: one close-up per place ─────────────────────────────────────

  Widget _parts(BuildContext context) {
    final allowed = _allowed;
    final places = _readOnly && widget.site != null
        ? InjectionAdmin.sites.where((s) => s.value == widget.site).toList()
        : InjectionAdmin.sites;
    return LayoutBuilder(
      key: const ValueKey('parts'),
      builder: (context, box) {
        final cols = widget.partsColumns ?? math.max(1, math.min(places.length, (box.maxWidth / 150).floor()));
        final tileW = math.min(180.0, (box.maxWidth - (cols - 1) * 8) / cols);
        return Wrap(
          alignment: WrapAlignment.center,
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final s in places)
              SizedBox(
                width: tileW,
                child: InjectionPartTile(
                  site: s.value,
                  side: widget.site == s.value ? widget.side : null,
                  selected: widget.site == s.value,
                  active: allowed.contains(s.value),
                  onPick: _readOnly ? null : (side) => _pick(s.value, side),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// One body part, drawn close up, with where to inject; L / R below (not for the abdomen).
class InjectionPartTile extends StatelessWidget {
  const InjectionPartTile({
    super.key,
    required this.site,
    required this.side,
    this.selected = true,
    this.active = true,
    this.onPick,
    this.showHint = true,
  });

  final String site;
  final String? side;
  final bool selected;
  final bool active;
  final bool showHint;

  /// Side picked ('l' / 'r' / null for the abdomen). Null = read only.
  final void Function(String? side)? onPick;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final tone = selected ? c.brand : (active ? c.info : c.textMuted);
    final hasSide = site != 'abdomen';
    final title = InjectionAdmin.sites.firstWhere((s) => s.value == site, orElse: () => InjectionAdmin.sites.first).short;
    Widget sideBtn(String v, String label) {
      final on = selected && side == v;
      return Expanded(
        child: InkWell(
          onTap: onPick == null ? null : () => onPick!(v),
          borderRadius: BorderRadius.circular(6),
          child: Container(
            height: 26,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: on ? c.brand : null,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: on ? c.brand : c.border),
            ),
            child: Text(label,
                style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: on ? c.surface : c.textSecondary)),
          ),
        ),
      );
    }

    final tile = Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: selected ? c.brand.withValues(alpha: 0.06) : c.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: selected ? c.brand : c.border, width: selected ? 1.6 : 1),
      ),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(
            child: Text(title,
                style: GText.body2Bold(active || selected ? c.textPrimary : c.textMuted), overflow: TextOverflow.ellipsis),
          ),
          if (selected) Icon(Icons.check_circle_rounded, size: 16, color: c.brand),
        ]),
        const SizedBox(height: 4),
        AspectRatio(
          aspectRatio: 1.15,
          child: CustomPaint(
            painter: _partPainter(
              site,
              side,
              fill: c.brand.withValues(alpha: active || selected ? 0.10 : 0.05),
              line: c.brand.withValues(alpha: active || selected ? 0.45 : 0.2),
              spot: (selected || onPick != null) ? tone : null,
            ),
          ),
        ),
        if (showHint) ...[
          const SizedBox(height: 4),
          Text(InjectionBodyMap.findHint(site),
              maxLines: 2,
              style: GText.caption(c.textSecondary).copyWith(fontSize: 10.5, height: 1.25)),
        ],
        if (hasSide && (onPick != null || side != null)) ...[
          const SizedBox(height: 6),
          if (onPick == null)
            Text(side == 'l' ? 'Left side' : 'Right side',
                style: GText.caption(c.brand).copyWith(fontWeight: FontWeight.w800))
          else
            Row(children: [sideBtn('l', 'Left'), const SizedBox(width: 6), sideBtn('r', 'Right')]),
        ],
      ]),
    );
    if (onPick == null) return tile;
    return Tooltip(
      message: active ? InjectionBodyMap.findHint(site) : 'Not the usual place for this route',
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => onPick!(hasSide ? (selected ? side : null) : null),
        child: tile,
      ),
    );
  }
}

/// A small picture of where to inject, for the dispenser. Tap = bigger view (both views).
class InjectionSiteThumb extends StatelessWidget {
  const InjectionSiteThumb({super.key, required this.site, required this.side, this.route, this.size = 64, this.title});

  final String site;
  final String? side;
  final String? route;
  final double size;
  final String? title;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return Tooltip(
      message: '${InjectionBodyMap.placeText(site, side)}\n${InjectionBodyMap.findHint(site)}\nTap to see it bigger',
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () => GmwfDialog.show(
          context,
          icon: Icons.accessibility_new_rounded,
          title: 'Where to inject',
          subtitle: title,
          maxWidth: 440,
          body: InjectionBodyMap(route: route, site: site, side: side),
        ),
        child: Container(
          width: size,
          height: size,
          padding: const EdgeInsets.all(3),
          decoration: BoxDecoration(
            color: c.surface,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: c.brand.withValues(alpha: 0.45)),
          ),
          child: CustomPaint(
            painter: _partPainter(
              site,
              side,
              fill: c.brand.withValues(alpha: 0.10),
              line: c.brand.withValues(alpha: 0.45),
              spot: c.brand,
            ),
          ),
        ),
      ),
    );
  }
}

// ── Spots ────────────────────────────────────────────────────────────────────

class _Spot extends StatelessWidget {
  const _Spot({required this.active, required this.selected, required this.tip, required this.onTap, this.readOnly = false});
  final bool active, selected, readOnly;
  final String tip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final tone = selected ? c.brand : (active ? c.info : c.textMuted);
    final dot = AnimatedContainer(
      duration: const Duration(milliseconds: 150),
      width: 28,
      height: 28,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: tone.withValues(alpha: selected ? 0.22 : (active ? 0.10 : 0.04)),
        border: Border.all(color: tone.withValues(alpha: selected ? 1 : (active ? 0.55 : 0.2)), width: selected ? 2.2 : 1.2),
        boxShadow: selected ? [BoxShadow(color: tone.withValues(alpha: 0.35), blurRadius: 8)] : null,
      ),
      child: Container(
        width: selected ? 11 : 7,
        height: selected ? 11 : 7,
        decoration: BoxDecoration(shape: BoxShape.circle, color: tone.withValues(alpha: active || selected ? 1 : 0.35)),
      ),
    );
    if (readOnly) return Tooltip(message: tip, child: dot);
    return Tooltip(message: tip, child: InkResponse(onTap: onTap, radius: 20, child: dot));
  }
}

// ── Drawings (all from the one traced body outline, body_outline.dart) ──────────────────────

/// The figure (front or back) in [size]; [crop] (on the 1000 × 1000 grid) zooms into a part.
class _BodyPainter extends CustomPainter {
  _BodyPainter({
    required this.fill,
    required this.line,
    required this.back,
    this.crop,
    this.spot,
    this.spotColor,
    this.guide,
  });
  final Color fill, line;
  final bool back;
  final Rect? crop;

  /// Where to inject (1000 grid), drawn as a ring + dot.
  final Offset? spot;
  final Color? spotColor;

  /// Extra help lines for a close-up ('gluteal_l' / 'gluteal_r' quarters, 'abdomen' circle).
  final String? guide;

  @override
  void paint(Canvas canvas, Size size) {
    const a = BodyOutline.aspect;
    // Real units: the grid's x is squeezed by the figure's aspect.
    final view = crop == null
        ? const Rect.fromLTWH(0, 0, 1000 * a, 1000)
        : Rect.fromLTRB(crop!.left * a, crop!.top, crop!.right * a, crop!.bottom);
    final k = (size.width / view.width) < (size.height / view.height) ? size.width / view.width : size.height / view.height;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.translate((size.width - view.width * k) / 2 - view.left * k, (size.height - view.height * k) / 2 - view.top * k);
    canvas.scale(k);
    canvas.save();
    canvas.scale(a, 1);
    final body = BodyOutline.path;
    canvas.drawPath(body, Paint()..color = fill);
    canvas.restore();
    // Outline drawn at a steady width (not squeezed with the figure).
    final outline = body.transform((Matrix4.identity()..scaleByDouble(a, 1, 1, 1)).storage);
    canvas.drawPath(
      outline,
      Paint()
        ..color = line
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4 / k * (crop == null ? 1 : 1.2)
        ..strokeJoin = StrokeJoin.round,
    );
    Offset g(double x, double y) => Offset(x * a, y);
    final detail = Paint()
      ..color = line.withValues(alpha: 0.6)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.1 / k
      ..strokeCap = StrokeCap.round;
    if (back) {
      // One spine line only: no hip / buttock lines, nothing that shows a gender (user, 2026-12-14).
      canvas.drawLine(g(500, 150), g(500, 480), detail);
    } else {
      canvas.drawCircle(g(500, 430), 2.2 / k, Paint()..color = line);
    }
    final dash = Paint()
      ..color = (spotColor ?? line).withValues(alpha: 0.55)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1 / k;
    if (guide == 'gluteal_l' || guide == 'gluteal_r') {
      final cx = guide == 'gluteal_l' ? 440.0 : 560.0;
      _dashed(canvas, g(cx, 455), g(cx, 575), dash, 5 / k);
      _dashed(canvas, g(cx - 85, 515), g(cx + 85, 515), dash, 5 / k);
    } else if (guide == 'abdomen') {
      for (double t = 0; t < 6.28; t += 0.5) {
        canvas.drawArc(Rect.fromCircle(center: g(500, 430), radius: 22), t, 0.25, false, dash);
      }
    }
    final s = spot;
    if (s != null) {
      final col = spotColor ?? line;
      final o = g(s.dx, s.dy);
      final r = 9 / k;
      canvas.drawCircle(o, r, Paint()..color = col.withValues(alpha: 0.2));
      canvas.drawCircle(
          o,
          r,
          Paint()
            ..color = col
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.8 / k);
      canvas.drawCircle(o, 3.6 / k, Paint()..color = col);
    }
    canvas.restore();
  }

  void _dashed(Canvas canvas, Offset a, Offset b, Paint p, double step) {
    final total = (b - a).distance;
    final dir = (b - a) / total;
    for (double t = 0; t < total; t += step * 2) {
      canvas.drawLine(a + dir * t, a + dir * (t + step < total ? t + step : total), p);
    }
  }

  @override
  bool shouldRepaint(_BodyPainter old) =>
      old.fill != fill || old.line != line || old.back != back || old.crop != crop || old.spot != spot || old.guide != guide;
}

/// A close-up of one place on the same figure: which view, what to show, where the spot is.
({bool back, Rect crop, Offset spot, String? guide}) _closeUp(String site, String? side) {
  final left = side != 'r';
  double mx(double x) => left ? x : 1000 - x; // front view: patient's left = viewer's right
  switch (site) {
    case 'deltoid':
      return (back: false, crop: Rect.fromLTRB(left ? 560 : 140, 120, left ? 860 : 440, 400), spot: Offset(mx(755), 255), guide: null);
    case 'gluteal':
      // Back view: patient's left = viewer's left.
      return (
        back: true,
        crop: const Rect.fromLTRB(240, 420, 760, 640),
        spot: Offset(left ? 405 : 595, 500),
        guide: left ? 'gluteal_l' : 'gluteal_r',
      );
    case 'thigh':
      return (back: false, crop: Rect.fromLTRB(left ? 470 : 230, 610, left ? 770 : 530, 830), spot: Offset(mx(630), 690), guide: null);
    case 'abdomen':
      return (
        back: false,
        crop: const Rect.fromLTRB(260, 300, 740, 560),
        spot: Offset(side == 'r' ? 440 : (side == 'l' ? 560 : 560), 445),
        guide: 'abdomen',
      );
    default: // forearm
      return (back: false, crop: Rect.fromLTRB(left ? 600 : 100, 290, left ? 900 : 400, 520), spot: Offset(mx(792), 410), guide: null);
  }
}

/// A close-up tile of [site] on the patient's [side], with the spot in [spot] colour (null = none).
_BodyPainter _partPainter(String site, String? side, {required Color fill, required Color line, Color? spot}) {
  final v = _closeUp(site, side);
  return _BodyPainter(
    fill: fill,
    line: line,
    back: v.back,
    crop: v.crop,
    spot: spot == null ? null : v.spot,
    spotColor: spot,
    guide: spot == null ? null : v.guide,
  );
}