// Shared parts of the doctor's Add / Edit medicine window.
//
// The doctor reaches that window from two places: the prescription panel on the right
// (`doctor_right_panel.dart`) and "edit prescription" in the queue (`patient_queue.dart`).
// Both build it from these parts, so the stock note, the quantity field and the total
// read and look the same in both. Look and wording only: no stock rule lives here.

import 'package:flutter/material.dart';
import 'package:gmwf/design/tokens/comfort_colors.dart';
import 'package:gmwf/pages/dispensary/widgets/medicine_icon_badge.dart';
import 'package:gmwf/services/stock/nebulization_kit.dart';

/// The words used for one prescribed item. Nebulization is counted in nebulizations,
/// not "units": one nebulization takes Ventolin and saline from the stock by itself.
class DoctorMedicineWords {
  const DoctorMedicineWords._();

  static bool isNebulization(Map? med) {
    if (med == null) return false;
    for (final key in const ['id', 'inventoryId', 'medicineId']) {
      if ((med[key] ?? '').toString().trim() == NebulizationKit.id) return true;
    }
    return (med['name'] ?? '').toString().trim().toLowerCase() == 'nebulization';
  }

  /// "unit" / "units", or "nebulization" / "nebulizations".
  static String unit(Map? med, int count) {
    if (isNebulization(med)) return count == 1 ? 'nebulization' : 'nebulizations';
    return count == 1 ? 'unit' : 'units';
  }

  static String quantityLabel(Map? med) =>
      isNebulization(med) ? 'Number of nebulizations' : 'Quantity';

  /// The form shown on a medicine row: the stored form, else read from the name.
  static String typeOf(Map med) {
    final rawType =
        (med['type'] ?? med['dosageForm'] ?? med['form'] ?? med['category'] ?? '').toString().trim();
    if (rawType.isNotEmpty && rawType.toLowerCase() != 'null') return rawType;
    final rawName = (med['name'] ?? '').toString().trim().toLowerCase();
    if (rawName.contains('cap')) return 'Capsule';
    if (rawName.contains('tab')) return 'Tablet';
    if (rawName.contains('syp') || rawName.contains('syrup')) return 'Syrup';
    if (rawName.contains('susp')) return 'Suspension';
    if (rawName.contains('inj')) return 'Injection';
    if (rawName.contains('infusion') || rawName.contains('drip')) return 'Infusion';
    if (rawName.contains('drop')) return 'Drops';
    return 'Medicine';
  }

  /// Text of the "Added (...)" badge: the timing for timed medicines, otherwise
  /// the real quantity (never a made-up "1 unit").
  static String addedText(Map? m) {
    if (m == null) return 'Added';
    final timing = (m['timing'] ?? '').toString().trim();
    if (timing.isNotEmpty) return 'Added ($timing)';
    final q = m['quantity'] ?? 1;
    final count = q is num ? q.toInt() : (int.tryParse(q.toString()) ?? 2);
    return 'Added ($q ${unit(m, count)})';
  }
}

/// One line that says what the dispenser has for this medicine:
/// in stock (green), low (amber, 10 or fewer) or out of stock (red).
class MedicineStockNote extends StatelessWidget {
  const MedicineStockNote({
    super.key,
    required this.available,
    this.reserved = 0,
    this.med,
  });

  /// What can still be prescribed (shelf minus what is reserved).
  final int available;

  /// Units held for other patients' prescriptions not given out yet.
  final int reserved;

  /// The medicine, to pick the right word (units / nebulizations).
  final Map? med;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final out = available <= 0;
    final low = !out && available <= 10;
    final tone = out ? c.danger : (low ? c.warning : c.success);
    final bg = out ? c.dangerBg : (low ? c.warningBg : c.successBg);
    final word = DoctorMedicineWords.unit(med, available);
    final text = out
        ? 'Out of stock'
        : (low ? 'Low stock: $available $word left' : 'In stock: $available $word');
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: tone.withValues(alpha: 0.45)),
      ),
      child: Row(
        children: [
          Icon(
            out
                ? Icons.block_rounded
                : (low ? Icons.warning_amber_rounded : Icons.inventory_2_outlined),
            size: 16,
            color: tone,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: tone),
            ),
          ),
          if (reserved > 0) ...[
            const SizedBox(width: 8),
            Text(
              '$reserved reserved for others',
              style: TextStyle(fontSize: 11, color: c.textSecondary),
            ),
          ],
        ],
      ),
    );
  }
}

/// The formula of an inventory medicine, shown under its name.
class MedicineFormulaLine extends StatelessWidget {
  const MedicineFormulaLine({super.key, required this.formula});

  final String formula;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(Icons.biotech_rounded, size: 15, color: c.brand),
        const SizedBox(width: 4),
        Expanded(
          child: Text(
            formula,
            style: TextStyle(
              fontSize: 12,
              color: c.brand,
              fontStyle: FontStyle.italic,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
      ],
    );
  }
}

