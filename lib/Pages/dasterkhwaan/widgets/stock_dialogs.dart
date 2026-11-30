// lib/pages/dasterkhwaan/widgets/stock_dialogs.dart
//
// All stock-related bottom sheets:
//   • showAddStockDialog   — add or edit a stock item
//   • showAdjustStockDialog — add / remove quantity
//
// Imports palette constants from cook_dialog.dart

import 'package:flutter/material.dart';
import 'package:gmwf/design/tokens/comfort_colors.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import '../../../models/stock_item.dart';
import '../../../widgets/app_feedback.dart';
import '../../../services/cloud/cloud_db.dart';
import 'cook_dialog.dart' show kInputDeco;

// ════════════════════════════════════════════════════════════════════════════
// ADD / EDIT STOCK ITEM
// ════════════════════════════════════════════════════════════════════════════

void showAddStockDialog(
  BuildContext context, {
  StockItem? editItem,
  required String branchId,
  required List<StockItem> allStockItems,
  required Future<void> Function() onDone,
}) {
  final isEdit   = editItem != null;
  final formKey  = GlobalKey<FormState>();
  final nameCtrl = TextEditingController(text: editItem?.name ?? '');
  final qtyCtrl  = TextEditingController(
      text: isEdit ? '${editItem.quantity}' : '0');
  String unit = editItem?.unit ?? 'kg';

  const units = [
    'kg', 'gram', 'liter', 'piece', 'packet', 'bundle', 'bunch', 'handi', 'plate'
  ];

  showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => StatefulBuilder(
      builder: (ctx, setModal) => Padding(
        padding:
            EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 32),
          child: Form(
            key: formKey,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Row(children: [
                Container(
                  width: 32,
                  height: 32,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                      color: ctx.comfort.brand.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(8)),
                  child: Icon(
                    isEdit ? Icons.edit_rounded : Icons.add_box_rounded,
                    color: ctx.comfort.brand,
                    size: 18,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(isEdit ? 'Edit Stock Item' : 'Add Stock Item',
                      style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                          color: ctx.comfort.textPrimary)),
                ),
              ]),
              const SizedBox(height: 20),

              // Name — autocomplete for new, locked for edit
              if (!isEdit)
                Autocomplete<String>(
                  optionsBuilder: (v) {
                    if (v.text.isEmpty) return const [];
                    return allStockItems
                        .where((i) => i.name
                            .toLowerCase()
                            .contains(v.text.toLowerCase()))
                        .map((i) => i.name)
                        .take(6);
                  },
                  fieldViewBuilder: (ctx2, ctrl, focus, _) =>
                      TextFormField(
                    controller: ctrl,
                    focusNode: focus,
                    decoration: kInputDeco(
                        'Item Name *', Icons.inventory_2_outlined, ctx2),
                    textCapitalization: TextCapitalization.words,
                    validator: (v) {
                      if (v?.trim().isEmpty ?? true) return 'Required';
                      final name = v!.trim().toLowerCase();
                      if (allStockItems.any((i) => i.name.toLowerCase() == name)) {
                        return 'Already in stock. Edit quantity instead.';
                      }
                      return null;
                    },
                    onChanged: (v) => nameCtrl.text = v,
                  ),
                  onSelected: (s) {
                    nameCtrl.text = s;
                    final found = allStockItems.firstWhere(
                        (i) => i.name == s,
                        orElse: () => StockItem(
                            id: '',
                            name: s,
                            quantity: 0,
                            unit: 'kg',
                            lastUpdated: Timestamp.now()));
                    setModal(() => unit = found.unit);
                  },
                )
              else
                TextFormField(
                  controller: nameCtrl,
                  readOnly: true,
                  decoration:
                      kInputDeco('Item Name', Icons.inventory_2_outlined, ctx),
                ),

              const SizedBox(height: 14),
              Row(children: [
                Expanded(
                  child: TextFormField(
                    controller: qtyCtrl,
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    decoration: kInputDeco(
                        isEdit ? 'Set Quantity' : 'Initial Quantity',
                        Icons.scale_rounded, ctx),
                    validator: (v) =>
                        (double.tryParse(v!) ?? -1) < 0
                            ? 'Must be ≥ 0'
                            : null,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: DropdownButtonFormField<String>(
                    initialValue: unit,
                    decoration: kInputDeco('Unit', Icons.straighten, ctx),
                    items: units
                        .map((u) => DropdownMenuItem(
                            value: u, child: Text(u)))
                        .toList(),
                    onChanged: (v) => setModal(() => unit = v!),
                  ),
                ),
              ]),
              const SizedBox(height: 24),
              Row(children: [
                Expanded(
                  child: TextButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: const Text('Cancel'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  flex: 2,
                  child: FilledButton(
                    onPressed: () async {
                      if (!formKey.currentState!.validate()) return;
                      final name = nameCtrl.text.trim();
                      if (name.isEmpty) {
                        AppFeedback.showWarning(ctx, 'Enter item name');
                        return;
                      }
                      final qty = double.tryParse(qtyCtrl.text) ?? 0;
                      final ref = FirebaseFirestore.instance
                          .collection('branches')
                          .doc(branchId)
                          .collection('dasterkhwaan_stock')
                          .doc(name);
                      final snap = await ref.get().timeout(const Duration(seconds: 8),
                          onTimeout: () => ref.get(const GetOptions(source: Source.cache)));
                      if (isEdit) {
                        await CloudDb.instance.ref(ref).update({
                          'quantity':    qty,
                          'unit':        unit,
                          'lastUpdated': FieldValue.serverTimestamp(),
                        });
                      } else if (snap.exists) {
                        AppFeedback.showWarning(
                          ctx,
                          'Product already exists',
                          subtitle: 'Edit its quantity instead of creating a duplicate.',
                        );
                        return;
                      } else {
                        await CloudDb.instance.ref(ref).set({
                          'name':        name,
                          'quantity':    qty,
                          'unit':        unit,
                          'lastUpdated': FieldValue.serverTimestamp(),
                        });
                      }
                      await onDone();
                      if (ctx.mounted) Navigator.pop(ctx);
                      AppFeedback.showSuccess(
                        context,
                        isEdit ? '$name updated' : '$name added to stock',
                        subtitle: isEdit ? 'Stock values updated' : 'Added $qty $unit to local inventory',
                      );
                    },
                    child: Text(isEdit ? 'Update Stock' : 'Add to Stock'),
                  ),
                ),
              ]),
            ]),
          ),
        ),
      ),
    ),
  );
}

