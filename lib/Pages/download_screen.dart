// lib/pages/download_screen.dart — Enhanced with Date Range & Visualizations
// Note: excel package aliased as 'xl' to avoid Border conflict with Flutter

import 'package:gmwf/utils/quiet_log.dart';
import 'package:gmwf/services/branch_lock.dart';
import 'package:gmwf/widgets/gmwf_pickers.dart';
import 'package:gmwf/services/branch_scope.dart';
import 'dart:convert';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:excel/excel.dart' as xl;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:gmwf/widgets/gmwf_select.dart';
import 'package:gmwf_ui/gmwf_ui.dart' hide AppToast;
import 'package:gmwf/design/components/app_toast.dart';
import 'package:gmwf/widgets/erp/office_erp.dart';
import 'package:gmwf/pages/home/home_module_host.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:hive_flutter/hive_flutter.dart';
import '../services/local_storage_service.dart';
import '../services/branch_desk_settings.dart';
import '../services/dispensary_archive.dart';
import '../services/finance_local_storage.dart';
import '../services/donations_local_storage.dart';
import 'school/utils/school_local_storage.dart';
import '../widgets/file_action_helper.dart';

// ─── Date Filter Mode ────────────────────────────────────────────────────────
enum DateFilterMode { allTime, singleDay, dateRange }

class DownloadScreen extends StatefulWidget {
  /// When non-null, the screen is locked to this branch only.
  /// Pass this for branch managers and supervisors.
  final String? lockedBranchId;

  const DownloadScreen({super.key, this.lockedBranchId});

  @override
  State<DownloadScreen> createState() => _DownloadScreenState();
}

