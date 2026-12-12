// Adding a medicine that was deleted here before (user, 2026-12-12): the person is told when
// it was deleted, why, who asked / approved and what happened to its units, and picks
// "Bring the old units back" or "Start anew". Old units never come back by themselves;
// bringing them back travels inside the add-stock request (a second person approves it).

import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart';

import '../../../services/stock/stock_add_approval.dart';
import '../../../services/stock/stock_delete_archive.dart';
import '../../../services/stock/stock_pool.dart';
import '../../../widgets/gmwf_dialog.dart';

class DeletedStockPrompt {
  DeletedStockPrompt._();

  static String _fmt(double v) => v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(1);

  static String _day(DateTime? t) => t == null
      ? 'an earlier date'
      : '${t.day.toString().padLeft(2, '0')}-${t.month.toString().padLeft(2, '0')}-${t.year}';

  /// Asks for each line whose medicine has a deleted batch with old units still out.
  /// Returns the lines (with the answer in `bringBack`), or null when the person cancelled.
  static Future<List<StockAddLine>?> ask(BuildContext context, StockPool pool, List<StockAddLine> lines) async {
    final out = <StockAddLine>[];
    for (final l in lines) {
      final deleted = StockDeleteArchive.deletedFor(pool, {'name': l.name, 'type': l.type, 'dose': l.dose},
          withUnitsOnly: true);
      if (deleted.isEmpty || l.qty <= 0) {
        out.add(l);
        continue;
      }
      if (!context.mounted) return null;
      final back = await _askOne(context, l, deleted);
      if (back == null) return null;
      out.add(back ? l.withBringBack([for (final d in deleted) d.toBringBack()]) : l);
    }
    return out;
  }

  /// true = bring back, false = start anew, null = cancel.
  static Future<bool?> _askOne(BuildContext context, StockAddLine l, List<DeletedStock> deleted) {
    final total = deleted.fold<double>(0, (n, d) => n + d.units);
    return showDialog<bool>(
      context: context,
      builder: (ctx) {
        final c = ctx.comfort;
        return GmwfDialog(
          icon: GIcons.history,
          tone: c.warning,
          title: 'This medicine was deleted here before',
          subtitle: [l.name, l.type, l.dose].where((s) => s.trim().isNotEmpty).join(' · '),
          maxWidth: 520,
          onClose: () => Navigator.pop(ctx),
          body: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            for (final d in deleted)
              Container(
                width: double.infinity,
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: c.surface,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: c.border),
                ),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('Deleted on ${_day(d.at)}${d.expiry.isEmpty ? '' : ' · expiry ${d.expiry}'}',
                      style: GText.body2Bold(c.textPrimary)),
                  const SizedBox(height: 4),
                  if (d.reason.isNotEmpty) Text('Reason: ${d.reason}', style: GText.caption(c.textPrimary)),
                  Text('${_fmt(d.units)} units left in it: ${d.fateLabel}', style: GText.caption(c.textPrimary)),
                  if (d.askedBy.isNotEmpty) Text('Asked by ${d.askedBy}', style: GText.caption(c.textSecondary)),
                  if (d.approvedBy.isNotEmpty) Text('Approved by ${d.approvedBy}', style: GText.caption(c.textSecondary)),
                ]),
              ),
            const SizedBox(height: 4),
            Text(
              'Do you want those ${_fmt(total)} old units back on the shelf with this new stock, '
              'or start anew with only the ${_fmt(l.qty)} you are adding now?',
              style: GText.body2(c.textPrimary),
            ),
            const SizedBox(height: 6),
            Text(
              'Either way this goes as a request: nothing changes until another person approves it.',
              style: GText.caption(c.textSecondary),
            ),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            OutlinedButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Start anew')),
            GmwfPrimaryButton(
              label: 'Bring back ${_fmt(total)} old units',
              onPressed: () => Navigator.pop(ctx, true),
            ),
          ],
        );
      },
    );
  }
}