// ════════════════════════════════════════════════════════════════════════════
// ADJUST STOCK (Add or Remove quantity)
// ════════════════════════════════════════════════════════════════════════════

void showAdjustStockDialog(
  BuildContext context,
  StockItem item, {
  required bool isAdd,
  required String branchId,
  required Future<void> Function(String itemName, double delta) onAdjust,
}) {
  final formKey = GlobalKey<FormState>();
  final qtyCtrl = TextEditingController(text: '1.0');
  final c = context.comfort;
  final Color actionColor = isAdd ? c.success : c.danger;

  showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => Padding(
      padding:
          EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 32),
        child: Form(
          key: formKey,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Row(children: [
              Container(
                width: 32,
                height: 32,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                    color: actionColor.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(8)),
                child: Icon(
                  isAdd
                      ? Icons.add_circle_outline_rounded
                      : Icons.remove_circle_outline_rounded,
                  color: actionColor,
                  size: 18,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(isAdd ? 'Add Stock' : 'Remove Stock',
                      style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                          color: c.textPrimary)),
                  Text(item.name,
                      style: TextStyle(color: c.textSecondary, fontSize: 13)),
                ]),
              ),
            ]),
            const SizedBox(height: 16),

            // Current stock display
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              decoration: BoxDecoration(
                  color: c.surfaceSunken,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: c.border)),
              child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                Text('Current Stock',
                    style: TextStyle(color: c.textSecondary, fontSize: 13)),
                Text('${item.quantity} ${item.unit}',
                    style: TextStyle(
                        fontWeight: FontWeight.w700,
                        color: c.textPrimary,
                        fontSize: 15)),
              ]),
            ),
            const SizedBox(height: 14),

            TextFormField(
              controller: qtyCtrl,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              decoration:
                  kInputDeco('Quantity (${item.unit})', Icons.scale_rounded, context),
              validator: (v) {
                final qty = double.tryParse(v ?? '');
                if (qty == null || qty <= 0) return 'Must be > 0';
                if (!isAdd && qty > item.quantity) {
                  return 'Max: ${item.quantity} ${item.unit}';
                }
                return null;
              },
            ),
            const SizedBox(height: 24),
            Row(children: [
              Expanded(
                child: TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('Cancel'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                flex: 2,
                child: FilledButton(
                  style: isAdd
                      ? null
                      : FilledButton.styleFrom(
                          backgroundColor: c.danger,
                          foregroundColor: c.onBrand,
                        ),
                  onPressed: () async {
                    if (!formKey.currentState!.validate()) return;
                    final qty = double.parse(qtyCtrl.text);
                    await onAdjust(item.name, isAdd ? qty : -qty);
                    if (context.mounted) Navigator.pop(context);
                    AppFeedback.showSuccess(
                      context,
                      isAdd ? 'Added $qty ${item.unit} of ${item.name}' : 'Removed $qty ${item.unit} of ${item.name}',
                      subtitle: 'Inventory adjusted successfully',
                    );
                  },
                  child: Text(isAdd ? 'Add Stock' : 'Remove'),
                ),
              ),
            ]),
          ]),
        ),
      ),
    ),
  );
}