class _DownloadScreenState extends State<DownloadScreen>
    with TickerProviderStateMixin {
  String? _selectedBranch;
  bool _isDownloadingJson = false;
  bool _isDownloadingExcel = false;
  String _statusMessage = 'Ready';

  // Date filter state
  DateFilterMode _dateMode = DateFilterMode.allTime;
  DateTime? _singleDate;
  DateTime? _rangeStart;
  DateTime? _rangeEnd;

  // Live counts across all modules
  int _totalPatients = 0, _totalTokens = 0, _totalPrescriptions = 0, _totalDispensary = 0;
  int _totalDonations = 0, _totalFood = 0, _totalFoodStock = 0, _totalFoodLogs = 0, _totalCredits = 0;
  int _totalMadrassaS = 0, _totalMadrassaL = 0;
  int _totalSchoolStudents = 0, _totalSchoolTeachers = 0, _totalSchoolLogs = 0;
  int _totalSchoolBooks = 0, _totalSchoolBookLoans = 0, _totalSchoolGrades = 0, _totalSchoolAudit = 0;
  int _totalOfficeBoyTasks = 0, _totalOfficeBoyLogs = 0;
  int _totalFinanceLoans = 0, _totalExpenses = 0;
  int _totalEmployees = 0, _totalSalaryHistory = 0;

  // Animation controllers
  late AnimationController _cardController;
  late AnimationController _statsController;
  late Animation<double> _cardFade;
  late Animation<double> _statsFade;

  final List<Map<String, String>> _availableBranches = [];
  final Set<String> _selectedCategories = {
    'dispensary',
    'dasterkhwaan',
    'madrassa',
    'school',
    'donations',
    'officeboy',
    'finance',
    'hr',
  };
  bool _isLoadingBranches = true;

  final List<Map<String, dynamic>> _categoryDef = [
    {'id': 'dispensary', 'label': 'Dispensary', 'icon': Icons.medication_outlined},
    {'id': 'dasterkhwaan', 'label': 'Dasterkhwaan & Food Stock', 'icon': Icons.restaurant_rounded},
    {'id': 'madrassa', 'label': 'Madrassa Module', 'icon': Icons.menu_book_rounded},
    {'id': 'school', 'label': 'School System (TWT)', 'icon': Icons.school_rounded},
    {'id': 'donations', 'label': 'Donations & Credit', 'icon': Icons.volunteer_activism_outlined},
    {'id': 'officeboy', 'label': 'Food Tokens (Dasterkhwaan)', 'icon': Icons.confirmation_number_rounded},
    {'id': 'finance', 'label': 'Finance, Loans & Expenses', 'icon': Icons.account_balance_wallet_rounded},
    {'id': 'hr', 'label': 'HR & Staff Payroll', 'icon': Icons.badge_rounded},
  ];

  @override
  void initState() {
    super.initState();
    _cardController = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 480));
    _statsController = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 380));
    _cardFade = CurvedAnimation(
        parent: _cardController, curve: Curves.easeOutCubic);
    _statsFade = CurvedAnimation(
        parent: _statsController, curve: Curves.easeOutCubic);
    _cardController.forward();

    // Pre-select locked branch immediately.
    if (_lockedBranch != null) {
      _selectedBranch = _lockedBranch;
    }

    _loadBranches();
  }

  /// The branch this screen is locked to: the caller's lock, or (branch lock, user 2026-12-04)
  /// the user's own branch for every non-HQ role.
  String? get _lockedBranch {
    final l = widget.lockedBranchId;
    if (l != null && l.isNotEmpty) return l;
    if (BranchLock.canPickOtherBranches()) return null;
    final own = BranchScope.homeBranch();
    return (own == null || own.isEmpty) ? null : own;
  }

  Future<void> _loadBranches() async {
    // ── Branch-locked mode: only fetch the one assigned branch ────────────
    if (_lockedBranch != null) {
      final bid = _lockedBranch!;
      try {
        final doc = await FirebaseFirestore.instance
            .collection('branches')
            .doc(bid)
            .get();
        final name = (doc.data()?['name'] as String?) ?? bid;
        if (mounted) {
          setState(() {
            _availableBranches
              ..clear()
              ..add({'id': bid, 'name': name});
            _selectedBranch = bid;
            _isLoadingBranches = false;
          });
        }
      } catch (_) {
        if (mounted) {
          setState(() {
            _availableBranches
              ..clear()
              ..add({'id': bid, 'name': bid});
            _selectedBranch = bid;
            _isLoadingBranches = false;
          });
        }
      }
      return;
    }
    // ── Global roles: check local Hive branches first (instant, 0 reads) ──
    final localBranches = LocalStorageService.getLocalBranchesList();
    if (localBranches.isNotEmpty) {
      if (mounted) {
        setState(() {
          _availableBranches.clear();
          _availableBranches.add({'id': 'all', 'name': 'All Branches'});
          _availableBranches.addAll(localBranches.map((b) => {'id': b['id'].toString(), 'name': b['name'].toString()}));
          _isLoadingBranches = false;
        });
      }
      return;
    }

    // Fallback: fetch from Firestore if local cache is completely empty
    try {
      final snap = await FirebaseFirestore.instance.collection('branches').get();
      final list = <Map<String, String>>[];
      for (final d in snap.docs) {
        final data = d.data();
        final name = (data['name'] ?? d.id).toString();
        list.add({'id': d.id, 'name': name});
        // Never a {id, name} stub over a record this PC already holds under any of its
        // keys (its settings, sessions and facilities would be lost): an existing record
        // only gets the name; a new one is marked as a stub.
        await BranchDeskSettings.rememberBranchName(d.id, name);
        // The branch's desk-facing settings, dated (newest wins; nothing else is stored).
        await BranchDeskSettings.applyRemote(d.id, data);
      }
      
      if (mounted) {
        setState(() {
          _availableBranches.clear();
          _availableBranches.add({'id': 'all', 'name': 'All Branches'});
          _availableBranches.addAll(list);
          _isLoadingBranches = false;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _isLoadingBranches = false);
    }
  }

  @override
  void dispose() {
    _cardController.dispose();
    _statsController.dispose();
    super.dispose();
  }

  // ─── Sanitisers ─────────────────────────────────────────────────────────────
  dynamic _sanitizeValue(dynamic value) {
    if (value is Timestamp) return value.toDate().toIso8601String();
    if (value is Map) {
      return value.map(
          (k, v) => MapEntry(k.toString(), _sanitizeValue(v)));
    }
    if (value is List) return value.map(_sanitizeValue).toList();
    return value ?? '';
  }

  Map<String, dynamic> _sanitizeForJson(Map<String, dynamic> data) =>
      data.map((key, value) =>
          MapEntry(key.toString(), _sanitizeValue(value)));

  // ─── Date helpers ────────────────────────────────────────────────────────────
  String get _dateLabel {
    switch (_dateMode) {
      case DateFilterMode.allTime:
        return 'All Time';
      case DateFilterMode.singleDay:
        return _singleDate != null
            ? DateFormat('dd-MM-yyyy').format(_singleDate!)
            : 'Pick a date';
      case DateFilterMode.dateRange:
        if (_rangeStart != null && _rangeEnd != null) {
          return '${DateFormat('dd MMM').format(_rangeStart!)} → ${DateFormat('dd-MM-yyyy').format(_rangeEnd!)}';
        }
        return 'Pick range';
    }
  }

  bool _isDateInRange(String? dateStr) {
    if (dateStr == null || _dateMode == DateFilterMode.allTime) return true;
    try {
      // dateStr may be "yyyy-MM-dd" (from serials doc id) or ISO8601
      final date = dateStr.length == 10
          ? DateFormat('yyyy-MM-dd').parse(dateStr)
          : DateTime.parse(dateStr);
      if (_dateMode == DateFilterMode.singleDay && _singleDate != null) {
        return date.year == _singleDate!.year &&
            date.month == _singleDate!.month &&
            date.day == _singleDate!.day;
      }
      if (_dateMode == DateFilterMode.dateRange &&
          _rangeStart != null &&
          _rangeEnd != null) {
        final start =
            DateTime(_rangeStart!.year, _rangeStart!.month, _rangeStart!.day);
        final end = DateTime(
            _rangeEnd!.year, _rangeEnd!.month, _rangeEnd!.day, 23, 59, 59);
        return date.isAfter(start.subtract(const Duration(seconds: 1))) &&
            date.isBefore(end.add(const Duration(seconds: 1)));
      }
    } catch (e, st) { logQuiet(e, st, 'download_screen#1'); }
    return true;
  }

  // ─── Date pickers ────────────────────────────────────────────────────────────
  Future<void> _pickSingleDate() async {
    final picked = await showGmwfDatePicker(
      context: context,
      initialDate: _singleDate ?? DateTime.now(),
      firstDate: DateTime(2020),
      lastDate: DateTime.now(),
      builder: (ctx, child) => _datePickerTheme(ctx, child),
    );
    if (picked != null) setState(() => _singleDate = picked);
  }

  Future<void> _pickDateRange() async {
    final picked = await showGmwfDateRangePicker(
      context: context,
      initialDateRange: (_rangeStart != null && _rangeEnd != null)
          ? DateTimeRange(start: _rangeStart!, end: _rangeEnd!)
          : null,
      firstDate: DateTime(2020),
      lastDate: DateTime.now(),
      builder: (ctx, child) => _datePickerTheme(ctx, child),
    );
    if (picked != null) {
      setState(() {
        _rangeStart = picked.start;
        _rangeEnd = picked.end;
      });
    }
  }

  Widget _datePickerTheme(
      BuildContext ctx, Widget? child) {
    final c = ctx.comfort;
    return Theme(
      data: Theme.of(ctx).copyWith(
        colorScheme: Theme.of(ctx).colorScheme.copyWith(
          primary: c.brand,
          onPrimary: c.onBrand,
          surface: c.surface,
          onSurface: c.textPrimary,
        ), dialogTheme: DialogThemeData(backgroundColor: c.surface),
      ),
      child: child!,
    );
  }

  // ─── Excel sheet builder ─────────────────────────────────────────────────────
  void _addSheet(xl.Excel excel, String sheetName,
      List<Map<String, dynamic>> data) {
    if (data.isEmpty) {
      excel[sheetName];
      return;
    }
    final sheet = excel[sheetName];
    final headers = data.first.keys.toList();
    sheet.appendRow(
        headers.map((h) => xl.TextCellValue(h.toString())).toList());
    for (final row in data) {
      sheet.appendRow(
          headers.map((h) => xl.TextCellValue(row[h].toString())).toList());
    }
  }

  List<Map<String, dynamic>> _getHiveData(String boxName, String branchId) {
    if (!Hive.isBoxOpen(boxName)) return [];
    final box = Hive.box(boxName);
    final prefix = '${branchId.toLowerCase()}__';
    final results = <Map<String, dynamic>>[];
    for (final key in box.keys) {
      if (branchId == 'all' || key.toString().toLowerCase().startsWith(prefix)) {
        final val = box.get(key);
        if (val is Map) {
          final mapData = Map<String, dynamic>.from(val);
          mapData['key'] = key.toString();
          results.add(_sanitizeForJson(mapData));
        }
      }
    }
    return results;
  }

  // ignore: unused_element
  void _addUniqueRecords(List<Map<String, dynamic>> targetList, List<Map<String, dynamic>> sourceList, String idKey) {
    final existingIds = targetList.map((e) => (e[idKey] ?? e['id'] ?? e['key'] ?? '').toString()).toSet();
    for (final item in sourceList) {
      final id = (item[idKey] ?? item['id'] ?? item['key'] ?? '').toString();
      if (id.isNotEmpty && !existingIds.contains(id)) {
        targetList.add(item);
        existingIds.add(id);
      }
    }
  }

  // ─── Core data fetcher (with date filtering) ──────────────────────────────
  Future<Map<String, dynamic>> _fetchAllData() async {
    final selectedId = _selectedBranch!;
    final bool downloadAll = selectedId == 'all';
    final db = FirebaseFirestore.instance;

    List<String> branchIdsToProcess = [];
    if (downloadAll) {
      branchIdsToProcess = _availableBranches
          .where((b) => b['id'] != 'all')
          .map((b) => b['id']!)
          .toList();
      if (branchIdsToProcess.isEmpty) throw 'No branches found';
    } else {
      branchIdsToProcess = [selectedId];
    }

    final List<Map<String, dynamic>> allPatients = [];
    final List<Map<String, dynamic>> allTokens = [];
    final List<Map<String, dynamic>> allPrescriptions = [];
    final List<Map<String, dynamic>> allDispensary = [];

    final List<Map<String, dynamic>> allDonations = [];
    final List<Map<String, dynamic>> allCredits = [];

    final List<Map<String, dynamic>> allFood = [];
    final List<Map<String, dynamic>> allFoodStock = [];
    final List<Map<String, dynamic>> allFoodLogs = [];

    final List<Map<String, dynamic>> allMadrassaStudents = [];
    final List<Map<String, dynamic>> allMadrassaLogs = [];

    final List<Map<String, dynamic>> allSchoolStudents = [];
    final List<Map<String, dynamic>> allSchoolTeachers = [];
    final List<Map<String, dynamic>> allSchoolLogs = [];
    final List<Map<String, dynamic>> allSchoolBooks = [];
    final List<Map<String, dynamic>> allSchoolBookLoans = [];
    final List<Map<String, dynamic>> allSchoolGrades = [];
    final List<Map<String, dynamic>> allSchoolAudit = [];

    final List<Map<String, dynamic>> allOfficeBoyTasks = [];
    final List<Map<String, dynamic>> allOfficeBoyLogs = [];

    final List<Map<String, dynamic>> allFinanceLoans = [];
    final List<Map<String, dynamic>> allExpenses = [];

    final List<Map<String, dynamic>> allEmployees = [];
    final List<Map<String, dynamic>> allSalaryHistory = [];

    int patients = 0, tokens = 0, prescriptions = 0, dispensary = 0;
    int donations = 0, credits = 0;
    int food = 0, foodStock = 0, foodLogs = 0;
    int madrassaS = 0, madrassaL = 0;
    int schoolS = 0, schoolT = 0, schoolLogs = 0, schoolBooks = 0, schoolLoans = 0, schoolGrades = 0, schoolAudit = 0;
    int obTasks = 0, obLogs = 0;
    int financeLoans = 0, expenses = 0;
    int employees = 0, salaryHistory = 0;

    // Pre-calculate date keys
    List<String> dsLegacyKeys = []; // ddMMyy
    List<String> dsDashKeys   = []; // yyyy-MM-dd

    if (_dateMode != DateFilterMode.allTime) {
      DateTime start = _dateMode == DateFilterMode.singleDay ? _singleDate! : _rangeStart!;
      DateTime end   = _dateMode == DateFilterMode.singleDay ? _singleDate! : _rangeEnd!;
      start = DateTime(start.year, start.month, start.day);
      end   = DateTime(end.year, end.month, end.day);
      int days = end.difference(start).inDays + 1;
      if (days > 400) days = 400;

      for (int i = 0; i < days; i++) {
        final d = start.add(Duration(days: i));
        dsLegacyKeys.add(DateFormat('ddMMyy').format(d));
        dsDashKeys.add(DateFormat('yyyy-MM-dd').format(d));
      }
    }

    final hasDispensary    = _selectedCategories.contains('dispensary');
    final hasDasterkhwaan  = _selectedCategories.contains('dasterkhwaan');
    final hasMadrassa      = _selectedCategories.contains('madrassa');
    final hasSchool        = _selectedCategories.contains('school');
    final hasDonations     = _selectedCategories.contains('donations');
    final hasOfficeBoy     = _selectedCategories.contains('officeboy');
    final hasFinance       = _selectedCategories.contains('finance');
    final hasHR            = _selectedCategories.contains('hr');

    for (final bid in branchIdsToProcess) {
      final bName = _availableBranches.firstWhere((b) => b['id'] == bid, orElse: () => {'name': bid})['name'] ?? bid;
      setState(() => _statusMessage = 'Fetching $bName records…');

      // ── 1. DISPENSARY ──
      if (hasDispensary) {
        // A. Patients: Local Hive first (instant, 0 reads)
        final localPatients = LocalStorageService.getAllLocalPatients(branchId: bid);
        for (final p in localPatients) {
          final sanitized = _sanitizeForJson(p);
          if (_isDateInRange(sanitized['registrationDate'] ?? sanitized['createdAt'])) {
            allPatients.add(sanitized);
            patients++;
          }
        }
        // Remote fallback only if local box is completely empty for this branch
        if (allPatients.isEmpty) {
          try {
            final snap = await db.collection('branches').doc(bid).collection('patients').limit(1000).get();
            for (final doc in snap.docs) {
              final data = doc.data(); data['patientId'] = doc.id; data['branchId'] = bid;
              final sanitized = _sanitizeForJson(data);
              if (_isDateInRange(sanitized['registrationDate'] ?? sanitized['createdAt'])) {
                allPatients.add(sanitized); patients++;
              }
            }
          } catch (e, st) { logQuiet(e, st, 'download_screen#2'); }
        }

        // B. Tokens: Local Hive entries first (instant, 0 reads)
        final localEntries = LocalStorageService.getLocalEntries(bid);
        for (final t in localEntries) {
          final d = Map<String, dynamic>.from(t);
          d['branchId'] = bid;
          final dateStr = (d['dateKey'] ?? d['date'] ?? d['createdAt'] ?? '').toString();
          if (_isDateInRange(dateStr)) {
            allTokens.add(_sanitizeForJson(d));
            tokens++;
          }
        }
        // Remote fallback only if local box had 0 tokens
        if (allTokens.isEmpty) {
          try {
            if (_dateMode == DateFilterMode.allTime) {
              final snap = await db.collection('branches').doc(bid).collection('serials').limit(45).get();
              for (final dateDoc in snap.docs) {
                for (final type in ['zakat', 'non-zakat', 'gmwf']) {
                  final qSnap = await dateDoc.reference.collection(type).limit(300).get();
                  for (final doc in qSnap.docs) {
                    final d = doc.data();
                    d['serial'] = doc.id; d['date'] = dateDoc.id; d['queueType'] = type; d['branchId'] = bid;
                    allTokens.add(_sanitizeForJson(d)); tokens++;
                  }
                }
              }
            } else {
              await Future.wait(dsLegacyKeys.map((key) async {
                final dateDoc = db.collection('branches').doc(bid).collection('serials').doc(key);
                await Future.wait(['zakat', 'non-zakat', 'gmwf'].map((type) async {
                  try {
                    final qSnap = await dateDoc.collection(type).limit(300).get();
                    for (final doc in qSnap.docs) {
                      final d = doc.data();
                      d['serial'] = doc.id; d['date'] = key; d['queueType'] = type; d['branchId'] = bid;
                      allTokens.add(_sanitizeForJson(d)); tokens++;
                    }
                  } catch (e, st) { logQuiet(e, st, 'download_screen#3'); }
                }));
              }));
            }
          } catch (e, st) { logQuiet(e, st, 'download_screen#4'); }
        }

        // C. Prescriptions: Local Hive first
        // + prescriptions older than ~6 months, kept in the archive (dispensary_archive.dart).
        // The archive keeps keys only in memory; its records are read from disk here, a piece
        // at a time (same key rule as _getHiveData).
        await DispensaryArchive.ensureOpen();
        final archivedPrefix = '${bid.toLowerCase()}__';
        final archivedRx = await DispensaryArchive.readArchived(
          LocalStorageService.prescriptionsBox,
          [
            for (final k in DispensaryArchive.archivedKeys(LocalStorageService.prescriptionsBox, includeMainKeys: true))
              if (bid == 'all' || k.toString().toLowerCase().startsWith(archivedPrefix)) k,
          ],
          skipMainKeys: false,
          remember: false,
        );
        final localPrescriptions = [
          ..._getHiveData(LocalStorageService.prescriptionsBox, bid),
          for (final e in archivedRx.entries)
            if (e.value is Map) _sanitizeForJson(Map<String, dynamic>.from(e.value as Map)..['key'] = e.key.toString()),
        ];
        for (final p in localPrescriptions) {
          final sanitized = _sanitizeForJson(p);
          if (_isDateInRange(sanitized['date'] ?? sanitized['createdAt'])) {
            allPrescriptions.add(sanitized);
            prescriptions++;
          }
        }
        if (allPrescriptions.isEmpty) {
          try {
            final patientSnap = await db.collection('branches').doc(bid).collection('prescriptions').limit(150).get();
            for (final pDoc in patientSnap.docs) {
              final prescSnap = await pDoc.reference.collection('prescriptions').limit(100).get();
              for (final doc in prescSnap.docs) {
                final data = doc.data();
                data['prescriptionId'] = doc.id; data['patientCnic'] = pDoc.id; data['branchId'] = bid;
                final sanitized = _sanitizeForJson(data);
                if (_isDateInRange(sanitized['date'] ?? sanitized['createdAt'])) {
                  allPrescriptions.add(sanitized); prescriptions++;
                }
              }
            }
          } catch (e, st) { logQuiet(e, st, 'download_screen#5'); }
        }

        // D. Inventory: Local Hive stockBox first
        if (Hive.isBoxOpen(LocalStorageService.stockBox)) {
          final sBox = Hive.box(LocalStorageService.stockBox);
          for (final key in sBox.keys) {
            final val = sBox.get(key);
            if (val is Map) {
              final d = Map<String, dynamic>.from(val);
              final itemBranch = (d['branchId'] ?? '').toString().toLowerCase().trim();
              if (itemBranch.isEmpty || itemBranch == bid.toLowerCase().trim() || bid == 'all') {
                d['itemId'] = key.toString();
                d['branchId'] = bid;
                allDispensary.add(_sanitizeForJson(d));
                dispensary++;
              }
            }
          }
        }
        if (allDispensary.isEmpty) {
          try {
            final snap = await db.collection('branches').doc(bid).collection('inventory').limit(1000).get();
            for (final doc in snap.docs) {
              final data = doc.data(); data['itemId'] = doc.id; data['branchId'] = bid;
              allDispensary.add(_sanitizeForJson(data)); dispensary++;
            }
          } catch (e, st) { logQuiet(e, st, 'download_screen#6'); }
        }
      }

      // ── 2. DASTERKHWAAN & FOOD STOCK ──
      if (hasDasterkhwaan) {
        // Food tokens: Local Hive first
        final localFood = _getHiveData(LocalStorageService.dasterkhwaanTokensBox, bid);
        for (final d in localFood) {
          if (_isDateInRange(d['date'] ?? d['createdAt'] ?? d['timestamp'])) {
            allFood.add(d);
            food++;
          }
        }
        if (allFood.isEmpty) {
          try {
            if (_dateMode == DateFilterMode.allTime) {
              final snap = await db.collection('branches').doc(bid).collection('dasterkhwaan').limit(45).get();
              for (final dateDoc in snap.docs) {
                final qSnap = await dateDoc.reference.collection('tokens').limit(300).get();
                for (final doc in qSnap.docs) {
                  final d = doc.data();
                  d['id'] = doc.id; d['date'] = dateDoc.id; d['branchId'] = bid;
                  allFood.add(_sanitizeForJson(d)); food++;
                }
              }
            } else {
              await Future.wait(dsDashKeys.map((key) async {
                try {
                  final qSnap = await db.collection('branches').doc(bid).collection('dasterkhwaan').doc(key).collection('tokens').limit(300).get();
                  for (final doc in qSnap.docs) {
                    final d = doc.data(); d['id'] = doc.id; d['date'] = key; d['branchId'] = bid;
                    allFood.add(_sanitizeForJson(d)); food++;
                  }
                } catch (e, st) { logQuiet(e, st, 'download_screen#7'); }
              }));
            }
          } catch (e, st) { logQuiet(e, st, 'download_screen#8'); }
        }

        // Food Stock Inventory: Local Hive first
        final localFoodStock = _getHiveData('dasterkhwaan_stock', bid);
        allFoodStock.addAll(localFoodStock);
        foodStock = allFoodStock.length;
        if (allFoodStock.isEmpty) {
          try {
            final snap = await db.collection('branches').doc(bid).collection('dasterkhwaan_stock').limit(500).get();
            for (final doc in snap.docs) {
              final d = doc.data(); d['id'] = doc.id; d['branchId'] = bid;
              allFoodStock.add(_sanitizeForJson(d)); foodStock++;
            }
          } catch (e, st) { logQuiet(e, st, 'download_screen#9'); }
        }

        // Food Stock Deduction Logs: Local Hive first
        final localFoodLogs = _getHiveData('dasterkhwaan_stock_logs', bid);
        for (final d in localFoodLogs) {
          if (_isDateInRange(d['timestamp'] ?? d['date'])) {
            allFoodLogs.add(d);
            foodLogs++;
          }
        }
        if (allFoodLogs.isEmpty) {
          try {
            final snap = await db.collection('branches').doc(bid).collection('dasterkhwaan_stock_logs').limit(500).get();
            for (final doc in snap.docs) {
              final d = doc.data(); d['id'] = doc.id; d['branchId'] = bid;
              if (_isDateInRange(d['timestamp'] ?? d['date'])) {
                allFoodLogs.add(_sanitizeForJson(d)); foodLogs++;
              }
            }
          } catch (e, st) { logQuiet(e, st, 'download_screen#10'); }
        }
      }

      // ── 3. MADRASSA MODULE ──
      if (hasMadrassa) {
        // Students: Local Hive first
        final localMadrassaS = _getHiveData(LocalStorageService.madrassaStudentsBox, bid);
        allMadrassaStudents.addAll(localMadrassaS);
        madrassaS = allMadrassaStudents.length;
        if (allMadrassaStudents.isEmpty) {
          try {
            final snap = await db.collection('branches').doc(bid).collection('madrassa_students').limit(500).get();
            for (final doc in snap.docs) {
              final data = doc.data(); data['studentId'] = doc.id; data['branchId'] = bid;
              allMadrassaStudents.add(_sanitizeForJson(data)); madrassaS++;
            }
          } catch (e, st) { logQuiet(e, st, 'download_screen#11'); }
        }

        // Daily Logs: Local Hive first
        final localMadrassaLogs = _getHiveData(LocalStorageService.madrassaLogsBox, bid);
        for (final d in localMadrassaLogs) {
          if (_isDateInRange(d['date'] ?? d['dateKey'])) {
            allMadrassaLogs.add(d);
            madrassaL++;
          }
        }
        if (allMadrassaLogs.isEmpty) {
          try {
            if (_dateMode == DateFilterMode.allTime) {
              final snap = await db.collection('branches').doc(bid).collection('madrassa_daily_logs').limit(60).get();
              for (final doc in snap.docs) {
                final d = doc.data(); d['date'] = doc.id; d['branchId'] = bid;
                allMadrassaLogs.add(_sanitizeForJson(d)); madrassaL++;
              }
            } else {
              await Future.wait(dsDashKeys.map((key) async {
                try {
                  final doc = await db.collection('branches').doc(bid).collection('madrassa_daily_logs').doc(key).get();
                  if (doc.exists) {
                    final d = doc.data() as Map<String, dynamic>; d['date'] = doc.id; d['branchId'] = bid;
                    allMadrassaLogs.add(_sanitizeForJson(d)); madrassaL++;
                  }
                } catch (e, st) { logQuiet(e, st, 'download_screen#12'); }
              }));
            }
          } catch (e, st) { logQuiet(e, st, 'download_screen#13'); }
        }
      }

      // ── 4. SCHOOL SYSTEM (TWT) ──
      if (hasSchool) {
        // Students: Local first
        final localSchoolS = SchoolLocalStorage.getAllStudentsCached(bid);
        allSchoolStudents.addAll(localSchoolS.map((e) => _sanitizeForJson(Map<String, dynamic>.from(e))));
        schoolS = allSchoolStudents.length;
        if (allSchoolStudents.isEmpty) {
          try {
            final snap = await db.collection('branches').doc(bid).collection('school_students').limit(500).get();
            for (final doc in snap.docs) {
              final d = doc.data(); d['id'] = doc.id; d['branchId'] = bid;
              allSchoolStudents.add(_sanitizeForJson(d)); schoolS++;
            }
          } catch (e, st) { logQuiet(e, st, 'download_screen#14'); }
        }

        // Teachers: Local first
        final localSchoolT = SchoolLocalStorage.getAllTeachersCached(bid);
        allSchoolTeachers.addAll(localSchoolT.map((e) => _sanitizeForJson(Map<String, dynamic>.from(e))));
        schoolT = allSchoolTeachers.length;
        if (allSchoolTeachers.isEmpty) {
          try {
            final snap = await db.collection('branches').doc(bid).collection('school_teachers').limit(200).get();
            for (final doc in snap.docs) {
              final d = doc.data(); d['id'] = doc.id; d['branchId'] = bid;
              allSchoolTeachers.add(_sanitizeForJson(d)); schoolT++;
            }
          } catch (e, st) { logQuiet(e, st, 'download_screen#15'); }
        }

        // Attendance Logs: Local first
        final localSchoolLogs = _getHiveData(LocalStorageService.schoolLogsBox, bid);
        for (final d in localSchoolLogs) {
          if (_isDateInRange(d['dateKey'] ?? d['date'] ?? d['id'])) {
            allSchoolLogs.add(d);
            schoolLogs++;
          }
        }
        if (allSchoolLogs.isEmpty) {
          try {
            final snap = await db.collection('branches').doc(bid).collection('school_logs').limit(200).get();
            for (final doc in snap.docs) {
              final d = doc.data(); d['dateKey'] = doc.id; d['branchId'] = bid;
              if (_isDateInRange(doc.id)) {
                allSchoolLogs.add(_sanitizeForJson(d)); schoolLogs++;
              }
            }
          } catch (e, st) { logQuiet(e, st, 'download_screen#16'); }
        }

        // Books: Local first
        allSchoolBooks.addAll(SchoolLocalStorage.getAllBooksCached(bid).map((e) => _sanitizeForJson(Map<String, dynamic>.from(e))));
        schoolBooks = allSchoolBooks.length;
        if (allSchoolBooks.isEmpty) {
          try {
            final snap = await db.collection('branches').doc(bid).collection('school_books').limit(500).get();
            for (final doc in snap.docs) {
              final d = doc.data(); d['id'] = doc.id; d['branchId'] = bid;
              allSchoolBooks.add(_sanitizeForJson(d)); schoolBooks++;
            }
          } catch (e, st) { logQuiet(e, st, 'download_screen#17'); }
        }

        // Book Loans: Local first
        allSchoolBookLoans.addAll(SchoolLocalStorage.getAllBookLoansCached(bid).map((e) => _sanitizeForJson(Map<String, dynamic>.from(e))));
        schoolLoans = allSchoolBookLoans.length;
        if (allSchoolBookLoans.isEmpty) {
          try {
            final snap = await db.collection('branches').doc(bid).collection('school_book_loans').limit(500).get();
            for (final doc in snap.docs) {
              final d = doc.data(); d['id'] = doc.id; d['branchId'] = bid;
              allSchoolBookLoans.add(_sanitizeForJson(d)); schoolLoans++;
            }
          } catch (e, st) { logQuiet(e, st, 'download_screen#18'); }
        }

        // Grades: Local first
        allSchoolGrades.addAll(SchoolLocalStorage.getAllGradesCached(bid).map((e) => _sanitizeForJson(Map<String, dynamic>.from(e))));
        schoolGrades = allSchoolGrades.length;
        if (allSchoolGrades.isEmpty) {
          try {
            final snap = await db.collection('branches').doc(bid).collection('school_grades').limit(500).get();
            for (final doc in snap.docs) {
              final d = doc.data(); d['id'] = doc.id; d['branchId'] = bid;
              allSchoolGrades.add(_sanitizeForJson(d)); schoolGrades++;
            }
          } catch (e, st) { logQuiet(e, st, 'download_screen#19'); }
        }

        // Audit Logs: Local first
        final localSchoolAudit = SchoolLocalStorage.getAuditLogsCached(bid);
        for (final a in localSchoolAudit) {
          final d = _sanitizeForJson(Map<String, dynamic>.from(a));
          if (_isDateInRange(d['timestamp'])) {
            allSchoolAudit.add(d);
            schoolAudit++;
          }
        }
        if (allSchoolAudit.isEmpty) {
          try {
            final snap = await db.collection('branches').doc(bid).collection('school_audit_logs').limit(300).get();
            for (final doc in snap.docs) {
              final d = doc.data(); d['id'] = doc.id; d['branchId'] = bid;
              if (_isDateInRange(d['timestamp'])) {
                allSchoolAudit.add(_sanitizeForJson(d)); schoolAudit++;
              }
            }
          } catch (e, st) { logQuiet(e, st, 'download_screen#20'); }
        }
      }

      // ── 5. DONATIONS & CREDIT LEDGER ──
      if (hasDonations) {
        // Donations: Local Hive first
        final localDons = DonationsLocalStorage.getAllDonations(bid);
        for (final d in localDons) {
          final m = _sanitizeForJson(d.toMap());
          m['branchId'] = bid;
          final dateStr = (m['date'] ?? m['createdAt'] ?? '').toString();
          if (_isDateInRange(dateStr)) {
            allDonations.add(m);
            donations++;
          }
        }
        if (allDonations.isEmpty) {
          try {
            Query q = db.collection('branches').doc(bid).collection('donations');
            if (_dateMode != DateFilterMode.allTime) {
              q = q.where('date', isGreaterThanOrEqualTo: dsDashKeys.first).where('date', isLessThanOrEqualTo: dsDashKeys.last);
            }
            final snap = await q.limit(500).get();
            for (final doc in snap.docs) {
              if (doc.id == 'credit_ledger') continue;
              final d = doc.data() as Map<String, dynamic>; d['id'] = doc.id; d['branchId'] = bid;
              allDonations.add(_sanitizeForJson(d)); donations++;
            }
          } catch (e, st) { logQuiet(e, st, 'download_screen#21'); }
        }

        // Credit Ledger: Local first
        final localCredits = _getHiveData('creditLedger', bid);
        for (final c in localCredits) {
          if (_isDateInRange(c['date'] ?? c['createdAt'])) {
            allCredits.add(c);
            credits++;
          }
        }
        if (allCredits.isEmpty) {
          try {
            Query q = db.collection('branches').doc(bid).collection('creditLedger');
            if (_dateMode != DateFilterMode.allTime) {
              q = q.where('date', isGreaterThanOrEqualTo: dsDashKeys.first).where('date', isLessThanOrEqualTo: dsDashKeys.last);
            }
            final snap = await q.limit(300).get();
            for (final doc in snap.docs) {
              final d = doc.data() as Map<String, dynamic>; d['id'] = doc.id; d['branchId'] = bid;
              allCredits.add(_sanitizeForJson(d)); credits++;
            }
          } catch (e, st) { logQuiet(e, st, 'download_screen#22'); }
        }
      }

      // ── 6. OFFICE BOY MODULE ──
      if (hasOfficeBoy) {
        final localObTasks = _getHiveData('office_boy_tasks', bid);
        allOfficeBoyTasks.addAll(localObTasks);
        obTasks = allOfficeBoyTasks.length;
        if (allOfficeBoyTasks.isEmpty) {
          try {
            final snap = await db.collection('branches').doc(bid).collection('office_boy_tasks').limit(300).get();
            for (final doc in snap.docs) {
              final d = doc.data(); d['id'] = doc.id; d['branchId'] = bid;
              allOfficeBoyTasks.add(_sanitizeForJson(d)); obTasks++;
            }
          } catch (e, st) { logQuiet(e, st, 'download_screen#23'); }
        }

        final localObLogs = _getHiveData('office_boy_logs', bid);
        allOfficeBoyLogs.addAll(localObLogs);
        obLogs = allOfficeBoyLogs.length;
        if (allOfficeBoyLogs.isEmpty) {
          try {
            final snap = await db.collection('branches').doc(bid).collection('office_boy_logs').limit(300).get();
            for (final doc in snap.docs) {
              final d = doc.data(); d['id'] = doc.id; d['branchId'] = bid;
              allOfficeBoyLogs.add(_sanitizeForJson(d)); obLogs++;
            }
          } catch (e, st) { logQuiet(e, st, 'download_screen#24'); }
        }
      }

      // ── 7. FINANCE & EXPENSES ──
      if (hasFinance) {
        final localLoans = _getHiveData(LocalStorageService.financeLoansBox, bid);
        allFinanceLoans.addAll(localLoans);
        financeLoans = allFinanceLoans.length;
        if (allFinanceLoans.isEmpty) {
          try {
            final snap = await db.collection('branches').doc(bid).collection('finance_loans').limit(500).get();
            for (final doc in snap.docs) {
              final d = doc.data(); d['id'] = doc.id; d['branchId'] = bid;
              allFinanceLoans.add(_sanitizeForJson(d)); financeLoans++;
            }
          } catch (e, st) { logQuiet(e, st, 'download_screen#25'); }
        }

        final localExp = _getHiveData(LocalStorageService.expensesBox, bid);
        for (final e in localExp) {
          if (_isDateInRange(e['date'] ?? e['timestamp'])) {
            allExpenses.add(e);
            expenses++;
          }
        }
        if (allExpenses.isEmpty) {
          try {
            final snap = await db.collection('branches').doc(bid).collection('expenses').limit(500).get();
            for (final doc in snap.docs) {
              final d = doc.data(); d['id'] = doc.id; d['branchId'] = bid;
              if (_isDateInRange(d['date'] ?? d['timestamp'])) {
                allExpenses.add(_sanitizeForJson(d)); expenses++;
              }
            }
          } catch (e, st) { logQuiet(e, st, 'download_screen#26'); }
        }
      }

      // ── 8. HR & PAYROLL ──
      if (hasHR) {
        final seenEmpMap = <String, Map<String, dynamic>>{};

        // A. Load local Hive records first (instant and offline-ready)
        final localHr = FinanceLocalStorage.getEmployees(bid);
        for (final emp in localHr) {
          if (FinanceLocalStorage.isExecutiveEmployee(emp)) continue;
          final key = (emp['cnic'] ?? emp['localId'] ?? emp['id'] ?? '').toString().trim();
          if (key.isNotEmpty) {
            seenEmpMap[key] = {
              ...emp,
              'id': emp['localId'] ?? emp['id'],
              'branchId': bid,
              'department': FinanceLocalStorage.normalizeDepartment(emp['department']?.toString()),
              'camp': FinanceLocalStorage.getEmployeeCamp(emp),
            };
          }
        }

        // B. Query Firestore if online
        try {
          final snap = await db.collection('branches').doc(bid).collection('employees').limit(300).get().timeout(const Duration(seconds: 4));
          for (final doc in snap.docs) {
            final d = doc.data();
            d['id'] = doc.id;
            d['branchId'] = bid;
            if (FinanceLocalStorage.isExecutiveEmployee(d)) continue;
            final key = (d['cnic'] ?? d['id'] ?? '').toString().trim();
            if (key.isNotEmpty && !seenEmpMap.containsKey(key)) {
              seenEmpMap[key] = {
                ...d,
                'department': FinanceLocalStorage.normalizeDepartment(d['department']?.toString()),
                'camp': FinanceLocalStorage.getEmployeeCamp(d),
              };
            }
          }
        } catch (e, st) { logQuiet(e, st, 'download_screen#27'); }

        for (final emp in seenEmpMap.values) {
          allEmployees.add(_sanitizeForJson(emp));
        }
        employees = allEmployees.length;

        final localSalary = _getHiveData(LocalStorageService.salaryHistoryBox, bid);
        for (final s in localSalary) {
          if (_isDateInRange(s['month'] ?? s['date'])) {
            allSalaryHistory.add(s);
            salaryHistory++;
          }
        }
        if (allSalaryHistory.isEmpty) {
          try {
            final snap = await db.collection('branches').doc(bid).collection('salary_history').limit(500).get();
            for (final doc in snap.docs) {
              final d = doc.data(); d['id'] = doc.id; d['branchId'] = bid;
              if (_isDateInRange(d['month'] ?? d['date'])) {
                allSalaryHistory.add(_sanitizeForJson(d)); salaryHistory++;
              }
            }
          } catch (e, st) { logQuiet(e, st, 'download_screen#28'); }
        }
        salaryHistory = allSalaryHistory.length;
      }

      setState(() {
        _totalPatients = patients; _totalTokens = tokens; _totalPrescriptions = prescriptions; _totalDispensary = dispensary;
        _totalDonations = donations; _totalCredits = credits;
        _totalFood = food; _totalFoodStock = foodStock; _totalFoodLogs = foodLogs;
        _totalMadrassaS = madrassaS; _totalMadrassaL = madrassaL;
        _totalSchoolStudents = schoolS; _totalSchoolTeachers = schoolT; _totalSchoolLogs = schoolLogs;
        _totalSchoolBooks = schoolBooks; _totalSchoolBookLoans = schoolLoans; _totalSchoolGrades = schoolGrades; _totalSchoolAudit = schoolAudit;
        _totalOfficeBoyTasks = obTasks; _totalOfficeBoyLogs = obLogs;
        _totalFinanceLoans = financeLoans; _totalExpenses = expenses;
        _totalEmployees = employees; _totalSalaryHistory = salaryHistory;
      });
    }

    // Sort lists
    if (hasDispensary) {
      _sortByDate(allPatients, ['registrationDate', 'createdAt']);
      _sortByDate(allTokens, ['date', 'createdAt']);
      _sortByDate(allPrescriptions, ['date', 'createdAt']);
    }
    if (hasDonations) {
      _sortByDate(allDonations, ['date', 'timestamp']);
      _sortByDate(allCredits, ['date', 'timestamp']);
    }
    if (hasDasterkhwaan) {
      _sortByDate(allFood, ['date', 'timestamp']);
      _sortByDate(allFoodLogs, ['timestamp', 'date']);
    }
    if (hasMadrassa) {
      _sortByDate(allMadrassaLogs, ['date', 'updatedAt']);
    }
    if (hasSchool) {
      _sortByDate(allSchoolLogs, ['dateKey', 'timestamp']);
      _sortByDate(allSchoolGrades, ['date', 'timestamp']);
      _sortByDate(allSchoolAudit, ['timestamp', 'date']);
    }
    if (hasOfficeBoy) {
      _sortByDate(allOfficeBoyTasks, ['createdAt', 'date']);
      _sortByDate(allOfficeBoyLogs, ['timestamp', 'date']);
    }
    if (hasFinance) {
      _sortByDate(allExpenses, ['date', 'timestamp']);
    }
    if (hasHR) {
      _sortByDate(allSalaryHistory, ['month', 'date']);
    }

    return {
      if (hasDispensary) 'patients': allPatients,
      if (hasDispensary) 'tokens': allTokens,
      if (hasDispensary) 'prescriptions': allPrescriptions,
      if (hasDispensary) 'dispensary': allDispensary,

      if (hasDasterkhwaan) 'food': allFood,
      if (hasDasterkhwaan) 'food_stock': allFoodStock,
      if (hasDasterkhwaan) 'food_logs': allFoodLogs,

      if (hasMadrassa) 'madrassa_students': allMadrassaStudents,
      if (hasMadrassa) 'madrassa_logs': allMadrassaLogs,

      if (hasSchool) 'school_students': allSchoolStudents,
      if (hasSchool) 'school_teachers': allSchoolTeachers,
      if (hasSchool) 'school_logs': allSchoolLogs,
      if (hasSchool) 'school_books': allSchoolBooks,
      if (hasSchool) 'school_book_loans': allSchoolBookLoans,
      if (hasSchool) 'school_grades': allSchoolGrades,
      if (hasSchool) 'school_audit_logs': allSchoolAudit,

      if (hasDonations) 'donations': allDonations,
      if (hasDonations) 'credits': allCredits,

      if (hasOfficeBoy) 'office_boy_tasks': allOfficeBoyTasks,
      if (hasOfficeBoy) 'office_boy_logs': allOfficeBoyLogs,

      if (hasFinance) 'finance_loans': allFinanceLoans,
      if (hasFinance) 'expenses': allExpenses,

      if (hasHR) 'employees': allEmployees,
      if (hasHR) 'salary_history': allSalaryHistory,
    };
  }

  void _sortByDate(
      List<Map<String, dynamic>> list, List<String> dateKeys) {
    list.sort((a, b) {
      String? aStr, bStr;
      for (final k in dateKeys) {
        if (a[k] != null) { aStr = a[k].toString(); break; }
      }
      for (final k in dateKeys) {
        if (b[k] != null) { bStr = b[k].toString(); break; }
      }
      if (aStr == null && bStr == null) return 0;
      if (aStr == null) return 1;
      if (bStr == null) return -1;
      try {
        return DateTime.parse(bStr).compareTo(DateTime.parse(aStr));
      } catch (_) {
        return bStr.compareTo(aStr);
      }
    });
  }

  // ─── Download handlers ───────────────────────────────────────────────────────
  Future<void> _downloadJson() async {
    final c = context.comfort;
    setState(() {
      _isDownloadingJson = true;
      _statusMessage = 'Fetching records…';
    });
    try {
      final data = await _fetchAllData();
      setState(() => _statusMessage = 'Encoding JSON…');

      final totalRecords = _totalPatients +
          _totalTokens +
          _totalPrescriptions +
          _totalDispensary +
          _totalDonations +
          _totalFood +
          _totalFoodStock +
          _totalFoodLogs +
          _totalCredits +
          _totalMadrassaS +
          _totalMadrassaL +
          _totalSchoolStudents +
          _totalSchoolTeachers +
          _totalSchoolLogs +
          _totalSchoolBooks +
          _totalSchoolBookLoans +
          _totalSchoolGrades +
          _totalSchoolAudit +
          _totalOfficeBoyTasks +
          _totalOfficeBoyLogs +
          _totalFinanceLoans +
          _totalExpenses +
          _totalEmployees +
          _totalSalaryHistory;

      final backupData = {
        'backupDate': DateTime.now().toIso8601String(),
        'branchSelection': _availableBranches.firstWhere((b) => b['id'] == _selectedBranch, orElse: () => {'name': _selectedBranch ?? 'Unknown'})['name'],
        'dateFilter': _buildDateFilterMeta(),
        'counts': {
          'patients': _totalPatients,
          'tokens': _totalTokens,
          'prescriptions': _totalPrescriptions,
          'dispensary': _totalDispensary,
          'donations': _totalDonations,
          'food_tokens': _totalFood,
          'food_stock': _totalFoodStock,
          'food_logs': _totalFoodLogs,
          'credits': _totalCredits,
          'madrassa_students': _totalMadrassaS,
          'madrassa_logs': _totalMadrassaL,
          'school_students': _totalSchoolStudents,
          'school_teachers': _totalSchoolTeachers,
          'school_logs': _totalSchoolLogs,
          'school_books': _totalSchoolBooks,
          'school_book_loans': _totalSchoolBookLoans,
          'school_grades': _totalSchoolGrades,
          'school_audit_logs': _totalSchoolAudit,
          'office_boy_tasks': _totalOfficeBoyTasks,
          'office_boy_logs': _totalOfficeBoyLogs,
          'finance_loans': _totalFinanceLoans,
          'expenses': _totalExpenses,
          'employees': _totalEmployees,
          'salary_history': _totalSalaryHistory,
        },
        'data': data,
      };
      final jsonString =
          const JsonEncoder.withIndent('  ').convert(backupData);
      final jsonBytes = utf8.encode(jsonString);
      final dateStr = DateFormat('yyyy-MM-dd_HH-mm-ss').format(DateTime.now());
      final rangeStr = _buildFilenameDateSuffix();
      final branchStr = _selectedBranch == 'all'
          ? 'all_branches'
          : _availableBranches.firstWhere((b) => b['id'] == _selectedBranch, orElse: () => {'name': _selectedBranch ?? 'Unknown'})['name']!.toLowerCase();
      final fileName = 'backup_${branchStr}_${rangeStr}_$dateStr.json';

      String? savePath;
      try {
        savePath = await FilePicker.platform.saveFile(
          dialogTitle: 'Save JSON Backup',
          fileName: fileName,
          bytes: jsonBytes,
          type: FileType.custom,
          allowedExtensions: ['json'],
        );
      } catch (e, st) { logQuiet(e, st, 'download_screen#29'); }

      if (savePath != null && savePath.isNotEmpty) {
        try {
          final file = File(savePath);
          await file.writeAsBytes(jsonBytes, flush: true);
        } catch (e, st) { logQuiet(e, st, 'download_screen#30'); }
      } else if (kIsWeb) {
        // Web: saveFile with bytes starts the download and returns null; there
        // is no temp directory, so getTempFilePath would throw "JSON failed".
        if (mounted) {
          _showSnack('✓ JSON Backup downloaded — $totalRecords total records', color: c.brand);
        }
        return;
      } else {
        savePath = await FileActionHelper.getTempFilePath(fileName, jsonBytes);
      }

      if (mounted) {
        Clipboard.setData(ClipboardData(text: savePath));
        _showSnack(
            '✓ JSON Backup saved — $totalRecords total records across ${_selectedCategories.length} modules\n$savePath',
            color: c.brand);
        FileActionHelper.showFileOptions(
          context,
          filePath: savePath,
          bytes: jsonBytes,
          fileName: fileName,
          title: 'JSON Backup Ready',
        );
      }
    } catch (e) {
      _showSnack('JSON failed: $e', color: c.danger);
    } finally {
      setState(() {
        _isDownloadingJson = false;
        if (!_isDownloadingExcel) _statusMessage = 'Ready';
      });
    }
  }

  Future<void> _downloadExcel() async {
    final c = context.comfort;
    setState(() {
      _isDownloadingExcel = true;
      _statusMessage = 'Fetching records…';
    });
    try {
      final data = await _fetchAllData();
      setState(() => _statusMessage = 'Building Excel workbook…');
      final excel = xl.Excel.createExcel();
      excel.rename('Sheet1', 'Instructions');
      excel['Instructions'].appendRow([xl.TextCellValue('GMWF Data Export Summary')]);
      excel['Instructions'].appendRow([xl.TextCellValue('Date Range: $_dateLabel')]);
      excel['Instructions'].appendRow([xl.TextCellValue('Generated At: ${DateTime.now()}')]);

      if (data.containsKey('patients')) _addSheet(excel, 'Patients', data['patients']);
      if (data.containsKey('tokens')) _addSheet(excel, 'Tokens', data['tokens']);
      if (data.containsKey('prescriptions')) _addSheet(excel, 'Prescriptions', data['prescriptions']);
      if (data.containsKey('dispensary')) _addSheet(excel, 'Dispensary_Inventory', data['dispensary']);
      if (data.containsKey('food')) _addSheet(excel, 'Food_Tokens', data['food']);
      if (data.containsKey('food_stock')) _addSheet(excel, 'Food_Stock_Inventory', data['food_stock']);
      if (data.containsKey('food_logs')) _addSheet(excel, 'Food_Stock_Audit_Logs', data['food_logs']);
      if (data.containsKey('madrassa_students')) _addSheet(excel, 'Madrassa_Students', data['madrassa_students']);
      if (data.containsKey('madrassa_logs')) _addSheet(excel, 'Madrassa_Logs', data['madrassa_logs']);
      if (data.containsKey('school_students')) _addSheet(excel, 'School_Students', data['school_students']);
      if (data.containsKey('school_teachers')) _addSheet(excel, 'School_Teachers', data['school_teachers']);
      if (data.containsKey('school_logs')) _addSheet(excel, 'School_Attendance_Logs', data['school_logs']);
      if (data.containsKey('school_books')) _addSheet(excel, 'School_Library_Books', data['school_books']);
      if (data.containsKey('school_book_loans')) _addSheet(excel, 'School_Book_Loans', data['school_book_loans']);
      if (data.containsKey('school_grades')) _addSheet(excel, 'School_Exams_&_Grades', data['school_grades']);
      if (data.containsKey('school_audit_logs')) _addSheet(excel, 'School_Audit_Logs', data['school_audit_logs']);
      if (data.containsKey('donations')) _addSheet(excel, 'Donations', data['donations']);
      if (data.containsKey('credits')) _addSheet(excel, 'Credits_Ledger', data['credits']);
      if (data.containsKey('office_boy_tasks')) _addSheet(excel, 'Office_Boy_Tasks', data['office_boy_tasks']);
      if (data.containsKey('office_boy_logs')) _addSheet(excel, 'Office_Boy_Logs', data['office_boy_logs']);
      if (data.containsKey('finance_loans')) _addSheet(excel, 'Finance_Loans', data['finance_loans']);
      if (data.containsKey('expenses')) _addSheet(excel, 'Operational_Expenses', data['expenses']);
      if (data.containsKey('employees')) _addSheet(excel, 'Employees_Directory', data['employees']);
      if (data.containsKey('salary_history')) _addSheet(excel, 'Salary_History', data['salary_history']);

      final totalRecords = _totalPatients +
          _totalTokens +
          _totalPrescriptions +
          _totalDispensary +
          _totalDonations +
          _totalFood +
          _totalFoodStock +
          _totalFoodLogs +
          _totalCredits +
          _totalMadrassaS +
          _totalMadrassaL +
          _totalSchoolStudents +
          _totalSchoolTeachers +
          _totalSchoolLogs +
          _totalSchoolBooks +
          _totalSchoolBookLoans +
          _totalSchoolGrades +
          _totalSchoolAudit +
          _totalOfficeBoyTasks +
          _totalOfficeBoyLogs +
          _totalFinanceLoans +
          _totalExpenses +
          _totalEmployees +
          _totalSalaryHistory;

      final excelBytesList = excel.encode();
      final Uint8List excelBytes = excelBytesList != null
          ? Uint8List.fromList(excelBytesList)
          : Uint8List(0);
      final dateStr = DateFormat('yyyy-MM-dd_HH-mm-ss').format(DateTime.now());
      final rangeStr = _buildFilenameDateSuffix();
      final branchStr = _selectedBranch == 'all'
          ? 'all_branches'
          : _availableBranches.firstWhere((b) => b['id'] == _selectedBranch, orElse: () => {'name': _selectedBranch ?? 'Unknown'})['name']!.toLowerCase();
      final fileName = 'backup_${branchStr}_${rangeStr}_$dateStr.xlsx';

      String? savePath;
      try {
        savePath = await FilePicker.platform.saveFile(
          dialogTitle: 'Save Excel Backup',
          fileName: fileName,
          bytes: excelBytes,
          type: FileType.custom,
          allowedExtensions: ['xlsx'],
        );
      } catch (e, st) { logQuiet(e, st, 'download_screen#31'); }

      if (savePath != null && savePath.isNotEmpty) {
        try {
          final file = File(savePath);
          await file.writeAsBytes(excelBytes, flush: true);
        } catch (e, st) { logQuiet(e, st, 'download_screen#32'); }
      } else {
        savePath = await FileActionHelper.getTempFilePath(fileName, excelBytes);
      }

      if (mounted) {
        Clipboard.setData(ClipboardData(text: savePath));
        _showSnack(
            '✓ Excel Backup saved — ${data.length} sheets, $totalRecords total rows\n$savePath',
            color: c.success);
        FileActionHelper.showFileOptions(
          context,
          filePath: savePath,
          bytes: excelBytes,
          fileName: fileName,
          title: 'Excel Backup Ready',
        );
      }
    } catch (e) {
      _showSnack('Excel failed: $e', color: c.danger);
    } finally {
      setState(() {
        _isDownloadingExcel = false;
        if (!_isDownloadingJson) _statusMessage = 'Ready';
      });
    }
  }

  Map<String, dynamic> _buildDateFilterMeta() {
    switch (_dateMode) {
      case DateFilterMode.allTime:
        return {'mode': 'allTime'};
      case DateFilterMode.singleDay:
        return {
          'mode': 'singleDay',
          'date': _singleDate?.toIso8601String()
        };
      case DateFilterMode.dateRange:
        return {
          'mode': 'dateRange',
          'from': _rangeStart?.toIso8601String(),
          'to': _rangeEnd?.toIso8601String(),
        };
    }
  }

  String _buildFilenameDateSuffix() {
    switch (_dateMode) {
      case DateFilterMode.allTime:
        return 'alltime';
      case DateFilterMode.singleDay:
        return _singleDate != null
            ? DateFormat('yyyy-MM-dd').format(_singleDate!)
            : 'alltime';
      case DateFilterMode.dateRange:
        if (_rangeStart != null && _rangeEnd != null) {
          return '${DateFormat('yyyy-MM-dd').format(_rangeStart!)}_to_${DateFormat('yyyy-MM-dd').format(_rangeEnd!)}';
        }
        return 'alltime';
    }
  }

  void _showSnack(String msg, {required Color color}) {
    if (!mounted) return;
    AppToast.showSnackBar(context, SnackBar(
      content: Text(msg, style: const TextStyle(fontSize: 13)),
      backgroundColor: color,
      duration: const Duration(seconds: 8),
      behavior: SnackBarBehavior.floating,
      shape:
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      action: SnackBarAction(
        label: 'Close',
        textColor: context.comfort.onBrand,
        onPressed: () =>
            AppToast.hideCurrent(),
      ),
    ));
  }

  // ─── Build ───────────────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final hosted = HomeModuleHost.isModuleRoot(context);
    final bool isBusy = _isDownloadingJson || _isDownloadingExcel;
    final bool canDownload =
        _selectedBranch != null && _isDateFilterValid();

    const gap = SizedBox(height: Gsp.sp3);
    final setup = <Widget>[
      _buildBranchCard(isBusy),
      gap,
      _buildCategoryCard(isBusy),
      gap,
      _buildDateFilterCard(isBusy),
    ];
    final result = <Widget>[
      if (isBusy) _buildProgressCard(),
      if (!isBusy && canDownload) ...[
        _buildStatsCard(),
        gap,
        _buildDownloadCard(),
      ],
      if (!isBusy && !canDownload) _buildEmptyState(),
    ];

    return Scaffold(
      backgroundColor: c.background,
      body: SafeArea(
        child: FadeTransition(
          opacity: _cardFade,
          child: OfficeErpPage(
            title: 'Download Backup',
            subtitle: 'Export records by branch & range',
            icon: Icons.cloud_download_rounded,
            breadcrumbs: const ['Administration'],
            // Inside the executive shell its header already names the page.
            actions: [
              if (!hosted && Navigator.of(context).canPop())
                OutlinedButton.icon(
                  onPressed: () => Navigator.maybePop(context),
                  icon: const Icon(GIcons.back, size: 16),
                  label: const Text('Back'),
                ),
            ],
            scroll: true,
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1200),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _buildHeaderCard(),
                    gap,
                    LayoutBuilder(builder: (context, box) {
                      if (box.maxWidth < 900) {
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [...setup, gap, ...result],
                        );
                      }
                      return Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: setup)),
                          const SizedBox(width: Gsp.sp4),
                          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: result)),
                        ],
                      );
                    }),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  bool _isDateFilterValid() {
    switch (_dateMode) {
      case DateFilterMode.allTime:
        return true;
      case DateFilterMode.singleDay:
        return _singleDate != null;
      case DateFilterMode.dateRange:
        return _rangeStart != null && _rangeEnd != null;
    }
  }

  // ─── Intro row (was the big header card) ────────────────────────────────────
  Widget _buildHeaderCard() {
    final c = context.comfort;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: Gsp.sp4, vertical: Gsp.sp3),
      decoration: _cardDecor(),
      child: Row(children: [
        Icon(Icons.cloud_download_rounded, color: c.textSecondary, size: 20),
        const SizedBox(width: Gsp.sp3),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Clinic Data Backup', style: GText.body1Bold(c.textPrimary)),
              Text('Export records by branch & range', style: GText.caption(c.textMuted)),
            ],
          ),
        ),
        _buildFormatBadge('JSON'),
        const SizedBox(width: Gsp.sp2),
        _buildFormatBadge('XLSX'),
      ]),
    );
  }

  Widget _buildFormatBadge(String label) => OfficeErpChip(label, color: context.comfort.textSecondary);

  // ─── Branch card ─────────────────────────────────────────────────────────────
  Widget _buildBranchCard(bool isBusy) {
    final c = context.comfort;
    // ── Branch-locked mode: show read-only row, no dropdown ─────────────
    final isLocked = _lockedBranch != null;
    if (isLocked) {
      final branchName = _availableBranches.isNotEmpty
          ? (_availableBranches.first['name'] ?? _lockedBranch!)
          : _lockedBranch!;
      return _group(
        Icons.account_tree_outlined,
        'Branch',
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2 + 2),
          decoration: BoxDecoration(
            color: c.surfaceSunken,
            borderRadius: OfficeErp.radius,
            border: Border.all(color: c.border),
          ),
          child: Row(children: [
            Icon(Icons.lock_outline_rounded, color: c.textMuted, size: 16),
            const SizedBox(width: Gsp.sp2),
            Expanded(child: Text(branchName, style: GText.body2Bold(c.textPrimary))),
            OfficeErpChip('Your Branch', color: c.brand),
          ]),
        ),
      );
    }
    // ── Global roles: full branch selector ───────────────────────────────
    return _group(
      Icons.account_tree_outlined,
      'Branch',
      child: _isLoadingBranches
          ? const LinearProgressIndicator()
          : GmwfSelect<String?>(
              label: 'Branch',
              showLabel: false,
              hint: 'Select Branch',
              icon: Icons.business_outlined,
              value: _selectedBranch,
              expand: true,
              height: 44,
              menuWidth: 320,
              enabled: !isBusy,
              items: [
                for (final e in _availableBranches)
                  GmwfSelectItem<String?>(
                    e['id'],
                    e['name'] ?? '',
                    icon: e['id'] == 'all' ? Icons.hub_outlined : Icons.location_on_outlined,
                  ),
              ],
              onChanged: (v) => setState(() => _selectedBranch = v),
            ),
    );
  }

  // ─── Category card ──────────────────────────────────────────────────────────
  Widget _buildCategoryCard(bool isBusy) {
    final c = context.comfort;
    return _group(
      Icons.category_outlined,
      'Data Categories',
      padding: EdgeInsets.zero,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextButton(
            onPressed: isBusy
                ? null
                : () {
                    setState(() {
                      _selectedCategories.addAll(_categoryDef.map((c) => c['id'].toString()));
                    });
                  },
            child: const Text('Select All'),
          ),
          Text('•', style: GText.caption(c.textMuted)),
          TextButton(
            onPressed: isBusy
                ? null
                : () {
                    setState(() {
                      _selectedCategories.clear();
                      _selectedCategories.add(_categoryDef.first['id'].toString());
                    });
                  },
            child: const Text('Clear'),
          ),
        ],
      ),
      child: LayoutBuilder(builder: (context, box) {
        final cols = box.maxWidth >= 520 ? 2 : 1;
        final w = (box.maxWidth / cols).floorToDouble();
        return Wrap(
          children: [
            for (final (i, cat) in _categoryDef.indexed)
              SizedBox(
                width: w,
                child: _categoryRow(cat, isBusy, lastRow: i ~/ cols == (_categoryDef.length - 1) ~/ cols),
              ),
          ],
        );
      }),
    );
  }

  Widget _categoryRow(Map<String, dynamic> cat, bool isBusy, {required bool lastRow}) {
    final c = context.comfort;
    final selected = _selectedCategories.contains(cat['id']);
    void toggle(bool v) {
      setState(() {
        if (v) {
          _selectedCategories.add(cat['id']);
        } else if (_selectedCategories.length > 1) {
          _selectedCategories.remove(cat['id']);
        }
      });
    }

    return InkWell(
      onTap: isBusy ? null : () => toggle(!selected),
      child: Container(
        height: 44,
        padding: const EdgeInsetsDirectional.only(start: Gsp.sp1, end: Gsp.sp3),
        decoration: BoxDecoration(
          color: selected ? c.brandSoft.withValues(alpha: 0.5) : null,
          border: lastRow ? null : Border(bottom: BorderSide(color: c.border)),
        ),
        child: Row(children: [
          Checkbox(
            value: selected,
            visualDensity: VisualDensity.compact,
            onChanged: isBusy ? null : (v) => toggle(v ?? false),
          ),
          Icon(cat['icon'] as IconData, size: 16, color: selected ? c.brand : c.textMuted),
          const SizedBox(width: Gsp.sp2),
          Expanded(
            child: Text(
              cat['label'] as String,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: selected ? GText.body2Bold(c.textPrimary) : GText.body2(c.textSecondary),
            ),
          ),
        ]),
      ),
    );
  }

  // ─── Date filter card ────────────────────────────────────────────────────────
  Widget _buildDateFilterCard(bool isBusy) {
    final c = context.comfort;
    return _group(
      Icons.date_range_outlined,
      'Date Filter',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Mode toggle
          SegmentedButton<DateFilterMode>(
            showSelectedIcon: false,
            style: const ButtonStyle(visualDensity: VisualDensity.compact),
            segments: const [
              ButtonSegment(value: DateFilterMode.allTime, icon: Icon(Icons.all_inclusive_rounded, size: 14), label: Text('All Time')),
              ButtonSegment(value: DateFilterMode.singleDay, icon: Icon(Icons.today_rounded, size: 14), label: Text('Single Day')),
              ButtonSegment(value: DateFilterMode.dateRange, icon: Icon(Icons.date_range_rounded, size: 14), label: Text('Date Range')),
            ],
            selected: {_dateMode},
            onSelectionChanged: isBusy ? null : (s) => setState(() => _dateMode = s.first),
          ),

          const SizedBox(height: Gsp.sp3),

          // Date picker trigger
          if (_dateMode != DateFilterMode.allTime)
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 260),
              child: _buildDatePickerTrigger(isBusy),
            ),

          if (_dateMode == DateFilterMode.allTime)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2 + 2),
              decoration: BoxDecoration(
                color: c.info.withValues(alpha: 0.08),
                borderRadius: OfficeErp.radius,
                border: Border.all(color: c.info.withValues(alpha: 0.30)),
              ),
              child: Row(children: [
                Icon(Icons.info_outline, size: 16, color: c.info),
                const SizedBox(width: Gsp.sp2),
                Expanded(
                  child: Text('All records across every date will be exported', style: GText.body2(c.textSecondary)),
                ),
              ]),
            ),
        ],
      ),
    );
  }

  Widget _buildDatePickerTrigger(bool isBusy) {
    final c = context.comfort;
    if (_dateMode == DateFilterMode.singleDay) {
      return InkWell(
        key: const ValueKey('single'),
        borderRadius: OfficeErp.radius,
        onTap: isBusy ? null : _pickSingleDate,
        child: _dateChip(
          _singleDate != null
              ? DateFormat('EEEE, dd-MM-yyyy').format(_singleDate!)
              : 'Tap to pick a date',
          Icons.today_rounded,
          _singleDate != null,
        ),
      );
    }
    // Date range
    return Column(
      key: const ValueKey('range'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(children: [
          Expanded(
            child: InkWell(
              borderRadius: OfficeErp.radius,
              onTap: isBusy ? null : _pickDateRange,
              child: _dateChip(
                _rangeStart != null
                    ? 'From: ${DateFormat('dd-MM-yyyy').format(_rangeStart!)}'
                    : 'From date',
                Icons.calendar_today_rounded,
                _rangeStart != null,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: Gsp.sp2),
            child: Icon(GIcons.forward, size: 18, color: c.textMuted),
          ),
          Expanded(
            child: InkWell(
              borderRadius: OfficeErp.radius,
              onTap: isBusy ? null : _pickDateRange,
              child: _dateChip(
                _rangeEnd != null
                    ? 'To: ${DateFormat('dd-MM-yyyy').format(_rangeEnd!)}'
                    : 'To date',
                Icons.event_rounded,
                _rangeEnd != null,
              ),
            ),
          ),
        ]),
        if (_rangeStart != null && _rangeEnd != null) ...[
          const SizedBox(height: Gsp.sp2),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.timelapse_rounded, size: 14, color: c.textMuted),
              const SizedBox(width: 6),
              Text(
                '${_rangeEnd!.difference(_rangeStart!).inDays + 1} days selected',
                style: GText.caption(c.textSecondary).copyWith(fontWeight: FontWeight.w600),
              ),
            ],
          ),
        ]
      ],
    );
  }

  Widget _dateChip(String label, IconData icon, bool hasValue) {
    final c = context.comfort;
    return Container(
      height: 42,
      padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: OfficeErp.radius,
        border: Border.all(color: hasValue ? c.borderStrong : c.border),
      ),
      child: Row(children: [
        Icon(icon, size: 16, color: hasValue ? c.textSecondary : c.textMuted),
        const SizedBox(width: Gsp.sp2),
        Expanded(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: hasValue ? GText.body2Bold(c.textPrimary) : GText.body2(c.textMuted),
          ),
        ),
        Icon(Icons.edit_calendar_rounded, size: 15, color: c.textMuted),
      ]),
    );
  }

  // ─── Progress card ───────────────────────────────────────────────────────────
  Widget _buildProgressCard() {
    final c = context.comfort;
    return _group(
      Icons.downloading_rounded,
      'Progress',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(children: [
            SizedBox(width: 18, height: 18, child: CircularProgressIndicator(color: c.brand, strokeWidth: 2.5)),
            const SizedBox(width: Gsp.sp3),
            Expanded(child: Text(_statusMessage, style: GText.body2Bold(c.textPrimary))),
          ]),
          const SizedBox(height: Gsp.sp3),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(color: c.brand, backgroundColor: c.brandSoft, minHeight: 6),
          ),
          const SizedBox(height: Gsp.sp3),
          _buildLiveCountRow(),
        ],
      ),
    );
  }

  Widget _buildLiveCountRow() {
    final hasDispensary = _selectedCategories.contains('dispensary');
    final hasDasterkhwaan = _selectedCategories.contains('dasterkhwaan');
    final hasDonations = _selectedCategories.contains('donations');
    final hasMadrassa = _selectedCategories.contains('madrassa');
    final hasSchool = _selectedCategories.contains('school');
    final hasOfficeBoy = _selectedCategories.contains('officeboy');
    final hasFinance = _selectedCategories.contains('finance');
    final hasHR = _selectedCategories.contains('hr');

    return Wrap(
      spacing: Gsp.sp2,
      runSpacing: Gsp.sp2,
      children: [
        if (hasDispensary) ...[
          _miniStat('Patients', _totalPatients, Icons.people_outline),
          _miniStat('Tokens', _totalTokens, Icons.confirmation_number_outlined),
          _miniStat('Rx', _totalPrescriptions, Icons.medication_outlined),
          _miniStat('Rx Stock', _totalDispensary, Icons.inventory_2_outlined),
        ],
        if (hasDonations) ...[
          _miniStat('Donations', _totalDonations, Icons.volunteer_activism_outlined),
          _miniStat('Credits', _totalCredits, Icons.payments_outlined),
        ],
        if (hasDasterkhwaan) ...[
          _miniStat('Food Tokens', _totalFood, Icons.restaurant_outlined),
          _miniStat('Food Stock', _totalFoodStock, Icons.kitchen_outlined),
          _miniStat('Food Audit', _totalFoodLogs, Icons.history_rounded),
        ],
        if (hasMadrassa) ...[
          _miniStat('Madrassa Std', _totalMadrassaS, Icons.school_outlined),
          _miniStat('Madrassa Logs', _totalMadrassaL, Icons.history_edu_rounded),
        ],
        if (hasSchool) ...[
          _miniStat('Students', _totalSchoolStudents, Icons.groups_outlined),
          _miniStat('Teachers', _totalSchoolTeachers, Icons.record_voice_over_outlined),
          _miniStat('Attendance', _totalSchoolLogs, Icons.how_to_reg_outlined),
          _miniStat('Books', _totalSchoolBooks, Icons.local_library_outlined),
          _miniStat('Book Loans', _totalSchoolBookLoans, Icons.auto_stories_outlined),
          _miniStat('Grades', _totalSchoolGrades, Icons.grade_outlined),
          _miniStat('School Audit', _totalSchoolAudit, Icons.security_outlined),
        ],
        if (hasOfficeBoy) ...[
          _miniStat('OB Tasks', _totalOfficeBoyTasks, Icons.cleaning_services_outlined),
          _miniStat('OB Logs', _totalOfficeBoyLogs, Icons.task_alt_outlined),
        ],
        if (hasFinance) ...[
          _miniStat('Loans', _totalFinanceLoans, Icons.account_balance_wallet_outlined),
          _miniStat('Expenses', _totalExpenses, Icons.receipt_long_outlined),
        ],
        if (hasHR) ...[
          _miniStat('Employees', _totalEmployees, Icons.badge_outlined),
          _miniStat('Payroll', _totalSalaryHistory, Icons.monetization_on_outlined),
        ],
      ],
    );
  }

  Widget _miniStat(String label, int value, IconData icon) {
    final c = context.comfort;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: Gsp.sp2 + 2, vertical: Gsp.sp1 + 2),
      decoration: BoxDecoration(
        color: c.surfaceSunken,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: c.border),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 14, color: c.textMuted),
        const SizedBox(width: 6),
        Text('$value', style: GText.body2Bold(c.textPrimary).copyWith(fontFeatures: const [FontFeature.tabularFigures()])),
        const SizedBox(width: 4),
        Text(label, style: GText.caption(c.textMuted)),
      ]),
    );
  }

  // ─── Stats card ──────────────────────────────────────────────────────────────
  Widget _buildStatsCard() {
    final c = context.comfort;
    final total = _totalPatients +
        _totalTokens +
        _totalPrescriptions +
        _totalDispensary +
        _totalDonations +
        _totalFood +
        _totalFoodStock +
        _totalFoodLogs +
        _totalCredits +
        _totalMadrassaS +
        _totalMadrassaL +
        _totalSchoolStudents +
        _totalSchoolTeachers +
        _totalSchoolLogs +
        _totalSchoolBooks +
        _totalSchoolBookLoans +
        _totalSchoolGrades +
        _totalSchoolAudit +
        _totalOfficeBoyTasks +
        _totalOfficeBoyLogs +
        _totalFinanceLoans +
        _totalExpenses +
        _totalEmployees +
        _totalSalaryHistory;
    if (total == 0) return const SizedBox.shrink();

    final rows = _previewRows();
    return FadeTransition(
      opacity: _statsFade,
      child: _group(
        Icons.bar_chart_rounded,
        'Records Preview',
        padding: EdgeInsets.zero,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Column heads
            Container(
              height: OfficeErp.headerHeight,
              color: c.surfaceSunken,
              padding: const EdgeInsets.symmetric(horizontal: Gsp.sp4),
              child: Row(children: [
                Expanded(child: Text('RECORDS', style: GText.overline(c.textMuted))),
                SizedBox(width: 80, child: Text('COUNT', textAlign: TextAlign.end, style: GText.overline(c.textMuted))),
                SizedBox(width: 56, child: Text('SHARE', textAlign: TextAlign.end, style: GText.overline(c.textMuted))),
              ]),
            ),
            for (final (i, r) in rows.indexed) _statTile(r.$1, r.$2, r.$3, _segmentColor(i), total),
            // Proportional bar
            Padding(
              padding: const EdgeInsets.fromLTRB(Gsp.sp4, Gsp.sp3, Gsp.sp4, Gsp.sp2),
              child: _buildProportionBar(total, rows),
            ),
            Padding(
              padding: const EdgeInsets.only(bottom: Gsp.sp3),
              child: Center(
                child: Text('$total total records · sorted newest first', style: GText.caption(c.textMuted)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// The non-zero record groups, in the order the old preview listed them.
  List<(String, int, IconData)> _previewRows() => [
        if (_totalPatients > 0) ('Patients', _totalPatients, Icons.people_rounded),
        if (_totalTokens > 0) ('Tokens', _totalTokens, Icons.confirmation_number_rounded),
        if (_totalPrescriptions > 0) ('Prescriptions', _totalPrescriptions, Icons.medication_rounded),
        if (_totalDispensary > 0) ('Medicine Stock', _totalDispensary, Icons.inventory_2_rounded),
        if (_totalDonations > 0) ('Donations', _totalDonations, Icons.volunteer_activism_rounded),
        if (_totalFood > 0) ('Food Tokens', _totalFood, Icons.restaurant_rounded),
        if (_totalFoodStock > 0) ('Food Stock Items', _totalFoodStock, Icons.kitchen_rounded),
        if (_totalFoodLogs > 0) ('Food Audit Logs', _totalFoodLogs, Icons.history_rounded),
        if (_totalCredits > 0) ('Credits', _totalCredits, Icons.payments_rounded),
        if (_totalMadrassaS > 0) ('Madrassa Students', _totalMadrassaS, Icons.school_rounded),
        if (_totalMadrassaL > 0) ('Madrassa Logs', _totalMadrassaL, Icons.menu_book_rounded),
        if (_totalSchoolStudents > 0) ('School Students', _totalSchoolStudents, Icons.groups_rounded),
        if (_totalSchoolTeachers > 0) ('School Faculty', _totalSchoolTeachers, Icons.record_voice_over_rounded),
        if (_totalSchoolLogs > 0) ('School Attendance', _totalSchoolLogs, Icons.how_to_reg_rounded),
        if (_totalSchoolBooks > 0) ('Library Books', _totalSchoolBooks, Icons.local_library_rounded),
        if (_totalSchoolBookLoans > 0) ('Book Loans', _totalSchoolBookLoans, Icons.auto_stories_rounded),
        if (_totalSchoolGrades > 0) ('Exam Grades', _totalSchoolGrades, Icons.grade_rounded),
        if (_totalSchoolAudit > 0) ('School Audit Logs', _totalSchoolAudit, Icons.security_rounded),
        if (_totalOfficeBoyTasks > 0) ('Office Boy Tasks', _totalOfficeBoyTasks, Icons.cleaning_services_rounded),
        if (_totalOfficeBoyLogs > 0) ('Office Boy Logs', _totalOfficeBoyLogs, Icons.task_alt_rounded),
        if (_totalFinanceLoans > 0) ('Finance Loans', _totalFinanceLoans, Icons.account_balance_wallet_rounded),
        if (_totalExpenses > 0) ('Expenses', _totalExpenses, Icons.receipt_long_rounded),
        if (_totalEmployees > 0) ('Staff Employees', _totalEmployees, Icons.badge_rounded),
        if (_totalSalaryHistory > 0) ('Salary Payroll', _totalSalaryHistory, Icons.monetization_on_rounded),
      ];

  /// Theme chart colours, repeated, so the bar segments can be told apart.
  Color _segmentColor(int i) {
    final c = context.comfort;
    final palette = [c.chart1, c.chart2, c.chart3, c.chart4, c.info, c.warning];
    return palette[i % palette.length];
  }

  Widget _statTile(String label, int value, IconData icon, Color swatch, int total) {
    final c = context.comfort;
    final pct = total > 0 ? (value / total * 100).round() : 0;
    return Container(
      height: 36,
      padding: const EdgeInsets.symmetric(horizontal: Gsp.sp4),
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: c.border))),
      child: Row(children: [
        Container(width: 8, height: 8, decoration: BoxDecoration(color: swatch, borderRadius: BorderRadius.circular(2))),
        const SizedBox(width: Gsp.sp2),
        Icon(icon, size: 15, color: c.textMuted),
        const SizedBox(width: Gsp.sp2),
        Expanded(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.body2(c.textSecondary))),
        SizedBox(
          width: 80,
          child: Text('$value',
              textAlign: TextAlign.end,
              style: GText.body2Bold(c.textPrimary).copyWith(fontFeatures: const [FontFeature.tabularFigures()])),
        ),
        SizedBox(width: 56, child: Text('$pct%', textAlign: TextAlign.end, style: GText.caption(c.textMuted))),
      ]),
    );
  }

  Widget _buildProportionBar(int total, List<(String, int, IconData)> rows) {
    final c = context.comfort;
    return ClipRRect(
      borderRadius: BorderRadius.circular(4),
      child: Container(
        height: 8,
        color: c.surfaceSunken,
        child: Row(
          children: [
            for (final (i, r) in rows.indexed)
              Flexible(
                flex: (r.$2 / total * 1000).round(),
                child: Container(color: _segmentColor(i)),
              ),
          ],
        ),
      ),
    );
  }

  // ─── Download card ───────────────────────────────────────────────────────────
  Widget _buildDownloadCard() {
    final c = context.comfort;
    return _group(
      Icons.download_rounded,
      'Export',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Summary row
          Container(
            margin: const EdgeInsets.only(bottom: Gsp.sp3),
            padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2),
            decoration: BoxDecoration(
              color: c.surfaceSunken,
              borderRadius: OfficeErp.radius,
              border: Border.all(color: c.border),
            ),
            child: Row(children: [
              Icon(Icons.filter_list_rounded, size: 15, color: c.textMuted),
              const SizedBox(width: Gsp.sp2),
              Expanded(
                child: Text(
                  '${_availableBranches.firstWhere((b) => b['id'] == _selectedBranch, orElse: () => {'name': _selectedBranch ?? 'Unknown'})['name']}  ·  $_dateLabel',
                  style: GText.body2(c.textSecondary),
                ),
              ),
            ]),
          ),
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(
              child: _downloadButton(
                'Download JSON',
                Icons.data_object_rounded,
                _isDownloadingExcel ? null : _downloadJson,
                'Structured · nested · machine-readable',
                primary: true,
              ),
            ),
            const SizedBox(width: Gsp.sp3),
            Expanded(
              child: _downloadButton(
                'Download Excel',
                Icons.table_chart_rounded,
                _isDownloadingJson ? null : _downloadExcel,
                '${_selectedCategories.length + 3} sheets · sorted · human-readable',
              ),
            ),
          ]),
        ],
      ),
    );
  }

  Widget _downloadButton(String label, IconData icon, VoidCallback? onTap, String subtitle, {bool primary = false}) {
    final c = context.comfort;
    final button = primary
        ? FilledButton.icon(onPressed: onTap, icon: Icon(icon, size: 18), label: Text(label))
        : OutlinedButton.icon(onPressed: onTap, icon: Icon(icon, size: 18), label: Text(label));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(height: 42, child: button),
        const SizedBox(height: Gsp.sp1),
        Text(subtitle, textAlign: TextAlign.center, style: GText.caption(c.textMuted)),
      ],
    );
  }

  // ─── Empty state ─────────────────────────────────────────────────────────────
  Widget _buildEmptyState() {
    final c = context.comfort;
    return Container(
      padding: const EdgeInsets.symmetric(vertical: Gsp.sp6, horizontal: Gsp.sp5),
      decoration: _cardDecor(),
      child: Column(children: [
        const GEmptyIllustration(
          GEmptyIllustrationKind.general,
          size: 120,
          fallbackIcon: Icons.tune_rounded,
        ),
        const SizedBox(height: Gsp.sp3),
        Text(
          _selectedBranch == null
              ? 'Select a branch to continue'
              : 'Complete the date filter to continue',
          style: GText.body2(c.textSecondary),
          textAlign: TextAlign.center,
        ),
      ]),
    );
  }

  // ─── Shared helpers ──────────────────────────────────────────────────────────
  BoxDecoration _cardDecor() {
    final c = context.comfort;
    return BoxDecoration(
      color: c.surface,
      borderRadius: OfficeErp.radius,
      border: Border.all(color: c.border),
    );
  }

  /// A bordered group with a slim title bar (same as the Users screens).
  Widget _group(IconData icon, String title,
      {required Widget child, Widget? trailing, EdgeInsetsGeometry padding = const EdgeInsets.all(Gsp.sp4)}) {
    final c = context.comfort;
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: _cardDecor(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            constraints: const BoxConstraints(minHeight: 44),
            padding: const EdgeInsetsDirectional.fromSTEB(Gsp.sp4, Gsp.sp1, Gsp.sp2, Gsp.sp1),
            child: Row(children: [
              Icon(icon, size: 16, color: c.textSecondary),
              const SizedBox(width: Gsp.sp2),
              Expanded(child: Text(title, style: GText.body1Bold(c.textPrimary))),
              ?trailing,
            ]),
          ),
          Divider(height: 1, color: c.border),
          Padding(padding: padding, child: child),
        ],
      ),
    );
  }

}
