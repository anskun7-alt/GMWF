// lib/pages/branches.dart

import 'package:gmwf/widgets/gmwf_pickers.dart';
import 'package:gmwf/utils/quiet_log.dart';
import 'package:gmwf/services/vitals_temp_unit.dart';
import 'dart:async';
import 'dart:math' as math;
import 'package:gmwf_ui/gmwf_ui.dart'
    show GComfortColors, GComfortColorsContext, GEmptyIllustration, GEmptyIllustrationKind, GIcons, GText, Gr, Gsp;
import 'package:flutter/material.dart';
import 'package:gmwf/widgets/sync_state_chip.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:gmwf/design/components/app_toast.dart';
import 'package:gmwf/widgets/gmwf_loading.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:firebase_auth/firebase_auth.dart';

import '../services/camp_session_service.dart';
import '../services/user_theme_service.dart';
import '../providers/branches_providers.dart';
import '../theme/app_theme.dart';
import '../theme/role_theme_provider.dart';

import 'branches_register.dart';
import '../services/branch_create_permission.dart';
import 'dispensary/patient_detail_screen.dart';
import '../services/local_storage_service.dart';
import '../services/dispensary_archive.dart';
import '../services/branch_record_service.dart';
import '../services/serial_branch.dart';
import '../services/visit_number.dart';
import '../services/vitals/vital_blank.dart';
import '../utils/branch_labels.dart';
import '../widgets/erp/office_erp.dart';
import '../services/branch_day_report.dart';
import '../services/master_proforma_service.dart';
import '../services/stock/ledger_export.dart';
import 'dispensary/widgets/ledger_download_button.dart';
import '../widgets/charts/gmwf_bar_charts.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Helpers
// ─────────────────────────────────────────────────────────────────────────────

String _resolvePatientCampLabel(Map<String, dynamic> p, String branchId) {
  final parts = <String>[];
  final hasCamps = CampSessionService.hasCampsForBranch(branchId);

  // 1. Resolve Camp / Facility (only for multi-camp branches like Karachi)
  if (hasCamps) {
    final cId = (p['dispensaryId'] ?? p['campId'] ?? p['subDispensaryId'])?.toString().trim();
    if (cId != null && cId.isNotEmpty && cId != 'all' && cId != 'main') {
      final label = CampSessionService.getCampLabel(cId, branchId);
      if (label.isNotEmpty) parts.add(label);
    } else {
      final serial = (p['serial'] ?? p['id'] ?? '').toString();
      final sParts = serial.split('-');
      if (sParts.length > 2) {
        final tag = sParts[1].toUpperCase();
        if (tag == 'SADD' || tag == 'SAD' || tag == 'SADDAR' || tag == 'KAP' || tag == 'KAPAYYA') {
          parts.add('Saddar Dispensary');
        } else if (tag == 'HC' || tag == 'HAJI' || tag == 'HAJICAMP') {
          parts.add('Haji Camp Dispensary');
        } else if (tag.isNotEmpty) {
          parts.add(tag);
        }
      }
    }
  }

  // 2. Resolve Shift / Session
  final sess = (p['session'] ?? p['shift'] ?? p['campSession'])?.toString().toLowerCase().trim();
  if (sess == 'morning') {
    parts.add('🌅 Morning');
  } else if (sess == 'evening') {
    parts.add('🌆 Evening');
  } else if (sess == 'night') {
    parts.add('🌙 Night');
  } else if (sess != null && sess.isNotEmpty && sess != 'day' && sess != 'all') {
    parts.add(sess[0].toUpperCase() + sess.substring(1));
  } else {
    final dispAt = p['dispensedAt'] ?? p['createdAt'] ?? p['time'];
    DateTime? dt;
    if (dispAt is DateTime) {
      dt = dispAt;
    } else if (dispAt is String) {
      dt = DateTime.tryParse(dispAt);
    }
    if (dt != null) {
      if (dt.hour >= 6 && dt.hour < 14) {
        parts.add('🌅 Morning');
      } else if (dt.hour >= 14 && dt.hour < 22) {
        parts.add('🌆 Evening');
      } else {
        parts.add('🌙 Night');
      }
    }
  }

  if (parts.isEmpty) {
    final bName = branchId.isNotEmpty ? branchId[0].toUpperCase() + branchId.substring(1) : 'Main';
    parts.add('$bName Facility');
  }

  return parts.join(' • ');
}

String _formatCnic(String raw) {
  final clean = raw.replaceAll(RegExp(r'[^0-9]'), '');
  if (clean.length == 13) {
    return '${clean.substring(0, 5)}-${clean.substring(5, 12)}-${clean.substring(12)}';
  }
  return raw;
}

bool _isVitalsAllowedForBranchOrCamp(String branchId, {String? campId}) {
  final b = branchId.toLowerCase().trim();
  if (b.isEmpty || b == 'all' || b == 'global') return true;

  if (campId != null && campId.isNotEmpty && campId != 'all') {
    final camps = CampSessionService.getCampsForBranch(b, includeClosed: true);
    for (final c in camps) {
      final id = (c['id'] ?? '').toString().toLowerCase().trim();
      final tag = (c['dispensaryTag'] ?? c['tag'] ?? '').toString().toLowerCase().trim();
      if (id == campId.toLowerCase().trim() || tag == campId.toLowerCase().trim()) {
        if (c['allowVitalsToken'] != null) {
          final v = c['allowVitalsToken'];
          return v == true || v == 'true' || v == 1;
        }
      }
    }
  }

  return LocalStorageService.isVitalsTokenAllowed(b);
}

// ─────────────────────────────────────────────────────────────────────────────
// Branches Main Widget
// ─────────────────────────────────────────────────────────────────────────────

class Branches extends ConsumerStatefulWidget {
  final bool showRegisterButton;
  final String? branchId;
  final bool? isManager;
  final String? initialBranchId;
  final bool? flagReverted;

  const Branches({
    super.key,
    this.showRegisterButton = true,
    this.branchId,
    this.isManager,
    this.initialBranchId,
    this.flagReverted,
  });

  @override
  ConsumerState<Branches> createState() => _BranchesState();
}

class _BranchesState extends ConsumerState<Branches> with AutomaticKeepAliveClientMixin {
  /// Theme colours (GMWF / Nexus / Twilight, light or dark): the only colour source here.
  GComfortColors get c => context.comfort;

  @override
  bool get wantKeepAlive => true;

  static String _recordStage(Map<String, dynamic> record) {
    final status = (record['status'] ?? '').toString().toLowerCase().trim();
    final dispenseStatus = (record['dispenseStatus'] ?? '').toString().toLowerCase().trim();

    if (status == 'dispensed' || dispenseStatus == 'dispensed' || record['dispensedAt'] != null) {
      return 'dispensed';
    }
    if (status == 'prescribed' ||
        status == 'completed' ||
        status == 'waiting_for_dispense' ||
        status == 'waiting_to_dispense' ||
        dispenseStatus == 'waiting_for_dispense' ||
        dispenseStatus == 'waiting_to_dispense' ||
        dispenseStatus == 'waiting') {
      return 'waiting_dispensary';
    }
    return 'waiting_doctor';
  }

  /// The value the "Sort Records" choice (Filters) sorts by.
  static String _recordSortValue(Map<String, dynamic> record, String field) {
    switch (field) {
      case 'name':
        return (record['name'] ?? record['patientName'] ?? '').toString().toLowerCase();
      case 'status':
        return _recordStage(record);
      case 'type':
        return (record['type'] ?? record['queueType'] ?? '').toString().toLowerCase();
      case 'facility':
        return (record['campId'] ?? record['dispensaryId'] ?? record['dispensaryTag'] ?? '').toString().toLowerCase();
      case 'token':
      default:
        return (record['serial'] ?? record['id'] ?? '').toString().toLowerCase();
    }
  }

  String? _selectedBranchId;
  String _selectedBranchName = 'Branch';
  String _searchQuery = '';
  String _sortField = 'token';
  bool _sortAscending = true;
  String _chartRange = '7d'; // '7d', '14d', '30d', 'month'
  bool _showBarChart = true; // plain bars first (user, 2026-12-05)
  String _selectedCampFilter = 'all'; // 'all', 'haji', 'saddar'
  final TextEditingController _searchController = TextEditingController();

  // ── Patient records section (Office ERP kit, 2026-12-03) ──
  /// Queue types left out by the "Type" show/hide filter (zakat, non-zakat, gmwf, other).
  Set<String> _hiddenTypes = <String>{};
  String? _selectedRecordKey;
  Timer? _searchDebounce;
  // Whole-history search (name / token / CNIC / phone): runs once per query in
  // slices, not inside build on every rebuild and keystroke.
  int _deepSearchGen = 0;
  String _deepSearchFor = '';
  String? _deepSearchPending;
  bool _deepSearching = false;
  List<(String, Map<String, dynamic>)> _deepSearchHits = const [];
  // Rows, filters and counts are worked out once per change of records or
  // filters, not on every rebuild.
  _RecordsView? _recordsView;
  Object? _recordsViewKey;

  @override
  void initState() {
    super.initState();
    final initialId = widget.branchId ?? widget.initialBranchId ?? LocalStorageService.getActiveBranchId();
    if (initialId != null && initialId.isNotEmpty && initialId != 'all') {
      _selectedBranchId = initialId;
    }
  }

