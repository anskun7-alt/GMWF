// lib/pages/dispensary/widgets/syringe_link.dart
//
// Two injections given in ONE syringe (user, 2026-12-12), drawn the same way on the doctor's
// right panel AND the Edit Prescription window (they share workflows and visuals):
//   • the injection drawn into another sits right under it, set in (a sub-injection);
//   • a coloured arc leaves the first one's icon, bends down the side and comes back in with
//     an arrow into the one drawn in (user, 2026-12-14: "a bent arc"); hover explains it;
//     the doctor panel, Edit Prescription AND the dispenser card draw it;
//   • a short tag: "Syringe n · 2 together" (+ Unlink) on the first, "In syringe n" on the other.

import 'package:flutter/material.dart';
import 'package:gmwf/widgets/gmwf_rail.dart';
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

  /// The row with the joining arc drawn down its left; [sub] sets a sub-injection in further.
  /// [anchorY] = height of the row's icon (null = the middle of the row).
  static Widget line(BuildContext context, List<(int, int)> spans, Widget row, {bool sub = false, double? anchorY, double topSkip = 0}) {
    if (spans.isEmpty) return row;
    final t = tones(context.comfort);
    final pad = sub ? subIndent : mainIndent;
    return Stack(children: [
      Padding(padding: EdgeInsetsDirectional.only(start: pad), child: row),
      PositionedDirectional(
        start: 0,
        top: 0,
        bottom: 0,
        width: pad,
        child: Tooltip(
          message: meaning,
          // The app's shared rail (gmwf_rail.dart): the first injection's dot is filled, the
          // one drawn into its syringe is soft, a line joins them (user, 2026-12-14).
          child: CustomPaint(
            painter: GmwfRailPainter(
              [for (final s in spans) railPart(t[(s.$1 - 1) % t.length], s.$2)],
              ring: context.comfort.surface,
              dotY: anchorY,
              topSkip: topSkip,
              rtl: Directionality.of(context) == TextDirection.rtl,
            ),
          ),
        ),
      ),
    ]);
  }

  /// Span code (0 starts, 1 ends, 2 passes, 3 middle) as a lane of the shared rail.
  static GmwfRailPart railPart(Color tone, int code) => switch (code) {
        0 => GmwfRailPart(tone: tone, above: false, dot: GmwfRailDot.filled),
        1 => GmwfRailPart(tone: tone, below: false),
        3 => GmwfRailPart(tone: tone),
        _ => GmwfRailPart(tone: tone, dot: GmwfRailDot.none),
      };

  /// Space in front of the first injection / the one drawn in with it.
  static const double mainIndent = 26, subIndent = 46;

  /// "Syringe 1 · 2 together" (+ Unlink) on the first row, "In syringe 1" on the one drawn in.
  static Widget tag(BuildContext context, int no, String text, {VoidCallback? onUnlink}) {
    final t = tones(context.comfort);
    final tone = t[(no - 1) % t.length];
    return Tooltip(
      message: '$meaning\n$text',
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
        decoration: BoxDecoration(
          color: tone.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(20),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.vaccines_rounded, size: 11, color: tone),
          const SizedBox(width: 4),
          Flexible(
            child: Text(text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, color: tone)),
          ),
          if (onUnlink != null) ...[
            const SizedBox(width: 6),
            Container(width: 1, height: 10, color: tone.withValues(alpha: 0.35)),
            const SizedBox(width: 4),
            InkWell(
              onTap: onUnlink,
              borderRadius: BorderRadius.circular(4),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(Icons.link_off_rounded, size: 11, color: tone),
                const SizedBox(width: 2),
                Text('Unlink', style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, color: tone)),
              ]),
            ),
          ],
        ]),
      ),
    );
  }

  /// The tag text for [m] (short; the arc shows which two belong together).
  static String tagText(Map m, List all) {
    final no = InjectionAdmin.syringeGroups(all)[m] ?? 1;
    final p = InjectionAdmin.partnerOf(m, all);
    if (p != null) return 'In syringe $no';
    final n = InjectionAdmin.mixedInto(m, all).length + 1;
    return 'Syringe $no · $n together';
  }

  /// Red warning above the medicine list when "same syringe" is set wrongly (two injections into
  /// each other, a chain, a missing name), with a one-tap "Give separately" (user, 2026-12-14).
  /// Doctor panel and Edit Prescription both show it; Save / Update refuse until it is gone.
  static Widget mixProblemBanner(BuildContext context, List lines, VoidCallback onGiveSeparately) {
    final problems = InjectionAdmin.mixProblems(lines);
    if (problems.isEmpty) return const SizedBox.shrink();
    final c = context.comfort;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: c.danger.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: c.danger.withValues(alpha: 0.45)),
      ),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(Icons.error_rounded, size: 20, color: c.danger),
        const SizedBox(width: 8),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Fix the syringe setting before saving', style: TextStyle(fontWeight: FontWeight.w800, color: c.danger)),
            for (final p in problems)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(p, style: TextStyle(fontSize: 12.5, color: c.textPrimary)),
              ),
            const SizedBox(height: 2),
            Text('Give them separately, or open "How to give" on one and pick the other.',
                style: TextStyle(fontSize: 12, color: c.textSecondary)),
          ]),
        ),
        const SizedBox(width: 8),
        FilledButton.icon(
          style: FilledButton.styleFrom(backgroundColor: c.danger, foregroundColor: c.onBrand),
          onPressed: onGiveSeparately,
          icon: const Icon(Icons.link_off_rounded, size: 16),
          label: const Text('Give separately'),
        ),
      ]),
    );
  }

  /// The message Save / Update show while [mixProblems] is not empty, or null.
  static String? saveBlock(List lines) {
    final p = InjectionAdmin.mixProblems(lines);
    return p.isEmpty ? null : '${p.first} Fix it (or press "Give separately") before saving.';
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
