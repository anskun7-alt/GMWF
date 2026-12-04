// lib/services/stock/proforma_relabel_fix.dart
//
// Brings stock batches in line with master-proforma changes (user, 2026-12-02). Only names,
// doses and codes change; quantities are never touched.
//   • Panadol tablets are 500 mg: batches booked as "Paracetamol 20 mg" (barcode 062) become
//     500 mg / 064, so they join the 500 mg stock.
//   • Antacid syrup = Similone (brand): syrups named Antacid or Similone (barcodes 403, 421)
//     become "Antacid (Similone)" / 403.
//   • The word "Standard" is not a dose: it is removed.
//
// Runs on every start (cheap: it only writes a batch that still needs it), so a stale copy
// that arrives later from the cloud or the LAN is corrected again.

import 'package:flutter/foundation.dart';

import '../master_proforma_service.dart';
import 'stock_ledger.dart';
import 'stock_pool.dart';
import 'stock_sync.dart';

class ProformaRelabelFix {
  ProformaRelabelFix._();

  static const Map<String, dynamic> panadol500 = {
    'dose': '500 mg',
    'dosage': '500 mg',
    'barcode': '064',
    'rollNo': '064',
    'code': 'MED-PARA-500',
    'itemCode': 'MED-PARA-500',
  };

  static const Map<String, dynamic> antacidSyrup = {
    'name': 'Antacid (Similone)',
    'formula': 'Antacid (Similone)',
    'barcode': '403',
    'rollNo': '403',
    'code': 'MED-ANT-SYR',
    'itemCode': 'MED-ANT-SYR',
  };

  static String _s(Object? v) => (v ?? '').toString().toLowerCase().trim();

  /// A Panadol / plain paracetamol TABLET batch booked as 20 mg (or under barcode 062).
  static bool isPanadol20(Map b) {
    final bar = _s(b['barcode'] ?? b['rollNo']);
    final code = _s(b['code'] ?? b['itemCode']);
    if (bar == '062' || bar == '62' || code == 'med-para-20') return true;
    final type = _s(b['type'] ?? b['dosageForm'] ?? b['form']);
    if (!type.contains('tab')) return false;
    final name = MasterProformaService.cleanBrandToFormula((b['name'] ?? b['formula'] ?? '').toString());
    if (name != 'Paracetamol (Panadol)') return false; // not Panadol Extra / CF / combinations
    final dose = _s(b['dose'] ?? b['dosage']).replaceAll(RegExp(r'\s+'), '');
    return dose == '20mg' || dose == '20';
  }

  /// An antacid / Similone SYRUP batch not yet named "Antacid (Similone)" / 403.
  static bool isAntacidSyrupToFix(Map b) {
    final type = _s(b['type'] ?? b['dosageForm'] ?? b['form']);
    final bar = _s(b['barcode'] ?? b['rollNo']);
    final text = '${_s(b['name'])} ${_s(b['formula'])}';
    // "syr" = syringe in this app, so only "syrup" / "syp" / "susp" mean syrup.
    final isSyrup = type.contains('syrup') || type.contains('syp') || type.contains('susp');
    final isIt = bar == '421' || (bar == '403' && isSyrup) ||
        (isSyrup && (text.contains('antacid') || text.contains('similone')));
    if (!isIt) return false;
    return (b['name'] ?? '').toString() != antacidSyrup['name'] || bar != '403';
  }

  static bool hasStandardDose(Map b) => _s(b['dose']) == 'standard' || _s(b['dosage']) == 'standard';

  /// The details to write for [b], or null when nothing needs changing.
  static Map<String, dynamic>? changesFor(Map b) {
    final out = <String, dynamic>{};
    if (isPanadol20(b)) {
      out.addAll(panadol500);
      out['doseFixedFrom'] = (b['dose'] ?? b['dosage'] ?? '20 mg').toString();
    }
    if (isAntacidSyrupToFix(b)) {
      out.addAll(antacidSyrup);
      out['nameFixedFrom'] = (b['name'] ?? '').toString();
    }
    if (!out.containsKey('dose') && hasStandardDose(b)) {
      out['dose'] = '';
      out['dosage'] = '';
    }
    return out.isEmpty ? null : out;
  }

  /// Relabels every batch on this PC that needs it. Returns how many were changed.
  static Future<int> apply() async {
    var changed = 0;
    try {
      await StockLedger.ensureOpen();
      for (final b in StockLedger.items()) {
        final changes = changesFor(b);
        if (changes == null) continue;
        final pool = StockPool.fromKey(b['pool']?.toString());
        final id = (b['medicineId'] ?? b['id'] ?? '').toString().trim();
        if (pool == null || id.isEmpty) continue;
        await StockSync.saveDetails(pool, id, changes);
        changed++;
      }
      if (changed > 0) debugPrint('[ProformaRelabelFix] relabelled $changed batch(es)');
    } catch (e) {
      debugPrint('[ProformaRelabelFix] skipped: $e');
    }
    return changed;
  }
}
