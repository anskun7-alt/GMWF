// lib/pages/dispensary/dispensar/medicine_ledger.dart

import 'package:gmwf/widgets/gmwf_loading.dart';
import 'package:gmwf/utils/quiet_log.dart';
import 'package:flutter/material.dart';
import 'package:gmwf/widgets/gmwf_select.dart';
import 'package:gmwf/widgets/gmwf_pickers.dart';
import 'package:gmwf/design/design_system.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:intl/intl.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:gmwf/services/local_storage_service.dart';
import 'package:gmwf/services/camp_session_service.dart';
import 'package:gmwf/services/master_proforma_service.dart';
import 'package:gmwf/services/stock/stock_month_book.dart';
import 'package:gmwf/services/stock/stock_day_book.dart';
import 'package:gmwf/services/stock/stock_pool.dart';
import 'package:gmwf/services/stock/stock_reader.dart';
import 'package:gmwf/widgets/global_module_wrapper.dart';
import 'package:gmwf/pages/dispensary/widgets/ledger_day_view.dart';
import 'package:gmwf/pages/dispensary/widgets/ledger_stock_sheet_view.dart';
import 'package:gmwf/pages/dispensary/widgets/ledger_medicine_history_view.dart';
import 'package:gmwf/pages/dispensary/widgets/ledger_download_button.dart';
import 'package:gmwf/services/stock/ledger_export.dart';
import '../../../realtime/realtime_manager.dart';
import 'dart:async';

class MedicineLedgerPage extends StatefulWidget {
  final String branchId;
  final Map<String, dynamic>? initialMedicine;
  final bool isEmbedded;

  const MedicineLedgerPage({
    super.key,
    required this.branchId,
    this.initialMedicine,
    this.isEmbedded = false,
  });

  @override
  State<MedicineLedgerPage> createState() => _MedicineLedgerPageState();
}

class _MedicineLedgerPageState extends State<MedicineLedgerPage> {
  bool get _isDark {
    try {
      if (Hive.isBoxOpen('app_settings')) {
        final dark = Hive.box('app_settings').get('is_dark_mode');
        if (dark != null) return dark == true;
      }
    } catch (e, st) { logQuiet(e, st, 'medicine_ledger#1'); }
    return Theme.of(context).brightness == Brightness.dark;
  }

  bool get _hasMultiCamps => CampSessionService.getCampsForBranch(widget.branchId).isNotEmpty;

  // ── State ──────────────────────────────────────────────────────────────────
  Map<String, dynamic>? _selectedMed;
  bool _isLoading = false;
  Map<String, dynamic>? _reportData;
  List<Map<String, dynamic>> _allMedicines = [];
  bool _isSearchingMeds = false;
  DateTime _selectedMonth = DateTime.now();
  String _selectedCampFilter = 'all';

  /// 'month' (default): collapsible months from the stock month book.
  /// 'medicine': the original per-month report with the medicine breakdown and history.
  static const String _viewModeKey = 'ledger_view_mode';
  String _viewMode = 'month';

  static const Set<String> _addActions = {
    'add_stock', 'restock', 'add_from_proforma', 'add_proforma_stock', 'proforma_add', 'proforma_import',
    'medicine_registered_directly', 'medicine_registered',
  };

  /// Only real additions count as "added". Other log kinds (dispensed, expiry, requests,
  /// stock checks, wipes…) have no added quantity; they used to show as "Restock +0.0".
  static bool _countsAsAdded(String action, dynamic quantityAdded) =>
      _addActions.contains(action) || (quantityAdded != null && action != 'dispensed');

  void _setViewMode(String mode) {
    if (mode == _viewMode) return;
    setState(() => _viewMode = mode);
    // The medicine-wise report is only worked out while it is shown.
    if (mode == 'medicine' && _reportData == null && !_isLoading) _loadReport();
    try {
      if (Hive.isBoxOpen('app_settings')) Hive.box('app_settings').put(_viewModeKey, mode);
    } catch (e, st) { logQuiet(e, st, 'medicine_ledger#2'); }
  }

  @override
  void initState() {
    super.initState();
    try {
      if (Hive.isBoxOpen('app_settings')) {
        final saved = Hive.box('app_settings').get(_viewModeKey, defaultValue: 'month');
        if (saved == 'medicine' || saved == 'day' || saved == 'sheet' || saved == 'history') _viewMode = saved as String;
      }
    } catch (e, st) { logQuiet(e, st, 'medicine_ledger#3'); }
    Future.wait([StockMonthBook.backfillOnce(), StockDayBook.backfillOnce()]).then((_) {
      if (mounted) setState(() {});
    });
    _selectedMed = widget.initialMedicine;
    if (_hasMultiCamps) {
      final active = CampSessionService.getActiveCamp(widget.branchId);
      if (active != null && active.isNotEmpty && active != 'all') {
        _selectedCampFilter = active;
      }
    }
    _initData();
  }

  Future<void> _initData() async {
    await _loadMedicines();
    if (_viewMode == 'medicine') _loadReport();
  }

  /// Month changed from the navigator: only the medicine-wise report needs reloading
  /// (month-wise and day-wise read this PC's stock book directly).
  void _reloadReportIfShown() {
    if (_viewMode == 'medicine') _loadReport();
  }

  // ── Data Fetching ──────────────────────────────────────────────────────────
  Future<void> _loadMedicines() async {
    setState(() => _isSearchingMeds = true);
    try {
      // Stock book: the batches of the selected camp's pool, or of every pool of the branch.
      final pools = _selectedCampFilter != 'all'
          ? [
              if (StockPool.of(widget.branchId, _selectedCampFilter,
                      fallbackCamp: CampSessionService.getActiveCamp(widget.branchId)) case final p?)
                p
            ]
          : StockPool.allFor(widget.branchId);
      final items = <Map<String, dynamic>>[
        for (final pool in pools) ...StockReader.batches(pool),
      ];
      setState(() {
        _allMedicines = items.map((m) {
          final copy = Map<String, dynamic>.from(m);
          final isCustom = copy['isCustomized'] == true || copy['userEdited'] == true;
          if (!isCustom) {
            final clean = MasterProformaService.cleanBrandToFormula(copy['name'] ?? copy['formula'] ?? '');
            if (clean.isNotEmpty) {
              copy['name'] = clean;
              copy['formula'] = clean;
            }
          }
          copy['id'] = (copy['medicineId'] ?? copy['id']).toString();
          return copy;
        }).toList()
          ..sort((a, b) => (a['name'] ?? '').toString().toLowerCase().compareTo((b['name'] ?? '').toString().toLowerCase()));
        _isSearchingMeds = false;
      });
    } catch (e) {
      debugPrint('Error loading medicines: $e');
      setState(() => _isSearchingMeds = false);
    }
  }

  String _cacheKey() {
    final monthStr = DateFormat('yyyy-MM').format(_selectedMonth);
    final campStr = _selectedCampFilter.toLowerCase();
    if (_selectedMed == null) {
      return 'v2_${widget.branchId}_${campStr}_all_meds_$monthStr';
    }
    final medId = _selectedMed!['id'] ?? _selectedMed!['docId'] ?? _selectedMed!['medicineId'] ?? _selectedMed!['name'];
    return 'v2_${widget.branchId}_${campStr}_${medId}_$monthStr';
  }

