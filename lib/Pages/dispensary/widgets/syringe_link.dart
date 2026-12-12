// lib/pages/dispensary/widgets/syringe_link.dart
//
// Two injections given in ONE syringe (user, 2026-12-12), drawn the same way on the doctor's
// right panel AND the Edit Prescription window (they share workflows and visuals):
//   • the injection drawn into another sits right under it, set in (a sub-injection);
//   • a coloured line with dots joins them down the left; hover explains it;
//   • a "Syringe n · with …" tag on both rows, with Unlink to give them separately again.

import 'package:flutter/material.dart';
import 'package:gmwf/design/design_system.dart';

import '../../../services/vitals/injection_admin.dart';

class SyringeLink {
  SyringeLink._();

  static List<Color> tones(GComfortColors c) => [c.info, c.brand, c.warning];

  /// [order] (indexes into [meds]) with each sub-injection moved right under its main one.
  static List<int> withSubInjections(List<int> order, List meds) {
    final subs = <int, List<int>>{};
    final isSub = <int>{};
    for (final i in order) {
      final p = InjectionAdmin.partnerOf(meds[i] as Map, meds);
      if (p == null) continue;
      final parent = meds.indexWhere((x) => identical(x, p));
      if (parent < 0 || parent == i || InjectionAdmin.partnerOf(meds[parent] as Map, meds) != null) continue;
      (subs[parent] ??= []).add(i);
      isSub.add(i);
    }
    if (isSub.isEmpty) return order;
    return [
      for (final i in order)
        if (!isSub.contains(i)) ...[i, ...?subs[i]],
    ];
  }

  /// For the row at [pos] of [shown]: each shared syringe whose line passes it —
  /// 0 = starts here, 1 = ends here, 2 = passes through, 3 = a middle member.
  static List<(int, int)> spans(List shown, int pos, List all) {
    final groups = InjectionAdmin.syringeGroups(all);
    if (groups.isEmpty) return const [];
    final at = <int, List<int>>{};
    for (var i = 0; i < shown.length; i++) {
      final g = groups[shown[i]];
      if (g != null) (at[g] ??= []).add(i);
    }
    final out = <(int, int)>[];
    for (final e in at.entries) {
      final first = e.value.first, last = e.value.last;
      if (first == last || pos < first || pos > last) continue;
      out.add((e.key, pos == first ? 0 : (pos == last ? 1 : (e.value.contains(pos) ? 3 : 2))));
    }
    return out;
  }

  static const String meaning = 'Given in ONE syringe: the injection set in below is drawn into the one above, '
      'so both go in the same place the same way. Tap Unlink on the tag to give them separately.';

  /// The row with the joining line drawn down its left; [sub] sets a sub-injection in further.
  static Widget line(BuildContext context, List<(int, int)> spans, Widget row, {bool sub = false}) {
    if (spans.isEmpty) return row;
    final t = tones(context.comfort);
    return Stack(children: [
      Padding(padding: EdgeInsetsDirectional.only(start: sub ? 30 : 10), child: row),
      PositionedDirectional(
        start: 0,
        top: 0,
        bottom: 0,
        width: 12,
        child: Tooltip(
          message: meaning,
          child: CustomPaint(painter: SyringeLinePainter([for (final s in spans) (t[(s.$1 - 1) % t.length], s.$2)])),
        ),
      ),
    ]);
  }

  /// "Syringe 1 · with Paracetamol" (+ Unlink) for a row of a pair.
  static Widget tag(BuildContext context, int no, String text, {VoidCallback? onUnlink}) {
    final t = tones(context.comfort);
    final tone = t[(no - 1) % t.length];
    return Tooltip(
      message: meaning,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
        decoration: BoxDecoration(
          color: tone.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(5),
          border: Border.all(color: tone.withValues(alpha: 0.45)),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.link_rounded, size: 11, color: tone),
          const SizedBox(width: 3),
          Flexible(
            child: Text('Syringe $no · $text',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: tone)),
          ),
          if (onUnlink != null) ...[
            const SizedBox(width: 6),
            InkWell(
              onTap: onUnlink,
              borderRadius: BorderRadius.circular(4),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(Icons.link_off_rounded, size: 11, color: tone),
                const SizedBox(width: 2),
                Text('Unlink',
                    style: TextStyle(
                        fontSize: 10, fontWeight: FontWeight.w800, color: tone, decoration: TextDecoration.underline)),
              ]),
            ),
          ],
        ]),
      ),
    );
  }

  /// The tag text for [m]: "drawn in with X" on the sub-injection, "with Y" on the main one.
  static String tagText(Map m, List all) {
    final p = InjectionAdmin.partnerOf(m, all);
    return p != null ? 'drawn in with ${InjectionAdmin.labelOf(p)}' : 'with ${InjectionAdmin.mixedInto(m, all).join(' + ')}';
  }

  /// Gives [m]'s pair separately again: clears "in one syringe with" on the pair's lines.
  static void unlink(List lines, Map m) {
    for (final o in lines) {
      if (o is! Map) continue;
      final mine = identical(o, m);
      final intoM = identical(InjectionAdmin.partnerOf(o, lines), m);
      if (!(mine || intoM)) continue;
      final a = o[InjectionAdmin.field];
      if (a is Map && a.containsKey('mixWith')) {
        final next = Map<String, dynamic>.from(a)..remove('mixWith');
        if (next.isEmpty) {
          o.remove(InjectionAdmin.field);
        } else {
          o[InjectionAdmin.field] = next;
        }
      }
    }
  }
}

/// The joining line: per entry a colour and 0 = starts, 1 = ends, 2 = passes, 3 = middle.
class SyringeLinePainter extends CustomPainter {
  SyringeLinePainter(this.parts);
  final List<(Color, int)> parts;

  @override
  void paint(Canvas canvas, Size size) {
    final dotY = size.height * 0.42;
    for (final (i, p) in parts.indexed) {
      final x = 4.0 + i * 4;
      final line = Paint()
        ..color = p.$1
        ..strokeWidth = 2.2
        ..strokeCap = StrokeCap.round;
      canvas.drawLine(Offset(x, p.$2 == 0 ? dotY : 0), Offset(x, p.$2 == 1 ? dotY : size.height), line);
      if (p.$2 != 2) {
        canvas.drawCircle(Offset(x, dotY), 4, Paint()..color = p.$1);
        canvas.drawCircle(Offset(x, dotY), 1.6, Paint()..color = const Color(0xFFFFFFFF));
      }
    }
  }

  @override
  bool shouldRepaint(SyringeLinePainter old) => old.parts.toString() != parts.toString();
}
