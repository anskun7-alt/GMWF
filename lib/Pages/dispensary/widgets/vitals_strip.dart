// One slim strip of vitals for the doctor and dispenser patient cards (user, 2026-12-12:
// "redesign is needed … match the above vibes"). Replaces the big pastel boxes: each reading
// is label · value in its status colour · a small HIGH / WATCH / LOW word, and an optional
// line under it ("2-h PP · Diabetic", "Rec: 120/80"). Wraps onto two lines on narrow panes.

import 'package:flutter/material.dart';
import 'package:gmwf/design/design_system.dart';

import '../doctor/patient_info.dart';

class VitalsStripItem {
  const VitalsStripItem({
    required this.label,
    required this.icon,
    required this.eval,
    this.unit = '',
    this.sub,
  });

  final String label;
  final IconData icon;
  final VitalEvaluation eval;
  final String unit;
  final String? sub;

  bool get hasValue => eval.status != VitalStatus.neutral;

  /// The figure without its unit ("999/999", "99.9").
  (String value, String unit) get split {
    var v = eval.displayValue.trim();
    var u = unit;
    if (u.isNotEmpty && v.endsWith(u)) {
      v = v.substring(0, v.length - u.length).trim();
    } else if (u.isEmpty && (v.endsWith('°C') || v.endsWith('°F'))) {
      u = v.substring(v.length - 2);
      v = v.substring(0, v.length - 2).trim();
    }
    return (v, u);
  }
}

class VitalsStrip extends StatelessWidget {
  const VitalsStrip({super.key, required this.items, this.dense = false});

  final List<VitalsStripItem> items;
  final bool dense;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return LayoutBuilder(builder: (context, box) {
      // Two per line under 520 px, else all on one line.
      final perLine = box.maxWidth < 520 ? 2 : items.length;
      final rows = <List<VitalsStripItem>>[
        for (var i = 0; i < items.length; i += perLine)
          items.sublist(i, (i + perLine).clamp(0, items.length)),
      ];
      return Container(
        decoration: BoxDecoration(
          color: c.surfaceSunken,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: c.border),
        ),
        child: Column(children: [
          for (var r = 0; r < rows.length; r++) ...[
            if (r > 0) Divider(height: 1, color: c.border),
            IntrinsicHeight(
              child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                for (var i = 0; i < rows[r].length; i++) ...[
                  if (i > 0) VerticalDivider(width: 1, color: c.border),
                  Expanded(child: _cell(context, rows[r][i])),
                ],
                // Keep the last short line's cells the same width as above.
                for (var i = rows[r].length; i < perLine; i++) ...[
                  VerticalDivider(width: 1, color: c.border),
                  const Expanded(child: SizedBox()),
                ],
              ]),
            ),
          ],
        ]),
      );
    });
  }

  Widget _cell(BuildContext context, VitalsStripItem it) {
    final c = context.comfort;
    final st = it.eval.status;
    final tone = switch (st) {
      VitalStatus.critical => c.danger,
      VitalStatus.warning => c.warning,
      VitalStatus.normal => c.textPrimary,
      VitalStatus.neutral => c.textMuted,
    };
    final (value, unit) = it.split;
    final tag = it.eval.statusTag;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: 10, vertical: dense ? 6 : 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(children: [
            Icon(it.icon, size: 12, color: st == VitalStatus.neutral ? c.textMuted : (tag != null ? tone : c.brand)),
            const SizedBox(width: 4),
            Text(it.label, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: c.textSecondary)),
            const Spacer(),
            if (tag != null)
              Text(tag, style: TextStyle(fontSize: 9.5, fontWeight: FontWeight.w800, color: tone, letterSpacing: 0.4)),
          ]),
          const SizedBox(height: 2),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: AlignmentDirectional.centerStart,
            child: Text.rich(TextSpan(children: [
              TextSpan(
                text: it.hasValue ? value : '—',
                style: TextStyle(fontSize: dense ? 15 : 16, fontWeight: FontWeight.w800, color: tone),
              ),
              if (it.hasValue && unit.isNotEmpty)
                TextSpan(text: ' $unit', style: TextStyle(fontSize: 11, color: c.textSecondary)),
            ])),
          ),
          if (it.sub != null && it.sub!.isNotEmpty)
            Text(
              it.sub!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 10.5, color: c.textSecondary, fontWeight: FontWeight.w600),
            ),
        ],
      ),
    );
  }
}
