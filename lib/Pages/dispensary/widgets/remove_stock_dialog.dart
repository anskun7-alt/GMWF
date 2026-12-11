// "Remove from stock" (stock audit plan part 10): damaged / expired / lost units leave the
// shelf only through an approved request. One batch, how many, why, who found it.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gmwf/services/local_storage_service.dart';
import 'package:gmwf/services/stock/expiry_format.dart';
import 'package:gmwf/services/stock/stock_ledger.dart';
import 'package:gmwf/services/stock/stock_pool.dart';
import 'package:gmwf/services/stock/stock_removal.dart';
import 'package:gmwf/utils/dispose_after_close.dart';
import 'package:gmwf/widgets/gmwf_dialog.dart';
import 'package:gmwf/widgets/gmwf_select.dart';
import 'package:gmwf_ui/gmwf_ui.dart';

String _fmt(num v) => v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(1);

/// Opens the window for [batches] (records of [pool] with `id` / `medicineId`). Returns the
/// request id sent, or null.
Future<String?> showRemoveStockDialog(
  BuildContext context, {
  required StockPool pool,
  required List<Map<String, dynamic>> batches,
  String? branchId,
}) async {
  String idOf(Map b) => (b['medicineId'] ?? b['id'] ?? b['_docId'] ?? '').toString();
  final withStock = [
    for (final b in batches)
      if (idOf(b).isNotEmpty && StockLedger.quantityOf(pool.key, idOf(b)) > 0) b,
  ];
  if (withStock.isEmpty) {
    await GmwfDialog.show<void>(context,
        icon: Icons.inventory_2_outlined,
        title: 'Nothing to remove',
        body: const Text('No batch of this medicine has stock on the shelf.'));
    return null;
  }
  var picked = idOf(withStock.first);
  var reason = StockRemovalReason.damaged;
  final qty = TextEditingController();
  final note = TextEditingController();
  final found = TextEditingController(text: LocalStorageService.getActiveUsername());
  String? error;
  var busy = false;

  final result = await showDialog<String>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => StatefulBuilder(builder: (ctx, setLocal) {
      final c = ctx.comfort;
      final onShelf = StockLedger.quantityOf(pool.key, picked);
      final batch = withStock.firstWhere((b) => idOf(b) == picked);
      InputDecoration deco(String label, {String? hint}) =>
          InputDecoration(labelText: label, hintText: hint, isDense: true, border: const OutlineInputBorder());

      Future<void> send() async {
        final n = double.tryParse(qty.text.trim()) ?? 0;
        final e = StockRemoval.check(qty: n, onShelf: onShelf, reason: reason, note: note.text);
        if (e != null) {
          setLocal(() => error = e);
          return;
        }
        setLocal(() {
          busy = true;
          error = null;
        });
        try {
          final id = await StockRemoval.sendRequest(
            pool: pool,
            batch: batch,
            qty: n,
            reason: reason,
            note: note.text,
            foundBy: found.text,
            branchId: branchId,
          );
          if (ctx.mounted) Navigator.of(ctx).pop(id);
        } catch (e) {
          setLocal(() {
            busy = false;
            error = e.toString();
          });
        }
      }

      return GmwfDialog(
        icon: Icons.remove_circle_outline_rounded,
        tone: c.danger,
        title: 'Remove from stock',
        subtitle: 'Damaged, expired or lost units. A second person approves before the stock changes.',
        maxWidth: 520,
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            GmwfSelect<String>(
              label: 'Batch',
              value: picked,
              expand: true,
              items: [
                for (final b in withStock)
                  GmwfSelectItem(
                    idOf(b),
                    '${b['name'] ?? ''} ${b['dose'] ?? ''}'.trim(),
                    subtitle: 'Expiry ${ExpiryFormat.display(b['expiryDate'] ?? b['expiry'])} · '
                        '${_fmt(StockLedger.quantityOf(pool.key, idOf(b)))} on the shelf',
                  ),
              ],
              onChanged: (v) => setLocal(() => picked = v),
            ),
            const SizedBox(height: 12),
            GmwfSelect<String>(
              label: 'Reason',
              value: reason,
              expand: true,
              items: [
                for (final r in StockRemovalReason.all) GmwfSelectItem(r, StockRemovalReason.label(r)),
              ],
              onChanged: (v) => setLocal(() => reason = v),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: qty,
              autofocus: true,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))],
              decoration: deco('Units to remove *', hint: '${_fmt(onShelf)} on the shelf'),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: note,
              decoration: deco(reason == StockRemovalReason.other ? 'What happened *' : 'What happened (optional)'),
            ),
            const SizedBox(height: 10),
            TextField(controller: found, decoration: deco('Found by')),
            if (error != null) ...[
              const SizedBox(height: 8),
              Text(error!, style: TextStyle(fontSize: 12.5, color: c.danger, fontWeight: FontWeight.w600)),
            ],
          ],
        ),
        actions: [
          TextButton(onPressed: busy ? null : () => Navigator.of(ctx).pop(), child: const Text('Cancel')),
          GmwfPrimaryButton(
            label: 'Send for approval',
            danger: true,
            busy: busy,
            busyLabel: 'Sending…',
            onPressed: busy ? null : send,
          ),
        ],
      );
    }),
  );
  disposeAfterClose([qty, note, found]);
  return result;
}
