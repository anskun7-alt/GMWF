// What happened to the units left in a batch being deleted (user, 2026-12-12).
// Shared by every delete window: Expired, Damaged, Lost / missing, Thrown away, Returned to
// supplier, Kept for the next batch, Other (+ words).

import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart';

import '../../../services/stock/stock_delete_archive.dart';
import '../../../services/stock/stock_removal.dart';

class StockFatePicker extends StatelessWidget {
  final double units;
  final String? fate;
  final TextEditingController noteCtrl;
  final ValueChanged<String> onFate;
  final VoidCallback? onNoteChanged;

  const StockFatePicker({
    super.key,
    required this.units,
    required this.fate,
    required this.noteCtrl,
    required this.onFate,
    this.onNoteChanged,
  });

  static String _fmt(double v) => v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(1);

  static String hint(String f) => switch (f) {
        StockRemovalReason.expired => 'Past its expiry date, taken off the shelf.',
        StockRemovalReason.damaged => 'Broken, wet, spoiled or not usable.',
        StockRemovalReason.lost => 'Not found on the shelf.',
        StockRemovalReason.thrownAway => 'Thrown away for another reason.',
        StockRemovalReason.returned => 'Sent back to the supplier.',
        StockRemovalReason.keptForNext =>
          'Still usable. They can be added again when this medicine is next added (you will be asked).',
        _ => 'Write what happened below.',
      };

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: c.warningBg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: c.warning.withValues(alpha: 0.4)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        Text('${_fmt(units)} units are still in this batch. What happened to them?',
            style: GText.body2Bold(c.textPrimary)),
        const SizedBox(height: 4),
        Text('They are taken off the stock with this answer, so reports show where they went.',
            style: GText.caption(c.textSecondary)),
        const SizedBox(height: 10),
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (final f in StockDeleteArchive.fates)
            ChoiceChip(
              label: Text(StockRemovalReason.label(f)),
              selected: fate == f,
              onSelected: (_) => onFate(f),
            ),
        ]),
        if (fate != null) ...[
          const SizedBox(height: 8),
          Text(hint(fate!), style: GText.caption(c.textSecondary)),
        ],
        if (fate == StockRemovalReason.other) ...[
          const SizedBox(height: 8),
          TextField(
            controller: noteCtrl,
            onChanged: (_) => onNoteChanged?.call(),
            decoration: const InputDecoration(
              labelText: 'What happened to the units?',
              border: OutlineInputBorder(),
              isDense: true,
            ),
          ),
        ],
      ]),
    );
  }
}
