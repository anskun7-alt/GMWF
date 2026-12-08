// lib/pages/dispensary/widgets/cannula_size_picker.dart
//
// "Which cannula size?" — asked on the dispenser desk before an infusion is given, only
// when the shelf holds more than one size. Each infusion takes one cannula from stock
// (StockActions.dispense); before this the app always took the first to expire, whatever
// its size, so the stock book could show the wrong size going down.
//
// Returns the size picked ("22G"), '' for "First to expire" (the old behaviour), or null
// when the dispenser closed the dialog (the dispense is then not started).

import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart' show GComfortColorsContext, GIcons, GText, Gsp;

import 'package:gmwf/widgets/gmwf_dialog.dart';
import 'package:gmwf/widgets/gmwf_option_card.dart';

Future<String?> showCannulaSizePicker(
  BuildContext context, {
  required List<({String size, double qty})> sizes,
  required int needed,
}) {
  String qtyText(double q) => q == q.roundToDouble() ? q.toStringAsFixed(0) : q.toStringAsFixed(1);

  return showDialog<String>(
    context: context,
    builder: (ctx) {
      final c = ctx.comfort;
      return GmwfDialog(
        icon: GIcons.inventory,
        title: 'Which cannula size?',
        subtitle: needed == 1 ? '1 cannula is taken for the infusion' : '$needed cannulas are taken for the infusions',
        maxWidth: 440,
        body: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Pick the size you are giving, so the stock book takes the same one.',
                style: GText.body2(c.textSecondary)),
            const SizedBox(height: Gsp.sp3),
            for (final s in sizes) ...[
              GmwfOptionCard(
                leading: Icon(GIcons.inventory, size: 20, color: s.qty < needed ? c.warning : c.brand),
                tone: s.qty < needed ? c.warning : c.brand,
                title: s.size.isEmpty ? 'No size written' : s.size,
                subtitle: s.qty < needed
                    ? '${qtyText(s.qty)} on the shelf. Not enough: the rest comes from another size.'
                    : '${qtyText(s.qty)} on the shelf',
                onTap: () => Navigator.pop(ctx, s.size.isEmpty ? '' : s.size),
              ),
              const SizedBox(height: Gsp.sp2),
            ],
            GmwfOptionCard(
              leading: Icon(GIcons.time, size: 20, color: c.textSecondary),
              tone: c.textSecondary,
              title: 'First to expire',
              subtitle: 'Let the app take the cannula that expires soonest, whatever its size.',
              onTap: () => Navigator.pop(ctx, ''),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
        ],
      );
    },
  );
}
