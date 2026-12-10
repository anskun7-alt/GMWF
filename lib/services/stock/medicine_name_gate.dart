// lib/services/stock/medicine_name_gate.dart
//
// The dispenser sees the medicine BARCODE, not its name (user, 2026-12-09).
//
//   • Rule per branch AND camp: desk setting `dispenserSeesMedicineNames`
//     (BranchDeskSettings, a `{all, <camp>}` map; a camp's own value wins). Default ON
//     (user, 2026-12-09: "show names by default"): names are hidden only where HQ / the
//     Chairman switch them off in Branches management › Medicines; it reaches
//     the desks like dual tokens (LAN server and cloud), so it works without a restart.
//   • Who it applies to: the dispensing desk roles (dispenser, pharmacist, hybrid desk).
//     Doctors, supervisors, managers and HQ always see names.
//   • What is shown instead: the proforma barcode with its form, "TAB-001". A medicine with
//     no proforma barcode (a doctor's custom medicine, an old batch) keeps its name: there
//     is nothing else to know it by.
//   • Display only. Records, requests, logs, stock movements and PDFs for the patient keep
//     the real name; nothing stored changes.
//   • Search: while names are hidden a typed NAME finds nothing (it would give the names
//     away one guess at a time); barcodes, typed or scanned, work as before.

import 'package:flutter/foundation.dart';

import '../branch_desk_settings.dart';
import '../local_storage_service.dart';
import '../master_proforma_service.dart';
import 'stock_ledger.dart';
import 'stock_pool.dart';

class MedicineNameGate {
  MedicineNameGate._();

  /// The roles that work the dispensing desk. A role that also includes the doctor, or
  /// any senior role, is never limited.
  static bool appliesToRole(String? role) {
    final r = (role ?? '').toLowerCase().replaceAll('_', ' ').trim();
    if (r.isEmpty) return false;
    for (final senior in const ['doc', 'supervisor', 'incharge', 'manager', 'admin', 'hq', 'chairman', 'ceo', 'director', 'server']) {
      if (r.contains(senior)) return false;
    }
    return r.contains('dispens') || r.contains('pharmac') || r.contains('hybrid') || (r.contains('+') && r.contains('dis'));
  }

  // One answer per (branch, camp, role) until a branch setting changes: screens ask per
  // row and per rebuild.
  static int _memoRevision = -1;
  static final Map<String, bool> _memo = {};

  /// Whether THIS user sees barcodes instead of medicine names in [branchId] / [camp].
  /// [camp] null = this PC's active camp of that branch.
  static bool hidesNames(String? branchId, {String? camp}) {
    final role = LocalStorageService.getActiveUserRole();
    if (!appliesToRole(role)) return false;
    final rev = BranchDeskSettings.revision.value;
    if (rev != _memoRevision) {
      _memo.clear();
      _memoRevision = rev;
    }
    final b = (branchId ?? '').toLowerCase().trim();
    final c = StockPool.normalizeCamp(camp) ?? StockPool.current(b)?.camp;
    return _memo.putIfAbsent('$b|${c ?? ''}|$role', () => !BranchDeskSettings.dispenserSeesMedicineNames(b, camp: c));
  }

  /// "TAB-001" for a proforma barcode, or '' when [barcode] is not one.
  static String barcodeLabel(Object? barcode, {Object? type}) {
    final raw = (barcode ?? '').toString().trim();
    if (MasterProformaService.normalizeProformaBarcode(raw) == null) return '';
    return MasterProformaService.displayBarcodeFor(raw, type: type?.toString());
  }

  /// What to show for a medicine: [name], or its barcode when [hide] is on and it has one.
  static String label({required bool hide, required String name, Object? barcode, Object? type}) {
    if (!hide) return name;
    final code = barcodeLabel(barcode, type: type);
    return code.isEmpty ? name : code;
  }