/// Quantity of a one-time item (injection, drip, dressing, nebulization…):
/// minus / plus buttons around the number, and quick choices 1 to 5.
class MedicineQuantityStepper extends StatelessWidget {
  const MedicineQuantityStepper({
    super.key,
    required this.controller,
    required this.onChanged,
    this.onSubmitted,
    this.label = 'Quantity',
  });

  final TextEditingController controller;

  /// Called after the number changed (typed, stepped or picked).
  final VoidCallback onChanged;
  final VoidCallback? onSubmitted;
  final String label;

  void _set(int value) {
    controller.text = value.toString();
    controller.selection = TextSelection.collapsed(offset: controller.text.length);
    onChanged();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            IconButton(
              onPressed: () {
                final current = int.tryParse(controller.text.trim()) ?? 1;
                if (current > 1) _set(current - 1);
              },
              icon: Icon(Icons.remove_circle_outline, color: c.brand),
              tooltip: 'One less',
            ),
            Expanded(
              child: TextField(
                controller: controller,
                keyboardType: TextInputType.number,
                textAlign: TextAlign.center,
                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                decoration: InputDecoration(
                  labelText: label,
                  border: const OutlineInputBorder(),
                  isDense: true,
                ),
                onChanged: (_) => onChanged(),
                onSubmitted: onSubmitted == null ? null : (_) => onSubmitted!(),
              ),
            ),
            IconButton(
              onPressed: () => _set((int.tryParse(controller.text.trim()) ?? 0) + 1),
              icon: Icon(Icons.add_circle_outline, color: c.brand),
              tooltip: 'One more',
            ),
          ],
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: const ['1', '2', '3', '4', '5'].map((chip) {
            final selected = controller.text.trim() == chip;
            return InkWell(
              onTap: () => _set(int.parse(chip)),
              borderRadius: BorderRadius.circular(16),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 5),
                decoration: BoxDecoration(
                  color: selected ? c.brand : c.surfaceSunken,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: selected ? c.brand : c.border),
                ),
                child: Text(
                  chip,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.bold,
                    color: selected ? c.onBrand : c.textPrimary,
                  ),
                ),
              ),
            );
          }).toList(),
        ),
      ],
    );
  }
}

/// "Total to give" for a medicine taken daily: units per day × days,
/// or bottles for a syrup.
class MedicineTotalNote extends StatelessWidget {
  const MedicineTotalNote({
    super.key,
    required this.isSyrup,
    required this.dailyCount,
    required this.days,
    this.dosage = '',
    this.mealTiming = '',
  });

  final bool isSyrup;
  final int dailyCount;
  final int days;
  final String dosage;
  final String mealTiming;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final total = isSyrup ? days : dailyCount * days;
    final dayWord = 'day${days > 1 ? "s" : ""}';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: c.brand.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: c.brand.withValues(alpha: 0.25)),
      ),
      child: Row(
        children: [
          Icon(
            isSyrup ? Icons.science_outlined : Icons.calculate_outlined,
            color: c.brand,
            size: 18,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              isSyrup
                  ? 'Quantity: $total bottle${total > 1 ? "s" : ""} (1/day × $days $dayWord) • Dose: $dosage ($mealTiming)'
                  : 'Total Dispense: $total unit(s) ($dailyCount/day × $days $dayWord)',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: c.brand),
            ),
          ),
        ],
      ),
    );
  }
}

/// One medicine in the doctor's medicine search ("Select Prescription Medicine").
/// The same row in the prescription panel and in edit prescription: coloured form
/// icon, name on its own line, form and strength below, the formula, what is
/// available, and either "+ Select" or "Added" with Edit and remove.
class DoctorMedicineSearchRow extends StatelessWidget {
  const DoctorMedicineSearchRow({
    super.key,
    required this.name,
    required this.type,
    required this.available,
    required this.onTap,
    this.dose = '',
    this.formula = '',
    this.reserved = 0,
    this.addedText,
    this.onEdit,
    this.onRemove,
  });

  final String name;
  final String type;
  final String dose;
  final String formula;

  /// What can still be prescribed.
  final int available;

  /// Held for other patients' prescriptions not given out yet.
  final int reserved;

  /// Not null = this medicine is already on the prescription.
  final String? addedText;
  final VoidCallback onTap;
  final VoidCallback? onEdit;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final isOutOfStock = available <= 0;
    final isLowStock = available > 0 && available <= 10;
    final isAdded = addedText != null;
    final tone = isOutOfStock ? c.danger : (isLowStock ? c.warning : c.success);
    final toneBg = isOutOfStock ? c.dangerBg : (isLowStock ? c.warningBg : c.successBg);

