// Shared parts of the doctor's Add / Edit medicine window.
//
// The doctor reaches that window from two places: the prescription panel on the right
// (`doctor_right_panel.dart`) and "edit prescription" in the queue (`patient_queue.dart`).
// Both build it from these parts, so the stock note, the quantity field and the total
// read and look the same in both. Look and wording only: no stock rule lives here.

import 'package:flutter/material.dart';
import 'package:gmwf/design/tokens/comfort_colors.dart';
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