  /// [label] for a stock / catalogue / prescription record (reads the usual keys).
  static String labelOf(Map item, {required bool hide, String? name}) => label(
        hide: hide,
        name: name ?? (item['name'] ?? item['formula'] ?? item['medicineName'] ?? '').toString(),
        barcode: barcodeOf(item),
        type: item['type'] ?? item['medicineType'] ?? item['dosageForm'],
      );

  /// The proforma barcode a record carries, or ''.
  static String barcodeOf(Map item) {
    for (final k in const ['barcode', 'rollNo', 'medicineBarcode', 'proformaBarcode']) {
      final v = (item[k] ?? '').toString().trim();
      if (MasterProformaService.normalizeProformaBarcode(v) != null) return v;
    }
    return '';
  }

  /// Whether a record's name is really hidden for this user (it has a barcode to show).
  static bool isHidden(Map item, {required bool hide}) => hide && barcodeOf(item).isNotEmpty;

  /// Whether a search box may match [query] against medicine NAMES: always when names
  /// are shown; never while they are hidden.
  static bool mayMatchName({required bool hide}) => !hide;

  // ── Messages that carry only a NAME (restock alerts, old log lines) ───────────

  static final Map<String, Map<String, ({String barcode, String type})>> _byName = {};
  static final Map<String, DateTime> _byNameAt = {};
  static int _byNameRevision = -1;

  static String _nameKey(Object? v) => (v ?? '').toString().toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim();

  /// The proforma barcode (and form) of the medicine called [name]: first a batch of that
  /// name in the branch's stock ([camp]'s pool when given, else every pool of the branch),
  /// then the proforma catalogue. Null when none carries a barcode. Kept for a minute.
  static ({String barcode, String type})? barcodeForName(String name, {String? branchId, String? camp}) {
    final key = _nameKey(name);
    if (key.isEmpty) return null;
    final rev = BranchDeskSettings.revision.value;
    if (rev != _byNameRevision) {
      _byName.clear();
      _byNameAt.clear();
      _byNameRevision = rev;
    }
    final b = StockPool.normalizeBranch(branchId);
    final c = StockPool.normalizeCamp(camp);
    final cacheKey = '$b|${c ?? ''}';
    final at = _byNameAt[cacheKey];
    if (at == null || DateTime.now().difference(at) > const Duration(minutes: 1)) {
      final index = <String, ({String barcode, String type})>{};
      void take(Map item) {
        final code = barcodeOf(item);
        if (code.isEmpty) return;
        final entry = (barcode: code, type: (item['type'] ?? '').toString());
        for (final n in [item['name'], item['formula']]) {
          final k = _nameKey(n);
          if (k.isNotEmpty) index.putIfAbsent(k, () => entry);
        }
      }

      if (b.isNotEmpty) {
        final pools = c == null ? StockPool.allFor(b) : [?StockPool.of(b, c)];
        for (final p in pools) {
          for (final item in StockLedger.items(pool: p.key)) {
            take(item);
          }
        }
      }
      try {
        for (final item in MasterProformaService.getAllProformaItems()) {
          take(item);
        }
      } catch (_) {
        // The catalogue is not open yet: stock alone.
      }
      _byName[cacheKey] = index;
      _byNameAt[cacheKey] = DateTime.now();
    }
    return _byName[cacheKey]?[key];
  }

  /// [label] for a message that carries only the medicine's NAME: its barcode is looked up
  /// by name (see [barcodeForName]); no barcode found = the name.
  static String labelByName({required bool hide, required String name, String? branchId, String? camp, Object? type}) {
    if (!hide) return name;
    final hit = barcodeForName(name, branchId: branchId, camp: camp);
    if (hit == null) return name;
    return label(hide: true, name: name, barcode: hit.barcode, type: type ?? hit.type);
  }

  @visibleForTesting
  static void resetForTest() {
    _memo.clear();
    _memoRevision = -1;
    _byName.clear();
    _byNameAt.clear();
    _byNameRevision = -1;
  }
}