  @override
  void didUpdateWidget(Branches oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.branchId != oldWidget.branchId || widget.initialBranchId != oldWidget.initialBranchId) {
      final newId = widget.branchId ?? widget.initialBranchId;
      if (newId != null && newId.isNotEmpty && newId != 'all') {
        setState(() {
          _selectedBranchId = newId;
        });
      }
    }
  }

  Map<String, dynamic>? _cachedPerfData;
  String? _cachedPerfKey;
  DateTime? _lastPerfComputeTime;
  String? _perfComputingKey;
  int _perfGen = 0;

  /// Chart figures for the performance card. The count walks the whole token
  /// history, so it no longer runs inside build (it froze the page on every
  /// records update): build gets the last figures of the same branch / range /
  /// camp at once, and a sliced recount runs in the background (same rules,
  /// same 15 s freshness as before).
  Map<String, dynamic> _computeRealPerformanceData(String branchId, String range, {List<Map<String, dynamic>>? extraRecords}) {
    final camp = _selectedCampFilter;
    final curKey = '$branchId|$range|$camp|${extraRecords?.length ?? 0}';
    final now = DateTime.now();
    final fresh = _cachedPerfKey == curKey &&
        _cachedPerfData != null &&
        _lastPerfComputeTime != null &&
        now.difference(_lastPerfComputeTime!).inSeconds < 15;
    if (!fresh && _perfComputingKey != curKey) {
      _perfComputingKey = curKey;
      final gen = ++_perfGen;
      final extra = extraRecords == null ? null : List<Map<String, dynamic>>.from(extraRecords);
      Future<void>(() async {
        final result = await _countPerformanceData(branchId, range, camp, extra);
        if (!mounted || gen != _perfGen) return;
        setState(() {
          _cachedPerfData = result;
          _cachedPerfKey = curKey;
          _lastPerfComputeTime = DateTime.now();
          _perfComputingKey = null;
        });
      });
    }
    final prefix = '$branchId|$range|$camp|';
    if (_cachedPerfData != null && (_cachedPerfKey ?? '').startsWith(prefix)) return _cachedPerfData!;
    // Nothing counted yet for this choice: empty days (labels only) until the count lands.
    final days = _perfDays(range, now);
    final dfLabel = DateFormat('d MMM');
    return {
      'tokens': List<double>.filled(days.length, 0.0),
      'prescriptions': List<double>.filled(days.length, 0.0),
      'dispensary': List<double>.filled(days.length, 0.0),
      'labels': [for (final d in days) dfLabel.format(d)],
    };
  }

  static List<DateTime> _perfDays(String range, DateTime now) {
    int numDays = 7;
    if (range == '14d') numDays = 14;
    if (range == '30d') numDays = 30;
    if (range == 'month') numDays = now.day.clamp(1, 31);
    return [
      for (int i = numDays - 1; i >= 0; i--) DateTime(now.year, now.month, now.day).subtract(Duration(days: i)),
    ];
  }

  Future<Map<String, dynamic>> _countPerformanceData(
    String branchId,
    String range,
    String selectedCampFilter,
    List<Map<String, dynamic>>? extraRecords,
  ) async {
    final now = DateTime.now();
    int numDays = 7;
    if (range == '14d') numDays = 14;
    if (range == '30d') numDays = 30;
    if (range == 'month') numDays = now.day.clamp(1, 31);

    final days = <DateTime>[];
    for (int i = numDays - 1; i >= 0; i--) {
      days.add(DateTime(now.year, now.month, now.day).subtract(Duration(days: i)));
    }

    final tokensList = List<double>.filled(numDays, 0.0);
    final prescList = List<double>.filled(numDays, 0.0);
    final dispList = List<double>.filled(numDays, 0.0);

    final dfDdmmyy = DateFormat('ddMMyy');
    final dfYmd = DateFormat('yyyy-MM-dd');
    final dfLabel = DateFormat('d MMM');

    final dateIndexMap = <String, int>{};
    final labels = <String>[];
    for (int i = 0; i < days.length; i++) {
      dateIndexMap[dfDdmmyy.format(days[i])] = i;
      dateIndexMap[dfYmd.format(days[i])] = i;
      labels.add(dfLabel.format(days[i]));
    }

    final targetB = branchId.toLowerCase().trim();
    final seenSerials = <String>{};

    void processRecord(Map<dynamic, dynamic> val) {
      final b = (val['branchId'] ?? '').toString().toLowerCase().trim();
      if (targetB != 'all' && b.isNotEmpty && !b.contains(targetB) && !targetB.contains(b)) {
        return;
      }
      if (selectedCampFilter != 'all') {
        final matches = CampSessionService.matchesCamp(
          selectedCamp: selectedCampFilter,
          dispensaryId: val['dispensaryId']?.toString(),
          campId: val['campId']?.toString(),
          dispensaryTag: val['dispensaryTag']?.toString(),
          serial: (val['serial'] ?? val['tokenSerial'] ?? val['id'])?.toString(),
        );
        if (!matches) return;
      }

      final serial = (val['serial'] ?? val['tokenSerial'] ?? val['id'] ?? '').toString().trim().toUpperCase();
      if (serial.isNotEmpty) {
        // Serials are per-branch day counters: in the all-branches view the same
        // serial at two branches is two tokens.
        final dedupKey = (targetB == 'all' && b.isNotEmpty)
            ? '${LocalStorageService.sanitizeBranchId(b, fallback: b)}|$serial'
            : serial;
        if (!seenSerials.add(dedupKey)) return;
      }

      var dk = (val['dateKey'] ?? val['date'] ?? '').toString().trim();
      if (dk.contains('_')) {
        dk = dk.split('_')[0];
      }
      if (serial.isNotEmpty && (dk.isEmpty || dk.length != 6)) {
        final sdk = CampSessionService.getDateKeyFromSerial(serial);
        if (sdk.isNotEmpty) dk = sdk;
      }
      if (dk.length > 6) {
        try {
          final parsed = DateTime.tryParse(dk);
          if (parsed != null) {
            dk = dfDdmmyy.format(parsed);
          } else {
            final alt = DateFormat('dd-MM-yyyy').tryParse(dk) ??
                        DateFormat('dd/MM/yyyy').tryParse(dk) ??
                        DateFormat('dd MMM yyyy').tryParse(dk);
            if (alt != null) dk = dfDdmmyy.format(alt);
          }
        } catch (e, st) { logQuiet(e, st, 'branches#1'); }
      }
      if (dateIndexMap[dk] == null) {
        final tsStr = (val['dispensedAt'] ?? val['createdAt'] ?? val['timestamp'])?.toString();
        if (tsStr != null && tsStr.isNotEmpty) {
          final parsed = DateTime.tryParse(tsStr);
          if (parsed != null) {
            final altDk = dfDdmmyy.format(parsed);
            if (dateIndexMap.containsKey(altDk)) dk = altDk;
          }
        }
      }

      final idx = dateIndexMap[dk];
      if (idx != null && SerialBranch.fits(serial, targetB)) {
        tokensList[idx] += 1.0;
        final status = (val['status'] ?? '').toString().toLowerCase();
        final dStatus = (val['dispenseStatus'] ?? '').toString().toLowerCase();
        if (status == 'completed' || status == 'prescribed' || dStatus == 'dispensed' || val['dispensedAt'] != null) {
          prescList[idx] += 1.0;
        }
        if (dStatus == 'dispensed' || status == 'dispensed' || val['dispensedAt'] != null) {
          dispList[idx] += 1.0;
        }
      }
    }

    try {
      if (Hive.isBoxOpen(LocalStorageService.entriesBox)) {
        // Same records in the same order as before; a turn for the screen every ~6 ms.
        // (The chart covers at most the last 31 days, so the archive of visits older than
        // ~6 months is not read; a range reaching that far would read only its days.)
        final values = await DispensaryArchive.historyValuesInRange(LocalStorageService.entriesBox, days.first, days.last);
        final slice = Stopwatch()..start();
        for (var i = 0; i < values.length; i++) {
          final val = values[i];
          if (val is Map) processRecord(val);
          if (i % 512 == 511 && slice.elapsedMilliseconds >= 6) {
            await Future<void>.delayed(Duration.zero);
            if (!mounted) break;
            slice.reset();
          }
        }
      }
    } catch (e, st) { logQuiet(e, st, 'branches#2'); }

    if (extraRecords != null) {
      for (final val in extraRecords) {
        processRecord(val);
      }
    }

    return {
      'tokens': tokensList,
      'prescriptions': prescList,
      'dispensary': dispList,
      'labels': labels,
    };
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _deepSearchGen++;
    _perfGen++;
    _searchController.dispose();
    super.dispose();
  }

  void _showDateRangePicker(BuildContext context, RoleThemeData t) async {
    final currentRange = ref.read(branchDateRangeProvider);
    final initialDateRange = DateTimeRange(
      start: currentRange.start ?? DateTime.now(),
      end: currentRange.end ?? DateTime.now(),
    );

    // The app's own range calendar (one month at a time). Material's full-screen one built
    // every month since 2020 and was slow to open (user, 2026-12-11).
    final picked = await showGmwfDateRangePicker(
      context: context,
      firstDate: DateTime(2020),
      lastDate: DateTime.now(),
      initialDateRange: initialDateRange,
    );

    if (picked != null) {
      ref.read(branchDateRangeProvider.notifier).state = DateRange(
        start: picked.start,
        end: picked.end,
      );
      setState(() {});
    }
  }

  void _showFilterModal(BuildContext context, RoleThemeData t) {
    showModalBottomSheet(
      context: context,
      clipBehavior: Clip.antiAlias,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (context, setModalState) {
            final c = context.comfort;
            final sectionLabel = TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: c.textSecondary);
            final shiftFilter = ref.watch(branchShiftFilterProvider);
            final mDay = ref.watch(branchMultiDayFilterProvider);
            final mVisit = ref.watch(branchMultiVisitFilterProvider);

            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Header
                Container(
                  padding: const EdgeInsets.fromLTRB(20, 14, 12, 12),
                  decoration: BoxDecoration(
                    border: Border(bottom: BorderSide(color: c.border)),
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 32,
                        height: 32,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: c.brand.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Icon(Icons.filter_list_rounded, color: c.brand, size: 18),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          "Filter Records",
                          style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700, color: c.textPrimary),
                        ),
                      ),
                      TextButton(
                        onPressed: () {
                          ref.read(branchShiftFilterProvider.notifier).state = null;
                          ref.read(branchMultiDayFilterProvider.notifier).state = false;
                          ref.read(branchMultiVisitFilterProvider.notifier).state = false;
                          setState(() {
                            _hiddenTypes = <String>{};
                            _sortField = 'token';
                            _sortAscending = true;
                          });
                          setModalState(() {});
                        },
                        child: const Text("Reset All"),
                      ),
                    ],
                  ),
                ),
                // Body
                Flexible(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Queue type is the "Type" show / hide filter in the records toolbar.
                  Text("Sort Records", style: sectionLabel),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          value: _sortField,
                          style: TextStyle(fontSize: 13, color: c.textPrimary),
                          decoration: const InputDecoration(isDense: true),
                          items: const [
                            DropdownMenuItem(value: 'token', child: Text('Token number')),
                            DropdownMenuItem(value: 'name', child: Text('Patient name')),
                            DropdownMenuItem(value: 'status', child: Text('Status')),
                            DropdownMenuItem(value: 'type', child: Text('Queue type')),
                            DropdownMenuItem(value: 'facility', child: Text('Facility')),
                          ],
                          onChanged: (value) {
                            if (value == null) return;
                            setState(() {
                              _sortField = value;
                            });
                            setModalState(() {});
                          },
                        ),
                      ),
                      const SizedBox(width: 10),
                      IconButton(
                        tooltip: _sortAscending ? 'Ascending' : 'Descending',
                        onPressed: () {
                          setState(() {
                            _sortAscending = !_sortAscending;
                          });
                          setModalState(() {});
                        },
                        icon: Icon(_sortAscending ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded, color: c.textSecondary),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Text("Shift", style: sectionLabel),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    children: [
                      _buildModalChip("All Shifts", shiftFilter == null, () {
                        ref.read(branchShiftFilterProvider.notifier).state = null;
                        setModalState(() {});
                        setState(() {});
                      }),
                      _buildModalChip("Morning", shiftFilter == 'morning', () {
                        ref.read(branchShiftFilterProvider.notifier).state = 'morning';
                        setModalState(() {});
                        setState(() {});
                      }),
                      _buildModalChip("Evening", shiftFilter == 'evening', () {
                        ref.read(branchShiftFilterProvider.notifier).state = 'evening';
                        setModalState(() {});
                        setState(() {});
                      }),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(
                        child: FilterChip(
                          label: const Text("Multi-Day Course"),
                          selected: mDay,
                          onSelected: (val) {
                            ref.read(branchMultiDayFilterProvider.notifier).state = val;
                            setModalState(() {});
                            setState(() {});
                          },
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: FilterChip(
                          label: const Text("Frequent Visits (2+)"),
                          selected: mVisit,
                          onSelected: (val) {
                            ref.read(branchMultiVisitFilterProvider.notifier).state = val;
                            setModalState(() {});
                            setState(() {});
                          },
                        ),
                      ),
                    ],
                  ),
                ],
              ),
                  ),
                ),
                // Footer
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                  decoration: BoxDecoration(
                    border: Border(top: BorderSide(color: c.border)),
                  ),
                  child: Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: FilledButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: const Text("Apply Filters"),
                    ),
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }

  // Colours come from the app theme's chip style.
  Widget _buildModalChip(String label, bool isSelected, VoidCallback onTap) {
    return ChoiceChip(
      label: Text(label),
      selected: isSelected,
      onSelected: (_) => onTap(),
    );
  }

  bool get _isSupervisorUser {
    final role = LocalStorageService.getActiveUserRole().toLowerCase().trim();
    return role.contains('supervisor') || widget.isManager == true;
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return ValueListenableBuilder<Box>(
      valueListenable: UserThemeService.listenable(),
      builder: (context, _, child) {
        final t = RoleThemeScope.dataOf(context);
        final branchesAsync = ref.watch(branchesListProvider);

        return Scaffold(
          backgroundColor: c.background,
          body: branchesAsync.when(
            loading: () => const GmwfLoading(message: 'Loading branches…', detail: 'Today''s figures for each branch come next.'),
            error: (e, _) => Center(child: Text('Error loading branches: $e', style: TextStyle(color: c.danger))),
            data: (branchMaps) {
              if (branchMaps.isEmpty) {
                return Center(
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Icon(Icons.store_rounded, size: 48, color: c.border),
                    const SizedBox(height: 16),
                    Text("No branches found", style: TextStyle(color: c.textMuted, fontSize: 16)),
                    // Creating a branch: Chairman, or an HQ Manager the Chairman allowed (2026-12-04).
                    if (widget.showRegisterButton && BranchCreatePermission.canCreate()) ...[
                      const SizedBox(height: 16),
                      ElevatedButton.icon(
                        onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => BranchesRegister())),
                        icon: const Icon(Icons.add_business_rounded),
                        label: const Text("Register New Branch"),
                      ),
                    ],
                  ]),
                );
              }

              // Resolve active branch
              var activeId = (widget.branchId != null && widget.branchId!.isNotEmpty && widget.branchId != 'all')
                  ? widget.branchId
                  : _selectedBranchId;
              if (activeId == null || activeId.isEmpty) {
                if (widget.initialBranchId != null && widget.initialBranchId!.isNotEmpty) {
                  activeId = widget.initialBranchId;
                }
              }
              if (activeId == null || activeId.isEmpty) {
                final externalTabId = ref.watch(selectedBranchTabIdProvider);
                if (externalTabId != null && externalTabId.isNotEmpty) {
                  activeId = externalTabId;
                }
              }
              if (activeId == null || activeId.isEmpty) {
                final localActive = LocalStorageService.getActiveBranchId();
                if (localActive != null && localActive.isNotEmpty) {
                  activeId = localActive;
                }
              }
              if (activeId == null || activeId.isEmpty) {
                activeId = branchMaps.first['id'] as String;
              }

              final matchIdx = branchMaps.indexWhere((m) {
                final id = (m['id'] as String).toLowerCase().trim();
                final target = activeId!.toLowerCase().trim();
                return id == target || id.contains(target) || target.contains(id);
              });

              final currentBranch = matchIdx != -1
                  ? branchMaps[matchIdx]
                  : {'id': activeId, 'name': activeId.toUpperCase()};
              final branchId = currentBranch['id'] as String;
              _selectedBranchName = currentBranch['name'] as String;

              return LayoutBuilder(
                builder: (context, constraints) {
                  final isMobile = constraints.maxWidth < 650;
                  return SingleChildScrollView(
                    padding: EdgeInsets.symmetric(
                      horizontal: isMobile ? 12 : 24,
                      vertical: isMobile ? 14 : 20,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _buildHeader(context, t, branchMaps, branchId),
                        const SizedBox(height: Gsp.sp5),
                        _buildMetricsCards(context, t, branchId),
                        if (!_isSupervisorUser) ...[
                          const SizedBox(height: Gsp.sp4),
                          _buildMiddleSection(context, t, branchId),
                        ],
                        const SizedBox(height: Gsp.sp5),
                        // Own Consumer: records updates (every LAN message today) rebuild
                        // only this section, not the header, KPI cards and charts.
                        Consumer(
                          builder: (context, sectionRef, _) =>
                              _buildPatientRecordsSection(context, t, branchId, sectionRef),
                        ),
                        const SizedBox(height: 36),
                      ],
                    ),
                  );
                },
              );
            },
          ),
        );
      },
    );
  }

  // ───────────────────────────────────────────────────────────────────────────
  // Shared dashboard pieces (look only, 2026-12-05): one card shell, one
  // segmented control and one legend chip for the whole summary.
  // ───────────────────────────────────────────────────────────────────────────

  static final NumberFormat _fmtCount = NumberFormat('#,###');

  Widget _dashCard({required Widget child, EdgeInsetsGeometry padding = const EdgeInsets.all(Gsp.sp4)}) {
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: Gr.card,
        border: Border.all(color: c.border),
        boxShadow: [
          BoxShadow(color: Colors.black.withValues(alpha: 0.04), blurRadius: 12, offset: const Offset(0, 2)),
        ],
      ),
      child: child,
    );
  }

  /// Pill-shaped segmented control: (label, icon, active, onTap, tooltip).
  Widget _segmented(List<(String, IconData?, bool, VoidCallback, String?)> items) {
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: c.surfaceSunken,
        borderRadius: Gr.input,
        border: Border.all(color: c.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (label, icon, active, onTap, tip) in items)
            _segmentButton(label: label, icon: icon, active: active, onTap: onTap, tooltip: tip),
        ],
      ),
    );
  }

  Widget _segmentButton({
    required String label,
    IconData? icon,
    required bool active,
    required VoidCallback onTap,
    String? tooltip,
  }) {
    final fg = active ? c.textPrimary : c.textSecondary;
    final button = InkWell(
      onTap: onTap,
      borderRadius: Gr.button,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOutCubic,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: active ? c.surface : Colors.transparent,
          borderRadius: Gr.button,
          border: Border.all(color: active ? c.border : Colors.transparent),
          boxShadow: active
              ? [BoxShadow(color: Colors.black.withValues(alpha: 0.06), blurRadius: 4, offset: const Offset(0, 1))]
              : null,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 14, color: active ? c.brand : c.textMuted),
              const SizedBox(width: 5),
            ],
            Text(
              label,
              style: GText.label(fg).copyWith(fontWeight: active ? FontWeight.w700 : FontWeight.w500, letterSpacing: 0),
            ),
          ],
        ),
      ),
    );
    return tooltip == null ? button : Tooltip(message: tooltip, child: button);
  }

  Widget _legendChip(String label, int total, Color? color) {
    final tone = color ?? c.textSecondary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: color == null ? c.surfaceSunken : tone.withValues(alpha: 0.08),
        borderRadius: Gr.chip,
        border: Border.all(color: color == null ? c.border : tone.withValues(alpha: 0.22)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (color != null) ...[
            Container(width: 8, height: 8, decoration: BoxDecoration(color: tone, shape: BoxShape.circle)),
            const SizedBox(width: 6),
          ],
          Text(label, style: GText.caption(c.textSecondary).copyWith(fontWeight: FontWeight.w600)),
          const SizedBox(width: 6),
          Text(
            _fmtCount.format(total),
            key: ValueKey('legend-total-$label'),
            style: GText.label(c.textPrimary).copyWith(fontWeight: FontWeight.w700, letterSpacing: 0),
          ),
        ],
      ),
    );
  }

  // ───────────────────────────────────────────────────────────────────────────
  // 1. Top Header Bar
  // ───────────────────────────────────────────────────────────────────────────

  Widget _buildHeader(BuildContext context, RoleThemeData t, List<Map<String, dynamic>> branches, String currentBranchId) {
    final role = LocalStorageService.getActiveUserRole().toLowerCase().trim();
    final canSwitchBranches = widget.isManager != true ||
        role.contains('chairman') ||
        role.contains('hq manager') ||
      role.replaceAll(RegExp(r'[^a-z]'), '') == 'hqmanager' ||
        role.contains('global admin');
    final dateRange = ref.watch(branchDateRangeProvider);
    String dateRangeLabel = 'Today';
    if (dateRange.start != null && dateRange.end != null) {
      final df = DateFormat('dd MMM');
      dateRangeLabel = DateUtils.isSameDay(dateRange.start, dateRange.end)
          ? df.format(dateRange.start!)
          : '${df.format(dateRange.start!)} - ${df.format(dateRange.end!)}';
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final isNarrow = constraints.maxWidth < 1100;

        final titleBlock = Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: c.brand.withValues(alpha: 0.12),
                borderRadius: Gr.input,
                border: Border.all(color: c.brand.withValues(alpha: 0.22)),
              ),
              child: Icon(GIcons.branch, size: 20, color: c.brand),
            ),
            const SizedBox(width: Gsp.sp3),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          "$_selectedBranchName Overview",
                          style: (constraints.maxWidth < 650 ? GText.h2(c.textPrimary) : GText.h1(c.textPrimary))
                              .copyWith(fontWeight: FontWeight.w800),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (branches.length > 1 && canSwitchBranches) ...[
                        const SizedBox(width: Gsp.sp1),
                        PopupMenuButton<String>(
                          tooltip: 'Switch Branch',
                          position: PopupMenuPosition.under,
                          onSelected: (bId) {
                            setState(() {
                              _selectedBranchId = bId;
                            });
                            ref.read(selectedBranchTabIdProvider.notifier).state = bId;
                          },
                          itemBuilder: (ctx) => branches.map((b) => PopupMenuItem(
                            value: b['id'] as String,
                            child: Row(
                              children: [
                                Icon(
                                  GIcons.branch,
                                  size: 16,
                                  color: b['id'] == currentBranchId ? ctx.comfort.brand : ctx.comfort.textSecondary,
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  b['name'] as String,
                                  style: TextStyle(
                                    fontWeight: b['id'] == currentBranchId ? FontWeight.bold : FontWeight.normal,
                                    color: b['id'] == currentBranchId ? ctx.comfort.brand : ctx.comfort.textPrimary,
                                  ),
                                ),
                              ],
                            ),
                          )).toList(),
                          child: Container(
                            width: 28,
                            height: 28,
                            decoration: BoxDecoration(
                              color: c.surface,
                              borderRadius: Gr.button,
                              border: Border.all(color: c.border),
                            ),
                            child: Icon(GIcons.chevronDown, size: 18, color: c.textSecondary),
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    "Monitor performance and operations across all departments.",
                    style: GText.body2(c.textSecondary),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
          ],
        );

        if (!isNarrow) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(child: titleBlock),
              const SizedBox(width: Gsp.sp4),
              _buildHeaderActionButtons(context, t, dateRangeLabel, currentBranchId),
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            titleBlock,
            const SizedBox(height: Gsp.sp3),
            _buildHeaderActionButtons(context, t, dateRangeLabel, currentBranchId),
          ],
        );
      },
    );
  }

  Widget _buildHeaderActionButtons(BuildContext context, RoleThemeData t, String dateRangeLabel, String currentBranchId) {
    final range = ref.watch(branchDateRangeProvider);
    final now = DateTime.now();
    final todayStart = DateTime(now.year, now.month, now.day);
    final isToday = range.isToday || (range.start != null && range.start!.isAtSameMomentAs(todayStart) && range.end != null && range.end!.isAtSameMomentAs(todayStart));

    final sevenDaysAgo = todayStart.subtract(const Duration(days: 7));
    final is7Days = !isToday && range.start != null && range.start!.isAtSameMomentAs(sevenDaysAgo);

    final monthStart = DateTime(now.year, now.month, 1);
    final isThisMonth = !isToday && range.start != null && range.start!.isAtSameMomentAs(monthStart);

    final thirtyDaysAgo = todayStart.subtract(const Duration(days: 30));
    final is30Days = !isToday && !is7Days && !isThisMonth && range.start != null && range.start!.isAtSameMomentAs(thirtyDaysAgo);

    final allTimeStart = DateTime(2025, 1, 1);
    final isAllTime = !isToday && range.start != null && range.start!.isAtSameMomentAs(allTimeStart);

    final isCustom = !isToday && !is7Days && !isThisMonth && !is30Days && !isAllTime;

    void pick(DateRange r) {
      ref.read(branchDateRangeProvider.notifier).state = r;
      setState(() {});
    }

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      physics: const BouncingScrollPhysics(),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _segmented([
            ('Today', null, isToday, () => pick(const DateRange()), null),
            ('7 Days', null, is7Days, () => pick(DateRange(start: sevenDaysAgo, end: todayStart)), null),
            ('This Month', null, isThisMonth, () => pick(DateRange(start: monthStart, end: todayStart)), null),
            ('30 Days', null, is30Days, () => pick(DateRange(start: thirtyDaysAgo, end: todayStart)), null),
            ('All Time', null, isAllTime, () => pick(DateRange(start: allTimeStart, end: todayStart)), null),
          ]),
          const SizedBox(width: Gsp.sp2),
          // Custom Date Range Selector
          OutlinedButton.icon(
            onPressed: () => _showDateRangePicker(context, t),
            icon: Icon(GIcons.calendar, size: 15, color: isCustom ? c.brand : c.textSecondary),
            label: Text(
              isCustom ? dateRangeLabel : "Custom",
              style: GText.label(isCustom ? c.brand : c.textPrimary)
                  .copyWith(fontWeight: isCustom ? FontWeight.w700 : FontWeight.w600, letterSpacing: 0),
            ),
            style: OutlinedButton.styleFrom(
              backgroundColor: isCustom ? Color.alphaBlend(c.brand.withValues(alpha: 0.12), c.surface) : c.surface,
              side: BorderSide(color: isCustom ? c.brand.withValues(alpha: 0.6) : c.border),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              minimumSize: const Size(0, 36),
              shape: RoundedRectangleBorder(borderRadius: Gr.input),
            ),
          ),
          const SizedBox(width: Gsp.sp2),
          // Sync & Refresh Button
          IconButton(
            onPressed: () {
              DispensaryNotifier.clearFetchCache();
              ref.invalidate(dispensaryProvider(currentBranchId));
              ref.invalidate(serialsSummaryProvider(currentBranchId));
              ref.invalidate(branchesListProvider);
              AppToast.show(message: 'Refreshing $_selectedBranchName data from Firestore...', kind: GToastKind.success);
              setState(() {});
            },
            icon: Icon(GIcons.sync, size: 17, color: c.brand),
            tooltip: 'Sync & Refresh from Firestore',
            style: IconButton.styleFrom(
              backgroundColor: c.brand.withValues(alpha: 0.10),
              minimumSize: const Size(36, 36),
              shape: RoundedRectangleBorder(
                borderRadius: Gr.input,
                side: BorderSide(color: c.brand.withValues(alpha: 0.28)),
              ),
              padding: const EdgeInsets.all(8),
            ),
          ),
        ],
      ),
    );
  }

  // ───────────────────────────────────────────────────────────────────────────
  // 2. Top KPI Summary Cards (Tokens, Prescriptions, Dispensary, Peak Record, Collection)
  // ───────────────────────────────────────────────────────────────────────────

  Widget _buildMetricsCards(BuildContext context, RoleThemeData t, String branchId) {
    final summaryAsync = ref.watch(serialsSummaryProvider(branchId));
    final data = summaryAsync.value ?? {};

    final totalTokens = data['total'] ?? 0;
    final zakatTokens = data['v1'] ?? 0;
    final nonZakatTokens = data['v2'] ?? 0;
    final gmwfTokens = data['v3'] ?? 0;

    // Money = one day's fee x the days of medicine of each token (a 3-day Zakat visit is
    // Rs 60). Tokens x one day showed less than reception collected.
    final zakatAmount = data['v1_sub'] ?? 0;
    final nonZakatAmount = data['v2_sub'] ?? 0;
    final totalAmount = zakatAmount + nonZakatAmount;
    final fmtTotal = NumberFormat('#,###').format(totalAmount);
    final fmtZakat = NumberFormat('#,###').format(zakatAmount);
    final fmtNonZakat = NumberFormat('#,###').format(nonZakatAmount);

    final prescribed = data['presc_prescribed'] ?? 0;
    final waitingDoctor = data['presc_waiting'] ?? 0;

    final dispensed = data['disp_dispensed'] ?? 0;
    final pendingDisp = data['disp_pending'] ?? 0;

    final dateRange = ref.watch(branchDateRangeProvider);
    final now = DateTime.now();
    final isSingleDayToday = dateRange.start == null || (
      dateRange.start!.year == now.year &&
      dateRange.start!.month == now.month &&
      dateRange.start!.day == now.day &&
      (dateRange.end == null || (
        dateRange.end!.year == now.year &&
        dateRange.end!.month == now.month &&
        dateRange.end!.day == now.day
      ))
    );

    final periodLabel = () {
      if (isSingleDayToday) return 'Today';
      final f = DateFormat('dd-MM-yyyy');
      final from = dateRange.start!, to = dateRange.end ?? dateRange.start!;
      if (DateUtils.isSameDay(from, to)) return f.format(from);
      return '${DateFormat('dd-MM').format(from)} to ${DateFormat('dd-MM').format(to)}';
    }();

    final subFilter = ref.watch(branchSubDispensaryFilterProvider);
    final effCamp = (_selectedCampFilter != 'all' && _selectedCampFilter.isNotEmpty)
        ? _selectedCampFilter
        : (subFilter != null && subFilter.isNotEmpty && subFilter != 'all' ? subFilter : null);

    final records = BranchRecordService.getBranchRecords(
      branchId,
      campId: effCamp,
      todayCount: isSingleDayToday ? totalTokens : null,
    );
    final peakCount = records.peakRecord.count;
    final peakDate = records.peakRecord.dateFormatted.isNotEmpty
        ? records.peakRecord.dateFormatted
        : "No history";

    final peakTitle = (effCamp != null && effCamp.isNotEmpty && effCamp != 'all')
        ? "${CampSessionService.getCampLabel(effCamp)} Peak"
        : "${_selectedBranchName.isNotEmpty ? _selectedBranchName : 'Branch'} Peak";

    // Sparklines: the day figures the performance card already counted for this
    // branch (no extra counting here; none until that count has landed).
    final perf = (_cachedPerfData != null && (_cachedPerfKey ?? '').startsWith('$branchId|')) ? _cachedPerfData : null;
    List<double>? series(String key) {
      final v = perf?[key];
      return (v is List<double> && v.length >= 2) ? v : null;
    }

        return LayoutBuilder(
          builder: (context, constraints) {
            final c = context.comfort;
            final w = constraints.maxWidth;
            final cols = w >= 1180 ? 5 : (w >= 760 ? 3 : (w >= 460 ? 2 : 1));
            const gap = Gsp.sp3;
            final cardWidth = ((w - gap * (cols - 1)) / cols).floorToDouble();

            final tokensColor = c.chart1;
            final revenueColor = c.chart2;
            final prescColor = c.chart3;
            final dispColor = c.info;
            final peakColor = c.chart4;

            return Wrap(
              spacing: gap,
              runSpacing: gap,
              children: [
                SizedBox(
                  width: cardWidth,
                  child: _buildKpiCard(
                    title: "Total Tokens",
                    mainCount: NumberFormat('#,###').format(totalTokens),
                    trendText: periodLabel,
                    isPositiveTrend: true,
                    badgeColor: tokensColor,
                    badgeIcon: GIcons.token,
                    subItems: [
                      {'label': BranchLabels.isKarachiBranch(branchId) ? BranchLabels.karachiZakatLabel : 'Zakat (Rs 20)', 'val': NumberFormat('#,###').format(zakatTokens)},
                      {'label': BranchLabels.isKarachiBranch(branchId) ? BranchLabels.karachiNonZakatLabel : 'Non-Zakat (Rs 100)', 'val': NumberFormat('#,###').format(nonZakatTokens)},
                      {'label': 'GMWF (Free)', 'val': NumberFormat('#,###').format(gmwfTokens)},
                    ],
                    spark: series('tokens'),
                    t: t,
                  ),
                ),
                SizedBox(
                  width: cardWidth,
                  child: _buildKpiCard(
                    title: "Total Prescriptions",
                    mainCount: NumberFormat('#,###').format(prescribed),
                    trendText: periodLabel,
                    isPositiveTrend: true,
                    badgeColor: prescColor,
                    badgeIcon: GIcons.prescription,
                    subItems: [
                      {'label': 'Waiting', 'val': NumberFormat('#,###').format(waitingDoctor)},
                      {'label': 'Prescribed', 'val': NumberFormat('#,###').format(prescribed)},
                    ],
                    spark: series('prescriptions'),
                    t: t,
                  ),
                ),
                SizedBox(
                  width: cardWidth,
                  child: _buildKpiCard(
                    title: "Total Dispensary",
                    mainCount: NumberFormat('#,###').format(dispensed),
                    trendText: periodLabel,
                    isPositiveTrend: true,
                    badgeColor: dispColor,
                    badgeIcon: GIcons.pharmacy,
                    subItems: [
                      {'label': 'Pending', 'val': NumberFormat('#,###').format(pendingDisp)},
                      {'label': 'Dispensed', 'val': NumberFormat('#,###').format(dispensed)},
                    ],
                    spark: series('dispensary'),
                    t: t,
                  ),
                ),
                SizedBox(
                  width: cardWidth,
                  child: _buildKpiCard(
                    title: peakTitle,
                    mainCount: NumberFormat('#,###').format(peakCount),
                    trendText: records.isNewRecordToday ? "🔥 Record Broken Today!" : peakDate,
                    isPositiveTrend: true,
                    badgeColor: peakColor,
                    badgeIcon: GIcons.star,
                    subItems: [
                      {'label': 'Record Date', 'val': peakDate},
                      {'label': isSingleDayToday ? 'Today Dealt' : 'Tokens, $periodLabel', 'val': NumberFormat('#,###').format(totalTokens)},
                    ],
                    t: t,
                  ),
                ),
                SizedBox(
                  width: cardWidth,
                  child: _buildKpiCard(
                    title: "Total Token Collection",
                    mainCount: "PKR $fmtTotal",
                    trendText: "Revenue",
                    isPositiveTrend: true,
                    badgeColor: revenueColor,
                    badgeIcon: GIcons.money,
                    subItems: [
                      {'label': BranchLabels.text('Zakat Rec.', branchId), 'val': 'Rs $fmtZakat'},
                      {'label': BranchLabels.text('Non-Zakat Rec.', branchId), 'val': 'Rs $fmtNonZakat'},
                      {'label': 'Free Tokens', 'val': 'Rs 0'},
                    ],
                    t: t,
                  ),
                ),
              ],
            );
          },
        );
  }

  Widget _buildKpiCard({
    required String title,
    required String mainCount,
    required String trendText,
    required bool isPositiveTrend,
    required Color badgeColor,
    required IconData badgeIcon,
    required List<Map<String, String>> subItems,
    required RoleThemeData t,
    List<double>? spark,
  }) {
    // An arrow only for a real "+n% / -n%" text; "Today", "Revenue" or a date get a plain tag.
    final signed = trendText.startsWith('+') || trendText.startsWith('-');
    final trendColor = signed ? (isPositiveTrend ? c.success : c.danger) : badgeColor;

    return _dashCard(
      padding: const EdgeInsets.fromLTRB(Gsp.sp4, Gsp.sp3, Gsp.sp4, Gsp.sp3),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Container(
                width: 28,
                height: 28,
                decoration: BoxDecoration(
                  color: badgeColor.withValues(alpha: 0.14),
                  borderRadius: Gr.button,
                ),
                child: Icon(badgeIcon, color: badgeColor, size: 15),
              ),
              const SizedBox(width: Gsp.sp2),
              Expanded(
                child: Text(
                  title,
                  style: GText.label(c.textSecondary).copyWith(letterSpacing: 0),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (trendText.isNotEmpty) ...[
                const SizedBox(width: 6),
                Flexible(
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: trendColor.withValues(alpha: 0.12),
                      borderRadius: Gr.chip,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (signed) ...[
                          Icon(
                            isPositiveTrend ? GIcons.trendUp : GIcons.trendDown,
                            size: 11,
                            color: trendColor,
                          ),
                          const SizedBox(width: 3),
                        ],
                        Flexible(
                          child: Text(
                            trendText,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: GText.micro(trendColor).copyWith(letterSpacing: 0, fontWeight: FontWeight.w700),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: Gsp.sp2),
          SizedBox(
            height: 34,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: AlignmentDirectional.centerStart,
                    child: Text(
                      mainCount,
                      style: GText.statLg(c.textPrimary).copyWith(fontSize: 26, fontWeight: FontWeight.w800, height: 1.1),
                    ),
                  ),
                ),
                if (spark != null) ...[
                  const SizedBox(width: Gsp.sp2),
                  Tooltip(
                    message: 'Last ${spark.length} days',
                    child: SizedBox(
                      width: 76,
                      height: 30,
                      child: CustomPaint(painter: _SparklinePainter(spark, badgeColor)),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: Gsp.sp3),
          Container(
            padding: const EdgeInsets.only(top: Gsp.sp2),
            decoration: BoxDecoration(border: Border(top: BorderSide(color: c.border))),
            child: Row(
              children: [
                for (var i = 0; i < subItems.length; i++) ...[
                  if (i > 0) Container(width: 1, height: 22, color: c.border, margin: const EdgeInsets.symmetric(horizontal: 6)),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          subItems[i]['label'] ?? '',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: GText.micro(c.textMuted).copyWith(letterSpacing: 0, fontWeight: FontWeight.w500),
                        ),
                        const SizedBox(height: 1),
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: AlignmentDirectional.centerStart,
                          child: Text(
                            subItems[i]['val'] ?? '0',
                            style: GText.label(c.textPrimary).copyWith(fontWeight: FontWeight.w700, letterSpacing: 0),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ───────────────────────────────────────────────────────────────────────────
  // 3. Middle Section (Performance Overview chart & Token Mix / Pipeline)
  // ───────────────────────────────────────────────────────────────────────────

  Widget _buildMiddleSection(BuildContext context, RoleThemeData t, String branchId) {
    return LayoutBuilder(
      builder: (context, constraints) {
        // Own Consumer: a records update rebuilds only this card, not the whole page.
        final perfCard = Consumer(
          builder: (context, cardRef, _) => _buildPerformanceChartCard(context, t, branchId, cardRef),
        );
        final mixCard = _buildTokenMixAndPipelineCard(context, t, branchId);
        if (constraints.maxWidth >= 980) {
          // One fixed height for both cards: the chart fills its card and the
          // two cards always line up (no IntrinsicHeight measuring pass).
          final mixWidth = (constraints.maxWidth * 0.32).clamp(320.0, 440.0);
          return SizedBox(
            height: 420,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: perfCard),
                const SizedBox(width: Gsp.sp4),
                SizedBox(width: mixWidth, child: mixCard),
              ],
            ),
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Taller on phones: controls, legend, the gaps strip and the figures
            // line wrap onto more rows there.
            SizedBox(height: constraints.maxWidth < 650 ? 580 : 440, child: perfCard),
            const SizedBox(height: Gsp.sp4),
            mixCard,
          ],
        );
      },
    );
  }

  /// A round axis top and step for counts (1, 2, 5 × 10ⁿ), with a little room
  /// above the highest point for the hover dot.
  static (double, double) _niceAxis(double rawMax) {
    if (rawMax <= 0) return (4, 1);
    final rough = rawMax / 4;
    final mag = math.pow(10, (math.log(rough) / math.ln10).floor()).toDouble();
    final n = rough / mag;
    final nice = n <= 1 ? 1.0 : (n <= 2 ? 2.0 : (n <= 5 ? 5.0 : 10.0));
    var interval = nice * mag;
    if (interval < 1) interval = 1;
    var top = (rawMax / interval).ceil() * interval;
    if (top - rawMax < interval * 0.15) top += interval;
    return (top, interval);
  }

  static String _compactCount(double v) {
    if (v >= 1000) {
      final k = v / 1000;
      return '${k == k.roundToDouble() ? k.toInt() : k.toStringAsFixed(1)}k';
    }
    return v.toInt().toString();
  }

  Widget _buildPerformanceChartCard(BuildContext context, RoleThemeData t, String branchId, WidgetRef cardRef) {
    final dispState = cardRef.watch(dispensaryProvider(branchId));
    final perfData = _computeRealPerformanceData(branchId, _chartRange, extraRecords: dispState.records);
    final tokensData = (perfData['tokens'] as List<double>?) ?? [];
    final prescData = (perfData['prescriptions'] as List<double>?) ?? [];
    final dispData = (perfData['dispensary'] as List<double>?) ?? [];
    final labels = (perfData['labels'] as List<String>?) ?? [];

    final tokensTotal = tokensData.fold<double>(0.0, (a, b) => a + b).toInt();
    final prescTotal = prescData.fold<double>(0.0, (a, b) => a + b).toInt();
    final dispTotal = dispData.fold<double>(0.0, (a, b) => a + b).toInt();

    final c = context.comfort;
    // Three clearly different colours (user, 2026-12-05: two blues could not be
    // told apart): brand green, blue, gold.
    final tokensColor = c.chart1;
    final prescColor = c.chart3;
    final dispColor = c.chart2;
    final gaps = PerfGaps.of(tokensData, prescData, dispData);

    double rawMax = 0;
    for (final v in [...tokensData, ...prescData, ...dispData]) {
      if (v > rawMax) rawMax = v;
    }
    final (maxY, interval) = _niceAxis(rawMax);
    final counting = _perfComputingKey != null;

    final subtitle = _selectedCampFilter == 'haji'
        ? 'Haji Camp Dispensary Data'
        : (_selectedCampFilter == 'saddar' ? 'Saddar Dispensary Data' : 'Collective Branch Performance');

    final modeControl = _segmented([
      ('Bars', GIcons.chart, _showBarChart, () => setState(() => _showBarChart = true), 'Bars per day'),
      ('Trend', GIcons.trendUp, !_showBarChart, () => setState(() => _showBarChart = false), 'Straight lines'),
    ]);
    final rangeControl = _segmented([
      ('7D', null, _chartRange == '7d', () => setState(() => _chartRange = '7d'), 'Last 7 Days'),
      ('14D', null, _chartRange == '14d', () => setState(() => _chartRange = '14d'), 'Last 14 Days'),
      ('30D', null, _chartRange == '30d', () => setState(() => _chartRange = '30d'), 'Last 30 Days'),
      ('Month', null, _chartRange == 'month', () => setState(() => _chartRange = 'month'), 'This Month'),
    ]);

    final titleBlock = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                'Performance Overview',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: GText.h3(c.textPrimary).copyWith(fontWeight: FontWeight.w700),
              ),
            ),
            if (counting) ...[
              const SizedBox(width: Gsp.sp2),
              SizedBox(
                width: 12,
                height: 12,
                child: CircularProgressIndicator(strokeWidth: 1.6, color: c.textMuted),
              ),
            ],
          ],
        ),
        const SizedBox(height: 2),
        Text(subtitle, style: GText.caption(c.brand).copyWith(fontWeight: FontWeight.w600)),
      ],
    );

    return _dashCard(
      padding: const EdgeInsets.fromLTRB(Gsp.sp5, Gsp.sp4, Gsp.sp5, Gsp.sp3),
      child: LayoutBuilder(
        builder: (context, box) {
          final stackHeader = box.maxWidth < 640;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (stackHeader) ...[
                titleBlock,
                const SizedBox(height: Gsp.sp3),
                Wrap(spacing: Gsp.sp2, runSpacing: Gsp.sp2, children: [modeControl, rangeControl]),
              ] else
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: titleBlock),
                    const SizedBox(width: Gsp.sp3),
                    modeControl,
                    const SizedBox(width: Gsp.sp2),
                    rangeControl,
                  ],
                ),
              const SizedBox(height: Gsp.sp3),
              Wrap(
                spacing: Gsp.sp2,
                runSpacing: Gsp.sp2,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  _legendChip('Tokens', tokensTotal, tokensColor),
                  _legendChip('Prescriptions', prescTotal, prescColor),
                  _legendChip('Dispensed', dispTotal, dispColor),
                ],
              ),
              const SizedBox(height: Gsp.sp3),
              Expanded(
                child: tokensData.isEmpty
                    ? Center(child: Text('No chart data for this period', style: GText.body2(c.textSecondary)))
                    : (_showBarChart
                        ? GmwfGroupedBarChart(
                            labels: labels,
                            series: [
                              GmwfBarSeries('Tokens', tokensData, tokensColor),
                              GmwfBarSeries('Prescriptions', prescData, prescColor),
                              GmwfBarSeries('Dispensed', dispData, dispColor),
                            ],
                            markers: [for (final s in gaps.dayShortfall) s > 0 ? '−$s' : null],
                            markerColor: c.warning,
                            detailNote: (i) {
                              final s = i < gaps.dayShortfall.length ? gaps.dayShortfall[i] : 0;
                              return s > 0 ? '$s not dispensed' : null;
                            },
                          )
                        : _buildFlLineChart(t, labels, tokensData, prescData, dispData, tokensColor, prescColor, dispColor, maxY, interval)),
              ),
              if (tokensData.isNotEmpty) ...[
                const SizedBox(height: Gsp.sp2),
                _perfGapsStrip(gaps),
              ],
            ],
          );
        },
      ),
    );
  }

  /// Shared axes / grid for both chart modes.
  FlTitlesData _chartTitles(List<String> labels, double interval) {
    final step = labels.length <= 8 ? 1 : (labels.length / 7).ceil();
    return FlTitlesData(
      topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
      rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
      leftTitles: AxisTitles(
        sideTitles: SideTitles(
          showTitles: true,
          reservedSize: 36,
          interval: interval,
          getTitlesWidget: (val, meta) {
            if (val % 1 != 0) return const SizedBox.shrink();
            return SideTitleWidget(
              meta: meta,
              space: 8,
              child: Text(
                _compactCount(val),
                style: GText.micro(c.textMuted).copyWith(fontWeight: FontWeight.w500, letterSpacing: 0),
              ),
            );
          },
        ),
      ),
      bottomTitles: AxisTitles(
        sideTitles: SideTitles(
          showTitles: true,
          reservedSize: 26,
          interval: 1,
          getTitlesWidget: (val, meta) {
            final i = val.round();
            if ((val - i).abs() > 0.01 || i < 0 || i >= labels.length || i % step != 0) return const SizedBox.shrink();
            return SideTitleWidget(
              meta: meta,
              space: 8,
              child: Text(
                labels[i],
                style: GText.micro(c.textSecondary).copyWith(fontWeight: FontWeight.w500, letterSpacing: 0),
              ),
            );
          },
        ),
      ),
    );
  }

  FlGridData _chartGrid(double interval) => FlGridData(
        show: true,
        drawVerticalLine: false,
        horizontalInterval: interval,
        getDrawingHorizontalLine: (_) => FlLine(color: c.border.withValues(alpha: 0.8), strokeWidth: 1, dashArray: const [3, 5]),
      );

  /// One line of the hover card: coloured dot, series name, value.
  List<TextSpan> _tooltipLine(String name, double value, Color color, {bool last = true}) => [
        TextSpan(text: '●  ', style: TextStyle(color: color, fontSize: 11, height: 1.6)),
        TextSpan(text: '$name  ', style: TextStyle(color: c.textSecondary, fontSize: 11.5, fontWeight: FontWeight.w500, height: 1.6)),
        TextSpan(text: _fmtCount.format(value.toInt()), style: TextStyle(color: c.textPrimary, fontSize: 11.5, fontWeight: FontWeight.w800, height: 1.6)),
        if (!last) const TextSpan(text: '\n'),
      ];

  TextStyle get _tooltipHeader => TextStyle(color: c.textPrimary, fontSize: 11.5, fontWeight: FontWeight.w700, height: 1.4);

  Widget _buildFlLineChart(
    RoleThemeData t,
    List<String> labels,
    List<double> tokensData,
    List<double> prescData,
    List<double> dispData,
    Color tokensColor,
    Color prescColor,
    Color dispColor,
    double maxY,
    double interval,
  ) {
    const names = ['Tokens', 'Prescriptions', 'Dispensed'];

    // Straight lines in three distinct colours: no smoothing, no shaded area,
    // no dashes, no point labels (user, 2026-12-05: the curves hid the gaps).
    LineChartBarData series(List<double> data, Color color) {
      return LineChartBarData(
        spots: [for (var i = 0; i < data.length; i++) FlSpot(i.toDouble(), data[i])],
        isCurved: false,
        isStrokeCapRound: true,
        color: color,
        barWidth: 2.4,
        dotData: const FlDotData(show: false),
        belowBarData: BarAreaData(show: false),
      );
    }

    return LineChart(
      LineChartData(
        minX: 0,
        maxX: math.max(1, labels.length - 1).toDouble(),
        minY: 0,
        maxY: maxY,
        gridData: _chartGrid(interval),
        borderData: FlBorderData(show: true, border: Border(bottom: BorderSide(color: c.border))),
        titlesData: _chartTitles(labels, interval),
        lineTouchData: LineTouchData(
          getTouchedSpotIndicator: (bar, indexes) => indexes
              .map((_) => TouchedSpotIndicatorData(
                    FlLine(color: c.textMuted.withValues(alpha: 0.45), strokeWidth: 1, dashArray: const [3, 3]),
                    FlDotData(
                      show: true,
                      getDotPainter: (spot, percent, b, index) => FlDotCirclePainter(
                        radius: 4.5,
                        color: b.color ?? c.brand,
                        strokeWidth: 2.5,
                        strokeColor: c.surface,
                      ),
                    ),
                  ))
              .toList(),
          touchTooltipData: LineTouchTooltipData(
            getTooltipColor: (_) => c.surfaceRaised,
            tooltipBorder: BorderSide(color: c.border),
            tooltipBorderRadius: Gr.input,
            tooltipPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            tooltipMargin: 14,
            maxContentWidth: 200,
            fitInsideHorizontally: true,
            fitInsideVertically: true,
            getTooltipItems: (spots) {
              return [
                for (var k = 0; k < spots.length; k++)
                  LineTooltipItem(
                    k == 0 ? '${labels.isEmpty ? '' : labels[spots[k].x.round().clamp(0, labels.length - 1)]}\n' : '',
                    _tooltipHeader,
                    textAlign: TextAlign.start,
                    children: _tooltipLine(
                      names[spots[k].barIndex.clamp(0, 2)],
                      spots[k].y,
                      spots[k].bar.color ?? c.textPrimary,
                    ),
                  ),
              ];
            },
          ),
        ),
        lineBarsData: [
          series(tokensData, tokensColor),
          series(prescData, prescColor),
          series(dispData, dispColor),
        ],
      ),
      duration: Duration.zero,
    );
  }

  /// The differences, in words: what the bars are for (user, 2026-12-05).
  Widget _perfGapsStrip(PerfGaps gaps) {
    Widget item(String label, int value) => Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('$label: ', style: GText.caption(c.textSecondary)),
            Text(
              _fmtCount.format(value),
              key: ValueKey('perf-gap-$label'),
              style: GText.caption(c.textPrimary).copyWith(fontWeight: FontWeight.w800),
            ),
          ],
        );
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: 6),
      decoration: BoxDecoration(color: c.surfaceSunken, borderRadius: Gr.input),
      child: Wrap(
        spacing: Gsp.sp4,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text('GAPS', style: GText.overline(c.textMuted)),
          item('Tokens without prescription', gaps.tokensWithoutPrescription),
          item('Prescriptions not dispensed', gaps.prescriptionsNotDispensed),
          if (_showBarChart && gaps.flaggedDays > 0)
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                  decoration: BoxDecoration(color: c.warning.withValues(alpha: 0.15), borderRadius: Gr.chip),
                  child: Text('−n', style: GText.micro(c.warning).copyWith(fontWeight: FontWeight.w800, letterSpacing: 0)),
                ),
                const SizedBox(width: 5),
                Text('= day with many not dispensed', style: GText.caption(c.textMuted)),
              ],
            ),
        ],
      ),
    );
  }

  Widget _buildTokenMixAndPipelineCard(BuildContext context, RoleThemeData t, String branchId) {
    final data = ref.watch(serialsSummaryProvider(branchId)).value ?? {};
    final total = data['total'] ?? 0;
    final zakat = data['v1'] ?? 0;
    final nonZakat = data['v2'] ?? 0;
    final gmwf = data['v3'] ?? 0;
    final prescribed = data['presc_prescribed'] ?? 0;
    final waiting = data['presc_waiting'] ?? 0;
    final dispensed = data['disp_dispensed'] ?? 0;
    final pendingDisp = data['disp_pending'] ?? 0;

    final c = context.comfort;
    final zakatColor = c.chart1;
    final nonZakatColor = c.chart2;
    final gmwfColor = c.chart3;
    final dispColor = c.info;
    final warnColor = c.chart4;

    final hasMix = total > 0;
    final prescPct = total > 0 ? (prescribed / total).clamp(0.0, 1.0) : 0.0;
    final dispPct = total > 0 ? (dispensed / total).clamp(0.0, 1.0) : 0.0;
    final queueCount = waiting + pendingDisp;
    final queuePct = total > 0 ? (queueCount / total).clamp(0.0, 1.0) : 0.0;

    Widget donut(double size) {
      // Ring and hole are worked out from the space given, so the ring always
      // fits inside its box (it was cut off at the top before).
      final ring = (size * 0.13).clamp(10.0, 26.0);
      final hole = math.max(0.0, size / 2 - ring - 2);
      return SizedBox.square(
        dimension: size,
        child: Stack(
          alignment: Alignment.center,
          children: [
            PieChart(
              PieChartData(
                startDegreeOffset: -90,
                centerSpaceRadius: hole,
                sectionsSpace: hasMix ? 2 : 0,
                pieTouchData: PieTouchData(enabled: false),
                borderData: FlBorderData(show: false),
                sections: hasMix
                    ? [
                        if (zakat > 0) PieChartSectionData(value: zakat.toDouble(), color: zakatColor, radius: ring, showTitle: false),
                        if (nonZakat > 0) PieChartSectionData(value: nonZakat.toDouble(), color: nonZakatColor, radius: ring, showTitle: false),
                        if (gmwf > 0) PieChartSectionData(value: gmwf.toDouble(), color: gmwfColor, radius: ring, showTitle: false),
                      ]
                    : [PieChartSectionData(value: 1, color: c.border, radius: ring, showTitle: false)],
              ),
            ),
            Padding(
              padding: EdgeInsets.all(ring + 6),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      NumberFormat('#,###').format(total),
                      style: GText.statLg(c.textPrimary).copyWith(fontSize: (size * 0.15).clamp(16.0, 28.0), fontWeight: FontWeight.w800),
                    ),
                  ),
                  Text('tokens', style: GText.caption(c.textMuted)),
                ],
              ),
            ),
          ],
        ),
      );
    }

    final chips = Wrap(
      spacing: 6,
      runSpacing: 6,
      alignment: WrapAlignment.center,
      children: [
        _mixPillChip(t, BranchLabels.zakat(branchId), zakat, zakatColor),
        _mixPillChip(t, BranchLabels.nonZakat(branchId), nonZakat, nonZakatColor),
        _mixPillChip(t, 'Free', gmwf, gmwfColor),
      ],
    );

    final pipeline = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text('PIPELINE', style: GText.overline(c.textMuted)),
        const SizedBox(height: Gsp.sp2),
        _pipelineProgressRow(t, 'Doctor Prescribed', prescribed, total, prescPct, gmwfColor),
        const SizedBox(height: Gsp.sp3),
        _pipelineProgressRow(t, 'Medicine Dispensed', dispensed, total, dispPct, dispColor),
        const SizedBox(height: Gsp.sp3),
        _pipelineProgressRow(t, 'Active Queue (Wait + Disp)', queueCount, total, queuePct, warnColor),
      ],
    );

    final header = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text('Token Mix & Pipeline', style: GText.h3(c.textPrimary).copyWith(fontWeight: FontWeight.w700)),
        const SizedBox(height: 2),
        Text('Category split & stage completion', style: GText.caption(c.textSecondary).copyWith(fontWeight: FontWeight.w600)),
      ],
    );

    return _dashCard(
      padding: const EdgeInsets.fromLTRB(Gsp.sp5, Gsp.sp4, Gsp.sp5, Gsp.sp4),
      child: LayoutBuilder(
        builder: (context, box) {
          if (box.hasBoundedHeight) {
            // Beside the chart: same height as the chart card, the donut takes the
            // room left over and stays a full circle.
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                header,
                const SizedBox(height: Gsp.sp3),
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, b) {
                      final s = math.min(math.min(b.maxWidth, b.maxHeight), 210.0);
                      if (s < 56) return const SizedBox.shrink();
                      return Center(child: donut(s));
                    },
                  ),
                ),
                const SizedBox(height: Gsp.sp3),
                chips,
                const SizedBox(height: Gsp.sp4),
                Divider(height: 1, color: c.border),
                const SizedBox(height: Gsp.sp3),
                pipeline,
              ],
            );
          }
          if (box.maxWidth >= 560) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                header,
                const SizedBox(height: Gsp.sp4),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    SizedBox(
                      width: 220,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [donut(160), const SizedBox(height: Gsp.sp3), chips],
                      ),
                    ),
                    const SizedBox(width: Gsp.sp6),
                    Expanded(child: pipeline),
                  ],
                ),
              ],
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              header,
              const SizedBox(height: Gsp.sp4),
              Center(child: donut(160)),
              const SizedBox(height: Gsp.sp3),
              chips,
              const SizedBox(height: Gsp.sp4),
              Divider(height: 1, color: c.border),
              const SizedBox(height: Gsp.sp3),
              pipeline,
            ],
          );
        },
      ),
    );
  }

  Widget _mixPillChip(RoleThemeData t, String label, int count, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: Gr.chip,
        border: Border.all(color: color.withValues(alpha: 0.22)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(width: 8, height: 8, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
          const SizedBox(width: 6),
          Text(label, style: GText.caption(c.textSecondary).copyWith(fontWeight: FontWeight.w600)),
          const SizedBox(width: 6),
          Text(_fmtCount.format(count), style: GText.caption(c.textPrimary).copyWith(fontWeight: FontWeight.w800)),
        ],
      ),
    );
  }

  Widget _pipelineProgressRow(RoleThemeData t, String label, int count, int total, double pct, Color color) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(2)),
            ),
            const SizedBox(width: Gsp.sp2),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: GText.caption(c.textSecondary).copyWith(fontWeight: FontWeight.w600),
              ),
            ),
            Text('$count / $total', style: GText.label(c.textPrimary).copyWith(letterSpacing: 0)),
            const SizedBox(width: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
              decoration: BoxDecoration(color: color.withValues(alpha: 0.12), borderRadius: Gr.chip),
              child: Text(
                '${(pct * 100).round()}%',
                style: GText.micro(color).copyWith(fontWeight: FontWeight.w700, letterSpacing: 0),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        ClipRRect(
          borderRadius: Gr.chip,
          child: SizedBox(
            height: 6,
            child: Stack(
              fit: StackFit.expand,
              children: [
                ColoredBox(color: c.surfaceSunken),
                FractionallySizedBox(
                  alignment: AlignmentDirectional.centerStart,
                  widthFactor: pct,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: Gr.chip,
                      gradient: LinearGradient(colors: [color.withValues(alpha: 0.65), color]),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }



  // ───────────────────────────────────────────────────────────────────────────
  // 4. All Branch Patient Records (Office ERP kit, 2026-12-03)
  //    Status tabs with counts · toolbar (search, facility, token, type, Filters)
  //    · dense sortable paged table · record panel on the right (bottom sheet on
  //    narrow screens). The records provider shows this PC's records at once and
  //    refreshes from the cloud in the background; rows, counts and filters are
  //    worked out once per change (not in every build), and the whole-history
  //    search runs once per query, a slice at a time.
  // ───────────────────────────────────────────────────────────────────────────

  static bool _isVitalsRecord(Map<String, dynamic> p) =>
      p['isVitalsOnly'] == true ||
      p['vitalsOnly'] == true ||
      (p['visitReason']?.toString().toLowerCase().contains('vitals') ?? false);

  /// The "Type" show / hide bucket of a record (same field the old type filter read).
  static String _typeBucket(Map<String, dynamic> p) {
    final t = p['type']?.toString().toLowerCase();
    return (t == 'zakat' || t == 'non-zakat' || t == 'gmwf') ? t! : 'other';
  }

  /// Search box: the list follows 250 ms after the last key.
  void _onRecordsSearchChanged(String raw) {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 250), () {
      if (!mounted) return;
      final q = raw.trim();
      if (q == _searchQuery) return;
      setState(() {
        _searchQuery = q;
      });
    });
  }

  /// Looks through this PC's whole token history for [query] — the same matching
  /// the old in-build scan did — a slice at a time, once per query and branch.
  Future<void> _runDeepSearch(String query, String branchId) async {
    final gen = ++_deepSearchGen;
    final forKey = '$branchId|$query';
    if (query.isEmpty || !Hive.isBoxOpen(LocalStorageService.entriesBox)) {
      if (!mounted) return;
      setState(() {
        _deepSearchHits = const [];
        _deepSearchFor = forKey;
        _deepSearching = false;
      });
      return;
    }
    if (mounted) setState(() => _deepSearching = true);
    final q = query.toLowerCase().trim();
    final qClean = q.replaceAll('-', '').replaceAll(' ', '');
    // Main box (in memory), then the archived tokens whose index line (name, serial, CNIC,
    // phone, key) holds the query: only those are read from disk. Same checks below.
    final mainBox = Hive.box(LocalStorageService.entriesBox);
    final keys = <dynamic>[...mainBox.keys];
    final values = <dynamic>[for (final k in keys) mainBox.get(k)];
    // Under 3 letters / digits only the recent (main box) records are searched; the screen says so.
    final archivedHits = await DispensaryArchive.searchArchivedByText(LocalStorageService.entriesBox, query);
    if (!mounted || gen != _deepSearchGen) return;
    for (final e in archivedHits) {
      keys.add(e.key);
      values.add(e.value);
    }
    final normBranch = branchId.toLowerCase().trim();
    final hits = <(String, Map<String, dynamic>)>[];
    final slice = Stopwatch()..start();
    final n = keys.length < values.length ? keys.length : values.length;
    for (var i = 0; i < n; i++) {
      final val = values[i];
      if (val is Map) {
        final k = keys[i];
        final b = (val['branchId'] ?? '').toString().toLowerCase().trim();
        final matchBranch = normBranch == 'all' || normBranch.isEmpty || b == normBranch || b.isEmpty;
        if (matchBranch) {
          final name = (val['patientName'] ?? val['name'] ?? '').toString().toLowerCase();
          final serial = (val['serial'] ?? val['tokenSerial'] ?? val['id'] ?? k).toString().toLowerCase();
          final cnic = (val['displayCnic'] ?? val['cnic'] ?? val['patientCnic'] ?? val['guardianCnic'] ?? '')
              .toString()
              .replaceAll('-', '')
              .replaceAll(' ', '');
          final phone = (val['phone'] ?? val['patientPhone'] ?? '').toString().replaceAll('-', '').replaceAll(' ', '');
          if (name.contains(q) || serial.contains(q) || (qClean.isNotEmpty && (cnic.contains(qClean) || phone.contains(qClean)))) {
            final d = Map<String, dynamic>.from(val);
            final upperSerial = (d['serial'] ?? d['tokenSerial'] ?? d['id'] ?? k).toString().toUpperCase().trim();
            d['name'] = d['patientName'] ?? d['name'] ?? 'Unknown';
            final dk = d['dateKey']?.toString() ?? '';
            if (dk.length == 6) {
              try {
                d['dispenseDate'] = DateFormat('dd-MM-yyyy').format(LocalStorageService.parseDdMMyy(dk));
              } catch (_) {
                d['dispenseDate'] = dk;
              }
            } else {
              d['dispenseDate'] = d['date']?.toString() ?? dk;
            }
            d['type'] = (d['queueType'] ?? d['type'] ?? 'zakat').toString().toLowerCase();
            hits.add((upperSerial, d));
          }
        }
      }
      if (i % 512 == 511 && slice.elapsedMilliseconds >= 6) {
        await Future<void>.delayed(Duration.zero);
        if (!mounted || gen != _deepSearchGen) return;
        slice.reset();
      }
    }
    if (!mounted || gen != _deepSearchGen) return;
    setState(() {
      _deepSearchHits = hits;
      _deepSearchFor = forKey;
      _deepSearching = false;
    });
  }

  /// Rows + counts for the current records and filters (same rules and order of
  /// checks as before: camp, type, shift, multi-day, frequent, search, token
  /// category, stage; then the "Sort Records" order).
  _RecordsView _buildRecordsView({
    required List<Map<String, dynamic>> records,
    required List<(String, Map<String, dynamic>)> hits,
    required String branchId,
    required String? shiftFilter,
    required bool mDay,
    required bool mVisit,
    required String stageFilter,
    required String tokenCat,
  }) {
    // Records first, then history matches whose token is not listed yet.
    final allList = <Map<String, dynamic>>[...records];
    if (hits.isNotEmpty) {
      final existing = records
          .map((e) => (e['serial'] ?? e['tokenSerial'] ?? e['id'] ?? '').toString().toUpperCase().trim())
          .toSet();
      for (final (serial, d) in hits) {
        if (existing.add(serial)) allList.add(d);
      }
    }

    final usedKeys = <String, int>{};
    final allRows = <_RecordRow>[];
    for (final p in allList) {
      final base = '${(p['branchId'] ?? '').toString().toLowerCase()}|${(p['serial'] ?? p['id'] ?? '').toString()}';
      final n = usedKeys.update(base, (v) => v + 1, ifAbsent: () => 0);
      allRows.add(_RecordRow(p, n == 0 ? base : '$base#$n', branchId));
    }

    bool inCamp(Map<String, dynamic> p) =>
        _selectedCampFilter == 'all' ||
        CampSessionService.matchesCamp(
          selectedCamp: _selectedCampFilter,
          dispensaryId: p['dispensaryId']?.toString(),
          campId: p['campId']?.toString(),
          dispensaryTag: p['dispensaryTag']?.toString(),
          serial: (p['serial'] ?? p['id'])?.toString(),
        );

    final q = _searchQuery.toLowerCase().trim();
    final qClean = q.replaceAll('-', '').replaceAll(' ', '');

    var waitingDoctor = 0, waitingDisp = 0, dispensed = 0, vitals = 0, campCount = 0;
    final typeCounts = <String, int>{};
    final filtered = <_RecordRow>[];
    for (final r in allRows) {
      final p = r.p;
      if (!inCamp(p)) continue;
      // Counts: camp filter only (as before).
      campCount++;
      switch (r.stage) {
        case 'waiting_doctor':
          waitingDoctor++;
        case 'waiting_dispensary':
          waitingDisp++;
        case 'dispensed':
          dispensed++;
      }
      if (r.isVitals) vitals++;
      final bucket = _typeBucket(p);
      typeCounts.update(bucket, (v) => v + 1, ifAbsent: () => 1);

      // Filters.
      if (_hiddenTypes.contains(bucket)) continue;
      if (shiftFilter != null) {
        final sess = (p['session'] ?? p['shift'] ?? '').toString().toLowerCase().trim();
        if (sess.isNotEmpty && sess != shiftFilter) continue;
      }
      if (mDay && ((p['daysOfMedicine'] as num?)?.toInt() ?? 1) <= 1) continue;
      if (mVisit && ((p['totalVisits'] as num?)?.toInt() ?? 0) <= 1) continue;
      if (_searchQuery.isNotEmpty) {
        final name = (p['name'] ?? '').toString().toLowerCase();
        final serial = (p['serial'] ?? p['id'] ?? '').toString().toLowerCase();
        final cnic = (p['displayCnic'] ?? p['cnic'] ?? p['patientCnic'] ?? p['guardianCnic'] ?? '')
            .toString()
            .toLowerCase()
            .replaceAll('-', '')
            .replaceAll(' ', '');
        final phone = (p['phone'] ?? p['patientPhone'] ?? '').toString().toLowerCase().replaceAll('-', '').replaceAll(' ', '');
        if (!name.contains(q) && !serial.contains(q) && !cnic.contains(qClean) && !phone.contains(qClean)) continue;
      }
      if (tokenCat == 'vitals' && !r.isVitals) continue;
      if (tokenCat == 'normal' && r.isVitals) continue;
      if (stageFilter == 'waiting_doctor' || stageFilter == 'waiting_dispensary' || stageFilter == 'dispensed') {
        if (r.stage != stageFilter) continue;
      }
      filtered.add(r);
    }

    final sortKeys = {for (final r in filtered) r: _recordSortValue(r.p, _sortField)};
    filtered.sort((a, b) {
      final res = sortKeys[a]!.compareTo(sortKeys[b]!);
      return _sortAscending ? res : -res;
    });

    return _RecordsView(
      rows: filtered,
      byKey: {for (final r in allRows) r.key: r},
      allCount: allList.length,
      waitingDoctor: waitingDoctor,
      waitingDispensary: waitingDisp,
      dispensed: dispensed,
      vitals: vitals,
      normal: campCount - vitals,
      typeCounts: typeCounts,
    );
  }

  void _copyText(BuildContext context, String text, String message) {
    Clipboard.setData(ClipboardData(text: text));
    AppToast.clear();
    AppToast.showSnackBar(
      context,
      SnackBar(content: Text(message), duration: const Duration(seconds: 1), behavior: SnackBarBehavior.floating),
    );
  }

  void _openPatientProfile(BuildContext context, _RecordRow r, String branchId) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => PatientDetailScreen(
          patientId: r.pid,
          isOnline: true,
          localBox: Hive.box('local_patients'),
          branchId: branchId,
          doctorId: FirebaseAuth.instance.currentUser?.uid ?? 'unknown',
          isAdmin: true,
        ),
      ),
    );
  }

  /// Opens a record: the right-hand panel on wide screens, a bottom sheet otherwise.
  void _openRecord(BuildContext context, _RecordRow r, String branchId) {
    if (OfficeErp.wide(context)) {
      setState(() => _selectedRecordKey = r.key);
      return;
    }
    OfficeErp.showDetail(
      context,
      (sheetCtx) => _recordPanel(sheetCtx, r, branchId, onClose: () => Navigator.pop(sheetCtx)),
    );
  }

  Widget _buildPatientRecordsSection(BuildContext context, RoleThemeData t, String branchId, WidgetRef sectionRef) {
    final c = context.comfort;
    final dispState = sectionRef.watch(dispensaryProvider(branchId));
    final shiftFilter = sectionRef.watch(branchShiftFilterProvider);
    final mDay = sectionRef.watch(branchMultiDayFilterProvider);
    final mVisit = sectionRef.watch(branchMultiVisitFilterProvider);
    final stageFilter = sectionRef.watch(branchStageFilterProvider);
    final tokenCat = sectionRef.watch(branchTokenCategoryFilterProvider);

    // Whole-history search for the current query (once per query and branch).
    final searchKey = '$branchId|$_searchQuery';
    if (_searchQuery.isNotEmpty && _deepSearchFor != searchKey && _deepSearchPending != searchKey) {
      _deepSearchPending = searchKey;
      final query = _searchQuery;
      Future.microtask(() => _runDeepSearch(query, branchId));
    }
    final hits = (_searchQuery.isNotEmpty && _deepSearchFor == searchKey)
        ? _deepSearchHits
        : const <(String, Map<String, dynamic>)>[];

    final viewKey = (
      identityHashCode(dispState.records),
      dispState.records.length,
      identityHashCode(hits),
      branchId,
      _selectedCampFilter,
      (_hiddenTypes.toList()..sort()).join(','),
      shiftFilter,
      mDay,
      mVisit,
      stageFilter,
      tokenCat,
      _sortField,
      _sortAscending,
      _searchQuery,
    );
    if (_recordsView == null || _recordsViewKey != viewKey) {
      _recordsView = _buildRecordsView(
        records: dispState.records,
        hits: hits,
        branchId: branchId,
        shiftFilter: shiftFilter,
        mDay: mDay,
        mVisit: mVisit,
        stageFilter: stageFilter,
        tokenCat: tokenCat,
      );
      _recordsViewKey = viewKey;
    }
    final view = _recordsView!;
    final allowsVitals = _isVitalsAllowedForBranchOrCamp(branchId, campId: _selectedCampFilter);
    final selected = _selectedRecordKey == null ? null : view.byKey[_selectedRecordKey];

    // ── Facility (camps) ──
    final campOptions = <String, String>{};
    if (CampSessionService.hasCampsForBranch(branchId) ||
        branchId.toLowerCase().contains('karachi') ||
        branchId.toLowerCase() == 'all') {
      final rawCamps = CampSessionService.getCampsForBranch(branchId, includeClosed: false);
      if (rawCamps.isNotEmpty) {
        for (final camp in rawCamps) {
          final cId = (camp['id'] ?? '').toString().trim();
          final cName = (camp['name'] ?? camp['id'] ?? '').toString().trim();
          if (cId.isNotEmpty) campOptions[cId.toLowerCase()] = cName;
        }
      } else if (branchId.toLowerCase().contains('karachi') || branchId.toLowerCase() == 'all') {
        campOptions['haji'] = 'Haji Camp Dispensary';
        campOptions['saddar'] = 'Saddar Dispensary';
      }
    }
    final bDisplayName = branchId == 'all' ? 'All' : _selectedBranchName;

    // ── Tabs ──
    const stageKeys = ['all', 'waiting_doctor', 'waiting_dispensary', 'dispensed'];
    final tabIndex = stageKeys.indexOf(stageFilter).clamp(0, 3);

    // ── Toolbar filters ──
    final filters = <Widget>[
      if (campOptions.isNotEmpty)
        OfficeErpFilter<String>(
          label: 'Facility',
          width: 220,
          value: campOptions.containsKey(_selectedCampFilter) ? _selectedCampFilter : 'all',
          options: {'all': 'All $bDisplayName (collective)', ...campOptions},
          onChanged: (cid) {
            setState(() {
              _selectedCampFilter = cid;
            });
            ref.read(branchSubDispensaryFilterProvider.notifier).state = cid == 'all' ? null : cid;
          },
        ),
      if (allowsVitals || view.vitals > 0)
        OfficeErpPickFilter(
          label: 'Token',
          width: 170,
          options: const {'normal': 'Normal', 'vitals': 'Vitals only'},
          counts: {'normal': view.normal, 'vitals': view.vitals},
          hidden: tokenCat == 'vitals'
              ? const {'normal'}
              : tokenCat == 'normal'
                  ? const {'vitals'}
                  : const <String>{},
          onChanged: (hidden) {
            final next = hidden.contains('normal') && !hidden.contains('vitals')
                ? 'vitals'
                : hidden.contains('vitals') && !hidden.contains('normal')
                    ? 'normal'
                    : 'all';
            ref.read(branchTokenCategoryFilterProvider.notifier).state = next;
            setState(() {});
          },
        ),
      OfficeErpPickFilter(
        label: 'Type',
        width: 170,
        options: {
          'zakat': BranchLabels.zakat(_selectedBranchId),
          'non-zakat': BranchLabels.nonZakat(_selectedBranchId),
          'gmwf': 'GMWF',
          if ((view.typeCounts['other'] ?? 0) > 0 || _hiddenTypes.contains('other')) 'other': 'Other',
        },
        counts: view.typeCounts,
        hidden: _hiddenTypes,
        onChanged: (hidden) => setState(() {
          _hiddenTypes = {...hidden};
        }),
      ),
    ];
    final modalActive = (shiftFilter != null ? 1 : 0) +
        (mDay ? 1 : 0) +
        (mVisit ? 1 : 0) +
        ((_sortField != 'token' || !_sortAscending) ? 1 : 0);

    // ── Body ──
    Widget body;
    if (!dispState.localLoaded && view.allCount == 0) {
      body = const GmwfLoading.inline(
        message: 'Loading branch records…',
        detail: 'This PC''s records first, then the cloud.',
        padding: EdgeInsets.symmetric(vertical: 28, horizontal: Gsp.sp4),
      );
    } else if (view.rows.isEmpty) {
      body = _buildRecordsEmpty(context, stillChecking: dispState.isSyncing || _deepSearching);
    } else {
      final wide = OfficeErp.wide(context);
      final shownRows = view.rows.length < 25 ? view.rows.length : 25;
      var height = OfficeErp.headerHeight + 40 + OfficeErp.rowHeight * (shownRows < 3 ? 3 : shownRows) + 2;
      if (height > 640) height = 640;
      final panel = (wide && selected != null)
          ? _recordPanel(context, selected, branchId, onClose: () => setState(() => _selectedRecordKey = null))
          : null;
      if (panel != null && height < 560) height = 560;
      body = SizedBox(
        height: height,
        child: OfficeErpMasterDetail(
          master: Container(
            decoration: BoxDecoration(borderRadius: OfficeErp.radius, border: Border.all(color: c.border)),
            clipBehavior: Clip.antiAlias,
            // Keyed by the filters (not by the records): a filter change starts at
            // page 1 as before, a records update keeps the page you are on.
            child: KeyedSubtree(
              key: ValueKey((viewKey.$4, viewKey.$5, viewKey.$6, viewKey.$7, viewKey.$8, viewKey.$9,
                  viewKey.$10, viewKey.$11, viewKey.$12, viewKey.$13, viewKey.$14)),
              child: _buildRecordsTable(context, view.rows, branchId, selectedKey: wide ? _selectedRecordKey : null),
            ),
          ),
          detail: panel,
        ),
      );
    }

    return Container(
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: Gr.card,
        border: Border.all(color: c.border),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.04), blurRadius: 12, offset: const Offset(0, 2))],
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        // Title bar
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(Gsp.sp4, Gsp.sp3, Gsp.sp3, Gsp.sp2),
          child: Wrap(
            spacing: Gsp.sp2,
            runSpacing: Gsp.sp1,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text('All Branch Patient Records', style: GText.body1Bold(c.textPrimary)),
              OfficeErpChip(
                allowsVitals ? 'Dual Tokens: Vitals & Normal Allowed' : 'Normal Tokens Only (Vitals Tokens Disabled)',
                color: allowsVitals ? c.success : c.info,
                icon: allowsVitals ? GIcons.vitals : GIcons.token,
              ),
              if (dispState.isSyncing && dispState.localLoaded)
                OfficeErpChip('Syncing with cloud', color: c.brand, icon: GIcons.sync)
              else if (dispState.isSyncing)
                OfficeErpChip('Syncing', color: c.brand, icon: GIcons.sync),
              if (_deepSearching) OfficeErpChip('Searching all history…', color: c.info, icon: GIcons.history),
              // Short queries search recent records only (the archive of older visits is not read).
              if (_searchQuery.trim().isNotEmpty && !DispensaryArchive.searchReachesArchive(_searchQuery))
                OfficeErpChip('Type 3 or more letters to also search older history', color: c.info, icon: GIcons.history),
            ],
          ),
        ),
        // Status tabs with counts
        Padding(
          padding: const EdgeInsetsDirectional.only(start: Gsp.sp2),
          child: OfficeErpTabs(
            labels: const ['All records', 'Waiting for doctor', 'Waiting for dispensary', 'Dispensed'],
            icons: const [GIcons.listView, GIcons.doctor, GIcons.pharmacy, GIcons.checkCircle],
            counts: [view.allCount, view.waitingDoctor, view.waitingDispensary, view.dispensed],
            selected: tabIndex,
            onChanged: (i) {
              ref.read(branchStageFilterProvider.notifier).state = stageKeys[i];
              setState(() {});
            },
          ),
        ),
        // The picture of the chosen day(s): figures, medicines given, type mix (user, 2026-12-11).
        if (view.allCount > 0) _dayPicture(context, view, branchId),
        Divider(height: 1, color: c.border),
        // Search + filters
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2),
          child: OfficeErpToolbar(
            search: _searchController,
            searchHint: 'Search token, patient name, CNIC or phone',
            onSearch: _onRecordsSearchChanged,
            filters: filters,
            trailing: [
              LedgerDownloadButton(
                label: 'Download day report',
                report: () async => _dayReport(view, branchId),
              ),
              OutlinedButton.icon(
                onPressed: () => _showFilterModal(context, t),
                icon: const Icon(GIcons.filter, size: 16),
                label: Text(modalActive > 0 ? 'Filters ($modalActive)' : 'Filters'),
              ),
            ],
          ),
        ),
        Divider(height: 1, color: c.border),
        Padding(padding: const EdgeInsets.all(Gsp.sp3), child: body),
      ]),
    );
  }

  // ── Day picture + day report (user, 2026-12-11) ─────────────────────────────
  _RecordsView? _dayVisitsView;
  List<DayReportVisit> _dayVisitsCache = const [];

  /// The shown rows as report lines (worked out once per filtered view).
  List<DayReportVisit> _dayVisits(_RecordsView view, String branchId) {
    if (identical(_dayVisitsView, view)) return _dayVisitsCache;
    _dayVisitsView = view;
    return _dayVisitsCache = [
      for (final r in view.rows)
        DayReportVisit(
          date: (r.p['dispenseDate'] ?? r.p['dateKey'] ?? '').toString(),
          token: r.serial,
          name: r.name,
          cnic: r.hasCnic ? r.formattedCnic : '',
          ageGender: r.ageGender,
          type: BranchLabels.text(r.type.toUpperCase(), branchId),
          status: r.stage == 'dispensed' ? 'Dispensed' : r.statusLabel,
          doctor: LocalStorageService.firstRealValue([r.p['doctorName'], r.p['doctor']]),
          facility: r.campLabel,
          isChild: r.isChild,
          isVitals: r.isVitals,
          meds: r.isVitals ? const [] : BranchDayReport.medsOf(r.p, barcodeOf: _medBarcode),
        ),
    ];
  }

  /// Catalogue barcode of a prescribed medicine ("TAB-001"): the line's own barcode, else the
  /// master list by code, by name + strength, then by name. Empty when not found.
  Map<String, String>? _barcodeIndex;
  String _medBarcode(Map m) {
    String k(Object? v) => '${v ?? ''}'.toLowerCase().replaceAll(RegExp(r'\s+'), '');
    final type = '${m['type'] ?? m['form'] ?? ''}';
    final own = '${m['barcode'] ?? m['rollNo'] ?? ''}'.trim();
    if (own.isNotEmpty) return MasterProformaService.displayBarcodeFor(own, type: type);
    final idx = _barcodeIndex ??= () {
      final out = <String, String>{};
      for (final p in MasterProformaService.getAllProformaItems()) {
        final b = '${p['barcode'] ?? ''}'.trim();
        if (b.isEmpty) continue;
        final shown = MasterProformaService.displayBarcode(b, '${p['type'] ?? ''}');
        final code = k(p['code'] ?? p['itemCode']);
        if (code.isNotEmpty) out.putIfAbsent('c:$code', () => shown);
        for (final n in {k(p['name']), k(p['formula'])}) {
          if (n.isEmpty) continue;
          out.putIfAbsent('n:$n|${k(p['dose'])}', () => shown);
          out.putIfAbsent('n:$n', () => shown);
        }
      }
      return out;
    }();
    final code = k(m['code'] ?? m['itemCode'] ?? m['medicineCode']);
    final name = k(m['name'] ?? m['medicineName']);
    final dose = k(m['dosage'] ?? m['dose'] ?? m['strength']);
    return idx['c:$code'] ?? idx['n:$name|$dose'] ?? idx['n:$name'] ?? '';
  }

  (DateTime, DateTime) _shownRange() {
    final r = ref.read(branchDateRangeProvider);
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    return (r.start ?? today, r.end ?? r.start ?? today);
  }

  LedgerReport? _dayReport(_RecordsView view, String branchId) {
    final visits = _dayVisits(view, branchId);
    if (visits.isEmpty) return null;
    final (from, to) = _shownRange();
    final place = [
      branchId == 'all' ? 'All branches' : _selectedBranchName,
      if (_selectedCampFilter != 'all' && _selectedCampFilter.isNotEmpty)
        CampSessionService.getCampLabel(_selectedCampFilter, branchId),
    ].join(' · ');
    return BranchDayReport.report(visits: visits, place: place, from: from, to: to);
  }

  Widget _dayPicture(BuildContext context, _RecordsView view, String branchId) {
    final c = context.comfort;
    final visits = _dayVisits(view, branchId);
    final totals = BranchDayReport.medicineTotals(visits);
    final units = totals.fold(0.0, (s, t) => s + t.units);
    final children = visits.where((v) => v.isChild).length;
    final dispensed = visits.where((v) => v.status == 'Dispensed').length;
    final (from, to) = _shownRange();
    final df = DateFormat('EEE, dd-MM-yyyy');
    final dayText = DateUtils.isSameDay(from, to) ? df.format(from) : '${df.format(from)} to ${df.format(to)}';
    String q(double v) => v == v.roundToDouble() ? NumberFormat('#,##0').format(v) : v.toStringAsFixed(1);
    final top = totals.take(6).toList();
    final topUnits = top.isEmpty ? 1.0 : top.first.units;
    final typeCounts = <String, int>{};
    for (final v in visits) {
      typeCounts[v.type] = (typeCounts[v.type] ?? 0) + 1;
    }
    final typeColors = [c.brand, c.info, c.warning, c.chart4, c.textMuted];
    final wide = MediaQuery.sizeOf(context).width >= 1000;

    Widget medBars = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Icon(GIcons.medicine, size: 16, color: c.brand),
        const SizedBox(width: 6),
        Expanded(child: Text('Medicines given most', style: GText.body2Bold(c.textPrimary))),
        if (totals.length > top.length)
          Text('+${totals.length - top.length} more in the report', style: GText.caption(c.textMuted)),
      ]),
      const SizedBox(height: 8),
      if (top.isEmpty)
        Text('No medicines given in this period yet.', style: GText.caption(c.textMuted))
      else
        for (final t in top)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Row(children: [
              SizedBox(
                width: wide ? 210 : 130,
                child: Text(t.barcode.isEmpty ? t.name : '${t.barcode} · ${t.name}',
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.caption(c.textPrimary)),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: t.units / topUnits,
                    minHeight: 10,
                    color: c.brand,
                    backgroundColor: c.brand.withValues(alpha: 0.10),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                width: 92,
                child: Text('${q(t.units)} · ${t.patients} pt',
                    textAlign: TextAlign.end, style: GText.caption(c.textSecondary).copyWith(fontWeight: FontWeight.w700)),
              ),
            ]),
          ),
    ]);

    Widget typeMix = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Icon(GIcons.token, size: 16, color: c.brand),
        const SizedBox(width: 6),
        Text('Patients by type', style: GText.body2Bold(c.textPrimary)),
      ]),
      const SizedBox(height: 10),
      ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: SizedBox(
          height: 14,
          child: Row(children: [
            for (final (i, e) in typeCounts.entries.indexed)
              Expanded(flex: e.value, child: Container(color: typeColors[i % typeColors.length])),
          ]),
        ),
      ),
      const SizedBox(height: 8),
      Wrap(spacing: 12, runSpacing: 4, children: [
        for (final (i, e) in typeCounts.entries.indexed)
          Row(mainAxisSize: MainAxisSize.min, children: [
            Container(width: 10, height: 10, decoration: BoxDecoration(color: typeColors[i % typeColors.length], shape: BoxShape.circle)),
            const SizedBox(width: 5),
            Text('${e.key} ${e.value}', style: GText.caption(c.textSecondary)),
          ]),
      ]),
    ]);

    return Padding(
      padding: const EdgeInsets.fromLTRB(Gsp.sp3, Gsp.sp3, Gsp.sp3, Gsp.sp2),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Icon(GIcons.calendar, size: 16, color: c.textSecondary),
          const SizedBox(width: 6),
          Expanded(child: Text(dayText, style: GText.body2Bold(c.textPrimary))),
          Text('Figures follow the filters below', style: GText.caption(c.textMuted)),
        ]),
        const SizedBox(height: 8),
        OfficeErpStatStrip([
          OfficeErpStat(label: 'Tokens', value: '${visits.length}', icon: GIcons.token),
          OfficeErpStat(label: 'Dispensed', value: '$dispensed', icon: GIcons.checkCircle, color: c.success,
              caption: visits.isEmpty ? null : '${(dispensed * 100 / visits.length).round()}%'),
          OfficeErpStat(label: 'Medicine units given', value: q(units), icon: GIcons.medicine, color: c.brand,
              caption: '${totals.length} medicines'),
          OfficeErpStat(label: 'Adults / children', value: '${visits.length - children} / $children', icon: GIcons.profile),
        ]),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(borderRadius: OfficeErp.radius, border: Border.all(color: c.border)),
          child: wide
              ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Expanded(flex: 3, child: medBars),
                  const SizedBox(width: 24),
                  Expanded(flex: 2, child: typeMix),
                ])
              : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [medBars, const SizedBox(height: 14), typeMix]),
        ),
      ]),
    );
  }

  Widget _buildRecordsEmpty(BuildContext context, {required bool stillChecking}) {
    final c = context.comfort;
    void setRange(DateTime start) {
      final now = DateTime.now();
      ref.read(branchDateRangeProvider.notifier).state = DateRange(
        start: start,
        end: DateTime(now.year, now.month, now.day),
      );
      setState(() {});
    }

    final now = DateTime.now();
    final todayStart = DateTime(now.year, now.month, now.day);
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 28),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          GEmptyIllustration(
            _searchQuery.isNotEmpty ? GEmptyIllustrationKind.search : GEmptyIllustrationKind.people,
            size: 120,
            fallbackIcon: Icons.calendar_today_outlined,
          ),
          const SizedBox(height: 12),
          Text(
            _searchQuery.isNotEmpty
                ? "No matching records found for '$_searchQuery'"
                : "No patient records for the selected period",
            style: GText.body1Bold(c.textPrimary),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 6),
          Text(
            _searchQuery.isNotEmpty
                ? "Check your spelling or reset filters to see all branch records."
                : "Today may have 0 tokens registered yet. Select a wider time window below to view recent clinic visits:",
            style: GText.body2(c.textSecondary),
            textAlign: TextAlign.center,
          ),
          if (stillChecking) ...[
            const SizedBox(height: 6),
            Text('Still checking the cloud for this period…', style: GText.caption(c.textMuted), textAlign: TextAlign.center),
          ],
          if (_searchQuery.isEmpty) ...[
            const SizedBox(height: 16),
            Wrap(spacing: 8, runSpacing: 8, alignment: WrapAlignment.center, children: [
              FilledButton.icon(
                onPressed: () => setRange(todayStart.subtract(const Duration(days: 7))),
                icon: const Icon(GIcons.calendar, size: 16),
                label: const Text('View Last 7 Days'),
              ),
              OutlinedButton.icon(
                onPressed: () => setRange(DateTime(now.year, now.month, 1)),
                icon: const Icon(GIcons.calendar, size: 16),
                label: const Text('View This Month'),
              ),
              OutlinedButton.icon(
                onPressed: () => setRange(DateTime(2025, 1, 1)),
                icon: const Icon(GIcons.history, size: 16),
                label: const Text('View All Time'),
              ),
            ]),
          ],
        ]),
      ),
    );
  }

  Widget _buildRecordsTable(BuildContext context, List<_RecordRow> rows, String branchId, {String? selectedKey}) {
    final c = context.comfort;
    return OfficeErpTable<_RecordRow>(
      rows: rows,
      rowKey: (r) => r.key,
      selectedKey: selectedKey,
      // Phones scroll the grid sideways instead of squeezing the columns.
      minWidth: 620,
      onRowTap: (r) => _openRecord(context, r, branchId),
      columns: [
        OfficeErpColumn(
          label: 'Token',
          width: 150,
          sortValue: (r) => r.serial.toLowerCase(),
          cell: (r) => OfficeErpCell.mono(context, r.serial),
        ),
        OfficeErpColumn(
          label: 'Patient',
          flex: 3,
          sortValue: (r) => r.name.toLowerCase(),
          cell: (r) => OfficeErpCell.primary(context, r.isFrequent ? '${r.name} 🔥' : r.name, sub: r.ageGender),
        ),
        OfficeErpColumn(
          label: 'CNIC',
          flex: 2,
          hideBelow: 820,
          sortValue: (r) => r.hasCnic ? r.formattedCnic : '',
          cell: (r) => r.hasCnic
              ? OfficeErpCell.primary(context, r.formattedCnic, sub: r.isChild ? 'Guardian' : null)
              : OfficeErpCell.text(context, '', muted: true),
        ),
        OfficeErpColumn(
          label: 'Phone',
          flex: 2,
          hideBelow: 1000,
          sortValue: (r) => r.hasPhone ? r.phone : '',
          cell: (r) => OfficeErpCell.text(context, r.hasPhone ? r.phone : ''),
        ),
        OfficeErpColumn(
          label: 'Mode',
          width: 104,
          hideBelow: 900,
          sortValue: (r) => r.isVitals ? 1 : 0,
          cell: (r) => r.isVitals
              ? OfficeErpChip('Vitals only', color: c.chart4)
              : OfficeErpCell.text(context, 'Normal', muted: true),
        ),
        OfficeErpColumn(
          label: 'Type',
          width: 110,
          hideBelow: 640,
          sortValue: (r) => r.type,
          cell: (r) => OfficeErpCell.text(context, BranchLabels.text(r.type.toUpperCase(), branchId)),
        ),
        OfficeErpColumn(
          label: 'Status',
          width: 168,
          sortValue: (r) => r.stage,
          cell: (r) => OfficeErpChip(r.statusLabel, color: _stageColor(c, r.stage)),
        ),
        OfficeErpColumn(
          label: 'Facility & shift',
          flex: 2,
          hideBelow: 1180,
          sortValue: (r) => r.campLabel,
          cell: (r) => OfficeErpCell.text(context, r.campLabel),
        ),
        OfficeErpColumn(
          label: 'Visits / course',
          flex: 2,
          hideBelow: 1300,
          sortValue: (r) => r.isVitals ? -1 : r.visits,
          cell: (r) => OfficeErpCell.text(context, r.visitsText, muted: !r.isVitals && r.visits <= 1 && r.days <= 1),
        ),
        OfficeErpColumn(
          label: '',
          width: 40,
          cell: (r) => _recordMenu(context, r, branchId),
        ),
      ],
    );
  }

  static Color _stageColor(GComfortColors c, String stage) => stage == 'dispensed'
      ? c.success
      : stage == 'waiting_dispensary'
          ? c.info
          : c.warning;

  /// Every per-record action of the old table menu.
  Widget _recordMenu(BuildContext context, _RecordRow r, String branchId) {
    final c = context.comfort;
    return PopupMenuButton<String>(
      tooltip: 'Actions',
      padding: EdgeInsets.zero,
      icon: Icon(GIcons.more, size: 18, color: c.textSecondary),
      onSelected: (val) {
        switch (val) {
          case 'details':
            _openRecord(context, r, branchId);
          case 'view':
            _openPatientProfile(context, r, branchId);
          case 'copy':
            _copyText(context, r.serial, 'Copied ${r.serial}');
          case 'copy_cnic':
            if (r.hasCnic) _copyText(context, r.rawCnic, 'Copied CNIC: ${r.formattedCnic}');
          case 'copy_phone':
            if (r.hasPhone) _copyText(context, r.phone, 'Copied Phone: ${r.phone}');
        }
      },
      itemBuilder: (ctx) => [
        const PopupMenuItem(value: 'details', child: ListTile(dense: true, leading: Icon(GIcons.vitals, size: 18), title: Text('Visit & Vitals Details'))),
        const PopupMenuItem(value: 'view', child: ListTile(dense: true, leading: Icon(GIcons.profile, size: 18), title: Text('View Profile'))),
        const PopupMenuItem(value: 'copy', child: ListTile(dense: true, leading: Icon(GIcons.copy, size: 18), title: Text('Copy Token'))),
        if (r.hasCnic)
          const PopupMenuItem(value: 'copy_cnic', child: ListTile(dense: true, leading: Icon(GIcons.copy, size: 18), title: Text('Copy CNIC'))),
        if (r.hasPhone)
          const PopupMenuItem(value: 'copy_phone', child: ListTile(dense: true, leading: Icon(GIcons.phone, size: 18), title: Text('Copy Phone'))),
      ],
    );
  }

  /// The record panel: what the old "Visit & Vitals Details" dialog showed, plus
  /// its actions (full profile, copy token / CNIC / phone).
  Widget _recordPanel(BuildContext ctx, _RecordRow r, String branchId, {VoidCallback? onClose}) {
    final c = ctx.comfort;
    final p = r.p;
    final tone = r.isVitals ? c.info : c.brand;

    final vitalsRaw = p['vitals'];
    final vitals = (vitalsRaw is Map) ? Map<String, dynamic>.from(vitalsRaw) : <String, dynamic>{};
    final docVitals = (vitals['doctorVitals'] is Map)
        ? Map<String, dynamic>.from(vitals['doctorVitals'])
        : (p['doctorVitals'] is Map ? Map<String, dynamic>.from(p['doctorVitals']) : <String, dynamic>{});
    final recVitals = (vitals['receptionistVitals'] is Map)
        ? Map<String, dynamic>.from(vitals['receptionistVitals'])
        : (p['receptionistVitals'] is Map ? Map<String, dynamic>.from(p['receptionistVitals']) : <String, dynamic>{});
    String? pickVital(String key, [List<String>? altKeys]) {
      for (final k in [key, ...?altKeys]) {
        final v = docVitals[k] ?? vitals[k] ?? recVitals[k] ?? p[k];
        if (!vitalNotMeasured(v)) return v.toString().trim();
      }
      return null;
    }

    final vitalsBy = LocalStorageService.firstRealValue([docVitals['addedBy'], recVitals['addedBy']]);
    final bpSys = pickVital('systolic', ['bp_sys', 'sys']);
    final bpDia = pickVital('diastolic', ['bp_dia', 'dia']);
    final rawBp = pickVital('bp');
    final bp = (bpSys != null && bpDia != null) ? '$bpSys/$bpDia' : rawBp;
    final sugar = pickVital('sugar', ['bloodSugar', 'bs', 'glucose']);
    final temp = pickVital('temp', ['temperature']);
    final weight = pickVital('weight', ['wt']);
    final pulse = pickVital('pulse', ['heartRate', 'hr']);
    final condition = pickVital('condition', ['complaint', 'patientCondition']) ?? (r.isVitals ? 'Vitals Inspection Checkup' : 'N/A');
    final diagnosis = pickVital('diagnosis') ?? (r.isVitals ? 'Vitals Check Completed' : 'N/A');
    final doctorName = pickVital('doctorName', ['doctor', 'drName']) ?? 'N/A';

    final presRaw = p['prescription'];
    final presMap = (presRaw is Map) ? Map<String, dynamic>.from(presRaw) : <String, dynamic>{};
    final medsList = (presMap['medicines'] ?? p['medicines'] ?? p['prescriptions']);
    final medicines = <Map<String, dynamic>>[
      if (medsList is List)
        for (final m in medsList)
          if (m is Map) Map<String, dynamic>.from(m),
    ];

    final ageGender = [
      if (r.age.isNotEmpty && r.age != 'N/A') '${r.age} yrs',
      if (r.gender.isNotEmpty && r.gender != 'N/A') r.gender,
    ].join(' • ');

    return OfficeErpDetailPanel(
      title: r.name,
      subtitle: '${r.serial} · ${r.campLabel.isNotEmpty ? r.campLabel : 'Branch Token'}',
      onClose: onClose,
      leading: Container(
        width: 36,
        height: 36,
        alignment: Alignment.center,
        decoration: BoxDecoration(color: tone.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(8)),
        child: Icon(r.isVitals ? GIcons.vitals : GIcons.medicine, color: tone, size: 18),
      ),
      chips: [
        OfficeErpChip(r.statusLabel, color: _stageColor(c, r.stage)),
        OfficeErpChip(r.isVitals ? 'Vitals only' : 'Normal', color: r.isVitals ? c.chart4 : null),
        OfficeErpChip(BranchLabels.text(r.type.toUpperCase(), branchId)),
        if (r.isFrequent) OfficeErpChip('Frequent 🔥', color: c.warning),
        SyncStateChip.forRecord(p, proofOnly: true),
      ],
      actions: [
        FilledButton.icon(
          onPressed: () {
            if (onClose != null && !OfficeErp.wide(ctx)) onClose();
            _openPatientProfile(context, r, branchId);
          },
          icon: const Icon(GIcons.profile, size: 16),
          label: const Text('Full Profile'),
        ),
        OutlinedButton.icon(
          onPressed: () => _copyText(ctx, r.serial, 'Copied ${r.serial}'),
          icon: const Icon(GIcons.copy, size: 16),
          label: const Text('Copy Token'),
        ),
        if (r.hasCnic)
          OutlinedButton.icon(
            onPressed: () => _copyText(ctx, r.rawCnic, 'Copied CNIC: ${r.formattedCnic}'),
            icon: const Icon(GIcons.copy, size: 16),
            label: const Text('Copy CNIC'),
          ),
        if (r.hasPhone)
          OutlinedButton.icon(
            onPressed: () => _copyText(ctx, r.phone, 'Copied Phone: ${r.phone}'),
            icon: const Icon(GIcons.phone, size: 16),
            label: const Text('Copy Phone'),
          ),
      ],
      children: [
        OfficeErpFacts(title: 'Visit', facts: [
          ('Token', r.serial),
          ('Category', r.isVitals ? 'Vitals Inspection Token' : 'Regular Consultation Token (${r.days}-Day Course)'),
          ('Status', r.statusLabel),
          ('Facility & shift', r.campLabel),
          ('Date', (p['dispenseDate'] ?? '').toString()),
          ('Visits', [
            r.visitsText,
            if (DateTime.tryParse('${p['lastVisitAt'] ?? ''}') case final last?)
              'before this: ${DateFormat('dd-MM-yyyy').format(last)}',
          ].join(' · ')),
        ]),
        Padding(
          padding: const EdgeInsets.only(top: Gsp.sp2),
          child: Text(
            r.isVitals
                ? 'Registered specifically for vital screening. No medicine course prescribed.'
                : 'Standard clinical evaluation with prescribed medicine regimen.',
            style: GText.caption(c.textMuted),
          ),
        ),
        OfficeErpFacts(title: 'Patient information', facts: [
          ('Full Name', r.name),
          ('CNIC', r.formattedCnic + (r.isChild ? ' (Guardian)' : '')),
          ('Age & Gender', ageGender),
          if (r.hasPhone) ('Phone', r.phone),
          ('Queue Category', BranchLabels.text(r.type.toUpperCase(), branchId)),
        ]),
        OfficeErpFacts(title: 'Recorded vitals', facts: [
          ('Blood Pressure', bp != null && !vitalNotMeasured(bp) ? '$bp mmHg' : ''),
          ('Blood Sugar', sugar != null ? '$sugar mg/dL' : ''),
          ('Temperature', temp != null ? VitalsTempUnit.label(temp) : ''),
          ('Weight', weight != null ? '$weight kg' : ''),
          ('Pulse', pulse != null ? '$pulse bpm' : ''),
          if (vitalsBy.isNotEmpty) ('Entered by', vitalsBy),
        ]),
        OfficeErpFacts(title: 'Doctor consultation', facts: [
          ('Condition', condition),
          ('Diagnosis', diagnosis),
          if (doctorName != 'N/A') ('Consulting Doctor', doctorName),
        ]),
        if (!r.isVitals)
          medicines.isEmpty
              ? OfficeErpFacts(title: 'Prescribed medicines (0)', facts: const [('Medicines', 'No medicines recorded in this token prescription')])
              : OfficeErpFacts(
                  title: 'Prescribed medicines (${medicines.length})',
                  facts: [
                    for (final m in medicines)
                      (
                        () {
                          final mName = (m['name'] ?? 'Medicine').toString();
                          final mDose = (m['dosage'] ?? m['dose'] ?? '').toString();
                          final shown = mDose.isNotEmpty ? '$mName ($mDose)' : mName;
                          final bc = _medBarcode(m);
                          return bc.isEmpty ? shown : '$bc · $shown';
                        }(),
                        [
                          if ((m['timing'] ?? '').toString().isNotEmpty) (m['timing'] ?? '').toString(),
                          if ((m['quantity'] ?? '').toString().isNotEmpty) 'Qty: ${m['quantity']}',
                        ].join(' · '),
                      ),
                  ],
                ),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Small sparkline for the KPI cards (smooth line + soft fill, last point marked).
// ─────────────────────────────────────────────────────────────────────────────

class _SparklinePainter extends CustomPainter {
  _SparklinePainter(this.values, this.color);

  final List<double> values;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (values.length < 2 || size.isEmpty) return;
    var maxV = values.first;
    var minV = values.first;
    for (final v in values) {
      if (v > maxV) maxV = v;
      if (v < minV) minV = v;
    }
    final span = (maxV - minV).abs() < 1e-9 ? 1.0 : (maxV - minV);
    final dx = size.width / (values.length - 1);
    final usable = size.height - 6;
    final pts = <Offset>[
      for (var i = 0; i < values.length; i++) Offset(i * dx, 3 + usable - ((values[i] - minV) / span) * usable),
    ];
    final line = Path()..moveTo(pts.first.dx, pts.first.dy);
    for (var i = 1; i < pts.length; i++) {
      final p0 = pts[i - 1];
      final p1 = pts[i];
      final mx = (p0.dx + p1.dx) / 2;
      line.cubicTo(mx, p0.dy, mx, p1.dy, p1.dx, p1.dy);
    }
    final fill = Path.from(line)
      ..lineTo(pts.last.dx, size.height)
      ..lineTo(pts.first.dx, size.height)
      ..close();
    canvas.drawPath(
      fill,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [color.withValues(alpha: 0.24), color.withValues(alpha: 0.0)],
        ).createShader(Offset.zero & size),
    );
    canvas.drawPath(
      line,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.8
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
    canvas.drawCircle(pts.last, 2.6, Paint()..color = color);
  }

  @override
  bool shouldRepaint(covariant _SparklinePainter old) {
    if (old.color != color || old.values.length != values.length) return true;
    if (identical(old.values, values)) return false;
    for (var i = 0; i < values.length; i++) {
      if (old.values[i] != values[i]) return true;
    }
    return false;
  }
}


// ─────────────────────────────────────────────────────────────────────────────
// Patient records: one row per record, values worked out once (lazily) instead
// of on every build of every cell.
// ─────────────────────────────────────────────────────────────────────────────

class _RecordRow {
  _RecordRow(this.p, this.key, this.branchId);

  final Map<String, dynamic> p;
  final String key;
  final String branchId;

  late final String serial = (p['serial'] ?? p['id'] ?? 'TK-000').toString();
  late final String pid = p['patientId']?.toString() ?? p['id']?.toString() ?? '';
  late final String name = () {
    final raw = LocalStorageService.firstRealValue([p['patientName'], p['name'], p['fullName']]);
    final low = raw.toLowerCase();
    return (raw.isEmpty || low == 'unknown' || low == 'unknown patient') ? 'Unknown Patient' : raw;
  }();
  late final String age = (p['age'] ?? p['patientAge'] ?? '').toString();
  late final String gender = (p['gender'] ?? p['patientGender'] ?? '').toString();
  late final String ageGender = [
    if (age.isNotEmpty && age != 'N/A') '$age yrs',
    if (gender.isNotEmpty && gender != 'N/A') gender,
  ].join(' • ');
  late final String phone = (p['phone'] ?? p['patientPhone'] ?? p['contactPhone'] ?? '').toString().trim();
  late final bool hasPhone = phone.isNotEmpty && phone != 'N/A' && phone != '-';
  late final String rawCnic =
      LocalStorageService.firstRealValue([p['displayCnic'], p['patientCnic'], p['cnic'], p['guardianCnic']]);
  late final bool hasCnic = rawCnic.isNotEmpty && rawCnic != 'N/A' && rawCnic != '0000000000000' && rawCnic != '-';
  late final String formattedCnic = hasCnic ? _formatCnic(rawCnic) : '—';
  // By the patient id / adult flag: a child's token also carries the guardian's CNIC in the
  // CNIC field, which counted every child as an adult.
  late final bool isChild = LocalStorageService.isChildPatientRecord(p);
  late final String type = () {
    final rawType = (p['queueType'] ?? p['type'] ?? p['category'] ?? '').toString().toLowerCase().trim();
    if (rawType.isEmpty || rawType == 'unknown') {
      return serial.contains('-NZ-') || serial.contains('NZ') ? 'non-zakat' : (serial.contains('-G-') ? 'gmwf' : 'zakat');
    }
    return rawType;
  }();
  late final bool isVitals = _BranchesState._isVitalsRecord(p);
  late final String stage = _BranchesState._recordStage(p);
  late final String statusLabel = stage == 'dispensed'
      ? 'Dispensed'
      : stage == 'waiting_dispensary'
          ? 'Waiting for Dispensary'
          : 'Waiting for Doctor';
  late final String campLabel = _resolvePatientCampLabel(p, branchId);
  late final int days = (p['daysOfMedicine'] as num?)?.toInt() ?? 1;
  late final int visits = (p['totalVisits'] as num?)?.toInt() ?? 1;
  late final bool isFrequent = p['frequentFlag'] == true;
  late final String visitsText = isVitals
      ? 'Vitals only'
      : [if (p['totalVisits'] != null) VisitNumber.label(visits), if (days > 1) '$days d course'].join(' · ');
}

class _RecordsView {
  const _RecordsView({
    required this.rows,
    required this.byKey,
    required this.allCount,
    required this.waitingDoctor,
    required this.waitingDispensary,
    required this.dispensed,
    required this.vitals,
    required this.normal,
    required this.typeCounts,
  });

  /// Filtered and sorted rows (the table pages and re-sorts these itself).
  final List<_RecordRow> rows;

  /// Every row by key (the panel finds its record even when filtered out).
  final Map<String, _RecordRow> byKey;
  final int allCount;
  final int waitingDoctor;
  final int waitingDispensary;
  final int dispensed;
  final int vitals;
  final int normal;
  final Map<String, int> typeCounts;
}