    return InkWell(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 9),
        color: isAdded
            ? c.brandSoft.withValues(alpha: 0.45)
            : (isOutOfStock ? c.surfaceSunken : c.surface),
        child: Row(
          children: [
            MedicineIconBadge(name: name, type: type, size: 26, iconSize: 14, borderRadius: 7),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Tooltip(
                    message: [name, if (dose.isNotEmpty) dose, type].join(' · '),
                    waitDuration: const Duration(milliseconds: 500),
                    child: Text(
                      name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        height: 1.25,
                        fontWeight: FontWeight.w700,
                        color: isOutOfStock ? c.textSecondary : c.textPrimary,
                      ),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                        decoration: BoxDecoration(
                          color: c.surfaceSunken,
                          border: Border.all(color: c.border, width: 0.8),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          type,
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w700,
                            color: MedicineIconBadge.typeColor(type,
                                name: name, dark: Theme.of(context).brightness == Brightness.dark),
                          ),
                        ),
                      ),
                      if (dose.isNotEmpty)
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 260),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                            decoration: BoxDecoration(
                              color: c.brandSoft,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              dose,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: c.brandStrong,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                  if (formula.isNotEmpty && formula.toLowerCase() != name.toLowerCase()) ...[
                    const SizedBox(height: 4),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 1),
                          child: Icon(Icons.biotech_rounded, size: 13, color: c.brand),
                        ),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Text(
                            formula,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11.5,
                              color: c.textSecondary,
                              fontStyle: FontStyle.italic,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 10),
            Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: toneBg,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: tone, width: 0.8),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (isOutOfStock) ...[
                        Icon(Icons.cancel_outlined, size: 12, color: tone),
                        const SizedBox(width: 4),
                      ] else if (isLowStock) ...[
                        Icon(Icons.warning_amber_rounded, size: 13, color: tone),
                        const SizedBox(width: 3),
                      ],
                      Text(
                        'Avail: ${isOutOfStock ? 0 : available}',
                        style: TextStyle(color: tone, fontWeight: FontWeight.bold, fontSize: 11),
                      ),
                    ],
                  ),
                ),
                if (reserved > 0)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      '$reserved reserved',
                      style: TextStyle(fontSize: 9.5, color: c.warning, fontStyle: FontStyle.italic),
                    ),
                  ),
              ],
            ),
            const SizedBox(width: 10),
            if (isAdded)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                    decoration: BoxDecoration(
                      color: c.brand.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: c.brand, width: 1),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.check_circle, color: c.brand, size: 14),
                        const SizedBox(width: 4),
                        Text(
                          addedText!,
                          style: TextStyle(color: c.brand, fontWeight: FontWeight.bold, fontSize: 11),
                        ),
                      ],
                    ),
                  ),
                  if (onEdit != null) ...[
                    const SizedBox(width: 5),
                    InkWell(
                      onTap: onEdit,
                      borderRadius: BorderRadius.circular(6),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 5),
                        decoration: BoxDecoration(
                          color: c.surfaceSunken,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.edit, size: 12, color: c.textPrimary),
                            const SizedBox(width: 3),
                            Text(
                              'Edit',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: c.textPrimary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                  if (onRemove != null) ...[
                    const SizedBox(width: 4),
                    Tooltip(
                      message: 'Remove from the prescription',
                      child: InkWell(
                        onTap: onRemove,
                        borderRadius: BorderRadius.circular(6),
                        child: Container(
                          padding: const EdgeInsets.all(5),
                          decoration: BoxDecoration(
                            color: c.danger.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Icon(Icons.close, size: 13, color: c.danger),
                        ),
                      ),
                    ),
                  ],
                ],
              )
            else
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: isOutOfStock ? c.surfaceSunken : (isLowStock ? c.warning : c.brand),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (isOutOfStock) ...[
                      Icon(Icons.block, color: c.textMuted, size: 14),
                      const SizedBox(width: 4),
                    ],
                    Text(
                      isOutOfStock ? 'Out of Stock' : '+ Select',
                      style: TextStyle(
                        color: isOutOfStock ? c.textMuted : c.onBrand,
                        fontWeight: FontWeight.bold,
                        fontSize: 11.5,
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// The notice under the search filters when a medicine could not be picked
/// (out of stock: red; anything else: amber).
class MedicineSearchNotice extends StatelessWidget {
  const MedicineSearchNotice({super.key, required this.text, required this.onClose});

  final String text;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final out = text.contains('Out of Stock');
    final tone = out ? c.danger : c.warning;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: out ? c.dangerBg : c.warningBg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: out ? c.danger : c.warning.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          Icon(out ? Icons.cancel_outlined : Icons.warning_amber_rounded, color: tone, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: tone),
            ),
          ),
          InkWell(onTap: onClose, child: Icon(Icons.close, size: 16, color: c.textMuted)),
        ],
      ),
    );
  }
}

/// Shown when the search finds nothing: the reason and "Add as Custom Medicine".
class MedicineSearchEmpty extends StatelessWidget {
  const MedicineSearchEmpty({super.key, required this.query, required this.onAddCustom});

  final String query;
  final VoidCallback onAddCustom;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(36),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.search_off_rounded, size: 54, color: c.textMuted),
            const SizedBox(height: 14),
            Text(
              query.isNotEmpty
                  ? 'No medicines found matching "$query"'
                  : 'No medicines in this category',
              style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600, color: c.textSecondary),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 16),
            ElevatedButton.icon(
              onPressed: onAddCustom,
              icon: const Icon(Icons.add, size: 18),
              label: const Text('Add as Custom Medicine'),
              style: ElevatedButton.styleFrom(
                backgroundColor: c.brand,
                foregroundColor: c.onBrand,
                padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 11),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}