  Future<void> _loadReport({bool forceRecalculate = false}) async {
    setState(() => _isLoading = true);

    final key = _cacheKey();
    final nowDt = DateTime.now();
    final isCurrentMonth = _selectedMonth.year == nowDt.year && _selectedMonth.month == nowDt.month;
    if (!forceRecalculate) {
      final cached = Hive.box(LocalStorageService.reportsCacheBox).get(key);
      if (cached is Map) {
        final genAt = DateTime.tryParse(cached['generatedAt']?.toString() ?? '');
        final isFresh = !isCurrentMonth || (genAt != null && nowDt.difference(genAt).inMinutes < 2);
        if (isFresh) {
          setState(() {
            _reportData = Map<String, dynamic>.from(cached);
            _isLoading = false;
          });
          return;
        }
      }
    }

    try {
      final medId = _selectedMed != null ? (_selectedMed!['id'] ?? _selectedMed!['docId'] ?? '') : '';
      final selectedYear = _selectedMonth.year;
      final selectedMonthVal = _selectedMonth.month;
      final targetCamp = _selectedCampFilter.toLowerCase().trim();

      // 1. Query Logs (Additions, Registrations, Edits) from inventory_log
      final List<Future<QuerySnapshot>> logQueries = [];
      final startOfMonth = DateTime(selectedYear, selectedMonthVal, 1);
      final endOfMonth = DateTime(selectedYear, selectedMonthVal + 1, 0, 23, 59, 59, 999);

      if (!RealtimeManager().isConnected) {
        if (_selectedMed != null) {
          if (medId.isNotEmpty) {
            logQueries.add(FirebaseFirestore.instance
                .collection('branches')
                .doc(widget.branchId)
                .collection('inventory_log')
                .where('medicineId', isEqualTo: medId)
                .where('timestamp', isGreaterThanOrEqualTo: Timestamp.fromDate(startOfMonth))
                .where('timestamp', isLessThanOrEqualTo: Timestamp.fromDate(endOfMonth))
                .get());
            logQueries.add(FirebaseFirestore.instance
                .collection('branches')
                .doc(widget.branchId)
                .collection('inventory_log')
                .where('docId', isEqualTo: medId)
                .where('timestamp', isGreaterThanOrEqualTo: Timestamp.fromDate(startOfMonth))
                .where('timestamp', isLessThanOrEqualTo: Timestamp.fromDate(endOfMonth))
                .get());
            logQueries.add(FirebaseFirestore.instance
                .collection('branches')
                .doc(widget.branchId)
                .collection('inventory_log')
                .where('newId', isEqualTo: medId)
                .where('timestamp', isGreaterThanOrEqualTo: Timestamp.fromDate(startOfMonth))
                .where('timestamp', isLessThanOrEqualTo: Timestamp.fromDate(endOfMonth))
                .get());
            logQueries.add(FirebaseFirestore.instance
                .collection('branches')
                .doc(widget.branchId)
                .collection('inventory_log')
                .where('oldId', isEqualTo: medId)
                .where('timestamp', isGreaterThanOrEqualTo: Timestamp.fromDate(startOfMonth))
                .where('timestamp', isLessThanOrEqualTo: Timestamp.fromDate(endOfMonth))
                .get());
          } else {
            logQueries.add(FirebaseFirestore.instance
                .collection('branches')
                .doc(widget.branchId)
                .collection('inventory_log')
                .where('medicineName', isEqualTo: _selectedMed!['name'])
                .where('timestamp', isGreaterThanOrEqualTo: Timestamp.fromDate(startOfMonth))
                .where('timestamp', isLessThanOrEqualTo: Timestamp.fromDate(endOfMonth))
                .get());
          }
        } else {
          logQueries.add(FirebaseFirestore.instance
              .collection('branches')
              .doc(widget.branchId)
              .collection('inventory_log')
              .where('timestamp', isGreaterThanOrEqualTo: Timestamp.fromDate(startOfMonth))
              .where('timestamp', isLessThanOrEqualTo: Timestamp.fromDate(endOfMonth))
              .get());
        }
      }

      final snapshots = await Future.wait(logQueries);
      final Map<String, DocumentSnapshot> uniqueDocs = {};
      for (final snap in snapshots) {
        for (final doc in snap.docs) {
          uniqueDocs[doc.id] = doc;
        }
      }

      double totalAdded = 0;
      double totalAdjusted = 0;
      List<Map<String, dynamic>> logs = [];

      for (final doc in uniqueDocs.values) {
        final d = doc.data() as Map<String, dynamic>;

        // Camp matching filter
        if (targetCamp != 'all' && targetCamp.isNotEmpty) {
          final itemCamp = (d['dispensaryId'] ?? d['campId'])?.toString().toLowerCase().trim();
          if (itemCamp != null && itemCamp.isNotEmpty && itemCamp != 'all' && itemCamp != targetCamp) {
            continue;
          }
        }

        final q = d['quantityAdded'];
        final qty = (q is num ? q.toDouble() : double.tryParse(q?.toString() ?? '') ?? 0.0);
        final ts = (d['timestamp'] as Timestamp?)?.toDate() ?? DateTime.now();
        final action = d['action'] ?? '';
        final medName = d['medicineName'] ?? d['name'] ?? 'Unknown Medicine';

        if (ts.year == selectedYear && ts.month == selectedMonthVal) {
          final campTag = (d['dispensaryTag'] ?? d['dispensaryId'] ?? d['campId'] ?? '').toString();
          if (action == 'edit_stock' || action == 'medicine_edited') {
            totalAdjusted += qty;
            logs.add({
              'type': qty >= 0 ? 'added' : 'removed',
              'qty': qty.abs(),
              'date': ts.toIso8601String(),
              'user': d['performedByName'] ?? d['performedBy'] ?? 'Admin',
              'msg': '${action == 'medicine_edited' ? 'Medicine Edited' : 'Manual Adjustment'} ($medName)',
              'medicineName': medName,
              'campTag': campTag,
            });
          } else if (_countsAsAdded(action.toString(), q)) {
            totalAdded += qty;
            // Legacy 'proforma' action names mapped at display time so old logs remain readable.
            final isProforma = action == 'add_proforma_stock' || action == 'add_from_proforma' || action == 'proforma_add' || action == 'proforma_import';
            final isReg = action == 'medicine_registered_directly' || action == 'medicine_registered';
            final actionLabel = isProforma ? 'Add Medicine' : (isReg ? 'Initial Registration' : 'Restock');
            final performer = d['performedByName'] ?? d['performedBy'] ?? 'Unknown';
            final performerRole = d['performedByRole'] != null ? ' (${d['performedByRole']})' : '';

            logs.add({
              'type': 'added',
              'qty': qty,
              'date': ts.toIso8601String(),
              'user': '$performer$performerRole',
              'msg': '$actionLabel ($medName)',
              'medicineName': medName,
              'details': (d['details'] ?? '').toString().replaceAll('Universal Proforma Catalog', 'Add Medicine'),
              'isProforma': isProforma,
              'campTag': campTag,
            });
          }
        }
      }

      // Merge offline local inventory logs from Hive
      try {
        final localAuditLogs = LocalStorageService.getLocalInventoryLogs(
          branchId: widget.branchId,
          medicineId: _selectedMed != null ? medId : null,
        );
        for (final d in localAuditLogs) {
          // Camp filter check
          if (targetCamp != 'all' && targetCamp.isNotEmpty) {
            final itemCamp = (d['dispensaryId'] ?? d['campId'])?.toString().toLowerCase().trim();
            if (itemCamp != null && itemCamp.isNotEmpty && itemCamp != 'all' && itemCamp != targetCamp) {
              continue;
            }
          }

          final q = d['quantityAdded'];
          final qty = (q is num ? q.toDouble() : double.tryParse(q?.toString() ?? '') ?? 0.0);
          final rawTs = d['createdAt'] ?? d['timestamp'];
          final ts = rawTs is DateTime ? rawTs : (DateTime.tryParse(rawTs?.toString() ?? '') ?? DateTime.now());
          final action = d['action'] ?? '';
          final medName = d['medicineName'] ?? d['name'] ?? 'Unknown Medicine';

          if (ts.year == selectedYear && ts.month == selectedMonthVal) {
            // Legacy 'proforma' action names mapped at display time so old logs remain readable.
            final isProforma = action == 'add_proforma_stock' || action == 'add_from_proforma' || action == 'proforma_add' || action == 'proforma_import';
            final isReg = action == 'medicine_registered_directly' || action == 'medicine_registered';
            final isEdit = action == 'edit_stock' || action == 'medicine_edited';
            final actionLabel = isProforma ? 'Add Medicine' : (isReg ? 'Initial Registration' : 'Restock');
            final performer = d['performedByName'] ?? d['performedBy'] ?? 'Unknown';
            final performerRole = d['performedByRole'] != null ? ' (${d['performedByRole']})' : '';
            final campTag = (d['dispensaryTag'] ?? d['dispensaryId'] ?? d['campId'] ?? '').toString();

            final alreadyPresent = logs.any((l) =>
                l['medicineName'] == medName &&
                (l['qty'] as num?)?.toDouble() == qty.abs() &&
                (DateTime.parse(l['date']).difference(ts).inMinutes.abs() < 5));

            if (!alreadyPresent) {
              if (isEdit) {
                if (q != null) {
                  totalAdjusted += qty;
                  logs.add({
                    'type': qty >= 0 ? 'added' : 'removed',
                    'qty': qty.abs(),
                    'date': ts.toIso8601String(),
                    'user': '$performer$performerRole',
                    'msg': '${action == 'medicine_edited' ? 'Medicine Edited' : 'Manual Adjustment'} ($medName)',
                    'medicineName': medName,
                    'campTag': campTag,
                  });
                }
              } else if (_countsAsAdded(action.toString(), q)) {
                final addQty = q != null
                    ? qty
                    : ((d['quantity'] is num)
                        ? (d['quantity'] as num).toDouble()
                        : (double.tryParse(d['quantity']?.toString() ?? '') ?? 0.0));
                totalAdded += addQty;
                logs.add({
                  'type': 'added',
                  'qty': addQty,
                  'date': ts.toIso8601String(),
                  'user': '$performer$performerRole',
                  'msg': '$actionLabel ($medName)',
                  'medicineName': medName,
                  'details': (d['details'] ?? '').toString().replaceAll('Universal Proforma Catalog', 'Add Medicine'),
                  'isProforma': isProforma,
                  'campTag': campTag,
                });
              }
            }
          }
        }
      } catch (e, st) { logQuiet(e, st, 'medicine_ledger#4'); }

      // Dispenses recorded by the stock book (one log per token, with the units really taken).
      // Tokens found here are not counted again from the dispensary records below.
      final loggedSerials = <String>{};
      double loggedRemoved = 0;
      try {
        final selName = _selectedMed == null
            ? ''
            : MasterProformaService.cleanBrandToFormula((_selectedMed!['name'] ?? '').toString()).toLowerCase();
        for (final d in LocalStorageService.getLocalInventoryLogs(branchId: widget.branchId)) {
          if (d['action'] != 'dispensed') continue;
          final ts = DateTime.tryParse((d['createdAt'] ?? d['timestamp'] ?? '').toString())?.toLocal();
          if (ts == null || ts.year != selectedYear || ts.month != selectedMonthVal) continue;
          final pool = (d['pool'] ?? '').toString().toLowerCase();
          if (targetCamp != 'all' && targetCamp.isNotEmpty && pool.contains('/') && !pool.endsWith('/$targetCamp')) {
            continue;
          }
          final serial = (d['serial'] ?? '').toString().trim();
          if (serial.isNotEmpty) loggedSerials.add(serial.toLowerCase());
          final items = d['items'];
          if (items is! List) continue;
          for (final it in items) {
            if (it is! Map) continue;
            final name = (it['name'] ?? '').toString();
            if (selName.isNotEmpty &&
                MasterProformaService.cleanBrandToFormula(name).toLowerCase() != selName) {
              continue;
            }
            final iq = it['quantity'];
            final qty = iq is num ? iq.toDouble() : double.tryParse(iq?.toString() ?? '') ?? 0.0;
            if (qty <= 0) continue;
            loggedRemoved += qty;
            logs.add({
              'type': 'removed',
              'qty': qty,
              'date': ts.toIso8601String(),
              'user': d['performedByName'] ?? d['performedBy'] ?? 'Dispenser',
              'msg': 'Dispensed to Patient',
              'medicineName': name,
              'patientName': serial.isEmpty ? 'Patient' : 'Token $serial',
              'serial': serial,
              'campTag': pool.contains('/') ? pool.split('/').last : '',
            });
          }
        }
      } catch (e, st) { logQuiet(e, st, 'medicine_ledger#5'); }

      // 2. Query Removals (Dispensing) over the selected month
      final List<DateTime> daysToFetch = [];
      DateTime start = DateTime(selectedYear, selectedMonthVal, 1);
      DateTime end = DateTime(selectedYear, selectedMonthVal + 1, 1).subtract(const Duration(seconds: 1));
      final today = DateTime.now();
      if (end.isAfter(today)) end = today;

      for (DateTime curr = start; curr.isBefore(end.add(const Duration(seconds: 1))); curr = curr.add(const Duration(days: 1))) {
        daysToFetch.add(curr);
      }

      double totalRemoved = loggedRemoved;

      final normBranchPrefix = '${widget.branchId.toLowerCase().trim()}_';
      final fetchFutures = daysToFetch.map((curr) async {
        final dateKey = DateFormat('ddMMyy').format(curr);
        double dayTotalRemoved = 0;
        List<Map<String, dynamic>> dayLogs = [];

        // 1. Try local dispensary records first
        final localRecords = <Map<String, dynamic>>[];
        if (Hive.isBoxOpen(LocalStorageService.dispensaryBox)) {
          final box = Hive.box(LocalStorageService.dispensaryBox);
          final targetPrefix = '$normBranchPrefix$dateKey';
          for (final k in box.keys) {
            if (k.toString().toLowerCase().startsWith(targetPrefix)) {
              final v = box.get(k);
              if (v is Map) localRecords.add(Map<String, dynamic>.from(v));
            }
          }
        }

        // 2. Query Firestore records (serials + legacy dispensary fallback) only if no local records and offline from LAN
        final firestoreRecords = <Map<String, dynamic>>[];
        if (localRecords.isEmpty && !RealtimeManager().isConnected) {
          try {
            final branchDoc = FirebaseFirestore.instance
                .collection('branches')
                .doc(widget.branchId);

            // Check serials collection for the date
            final serialsDateSnap = await branchDoc
                .collection('serials')
                .doc(dateKey)
                .get();
            
            if (serialsDateSnap.exists) {
              for (final qType in ['general', 'emergency', 'fasttrack', 'regular', 'zakat', 'non-zakat', 'gmwf']) {
                try {
                  final qSnap = await branchDoc
                      .collection('serials')
                      .doc(dateKey)
                      .collection(qType)
                      .where('dispenseStatus', isEqualTo: 'dispensed')
                      .get();
                  for (final doc in qSnap.docs) {
                    final data = doc.data();
                    data['serial'] ??= doc.id;
                    // Normalize prescriptions array from serial document structure
                    if (data['prescription'] is Map && data['prescriptions'] == null) {
                      final rxMap = data['prescription'] as Map;
                      data['prescriptions'] = rxMap['medicines'] ?? rxMap['prescriptions'] ?? [];
                    }
                    firestoreRecords.add(data);
                  }
                } catch (e, st) { logQuiet(e, st, 'medicine_ledger#6'); }
              }
            }

            // Legacy dispensary collection fallback if serials had no records
            if (firestoreRecords.isEmpty) {
              final dailySnap = await branchDoc
                  .collection('dispensary')
                  .doc(dateKey)
                  .collection(dateKey)
                  .get();
              for (final doc in dailySnap.docs) {
                firestoreRecords.add(doc.data());
              }
            }
          } catch (e, st) { logQuiet(e, st, 'medicine_ledger#7'); }
        }

        final combinedDaily = <String, Map<String, dynamic>>{};
        for (final r in localRecords) {
          final s = r['serial']?.toString() ?? '';
          if (s.isNotEmpty) combinedDaily[s] = r;
        }
        for (final r in firestoreRecords) {
          final s = r['serial']?.toString() ?? '';
          if (s.isNotEmpty) combinedDaily[s] = r;
        }

        for (final d in combinedDaily.values) {
          final serial = d['serial']?.toString() ?? '';
          if (loggedSerials.contains(serial.trim().toLowerCase())) continue; // counted above

          // Camp filter check
          if (targetCamp != 'all' && targetCamp.isNotEmpty) {
            final matches = CampSessionService.matchesCamp(
              selectedCamp: targetCamp,
              dispensaryId: d['dispensaryId']?.toString(),
              campId: d['campId']?.toString(),
              dispensaryTag: d['dispensaryTag']?.toString(),
              serial: serial,
            );
            if (!matches) continue;
          }

          final prescriptions = (d['prescriptions'] as List?) ?? [];
          for (final rx in prescriptions) {
            if (rx is! Map) continue;
            bool isMatch = false;
            final rxName = rx['name'] ?? '';

            if (_selectedMed != null) {
              final String rxId = (rx['inventoryId'] ?? rx['medicineId'] ?? rx['id'] ?? '').toString();
              if (medId.isNotEmpty && rxId.isNotEmpty && rxId == medId) {
                isMatch = true;
              } else {
                final nameMatch = rx['name'] == _selectedMed!['name'];
                final typeMatch = rx['type'] == _selectedMed!['type'];
                final doseMatch = rx['dose'] == _selectedMed!['dose'];
                isMatch = nameMatch && typeMatch && doseMatch;
              }
            } else {
              isMatch = true;
            }

            if (isMatch) {
              final dQty = d['daysOfMedicine'];
              final days = (dQty is num ? dQty.toDouble() : double.tryParse(dQty?.toString() ?? '') ?? 1.0);
              final perDayRaw = rx['quantity'] ?? rx['qty'] ?? 0;
              final perDay = perDayRaw is num ? perDayRaw.toDouble() : double.tryParse(perDayRaw.toString()) ?? 0.0;
              final rxTypeLower = (rx['type'] ?? '').toString().toLowerCase();
              final rxNameLower = rxName.toString().toLowerCase();
              // Same rule as the dispense (StockMath). Syrups dispensed before 2026-11-21 took
              // 1 bottle whatever the days, so those keep showing 1.
              final isSyrup = rxTypeLower.contains('syrup') || rxNameLower.contains('syp') || rxNameLower.contains('syrup');
              final at = DateTime.tryParse((d['dispensedAt'] ?? d['createdAt'] ?? '').toString());
              final oldSyrupRule = isSyrup && at != null && at.isBefore(DateTime(2026, 11, 21));
              final qty = oldSyrupRule
                  ? 1.0
                  : (perDay <= 0 ? 0.0 : StockMath.lineUnits(rx, days.round()));
              dayTotalRemoved += qty;

              final patientName = d['patientName'] ?? d['name'] ?? 'Unknown Patient';
              final patientCnic = d['patientCnic'] ?? d['cnic'] ?? '';
              final age = d['patientAge'] ?? d['age'] ?? '';
              final gender = d['patientGender'] ?? d['gender'] ?? '';

              final dispensedAtStr = d['dispensedAt']?.toString() ?? d['createdAt']?.toString();
              DateTime logDate = curr;
              if (dispensedAtStr != null) {
                final parsed = DateTime.tryParse(dispensedAtStr);
                if (parsed != null) logDate = parsed.toLocal();
              }

              dayLogs.add({
                'type': 'removed',
                'qty': qty,
                'date': logDate.toIso8601String(),
                'user': d['dispenserName'] ?? d['dispensedBy'] ?? 'Dispenser',
                'msg': 'Dispensed to Patient',
                'medicineName': rxName,
                'patientName': patientName,
                'patientCnic': patientCnic,
                'age': age,
                'gender': gender,
                'serial': serial,
                'days': days.toInt(),
                'campTag': d['dispensaryTag'] ?? d['dispensaryId'] ?? d['campId'] ?? '',
              });
            }
          }
        }
        return {'totalRemoved': dayTotalRemoved, 'logs': dayLogs};
      });

      final results = await Future.wait(fetchFutures);
      for (final res in results) {
        totalRemoved += ((res['totalRemoved'] as num?)?.toDouble() ?? 0.0);
        logs.addAll((res['logs'] as List<Map<String, dynamic>>));
      }

      logs.sort((a, b) => DateTime.parse(b['date']).compareTo(DateTime.parse(a['date'])));

      // Current live stock calculation
      double currentStock = 0;
      if (_selectedMed != null) {
        final rawQ = _selectedMed!['quantity'];
        currentStock = (rawQ is num ? rawQ.toDouble() : double.tryParse(rawQ?.toString() ?? '') ?? 0.0);
      } else {
        for (final m in _allMedicines) {
          final rawQ = m['quantity'];
          currentStock += (rawQ is num ? rawQ.toDouble() : double.tryParse(rawQ?.toString() ?? '') ?? 0.0);
        }
      }

      final report = {
        'totalAdded': totalAdded,
        'totalRemoved': totalRemoved,
        'totalAdjusted': totalAdjusted,
        'remaining': currentStock,
        'logs': logs,
        'generatedAt': DateTime.now().toIso8601String(),
      };

      await Hive.box(LocalStorageService.reportsCacheBox).put(key, report);

      if (mounted) {
        setState(() {
          _reportData = report;
          _isLoading = false;
        });
      }
    } catch (e) {
      debugPrint('Error generating report: $e');
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final isWrapped = GlobalModuleWrapper.isWrapped(context);
    final content = Container(
      color: c.background,
      child: _buildBody(),
    );

    if (widget.isEmbedded || isWrapped) return content;

    return Scaffold(
      backgroundColor: c.background,
      appBar: AppBar(
        backgroundColor: c.surface,
        foregroundColor: c.textPrimary,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        title: Text(
          _selectedMed != null
              ? '${_selectedMed!['name']} Ledger'
              : 'Dispensary Medicine Ledger',
          style: TextStyle(
            fontWeight: FontWeight.w700,
            fontSize: 17,
            color: c.textPrimary,
          ),
        ),
        actions: [
          IconButton(
            icon: Icon(Icons.refresh_rounded, color: c.brand),
            onPressed: () => _loadReport(forceRecalculate: true),
            tooltip: 'Recalculate Report',
          ),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(1),
          child: Divider(height: 1, color: c.border),
        ),
      ),
      body: content,
    );
  }

  Widget _buildBody() {
    return Column(
      children: [
        _buildFilterHeader(),
        Expanded(
          child: _viewMode == 'month'
              ? _buildMonthView()
              : _viewMode == 'day'
              ? _buildDayView()
              : _viewMode == 'history'
              ? _buildHistoryView()
              : _viewMode == 'sheet'
              ? _buildSheetView()
              : _isLoading
              ? GmwfLoading(message: 'Loading the medicine ledger…')
              : _reportData == null
                  ? _buildEmptyState('No records found for this period')
                  : _buildLedgerView(),
        ),
      ],
    );
  }

  Widget _buildFilterHeader() {
    final c = context.comfort;
    final isCompact = GBreakpoint.isCompact(context);
    final monthLabel = DateFormat('MMMM yyyy').format(_selectedMonth);
    final branchCamps = CampSessionService.getCampsForBranch(widget.branchId);
    final isAtCurrentMonth =
        _selectedMonth.year == DateTime.now().year && _selectedMonth.month == DateTime.now().month;

    final medicineSelector = InkWell(
      onTap: _showMedicinePicker,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        height: 38,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: c.surfaceSunken,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: c.borderStrong),
        ),
        child: Row(
          children: [
            Icon(Icons.medication_rounded, size: 17, color: c.brand),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                MasterProformaService.cleanBrandToFormula(
                  _selectedMed?['name']?.toString() ?? 'All Stock Items (Consolidated)',
                ),
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: c.textPrimary,
                ),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            Icon(Icons.keyboard_arrow_down_rounded, size: 18, color: c.textSecondary),
          ],
        ),
      ),
    );

    final Widget? campSelector = (_hasMultiCamps && branchCamps.isNotEmpty)
        ? _buildFilterDropdown(
            value: _selectedCampFilter,
            items: [
              {'id': 'all', 'label': '🏥 All Camps'},
              ...branchCamps.map((camp) => {
                    'id': (camp['id'] ?? '').toString().toLowerCase().trim(),
                    'label':
                        '📍 ${(camp['name'] ?? CampSessionService.getCampLabel((camp['id'] ?? '').toString(), widget.branchId)).toString()}',
                  }),
            ],
            onChanged: (v) {
              setState(() {
                _selectedCampFilter = v ?? 'all';
                _reportData = null;
              });
              _loadMedicines();
              _loadReport();
            },
          )
        : null;

    final monthNavigator = Container(
      height: 38,
      decoration: BoxDecoration(
        color: c.surfaceSunken,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: c.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            icon: Icon(Icons.chevron_left_rounded, size: 18, color: c.brand),
            padding: const EdgeInsets.symmetric(horizontal: 8),
            constraints: const BoxConstraints(minWidth: 34, minHeight: 38),
            onPressed: () {
              setState(() {
                _selectedMonth = DateTime(_selectedMonth.year, _selectedMonth.month - 1);
                _reportData = null;
              });
              _reloadReportIfShown();
            },
            tooltip: 'Previous Month',
          ),
          InkWell(
            onTap: () async {
              final DateTime? picked = await showGmwfDatePicker(
                context: context,
                initialDate: _selectedMonth,
                firstDate: DateTime(2020),
                lastDate: DateTime.now(),
                initialDatePickerMode: DatePickerMode.year,
              );
              if (picked != null) {
                setState(() {
                  _selectedMonth = DateTime(picked.year, picked.month);
                  _reportData = null;
                });
                _reloadReportIfShown();
              }
            },
            borderRadius: BorderRadius.circular(6),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.calendar_month_rounded, size: 14, color: c.brand),
                  const SizedBox(width: 6),
                  Text(
                    monthLabel,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: c.textPrimary,
                    ),
                  ),
                ],
              ),
            ),
          ),
          IconButton(
            icon: Icon(
              Icons.chevron_right_rounded,
              size: 18,
              color: isAtCurrentMonth ? c.textMuted : c.brand,
            ),
            padding: const EdgeInsets.symmetric(horizontal: 8),
            constraints: const BoxConstraints(minWidth: 34, minHeight: 38),
            onPressed: isAtCurrentMonth
                ? null
                : () {
                    setState(() {
                      _selectedMonth = DateTime(_selectedMonth.year, _selectedMonth.month + 1);
                      _reportData = null;
                    });
                    _reloadReportIfShown();
                  },
            tooltip: 'Next Month',
          ),
        ],
      ),
    );

    Widget modeBtn(String mode, String label, IconData icon) {
      final on = _viewMode == mode;
      return InkWell(
        onTap: () => _setViewMode(mode),
        borderRadius: BorderRadius.circular(8),
        child: Container(
          height: 30,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            color: on ? c.brandSoft : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
            border: on ? Border.all(color: c.brand) : null,
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, size: 14, color: on ? c.brand : c.textSecondary),
            const SizedBox(width: 6),
            Text(label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: on ? FontWeight.w700 : FontWeight.w500,
                  color: on ? c.brandStrong : c.textSecondary,
                )),
          ]),
        ),
      );
    }

    final viewToggle = Container(
      height: 38,
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: c.surfaceSunken,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: c.border),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        modeBtn('sheet', 'Stock sheet', Icons.fact_check_rounded),
        const SizedBox(width: 2),
        modeBtn('month', 'Month-wise', Icons.calendar_view_month_rounded),
        const SizedBox(width: 2),
        modeBtn('day', 'Day-wise', Icons.calendar_today_rounded),
        const SizedBox(width: 2),
        modeBtn('medicine', 'Medicine-wise', Icons.medication_rounded),
        const SizedBox(width: 2),
        modeBtn('history', 'Medicine history', Icons.timeline_rounded),
      ]),
    );
    // Month-wise lists every month; the stock sheet has its own period choice.
    final monthMode = _viewMode == 'month' || _viewMode == 'sheet' || _viewMode == 'history';
    final bookMode = _viewMode != 'medicine'; // month-wise / day-wise read the stock book

    final refreshBtn = Tooltip(
      message: bookMode ? 'Refresh' : 'Recalculate Report',
      child: InkWell(
        onTap: () {
          if (bookMode) {
            _loadMedicines();
          } else {
            _loadReport(forceRecalculate: true);
          }
        },
        borderRadius: BorderRadius.circular(10),
        child: Container(
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            color: c.surfaceSunken,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: c.border),
          ),
          child: Icon(Icons.refresh_rounded, size: 18, color: c.brand),
        ),
      ),
    );

    // Stock sheet, Day-wise and Medicine history have their own download in their header.
    final Widget? downloadBtn = _viewMode == 'month'
        ? LedgerDownloadButton(report: () async => _monthReport())
        : _viewMode == 'medicine'
            ? LedgerDownloadButton(report: () async => _medicineReport())
            : null;

    return Container(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      padding: EdgeInsets.symmetric(
        horizontal: isCompact ? 10 : 12,
        vertical: isCompact ? 8 : 10,
      ),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.border),
      ),
      child: isCompact
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(child: medicineSelector),
                    if (campSelector != null) ...[
                      const SizedBox(width: 8),
                      campSelector,
                    ],
                  ],
                ),
                const SizedBox(height: 8),
                Center(
                  child: SingleChildScrollView(scrollDirection: Axis.horizontal, child: viewToggle),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(child: monthMode ? const SizedBox.shrink() : Center(child: monthNavigator)),
                    const SizedBox(width: 8),
                    if (downloadBtn != null) ...[
                      downloadBtn,
                      const SizedBox(width: 8),
                    ],
                    refreshBtn,
                  ],
                ),
              ],
            )
          : Row(
              children: [
                Expanded(child: medicineSelector),
                if (campSelector != null) ...[
                  const SizedBox(width: 8),
                  campSelector,
                ],
                const SizedBox(width: 8),
                viewToggle,
                if (!monthMode) ...[
                  const SizedBox(width: 8),
                  monthNavigator,
                ],
                const SizedBox(width: 8),
                if (downloadBtn != null) ...[
                  downloadBtn,
                  const SizedBox(width: 8),
                ],
                refreshBtn,
              ],
            ),
    );
  }

  // ── Month-wise view (stock month book) ─────────────────────────────────────

  // Up to 3 decimals: nebulization takes part of a bottle (0.5 ml of 20 ml = 0.025), which
  // one decimal showed as 0.0.
  static String _fmtQty(double v) {
    if (v == v.roundToDouble()) return v.toStringAsFixed(0);
    return v.toStringAsFixed(3).replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
  }

  String _signed(double v) => v > 0 ? '+${_fmtQty(v)}' : _fmtQty(v);

  /// The stock pools of the chosen camp, or of every pool of the branch.
  List<StockPool> _bookPools() => _selectedCampFilter != 'all'
      ? [
          if (StockPool.of(widget.branchId, _selectedCampFilter,
                  fallbackCamp: CampSessionService.getActiveCamp(widget.branchId)) case final p?)
            p
        ]
      : StockPool.allFor(widget.branchId);

  /// Batch id → display name, so the batches of one medicine are added together.
  Map<String, String> _nameById() => <String, String>{
        for (final m in _allMedicines) (m['id'] ?? '').toString(): (m['name'] ?? '').toString(),
      };

  /// The batch ids of the medicine picked at the top; null = all medicines.
  Set<String>? _selectedMedIds() {
    if (_selectedMed == null) return null;
    final sel = (_selectedMed!['name'] ?? '').toString().toLowerCase();
    return {
      for (final m in _allMedicines)
        if ((m['name'] ?? '').toString().toLowerCase() == sel) (m['id'] ?? '').toString(),
    };
  }

  /// Day-wise: calendar of the chosen month from this PC's stock movements.
  Widget _buildDayView() {
    final nameById = _nameById();
    return LedgerDayView(
      month: _selectedMonth,
      branchId: widget.branchId,
      pools: _bookPools().map((p) => p.key).toSet(),
      onlyMedicineIds: _selectedMedIds(),
      nameOf: (m) {
        final n = nameById[m.medicineId];
        if (n != null && n.trim().isNotEmpty) return n;
        final clean = MasterProformaService.cleanBrandToFormula(m.name);
        return clean.isNotEmpty ? clean : m.name;
      },
    );
  }

  /// "Gujrat", "Karachi · Saddar": shown on downloads.
  String _placeLabel() {
    final camp = _selectedCampFilter != 'all'
        ? ' · ${CampSessionService.getCampLabel(_selectedCampFilter, widget.branchId)}'
        : '';
    final b = widget.branchId.trim();
    final branch = b.isEmpty ? '' : '${b[0].toUpperCase()}${b.substring(1)}';
    return '$branch$camp';
  }

  // ── Downloads of Month-wise and Medicine-wise (Excel / PDF, in plain words) ─

  String _medicineScope() => _selectedMed == null
      ? 'all medicines'
      : MasterProformaService.cleanBrandToFormula(_selectedMed!['name']?.toString() ?? 'this medicine');

  /// Month-wise: one summary line per month, then every medicine of every month.
  LedgerReport? _monthReport() {
    final nameById = _nameById();
    final months = StockMonthBook.months(
      pools: _bookPools().map((p) => p.key).toSet(),
      onlyMedicineIds: _selectedMedIds(),
      nameOf: (pool, id, stored) {
        final n = nameById[id];
        if (n != null && n.trim().isNotEmpty) return n;
        final clean = MasterProformaService.cleanBrandToFormula(stored);
        return clean.isNotEmpty ? clean : stored;
      },
    );
    if (months.isEmpty) return null;
    String monthText(String key) {
      final p = key.split('-');
      final y = int.tryParse(p.first) ?? 2000;
      final m = p.length > 1 ? int.tryParse(p[1]) ?? 1 : 1;
      return DateFormat('MMMM yyyy').format(DateTime(y, m));
    }

    final keys = months.keys.toList()..sort((a, b) => b.compareTo(a)); // newest first
    final summary = <List<Object?>>[];
    final detail = <List<Object?>>[];
    for (final k in keys) {
      final rows = [...months[k]!]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      var added = 0.0, given = 0.0, corrected = 0.0;
      for (final r in rows) {
        added += r.added + r.returned;
        given += r.dispensed;
        corrected += r.adjusted;
        detail.add([
          monthText(k),
          r.name,
          r.added + r.returned,
          r.dispensed,
          r.adjusted,
          r.added + r.returned + r.adjusted - r.dispensed,
          r.short > 0 ? r.short : '',
        ]);
      }
      summary.add([monthText(k), rows.length, added, given, corrected, added + corrected - given]);
    }
    return LedgerReport(
      title: 'Medicine stock, month by month',
      place: _placeLabel(),
      period: '${monthText(keys.last)} to ${monthText(keys.first)}',
      fileBase: 'GMWF_Medicine_month_by_month_${widget.branchId}',
      notes: [
        'What this shows: for ${_medicineScope()}, how much stock came in, how much was given to patients and '
            'any corrections, for each month.',
        '"Added" includes stock returned to the shelf. "Corrected" is an approved edit or a shelf count (it can '
            'be a minus). "Change in the month" = Added - Given + Corrected.',
        '"Not in stock when needed" is packaging (envelopes, bottles) that should have gone out with medicine but '
            'was not on the shelf.',
        'Figures are this PC\'s. The LAN server PC has every desk\'s changes.',
      ],
      tables: [
        LedgerTable(
          title: 'Each month',
          headers: const ['Month', 'Medicines with activity', 'Added (new stock)', 'Given to patients', 'Corrected', 'Change in the month'],
          widths: const [1.6, 1.4, 1.4, 1.4, 1.2, 1.4],
          rows: summary,
        ),
        LedgerTable(
          title: 'Each medicine, each month',
          headers: const ['Month', 'Medicine', 'Added (new stock)', 'Given to patients', 'Corrected', 'Change in the month', 'Not in stock when needed'],
          widths: const [1.3, 2.8, 1.2, 1.2, 1.0, 1.2, 1.3],
          rows: detail,
        ),
      ],
    );
  }

  /// Medicine-wise: the month's totals per medicine, then every entry of the month.
  LedgerReport? _medicineReport() {
    final report = _reportData;
    if (report == null) return null;
    double n(Object? v) => v is num ? v.toDouble() : double.tryParse(v?.toString() ?? '') ?? 0.0;
    final logs = [for (final l in (report['logs'] as List?) ?? const []) if (l is Map) l];
    final groups = <String, ({double added, double given, Set<String> patients})>{};
    final entries = <List<Object?>>[];
    final sortedLogs = [...logs]
      ..sort((a, b) => (DateTime.tryParse(a['date']?.toString() ?? '') ?? DateTime(2000))
          .compareTo(DateTime.tryParse(b['date']?.toString() ?? '') ?? DateTime(2000)));
    for (final l in sortedLogs) {
      final name = MasterProformaService.cleanBrandToFormula((l['medicineName'] ?? 'Unknown medicine').toString());
      final added = l['type'] == 'added';
      final qty = n(l['qty']);
      final who = (l['patientName'] ?? '').toString().trim();
      final g = groups[name] ?? (added: 0.0, given: 0.0, patients: <String>{});
      final pid = (l['patientCnic'] ?? l['patientName'] ?? '').toString();
      if (!added && pid.isNotEmpty) g.patients.add(pid);
      groups[name] = (added: g.added + (added ? qty : 0), given: g.given + (added ? 0 : qty), patients: g.patients);
      final date = DateTime.tryParse(l['date']?.toString() ?? '');
      final camp = (l['campTag'] ?? '').toString().trim();
      entries.add([
        date == null ? '' : DateFormat('dd-MM-yyyy').format(date.toLocal()),
        date == null ? '' : DateFormat('hh:mm a').format(date.toLocal()),
        name,
        added ? 'Stock added' : (who.isEmpty ? 'Given to a patient' : 'Given to $who'),
        added ? qty : -qty,
        camp.isEmpty ? '' : CampSessionService.getCampLabel(camp, widget.branchId),
        MasterProformaService.cleanBrandToFormula((l['msg'] ?? '').toString()),
      ]);
    }
    final names = groups.keys.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    final monthText = DateFormat('MMMM yyyy').format(_selectedMonth);
    return LedgerReport(
      title: 'Medicine report for $monthText',
      place: _placeLabel(),
      period: monthText,
      fileBase: 'GMWF_Medicine_report_${widget.branchId}_${DateFormat('yyyy_MM').format(_selectedMonth)}',
      notes: [
        'What this shows: for ${_medicineScope()} in $monthText, how much stock was added and how much was given '
            'to patients, per medicine, and then every entry of the month.',
        'Month total: added ${LedgerExport.numText(n(report['totalAdded']))}, given ${LedgerExport.numText(n(report['totalRemoved']))}'
            '${n(report['totalAdjusted']) == 0 ? '' : ', corrected ${LedgerExport.numText(n(report['totalAdjusted']))}'}.',
        'In "Every entry", a plus is stock coming in and a minus is medicine going out.',
      ],
      tables: [
        LedgerTable(
          title: 'Each medicine',
          headers: const ['Medicine', 'Added (new stock)', 'Given to patients', 'Patients'],
          widths: const [3.0, 1.3, 1.3, 1.0],
          rows: [
            for (final name in names) [name, groups[name]!.added, groups[name]!.given, groups[name]!.patients.length],
          ],
        ),
        LedgerTable(
          title: 'Every entry',
          headers: const ['Date', 'Time', 'Medicine', 'What happened', 'Quantity (+ in / - out)', 'Camp', 'Note'],
          widths: const [1.0, 0.8, 2.2, 1.8, 1.2, 1.0, 2.4],
          rows: entries,
        ),
      ],
    );
  }

  /// Medicine history: one medicine, day by day, every change with the stock left after it.
  Widget _buildHistoryView() {
    final ids = _selectedMedIds();
    String? key;
    if (ids != null) {
      for (final m in _allMedicines) {
        if (ids.contains((m['id'] ?? '').toString())) {
          key = StockReader.groupKey(m);
          break;
        }
      }
    }
    return LedgerMedicineHistoryView(
      branchId: widget.branchId,
      branchLabel: _placeLabel(),
      pools: _bookPools().map((p) => p.key).toSet(),
      batches: _allMedicines,
      initialKey: key,
    );
  }

  /// Stock sheet: Opening · Added · Given · Corrected · Closing per medicine for a period.
  Widget _buildSheetView() {
    return LedgerStockSheetView(
      branchId: widget.branchId,
      branchLabel: _placeLabel(),
      pools: _bookPools().map((p) => p.key).toSet(),
      batches: _allMedicines,
      onlyMedicineIds: _selectedMedIds(),
      codeOf: (m) => MasterProformaService.displayBarcode(m['barcode']?.toString(), m['type']?.toString()),
    );
  }

  Widget _buildMonthView() {
    final c = context.comfort;
    final pools = _bookPools();
    final nameById = _nameById();
    final onlyIds = _selectedMedIds();

    final months = StockMonthBook.months(
      pools: pools.map((p) => p.key).toSet(),
      onlyMedicineIds: onlyIds,
      nameOf: (pool, id, stored) {
        final n = nameById[id];
        if (n != null && n.trim().isNotEmpty) return n;
        final clean = MasterProformaService.cleanBrandToFormula(stored);
        return clean.isNotEmpty ? clean : stored;
      },
    );

    if (months.isEmpty) return _buildEmptyState('No stock movements recorded yet');

    final thisMonth = StockMonthBook.monthKey(DateTime.now());
    // Built month by month as the list scrolls.
    final monthList = months.entries.toList(growable: false);
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 20),
      itemCount: monthList.length + 1,
      itemBuilder: (context, i) {
        if (i < monthList.length) {
          final e = monthList[i];
          return _buildMonthSection(e.key, e.value, expanded: e.key == thisMonth);
        }
        return Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(
            'Months are kept from the stock movements this PC has received. Older months '
            '(before this update) are in the Medicine-wise view.',
            style: TextStyle(fontSize: 11, color: c.textMuted),
          ),
        );
      },
    );
  }

  Widget _buildMonthSection(String monthKey, List<StockMonthRow> rows, {required bool expanded}) {
    final c = context.comfort;
    final parts = monthKey.split('-');
    final label = parts.length == 2
        ? DateFormat('MMMM yyyy').format(DateTime(int.tryParse(parts[0]) ?? 2000, int.tryParse(parts[1]) ?? 1))
        : monthKey;
    double added = 0, dispensed = 0, adjusted = 0;
    for (final r in rows) {
      added += r.added + r.returned;
      dispensed += r.dispensed;
      adjusted += r.adjusted;
    }
    final moved = rows.where((r) => r.short <= 0 || r.added + r.dispensed + r.adjusted.abs() > 0).length;

    Widget chip(String text, Color fg, Color bg) => Container(
          margin: const EdgeInsets.only(left: 6),
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
          decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(6)),
          child: Text(text, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: fg)),
        );

    Widget cell(String text, {Color? color, bool head = false}) => SizedBox(
          width: 84,
          child: Text(
            text,
            textAlign: TextAlign.end,
            style: TextStyle(
              fontSize: head ? 11 : 12.5,
              fontWeight: head ? FontWeight.w700 : FontWeight.w600,
              color: color ?? (head ? c.textSecondary : c.textPrimary),
            ),
          ),
        );

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.border),
      ),
      // Own storage bucket (see _buildConsolidatedBreakdown).
      child: PageStorage(
        bucket: PageStorageBucket(),
        child: Theme(
          data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
          child: ExpansionTile(
            // PageStorageKey: an opened month stays open after it scrolls out of view.
            key: PageStorageKey<String>('ledger_month_$monthKey'),
            initiallyExpanded: expanded,
            leading: Icon(Icons.calendar_month_rounded, color: c.brand),
            title: Row(children: [
              Flexible(
                child: Text(label,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontWeight: FontWeight.w700, color: c.textPrimary, fontSize: 14)),
              ),
              chip('+${_fmtQty(added)}', c.success, c.successBg),
              chip('-${_fmtQty(dispensed)}', c.info, c.infoBg),
              if (adjusted != 0) chip('adj ${_signed(adjusted)}', c.warning, c.warningBg),
            ]),
            subtitle: Text('$moved medicines moved', style: TextStyle(fontSize: 11.5, color: c.textSecondary)),
            children: [
              Divider(height: 1, color: c.border),
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 8, 14, 4),
                child: Row(children: [
                  Expanded(
                    child: Text('MEDICINE',
                        style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: c.textSecondary)),
                  ),
                  cell('ADDED', head: true),
                  cell('DISPENSED', head: true),
                  cell('ADJUSTED', head: true),
                  cell('NET', head: true),
                ]),
              ),
              for (final r in rows)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                  decoration: BoxDecoration(border: Border(top: BorderSide(color: c.border))),
                  child: Row(children: [
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(r.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: c.textPrimary)),
                        if (r.short > 0)
                          Text('Not in stock when needed: ${_fmtQty(r.short)}',
                              style: TextStyle(fontSize: 11, color: c.danger, fontWeight: FontWeight.w600)),
                      ]),
                    ),
                    cell(r.added + r.returned > 0 ? '+${_fmtQty(r.added + r.returned)}' : '–',
                        color: r.added + r.returned > 0 ? c.success : c.textMuted),
                    cell(r.dispensed > 0 ? '-${_fmtQty(r.dispensed)}' : '–',
                        color: r.dispensed > 0 ? c.info : c.textMuted),
                    cell(r.adjusted != 0 ? _signed(r.adjusted) : '–',
                        color: r.adjusted != 0 ? c.warning : c.textMuted),
                    cell(_signed(r.net), color: r.net >= 0 ? c.success : c.danger),
                  ]),
                ),
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 4, 14, 0),
                  child: TextButton.icon(
                    onPressed: () {
                      final y = int.tryParse(parts.isNotEmpty ? parts[0] : '');
                      final m = int.tryParse(parts.length > 1 ? parts[1] : '');
                      if (y == null || m == null) return;
                      setState(() => _selectedMonth = DateTime(y, m));
                      _setViewMode('day');
                    },
                    icon: Icon(Icons.calendar_today_rounded, size: 15, color: c.brand),
                    label: Text('See day by day',
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: c.brand)),
                  ),
                ),
              ),
              const SizedBox(height: 6),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildLedgerView() {
    final c = context.comfort;
    final report = _reportData!;
    final logs = (report['logs'] as List?) ?? [];

    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 20),
      children: [
        _buildMetricCards(report),
        const SizedBox(height: 10),
        _buildLiveStockBanner(report),
        const SizedBox(height: 12),
        _buildConsolidatedBreakdown(report),
        const SizedBox(height: 14),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
          child: Row(
            children: [
              Icon(Icons.history_rounded, size: 18, color: c.brand),
              const SizedBox(width: 8),
              Text(
                'Audit & Dispensation History (${logs.length})',
                style: TextStyle(
                  color: c.textPrimary,
                  fontWeight: FontWeight.w700,
                  fontSize: 14.5,
                ),
              ),
            ],
          ),
        ),
        if (logs.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 40),
            child: Center(
              child: Text(
                'No transactions recorded for this period',
                style: TextStyle(color: c.textSecondary),
              ),
            ),
          )
        else
          ...logs.map((log) => _buildTransactionTile(log)),
      ],
    );
  }

  Widget _buildMetricCards(Map<String, dynamic> report) {
    final c = context.comfort;
    final ta = report['totalAdded'];
    final added = (ta is num ? ta.toDouble() : double.tryParse(ta?.toString() ?? '') ?? 0.0);
    final tr = report['totalRemoved'];
    final removed = (tr is num ? tr.toDouble() : double.tryParse(tr?.toString() ?? '') ?? 0.0);
    final tAdj = report['totalAdjusted'];
    final adjusted = (tAdj is num ? tAdj.toDouble() : double.tryParse(tAdj?.toString() ?? '') ?? 0.0);
    final net = added - removed;

    return LayoutBuilder(
      builder: (context, constraints) {
        final isNarrow = constraints.maxWidth < 640;
        final c1 = _solidSummaryCard(
          label: 'Total Added',
          value: '+${added.toStringAsFixed(0)}',
          icon: Icons.add_circle_outline_rounded,
          accentColor: c.success,
          bgTint: c.successBg,
        );
        final c2 = _solidSummaryCard(
          label: 'Dispensed',
          value: '-${removed.toStringAsFixed(0)}',
          icon: Icons.medication_outlined,
          accentColor: c.info,
          bgTint: c.infoBg,
        );
        final c3 = _solidSummaryCard(
          label: 'Adjustments',
          value: adjusted.toStringAsFixed(0),
          icon: Icons.tune_rounded,
          accentColor: c.warning,
          bgTint: c.warningBg,
        );
        final c4 = _solidSummaryCard(
          label: 'Net Flow',
          value: net >= 0 ? '+${net.toStringAsFixed(0)}' : net.toStringAsFixed(0),
          icon: Icons.account_balance_wallet_outlined,
          accentColor: c.brand,
          bgTint: c.brandSoft,
        );

        if (isNarrow) {
          return Column(
            children: [
              Row(
                children: [
                  Expanded(child: c1),
                  const SizedBox(width: 8),
                  Expanded(child: c2),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(child: c3),
                  const SizedBox(width: 8),
                  Expanded(child: c4),
                ],
              ),
            ],
          );
        }

        return Row(
          children: [
            Expanded(child: c1),
            const SizedBox(width: 8),
            Expanded(child: c2),
            const SizedBox(width: 8),
            Expanded(child: c3),
            const SizedBox(width: 8),
            Expanded(child: c4),
          ],
        );
      },
    );
  }

  Widget _buildLiveStockBanner(Map<String, dynamic> report) {
    final c = context.comfort;
    final remaining = report['remaining'];
    final remVal = (remaining is num ? remaining.toDouble() : double.tryParse(remaining?.toString() ?? '') ?? 0.0);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.border),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(9),
            decoration: BoxDecoration(
              color: c.brandSoft,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(Icons.inventory_2_rounded, size: 20, color: c.brand),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _selectedMed != null ? '${_selectedMed!['name']} Live Stock' : 'Active Stock on Hand',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: c.textPrimary,
                  ),
                ),
                Text(
                  'Branch: ${widget.branchId.toUpperCase()}${_selectedCampFilter != 'all' ? ' • Camp: ${(CampSessionService.getCampLabel(_selectedCampFilter).toUpperCase().contains('KAPAY') ? 'SADDAR' : CampSessionService.getCampLabel(_selectedCampFilter).toUpperCase())}' : ' • All Camps'}',
                  style: TextStyle(fontSize: 11.5, color: c.textSecondary),
                ),
              ],
            ),
          ),
          Text(
            remVal.toStringAsFixed(0),
            style: TextStyle(
              fontSize: 22,
              fontWeight: FontWeight.w800,
              color: c.brand,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildConsolidatedBreakdown(Map<String, dynamic> report) {
    if (_selectedMed != null) return const SizedBox.shrink();

    final c = context.comfort;
    final logs = (report['logs'] as List?) ?? [];
    final Map<String, Map<String, dynamic>> groups = {};

    for (final raw in logs) {
      // Synced/legacy log rows can be malformed (non-Map, qty as text); never let one break the view.
      if (raw is! Map) continue;
      final l = raw;
      final rawName = l['medicineName']?.toString() ?? 'Unknown Medicine';
      String name;
      try {
        name = MasterProformaService.cleanBrandToFormula(rawName);
      } catch (_) {
        name = rawName;
      }
      final type = l['type']?.toString() ?? 'removed';
      final qtyRaw = l['qty'];
      final qty = qtyRaw is num ? qtyRaw.toDouble() : (double.tryParse(qtyRaw?.toString() ?? '') ?? 0.0);
      final patientId = l['patientCnic'] ?? l['patientName'] ?? '';

      groups.putIfAbsent(name, () => {
        'added': 0.0,
        'removed': 0.0,
        'patients': <String>{},
      });

      if (type == 'added') {
        groups[name]!['added'] = (groups[name]!['added'] as double) + qty;
      } else {
        groups[name]!['removed'] = (groups[name]!['removed'] as double) + qty;
        if (patientId.toString().isNotEmpty) {
          (groups[name]!['patients'] as Set<String>).add(patientId.toString());
        }
      }
    }

    if (groups.isEmpty) return const SizedBox.shrink();

    return Container(
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.border),
      ),
      // Own storage bucket: the tile's open/closed state otherwise collides with the parent
      // ListView's saved scroll offset in PageStorage ("double is not a subtype of bool?").
      child: PageStorage(
        bucket: PageStorageBucket(),
        child: Theme(
          data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
          child: ExpansionTile(
            key: const ValueKey('ledger_breakdown_tile'),
            initiallyExpanded: false,
            leading: Icon(Icons.analytics_rounded, color: c.brand),
            title: Text(
              'Medicine Breakdown Summary',
              style: TextStyle(fontWeight: FontWeight.w700, color: c.textPrimary, fontSize: 14),
            ),
            subtitle: Text(
              '${groups.length} medicines moved this period',
              style: TextStyle(fontSize: 11.5, color: c.textSecondary),
            ),
            children: [
              Divider(height: 1, color: c.border),
              ListView.separated(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                padding: const EdgeInsets.all(12),
                itemCount: groups.length,
                separatorBuilder: (_, _) => Divider(height: 10, color: c.border),
                itemBuilder: (context, index) {
                  final name = groups.keys.elementAt(index);
                  final counts = groups[name]!;
                  final added = counts['added'] as double;
                  final removed = counts['removed'] as double;
                  final patientSet = counts['patients'] as Set<String>;
                  final net = added - removed;

                  return Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              name,
                              style: TextStyle(
                                fontWeight: FontWeight.w700,
                                color: c.textPrimary,
                                fontSize: 13,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Row(
                              children: [
                                if (added > 0)
                                  Container(
                                    margin: const EdgeInsets.only(right: 6),
                                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                    decoration: BoxDecoration(
                                      color: c.successBg,
                                      borderRadius: BorderRadius.circular(5),
                                      border: Border.all(color: c.success.withValues(alpha: 0.3)),
                                    ),
                                    child: Text(
                                      '+${added.toStringAsFixed(0)}',
                                      style: TextStyle(
                                        color: c.success,
                                        fontSize: 10.5,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                if (removed > 0)
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                    decoration: BoxDecoration(
                                      color: c.infoBg,
                                      borderRadius: BorderRadius.circular(5),
                                      border: Border.all(color: c.info.withValues(alpha: 0.3)),
                                    ),
                                    child: Text(
                                      '-${removed.toStringAsFixed(0)} (${patientSet.length} pts)',
                                      style: TextStyle(
                                        color: c.info,
                                        fontSize: 10.5,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      Text(
                        net >= 0 ? '+${net.toStringAsFixed(0)}' : net.toStringAsFixed(0),
                        style: TextStyle(
                          color: net >= 0 ? c.success : c.danger,
                          fontWeight: FontWeight.w800,
                          fontSize: 14.5,
                        ),
                      ),
                    ],
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTransactionTile(Map<dynamic, dynamic> log) {
    final c = context.comfort;
    final bool isAdded = log['type'] == 'added';
    final isProforma = log['isProforma'] == true;
    final date = DateTime.tryParse(log['date']?.toString() ?? '') ?? DateTime.now();
    final rawCampTag = (log['campTag'] ?? '').toString().trim().toUpperCase();
    final campTag = (rawCampTag.contains('KAPAY') || rawCampTag == 'KAPAYYA' || rawCampTag == 'KAPAYA')
        ? 'SADDAR'
        : (rawCampTag.isNotEmpty ? CampSessionService.getCampLabel(rawCampTag, widget.branchId).toUpperCase() : '');
    final rawMedName = (log['medicineName'] ?? '').toString();
    final medName = MasterProformaService.cleanBrandToFormula(rawMedName);
    final rawMsg = (log['msg'] ?? (isAdded ? 'Restock' : 'Dispensed')).toString();
    final msg = MasterProformaService.cleanBrandToFormula(rawMsg);

    final Color iconBg = isAdded ? c.successBg : c.infoBg;
    final Color iconFg = isAdded ? c.success : c.info;

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              // Action Icon Avatar
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: iconBg,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(
                  isAdded
                      ? (isProforma ? Icons.inventory_2_rounded : Icons.add_circle_outline_rounded)
                      : Icons.medication_outlined,
                  color: iconFg,
                  size: 16,
                ),
              ),
              const SizedBox(width: 10),
              // Medicine Title / Action
              Expanded(
                child: Text(
                  isAdded
                      ? msg
                      : '$medName • ${log['patientName'] ?? 'Unknown Patient'}',
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: c.textPrimary,
                    fontSize: 13.5,
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 8),
              // Quantity Delta
              Text(
                '${isAdded ? "+" : "-"}${log['qty']}',
                style: TextStyle(
                  color: iconFg,
                  fontWeight: FontWeight.w800,
                  fontSize: 15.5,
                ),
              ),
            ],
          ),
          if ((!isAdded && log['serial'] != null && log['serial'].toString().isNotEmpty) ||
              (!isAdded && log['patientCnic'] != null && log['patientCnic'].toString().isNotEmpty) ||
              (!isAdded && log['days'] != null) ||
              (campTag.isNotEmpty && campTag != 'ALL')) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (!isAdded && log['serial'] != null && log['serial'].toString().isNotEmpty)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: c.brandSoft,
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      '#${log['serial']}',
                      style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: c.brandStrong),
                    ),
                  ),
                if (!isAdded && log['patientCnic'] != null && log['patientCnic'].toString().isNotEmpty)
                  Text(
                    'CNIC: ${log['patientCnic']}',
                    style: TextStyle(fontSize: 11, color: c.textSecondary),
                  ),
                if (!isAdded && log['days'] != null)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: c.warningBg,
                      borderRadius: BorderRadius.circular(5),
                      border: Border.all(color: c.warning.withValues(alpha: 0.3)),
                    ),
                    child: Text(
                      '${log['days']}d supply',
                      style: TextStyle(fontSize: 10, color: c.warning, fontWeight: FontWeight.w700),
                    ),
                  ),
                if (campTag.isNotEmpty && campTag != 'ALL')
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: c.infoBg,
                      borderRadius: BorderRadius.circular(5),
                      border: Border.all(color: c.info.withValues(alpha: 0.3)),
                    ),
                    child: Text(
                      '📍 $campTag',
                      style: TextStyle(color: c.info, fontSize: 10, fontWeight: FontWeight.w700),
                    ),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 8),
          // Footer: Performed by & Date/Time
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Text(
                  'By: ${log['user'] ?? 'System'}',
                  style: TextStyle(color: c.textMuted, fontSize: 11),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Text(
                DateFormat('dd MMM, hh:mm a').format(date),
                style: TextStyle(color: c.textSecondary, fontSize: 11, fontWeight: FontWeight.w500),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _solidSummaryCard({
    required String label,
    required String value,
    required IconData icon,
    required Color accentColor,
    required Color bgTint,
  }) {
    final c = context.comfort;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      decoration: BoxDecoration(
        color: bgTint,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: accentColor.withValues(alpha: 0.3)),
      ),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: accentColor.withValues(alpha: _isDark ? 0.22 : 0.14),
              shape: BoxShape.circle,
            ),
            child: Icon(icon, color: accentColor, size: 18),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: c.textPrimary,
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                    height: 1.1,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: accentColor,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFilterDropdown({
    required String value,
    required List<Map<String, String>> items,
    required ValueChanged<String?> onChanged,
  }) {
    return GmwfSelect<String?>(
      label: 'Camp',
      showLabel: false,
      height: 38,
      value: items.any((i) => i['id'] == value) ? value : items.first['id'],
      items: [for (final i in items) GmwfSelectItem<String?>(i['id'], i['label']!)],
      onChanged: onChanged,
    );
  }

  void _showMedicinePicker() {
    final c = context.comfort;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => Container(
        height: MediaQuery.of(context).size.height * 0.7,
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          border: Border(top: BorderSide(color: c.border)),
        ),
        child: Column(
          children: [
            Container(
              margin: const EdgeInsets.all(12),
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: c.borderStrong,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Text(
              'Select Medicine for Ledger',
              style: TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 16,
                color: c.textPrimary,
              ),
            ),
            const SizedBox(height: 12),
            Divider(height: 1, color: c.border),
            Expanded(
              child: ListView.builder(
                itemCount: _allMedicines.length + 1,
                itemBuilder: (ctx, i) {
                  if (i == 0) {
                    return ListTile(
                      leading: CircleAvatar(
                        backgroundColor: c.brandSoft,
                        child: Icon(Icons.apps_rounded, size: 16, color: c.brand),
                      ),
                      title: Text(
                        'All Medicines (Consolidated)',
                        style: TextStyle(fontWeight: FontWeight.w700, color: c.textPrimary),
                      ),
                      subtitle: Text(
                        'Show ledger for all stock items combined',
                        style: TextStyle(color: c.textSecondary, fontSize: 12),
                      ),
                      onTap: () {
                        Navigator.pop(ctx);
                        setState(() {
                          _selectedMed = null;
                          _reportData = null;
                        });
                        _loadReport();
                      },
                    );
                  }
                  final med = _allMedicines[i - 1];
                  final cleanName = MasterProformaService.cleanBrandToFormula(med['name'] ?? med['formula'] ?? '');
                  return ListTile(
                    leading: CircleAvatar(
                      backgroundColor: c.brandSoft,
                      child: Icon(Icons.medication_rounded, size: 16, color: c.brand),
                    ),
                    title: Text(
                      cleanName.isNotEmpty ? cleanName : (med['name'] ?? ''),
                      style: TextStyle(fontWeight: FontWeight.w700, color: c.textPrimary),
                    ),
                    subtitle: Text(
                      '${med['type']} • ${med['dose'] ?? 'No Dose'} • Qty: ${med['quantity']}',
                      style: TextStyle(color: c.textSecondary, fontSize: 12),
                    ),
                    onTap: () {
                      Navigator.pop(ctx);
                      setState(() {
                        _selectedMed = med;
                        _reportData = null;
                      });
                      _loadReport();
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmptyState(String msg) {
    final c = context.comfort;
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const GEmptyIllustration(
            GEmptyIllustrationKind.activity,
            size: 152,
            fallbackIcon: Icons.query_stats_rounded,
          ),
          const SizedBox(height: 14),
          Text(msg, style: TextStyle(color: c.textSecondary, fontSize: 15, fontWeight: FontWeight.w600)),
        ],
      ),
    );
  }
}
