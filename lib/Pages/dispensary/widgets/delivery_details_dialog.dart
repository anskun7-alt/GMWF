// Delivery details asked before new stock is sent for approval (stock audit plan part 2).
// Supplier, invoice / delivery-note number and who received it are required; a photo of the
// note is optional and stays on this PC.

import 'package:flutter/material.dart';
import 'package:gmwf/services/image_upload_service.dart';
import 'package:gmwf/services/local_storage_service.dart';
import 'package:gmwf/services/stock/stock_delivery.dart';
import 'package:gmwf/utils/dispose_after_close.dart';
import 'package:gmwf/widgets/gmwf_dialog.dart';
import 'package:gmwf/widgets/gmwf_pickers.dart';
import 'package:gmwf_ui/gmwf_ui.dart';

typedef DeliveryAnswer = ({StockDelivery delivery, String? photo});

/// Asks for the delivery details of [what] ("+500 Vitamin B-complex"). Null = cancelled.
Future<DeliveryAnswer?> askDeliveryDetails(BuildContext context, {required String what}) async {
  final supplier = TextEditingController();
  final invoice = TextEditingController();
  final received = TextEditingController(text: LocalStorageService.getActiveUsername());
  final note = TextEditingController();
  var day = DateTime.now();
  String? photo;
  String? error;
  final known = StockDelivery.knownSuppliers();

  final result = await showDialog<DeliveryAnswer>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => StatefulBuilder(builder: (ctx, setLocal) {
      final c = ctx.comfort;
      InputDecoration deco(String label, {String? hint}) =>
          InputDecoration(labelText: label, hintText: hint, isDense: true, border: const OutlineInputBorder());
      return GmwfDialog(
        icon: Icons.local_shipping_rounded,
        title: 'Delivery details',
        subtitle: '$what. Needed for every addition so we always know where stock came from.',
        maxWidth: 520,
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Autocomplete<String>(
              optionsBuilder: (v) {
                final q = v.text.trim().toLowerCase();
                return q.isEmpty ? known.take(8) : known.where((s) => s.toLowerCase().contains(q)).take(8);
              },
              onSelected: (s) => supplier.text = s,
              fieldViewBuilder: (context, ctrl, focus, onSubmit) {
                if (ctrl.text != supplier.text && ctrl.text.isEmpty) ctrl.text = supplier.text;
                return TextField(
                  controller: ctrl,
                  focusNode: focus,
                  autofocus: true,
                  decoration: deco('Supplier *', hint: 'Company or person who delivered'),
                  onChanged: (v) => supplier.text = v,
                );
              },
            ),
            const SizedBox(height: 10),
            TextField(controller: invoice, decoration: deco('Invoice or delivery-note number *')),
            const SizedBox(height: 10),
            Row(children: [
              Expanded(child: TextField(controller: received, decoration: deco('Received by *'))),
              const SizedBox(width: 10),
              OutlinedButton.icon(
                icon: const Icon(Icons.event_rounded, size: 18),
                label: Text('Received ${GmwfDates.dmy(day)}'),
                onPressed: () async {
                  final d = await showGmwfDatePicker(
                    context: ctx,
                    initialDate: day,
                    firstDate: DateTime.now().subtract(const Duration(days: 90)),
                    lastDate: DateTime.now(),
                  );
                  if (d != null) setLocal(() => day = d);
                },
              ),
            ]),
            const SizedBox(height: 10),
            TextField(controller: note, decoration: deco('Note (optional)')),
            const SizedBox(height: 10),
            Row(children: [
              OutlinedButton.icon(
                icon: Icon(photo == null ? Icons.add_a_photo_rounded : Icons.check_circle_rounded, size: 18),
                label: Text(photo == null ? 'Add photo of the note (optional)' : 'Photo added · change'),
                onPressed: () async {
                  final src = await ImageUploadService.showSourceDialog(ctx, title: 'Photo of the delivery note');
                  if (src == null) return;
                  final b64 = await ImageUploadService.pickAndProcessImage(
                      source: src, maxWidth: 1400, maxHeight: 1400, quality: 70);
                  if (b64 != null && b64.isNotEmpty) setLocal(() => photo = b64);
                },
              ),
              if (photo != null) ...[
                const SizedBox(width: 6),
                TextButton(onPressed: () => setLocal(() => photo = null), child: const Text('Remove')),
              ],
            ]),
            const SizedBox(height: 4),
            Text('The photo stays on this PC.', style: TextStyle(fontSize: 11.5, color: c.textMuted)),
            if (error != null) ...[
              const SizedBox(height: 8),
              Text(error!, style: TextStyle(fontSize: 12.5, color: c.danger, fontWeight: FontWeight.w600)),
            ],
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Cancel')),
          GmwfPrimaryButton(
            label: 'Continue',
            onPressed: () {
              final e = StockDelivery.check(
                  supplier: supplier.text, invoiceNo: invoice.text, receivedBy: received.text);
              if (e != null) {
                setLocal(() => error = e);
                return;
              }
              Navigator.of(ctx).pop((
                delivery: StockDelivery(
                  supplier: supplier.text.trim(),
                  invoiceNo: invoice.text.trim(),
                  receivedBy: received.text.trim(),
                  receivedOn: day,
                  note: note.text.trim(),
                  hasPhoto: photo != null,
                ),
                photo: photo,
              ));
            },
          ),
        ],
      );
    }),
  );
  disposeAfterClose([supplier, invoice, received, note]);
  if (result != null) await StockDelivery.rememberSupplier(result.delivery.supplier);
  return result;
}

