// lib/pages/branches.dart

import 'dart:async';
import 'dart:ui' as ui;
import 'package:gmwf_ui/gmwf_ui.dart'
    show GComfortColors, GComfortColorsContext, GEmptyIllustration, GEmptyIllustrationKind, GIcons, GText, Gsp;
import 'package:flutter/material.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:gmwf/design/components/app_toast.dart';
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
import 'dispensary/patient_detail_screen.dart';
import '../services/local_storage_service.dart';
import '../services/branch_record_service.dart';
import '../utils/branch_labels.dart';
import '../widgets/erp/office_erp.dart';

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
  bool _showBarChart = false;
  String _selectedCampFilter = 'all'; // 'all', 'haji', 'saddar'
  // Hover changes repaint only the chart; a setState rebuilt the whole page
  // (patient search scan, peak record lookup) on every mouse move.
  final ValueNotifier<int?> _hoveredChartIndex = ValueNotifier<int?>(null);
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
        } catch (_) {}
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
      if (idx != null) {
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
        final box = Hive.box(LocalStorageService.entriesBox);
        // Same records in the same order as before; a turn for the screen every ~6 ms.
        final values = box.values.toList(growable: false);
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
    } catch (_) {}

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
    _hoveredChartIndex.dispose();
    super.dispose();
  }

  void _showDateRangePicker(BuildContext context, RoleThemeData t) async {
    final currentRange = ref.read(branchDateRangeProvider);
    final initialDateRange = DateTimeRange(
      start: currentRange.start ?? DateTime.now(),
      end: currentRange.end ?? DateTime.now(),
    );

    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2020),
      lastDate: DateTime.now().add(const Duration(days: 365)),
      initialDateRange: initialDateRange,
      builder: (context, child) {
        // Follows the app theme (light / dark and family) instead of a seed.
        final c = context.comfort;
        return Theme(
          data: Theme.of(context).copyWith(
            colorScheme: Theme.of(context).colorScheme.copyWith(
              primary: c.brand,
              onPrimary: c.onBrand,
              surface: c.surface,
              onSurface: c.textPrimary,
            ),
          ),
          child: child!,
        );
      },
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
            loading: () => Center(child: CircularProgressIndicator(color: c.brand)),
            error: (e, _) => Center(child: Text('Error loading branches: $e', style: TextStyle(color: c.danger))),
            data: (branchMaps) {
              if (branchMaps.isEmpty) {
                return Center(
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Icon(Icons.store_rounded, size: 48, color: c.border),
                    const SizedBox(height: 16),
                    Text("No branches found", style: TextStyle(color: c.textMuted, fontSize: 16)),
                    // Creating a branch: Chairman, CEO and Admin only (not the HQ Manager).
                    if (widget.showRegisterButton &&
                        const {'chairman', 'ceo', 'admin', 'global admin', 'super admin'}.contains(
                            (LocalStorageService.getActiveUserData()['role'] ?? '').toString().toLowerCase().trim())) ...[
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
                        const SizedBox(height: 16),
                        _buildMetricsCards(context, t, branchId),
                        if (!_isSupervisorUser) ...[
                          const SizedBox(height: 16),
                          _buildMiddleSection(context, t, branchId),
                        ],
                        const SizedBox(height: 20),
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
      dateRangeLabel = '${df.format(dateRange.start!)} - ${df.format(dateRange.end!)}';
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final isNarrow = constraints.maxWidth < 900;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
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
                              style: TextStyle(
                                fontSize: isNarrow ? 20 : 24,
                                fontWeight: FontWeight.w800,
                                color: c.textPrimary,
                                letterSpacing: -0.5,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          if (branches.length > 1 && canSwitchBranches) ...[
                            const SizedBox(width: 8),
                            PopupMenuButton<String>(
                              icon: Icon(Icons.keyboard_arrow_down_rounded, color: context.comfort.textSecondary),
                              tooltip: 'Switch Branch',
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
                                      Icons.store_rounded,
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
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        "Monitor performance and operations across all departments.",
                        style: TextStyle(fontSize: 13, color: c.textSecondary),
                      ),
                    ],
                  ),
                ),
                if (!isNarrow) _buildHeaderActionButtons(context, t, dateRangeLabel, currentBranchId),
              ],
            ),
            if (isNarrow) ...[
              const SizedBox(height: 14),
              _buildHeaderActionButtons(context, t, dateRangeLabel, currentBranchId),
            ],
          ],
        );
      },
    );
  }

  Widget _buildDatePresetChip(String label, bool isSelected, VoidCallback onTap, RoleThemeData t) {
    final fillColor = isSelected
        ? Color.alphaBlend(c.brand.withValues(alpha: 0.17), c.surface)
        : c.surface;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        decoration: BoxDecoration(
          color: fillColor,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: isSelected ? c.brand : c.border,
            width: isSelected ? 1.5 : 1,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: isSelected ? FontWeight.w800 : FontWeight.w600,
            color: isSelected ? c.brand : c.textSecondary,
          ),
        ),
      ),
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

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      physics: const BouncingScrollPhysics(),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _buildDatePresetChip("Today", isToday, () {
            ref.read(branchDateRangeProvider.notifier).state = const DateRange();
            setState(() {});
          }, t),
          const SizedBox(width: 6),
          _buildDatePresetChip("7 Days", is7Days, () {
            ref.read(branchDateRangeProvider.notifier).state = DateRange(
              start: sevenDaysAgo,
              end: todayStart,
            );
            setState(() {});
          }, t),
          const SizedBox(width: 6),
          _buildDatePresetChip("This Month", isThisMonth, () {
            ref.read(branchDateRangeProvider.notifier).state = DateRange(
              start: monthStart,
              end: todayStart,
            );
            setState(() {});
          }, t),
          const SizedBox(width: 6),
          _buildDatePresetChip("30 Days", is30Days, () {
            ref.read(branchDateRangeProvider.notifier).state = DateRange(
              start: thirtyDaysAgo,
              end: todayStart,
            );
            setState(() {});
          }, t),
          const SizedBox(width: 6),
          _buildDatePresetChip("All Time", isAllTime, () {
            ref.read(branchDateRangeProvider.notifier).state = DateRange(
              start: allTimeStart,
              end: todayStart,
            );
            setState(() {});
          }, t),
          const SizedBox(width: 8),
          // Custom Date Range Selector
          OutlinedButton.icon(
            onPressed: () => _showDateRangePicker(context, t),
            icon: Icon(Icons.calendar_month_rounded, size: 13, color: isCustom ? c.brand : c.textSecondary),
            label: Text(
              isCustom ? dateRangeLabel : "Custom",
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: isCustom ? FontWeight.w800 : FontWeight.w600,
                color: isCustom ? c.brand : c.textPrimary,
              ),
            ),
            style: OutlinedButton.styleFrom(
              backgroundColor: isCustom
                  ? Color.alphaBlend(
                      c.brand.withValues(alpha: 0.16),
                      c.surface,
                    )
                  : c.surface,
              side: BorderSide(color: isCustom ? c.brand : c.border),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            ),
          ),
          const SizedBox(width: 8),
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
            icon: Icon(Icons.sync_rounded, size: 16, color: c.brand),
            tooltip: 'Sync & Refresh from Firestore',
            style: IconButton.styleFrom(
              backgroundColor: c.brand.withValues(alpha: 0.12),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
                side: BorderSide(color: c.brand.withValues(alpha: 0.3)),
              ),
              padding: const EdgeInsets.all(8),
            ),
          ),
        ],
      ),
    );
  }

  // ───────────────────────────────────────────────────────────────────────────
  // 2. Top 4 KPI Summary Cards (Tokens, Prescriptions, Dispensary, Peak Record)
  // ───────────────────────────────────────────────────────────────────────────

  Widget _buildMetricsCards(BuildContext context, RoleThemeData t, String branchId) {
    final summaryAsync = ref.watch(serialsSummaryProvider(branchId));
    final data = summaryAsync.value ?? {};

    final totalTokens = data['total'] ?? 0;
    final zakatTokens = data['v1'] ?? 0;
    final nonZakatTokens = data['v2'] ?? 0;
    final gmwfTokens = data['v3'] ?? 0;

    final zakatAmount = zakatTokens * 20;
    final nonZakatAmount = nonZakatTokens * 100;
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

        return LayoutBuilder(
          builder: (context, constraints) {
            final c = context.comfort;
            final isWide = constraints.maxWidth >= 980;
            final isMedium = constraints.maxWidth >= 620;
            final cardWidth = isWide
                ? (constraints.maxWidth - 48) / 5
                : (isMedium ? (constraints.maxWidth - 12) / 2 : constraints.maxWidth);

            final tokensColor = c.chart1;
            final revenueColor = c.chart2;
            final prescColor = c.chart3;
            final dispColor = c.info;
            final peakColor = c.chart4;

            return Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                SizedBox(
                  width: cardWidth,
                  child: _buildKpiCard(
                    title: "Total Tokens",
                    mainCount: NumberFormat('#,###').format(totalTokens),
                    trendText: "Today",
                    isPositiveTrend: true,
                    badgeColor: tokensColor,
                    badgeIcon: Icons.people_alt_rounded,
                    subItems: [
                      {'label': BranchLabels.isKarachiBranch(branchId) ? BranchLabels.karachiZakatLabel : 'Zakat (Rs 20)', 'val': NumberFormat('#,###').format(zakatTokens)},
                      {'label': BranchLabels.isKarachiBranch(branchId) ? BranchLabels.karachiNonZakatLabel : 'Non-Zakat (Rs 100)', 'val': NumberFormat('#,###').format(nonZakatTokens)},
                      {'label': 'GMWF (Free)', 'val': NumberFormat('#,###').format(gmwfTokens)},
                    ],
                    t: t,
                  ),
                ),
                SizedBox(
                  width: cardWidth,
                  child: _buildKpiCard(
                    title: "Total Prescriptions",
                    mainCount: NumberFormat('#,###').format(prescribed),
                    trendText: "+8% vs yest",
                    isPositiveTrend: true,
                    badgeColor: prescColor,
                    badgeIcon: Icons.assignment_rounded,
                    subItems: [
                      {'label': 'Waiting', 'val': NumberFormat('#,###').format(waitingDoctor)},
                      {'label': 'Prescribed', 'val': NumberFormat('#,###').format(prescribed)},
                    ],
                    t: t,
                  ),
                ),
                SizedBox(
                  width: cardWidth,
                  child: _buildKpiCard(
                    title: "Total Dispensary",
                    mainCount: NumberFormat('#,###').format(dispensed),
                    trendText: "+5% vs yest",
                    isPositiveTrend: true,
                    badgeColor: dispColor,
                    badgeIcon: Icons.medication_liquid_rounded,
                    subItems: [
                      {'label': 'Pending', 'val': NumberFormat('#,###').format(pendingDisp)},
                      {'label': 'Dispensed', 'val': NumberFormat('#,###').format(dispensed)},
                    ],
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
                    badgeIcon: Icons.emoji_events_rounded,
                    subItems: [
                      {'label': 'Record Date', 'val': peakDate},
                      {'label': 'Today Dealt', 'val': NumberFormat('#,###').format(totalTokens)},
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
                    badgeIcon: Icons.account_balance_wallet_rounded,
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
  }) {
    final trendColor = isPositiveTrend
        ? c.success
        : c.danger;

    return ClipRRect(
      borderRadius: BorderRadius.circular(16),
      child: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              Color.alphaBlend(
                badgeColor.withValues(alpha: 0.06),
                c.surface,
              ),
              c.surface,
            ],
          ),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: badgeColor.withValues(alpha: 0.24),
            width: 1,
          ),
        ),
        child: Stack(
          children: [
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: 2.5,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [
                      badgeColor,
                      badgeColor.withValues(alpha: 0.45),
                    ],
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        width: 34,
                        height: 34,
                        decoration: BoxDecoration(
                          color: badgeColor.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: badgeColor.withValues(alpha: 0.32),
                            width: 1,
                          ),
                        ),
                        child: Icon(badgeIcon, color: badgeColor, size: 17),
                      ),
                      const SizedBox(width: 9),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              title,
                              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: c.textSecondary),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            const SizedBox(height: 3),
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.center,
                              children: [
                                Flexible(
                                  child: FittedBox(
                                    fit: BoxFit.scaleDown,
                                    alignment: Alignment.centerLeft,
                                    child: Text(
                                      mainCount,
                                      style: TextStyle(
                                        fontSize: 22,
                                        fontWeight: FontWeight.w900,
                                        color: c.textPrimary,
                                        letterSpacing: -0.5,
                                      ),
                                    ),
                                  ),
                                ),
                                if (trendText.isNotEmpty) ...[
                                  const SizedBox(width: 6),
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 5.5, vertical: 2),
                                    decoration: BoxDecoration(
                                      color: trendColor.withValues(alpha: 0.15),
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          isPositiveTrend ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded,
                                          size: 10,
                                          color: trendColor,
                                        ),
                                        const SizedBox(width: 2),
                                        Text(
                                          trendText,
                                          style: TextStyle(
                                            fontSize: 9,
                                            fontWeight: FontWeight.w700,
                                            color: trendColor,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Container(
                    padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 8),
                    decoration: BoxDecoration(
                      color: c.surfaceSunken,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: c.border, width: 0.8),
                    ),
                    child: Row(
                      children: subItems.map((item) {
                        return Expanded(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 2),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Text(
                                    item['label'] ?? '',
                                    style: TextStyle(fontSize: 10, fontWeight: FontWeight.w500, color: c.textMuted),
                                    textAlign: TextAlign.center,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Text(
                                    item['val'] ?? '0',
                                    style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: c.textPrimary),
                                    textAlign: TextAlign.center,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      }).toList(),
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

  // ───────────────────────────────────────────────────────────────────────────
  // 3. Middle Section (Performance Overview Multi-line Chart & Quick Actions)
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
          return IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(flex: 2, child: perfCard),
                const SizedBox(width: 14),
                Expanded(flex: 1, child: mixCard),
              ],
            ),
          );
        }
        return Column(
          children: [
            perfCard,
            const SizedBox(height: 14),
            mixCard,
          ],
        );
      },
    );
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
    final tokensColor = c.chart1;
    final prescColor = c.chart3;
    final dispColor = c.info;

    double maxY = 4;
    for (final v in [...tokensData, ...prescData, ...dispData]) {
      if (v > maxY) maxY = v;
    }
    maxY = (maxY * 1.18).ceilToDouble();

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: c.border, width: 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Performance Overview',
                      style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w800, color: c.textPrimary),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      _selectedCampFilter == 'haji'
                          ? 'Haji Camp Dispensary Data'
                          : (_selectedCampFilter == 'saddar' ? 'Saddar Dispensary Data' : 'Collective Branch Performance'),
                      style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: c.brand),
                    ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.all(2),
                decoration: BoxDecoration(
                  color: c.surfaceSunken,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: c.border),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _chartModeButton(t, label: 'Trend', icon: Icons.show_chart_rounded, active: !_showBarChart, onTap: () => setState(() => _showBarChart = false)),
                    _chartModeButton(t, label: 'Bars', icon: Icons.bar_chart_rounded, active: _showBarChart, onTap: () => setState(() => _showBarChart = true)),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              DropdownButtonHideUnderline(
                child: DropdownButton<String>(
                  value: _chartRange,
                  isDense: true,
                  dropdownColor: c.surface,
                  icon: Icon(Icons.keyboard_arrow_down_rounded, size: 18, color: c.textSecondary),
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: c.textPrimary),
                  items: const [
                    DropdownMenuItem(value: '7d', child: Text('Last 7 Days')),
                    DropdownMenuItem(value: '14d', child: Text('Last 14 Days')),
                    DropdownMenuItem(value: '30d', child: Text('Last 30 Days')),
                    DropdownMenuItem(value: 'month', child: Text('This Month')),
                  ],
                  onChanged: (val) {
                    if (val != null) setState(() => _chartRange = val);
                  },
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _buildTotalMetricBadge(label: 'Tokens', count: tokensTotal, color: tokensColor, icon: Icons.confirmation_number_outlined, t: t),
              _buildTotalMetricBadge(label: 'Prescriptions', count: prescTotal, color: prescColor, icon: Icons.medical_services_outlined, t: t),
              _buildTotalMetricBadge(label: 'Dispensed', count: dispTotal, color: dispColor, icon: Icons.medication_outlined, t: t),
              _buildTotalMetricBadge(label: 'Total Activity', count: tokensTotal + prescTotal + dispTotal, color: c.brand, icon: Icons.query_stats_rounded, t: t),
            ],
          ),
          const SizedBox(height: 12),
          Container(
            height: 215,
            width: double.infinity,
            padding: const EdgeInsets.fromLTRB(10, 14, 14, 8),
            decoration: BoxDecoration(
              color: c.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: c.border),
            ),
            child: tokensData.isEmpty
                ? Center(child: Text('No chart data for this period', style: TextStyle(color: c.textSecondary, fontSize: 12)))
                : (_showBarChart
                    ? _buildFlBarChart(t, labels, tokensData, prescData, dispData, tokensColor, prescColor, dispColor, maxY)
                    : _buildFlLineChart(t, labels, tokensData, prescData, dispData, tokensColor, prescColor, dispColor, maxY)),
          ),
        ],
      ),
    );
  }

  Widget _chartModeButton(RoleThemeData t, {required String label, required IconData icon, required bool active, required VoidCallback onTap}) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        decoration: BoxDecoration(
          color: active ? c.brand.withValues(alpha: 0.14) : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 14, color: active ? c.brand : c.textSecondary),
            const SizedBox(width: 4),
            Text(label, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: active ? c.brand : c.textSecondary)),
          ],
        ),
      ),
    );
  }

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
  ) {
    final step = labels.length > 10 ? (labels.length / 6).ceil() : 1;
    return LineChart(
      LineChartData(
        minY: 0,
        maxY: maxY,
        gridData: FlGridData(
          show: true,
          drawVerticalLine: false,
          getDrawingHorizontalLine: (_) => FlLine(color: c.border, strokeWidth: 1, dashArray: [4, 4]),
        ),
        borderData: FlBorderData(show: false),
        titlesData: FlTitlesData(
          topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
          rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
          leftTitles: AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              reservedSize: 34,
              getTitlesWidget: (val, meta) {
                if (val == meta.max && val % 1 != 0) return const SizedBox.shrink();
                return Text(
                  val.toInt().toString(),
                  style: TextStyle(fontSize: 10, color: c.textMuted, fontWeight: FontWeight.w600),
                );
              },
            ),
          ),
          bottomTitles: AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              reservedSize: 22,
              interval: 1,
              getTitlesWidget: (val, _) {
                final i = val.toInt();
                if (i < 0 || i >= labels.length || i % step != 0) return const SizedBox.shrink();
                return Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(labels[i], style: TextStyle(fontSize: 10, color: c.textSecondary, fontWeight: FontWeight.w600)),
                );
              },
            ),
          ),
        ),
        lineTouchData: LineTouchData(
          touchTooltipData: LineTouchTooltipData(
            getTooltipColor: (_) => c.surface,
            tooltipBorder: BorderSide(color: c.border),
            getTooltipItems: (spots) => spots.map((s) {
              final name = s.barIndex == 0 ? 'Tokens' : (s.barIndex == 1 ? 'Prescribed' : 'Dispensed');
              return LineTooltipItem('$name: ${s.y.toInt()}', TextStyle(color: s.bar.color ?? c.textPrimary, fontWeight: FontWeight.w700, fontSize: 11.5));
            }).toList(),
          ),
        ),
        lineBarsData: [
          LineChartBarData(
            spots: [for (var i = 0; i < tokensData.length; i++) FlSpot(i.toDouble(), tokensData[i])],
            isCurved: true,
            preventCurveOverShooting: true,
            color: tokensColor,
            barWidth: 2.6,
            dotData: FlDotData(show: tokensData.length <= 14),
            belowBarData: BarAreaData(
              show: true,
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [tokensColor.withValues(alpha: 0.18), tokensColor.withValues(alpha: 0.0)],
              ),
            ),
          ),
          LineChartBarData(
            spots: [for (var i = 0; i < prescData.length; i++) FlSpot(i.toDouble(), prescData[i])],
            isCurved: true,
            preventCurveOverShooting: true,
            color: prescColor,
            barWidth: 2.2,
            dotData: const FlDotData(show: false),
          ),
          LineChartBarData(
            spots: [for (var i = 0; i < dispData.length; i++) FlSpot(i.toDouble(), dispData[i])],
            isCurved: true,
            preventCurveOverShooting: true,
            color: dispColor,
            barWidth: 2.2,
            dashArray: [5, 3],
            dotData: const FlDotData(show: false),
          ),
        ],
      ),
    );
  }

  Widget _buildFlBarChart(
    RoleThemeData t,
    List<String> labels,
    List<double> tokensData,
    List<double> prescData,
    List<double> dispData,
    Color tokensColor,
    Color prescColor,
    Color dispColor,
    double maxY,
  ) {
    final step = labels.length > 10 ? (labels.length / 6).ceil() : 1;
    final barW = labels.length > 14 ? 6.0 : 12.0;
    return BarChart(
      BarChartData(
        minY: 0,
        maxY: maxY,
        gridData: FlGridData(
          show: true,
          drawVerticalLine: false,
          getDrawingHorizontalLine: (_) => FlLine(color: c.border, strokeWidth: 1, dashArray: [4, 4]),
        ),
        borderData: FlBorderData(show: false),
        titlesData: FlTitlesData(
          topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
          rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
          leftTitles: AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              reservedSize: 34,
              getTitlesWidget: (val, meta) {
                if (val == meta.max && val % 1 != 0) return const SizedBox.shrink();
                return Text(val.toInt().toString(), style: TextStyle(fontSize: 10, color: c.textMuted, fontWeight: FontWeight.w600));
              },
            ),
          ),
          bottomTitles: AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              reservedSize: 22,
              getTitlesWidget: (val, _) {
                final i = val.toInt();
                if (i < 0 || i >= labels.length || i % step != 0) return const SizedBox.shrink();
                return Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(labels[i], style: TextStyle(fontSize: 10, color: c.textSecondary, fontWeight: FontWeight.w600)),
                );
              },
            ),
          ),
        ),
        barTouchData: BarTouchData(
          touchTooltipData: BarTouchTooltipData(
            getTooltipColor: (_) => c.surface,
            tooltipBorder: BorderSide(color: c.border),
            getTooltipItem: (group, groupIndex, rod, rodIndex) {
              final name = rodIndex == 0 ? 'Tokens' : (rodIndex == 1 ? 'Prescribed' : 'Dispensed');
              return BarTooltipItem('$name: ${rod.toY.toInt()}', TextStyle(color: rod.color ?? c.textPrimary, fontWeight: FontWeight.w700, fontSize: 11.5));
            },
          ),
        ),
        barGroups: [
          for (var i = 0; i < tokensData.length; i++)
            BarChartGroupData(
              x: i,
              barsSpace: 2,
              barRods: [
                BarChartRodData(toY: tokensData[i], color: tokensColor, width: barW, borderRadius: const BorderRadius.vertical(top: Radius.circular(3))),
                BarChartRodData(toY: i < prescData.length ? prescData[i] : 0, color: prescColor, width: barW, borderRadius: const BorderRadius.vertical(top: Radius.circular(3))),
                BarChartRodData(toY: i < dispData.length ? dispData[i] : 0, color: dispColor, width: barW, borderRadius: const BorderRadius.vertical(top: Radius.circular(3))),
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

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: c.border, width: 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Token Mix & Pipeline', style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w800, color: c.textPrimary)),
          const SizedBox(height: 2),
          Text('Category split & stage completion', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: c.textSecondary)),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: c.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: c.border),
            ),
            child: Column(
              children: [
                SizedBox(
                  width: 112,
                  height: 112,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      PieChart(
                        PieChartData(
                          centerSpaceRadius: 36,
                          sectionsSpace: hasMix ? 3 : 0,
                          sections: hasMix
                              ? [
                                  if (zakat > 0) PieChartSectionData(value: zakat.toDouble(), color: zakatColor, radius: 16, showTitle: false),
                                  if (nonZakat > 0) PieChartSectionData(value: nonZakat.toDouble(), color: nonZakatColor, radius: 16, showTitle: false),
                                  if (gmwf > 0) PieChartSectionData(value: gmwf.toDouble(), color: gmwfColor, radius: 16, showTitle: false),
                                ]
                              : [PieChartSectionData(value: 1, color: c.border, radius: 15, showTitle: false)],
                        ),
                      ),
                      Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(NumberFormat('#,###').format(total), style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900, color: c.textPrimary)),
                          Text('tokens', style: TextStyle(fontSize: 10, color: c.textSecondary)),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  alignment: WrapAlignment.center,
                  children: [
                    _mixPillChip(t, 'Zakat', zakat, zakatColor),
                    _mixPillChip(t, 'Non-Zakat', nonZakat, nonZakatColor),
                    _mixPillChip(t, 'Free', gmwf, gmwfColor),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          _pipelineProgressRow(t, 'Doctor Prescribed', prescribed, total, prescPct, gmwfColor),
          const SizedBox(height: 10),
          _pipelineProgressRow(t, 'Medicine Dispensed', dispensed, total, dispPct, dispColor),
          const SizedBox(height: 10),
          _pipelineProgressRow(t, 'Active Queue (Wait + Disp)', queueCount, total, queuePct, warnColor),
        ],
      ),
    );
  }

  Widget _mixPillChip(RoleThemeData t, String label, int count, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: c.surfaceSunken,
        borderRadius: BorderRadius.circular(99),
        border: Border.all(color: c.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(width: 8, height: 8, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
          const SizedBox(width: 6),
          Text('$label  ', style: TextStyle(fontSize: 11, color: c.textSecondary, fontWeight: FontWeight.w600)),
          Text('$count', style: TextStyle(fontSize: 11, color: c.textPrimary, fontWeight: FontWeight.w800)),
        ],
      ),
    );
  }

  Widget _pipelineProgressRow(RoleThemeData t, String label, int count, int total, double pct, Color color) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(label, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: c.textSecondary)),
            Text('$count / $total (${(pct * 100).round()}%)', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: c.textPrimary)),
          ],
        ),
        const SizedBox(height: 5),
        ClipRRect(
          borderRadius: BorderRadius.circular(99),
          child: LinearProgressIndicator(
            value: pct,
            minHeight: 7,
            backgroundColor: c.surfaceSunken,
            valueColor: AlwaysStoppedAnimation<Color>(color),
          ),
        ),
      ],
    );
  }

  Widget _buildTotalMetricBadge({
    required String label,
    required int count,
    required Color color,
    required IconData icon,
    required RoleThemeData t,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
      decoration: BoxDecoration(
        color: Color.alphaBlend(color.withValues(alpha: 0.14), c.surface),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.33), width: 1.2),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(width: 7),
          Text(
            "$label: ",
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: c.textSecondary),
          ),
          Text(
            NumberFormat('#,###').format(count),
            style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w900, color: color),
          ),
        ],
      ),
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
    final eBox = Hive.box(LocalStorageService.entriesBox);
    final keys = eBox.keys.toList(growable: false);
    final values = eBox.values.toList(growable: false);
    final q = query.toLowerCase().trim();
    final qClean = q.replaceAll('-', '').replaceAll(' ', '');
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
                d['dispenseDate'] = DateFormat('dd MMM yyyy').format(LocalStorageService.parseDdMMyy(dk));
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
      body = Padding(
        padding: const EdgeInsets.symmetric(vertical: 28),
        child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: c.brand)),
          const SizedBox(width: 10),
          Text('Loading branch records…', style: GText.body2(c.textSecondary)),
        ]),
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
      decoration: BoxDecoration(color: c.surface, borderRadius: OfficeErp.radius, border: Border.all(color: c.border)),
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
        if (v != null && v.toString().trim().isNotEmpty && v.toString().trim() != 'N/A' && v.toString().trim() != '-') {
          return v.toString().trim();
        }
      }
      return null;
    }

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
          ('Visits', r.visitsText),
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
          ('Blood Pressure', bp != null ? '$bp mmHg' : ''),
          ('Blood Sugar', sugar != null ? '$sugar mg/dL' : ''),
          ('Temperature', temp != null ? '$temp °C' : ''),
          ('Weight', weight != null ? '$weight kg' : ''),
          ('Pulse', pulse != null ? '$pulse bpm' : ''),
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
                          return mDose.isNotEmpty ? '$mName ($mDose)' : mName;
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
// Custom Painters for Sparklines and Performance Charts
// ─────────────────────────────────────────────────────────────────────────────




class _PerformanceMultiLinePainter extends CustomPainter {
  final GComfortColors theme;
  final Color tokensColor;
  final Color prescriptionsColor;
  final Color dispensaryColor;
  final List<double> tokensData;
  final List<double> prescriptionsData;
  final List<double> dispensaryData;
  final List<String> dateLabels;
  final int? hoveredIndex;

  const _PerformanceMultiLinePainter({
    required this.theme,
    required this.tokensColor,
    required this.prescriptionsColor,
    required this.dispensaryColor,
    required this.tokensData,
    required this.prescriptionsData,
    required this.dispensaryData,
    required this.dateLabels,
    this.hoveredIndex,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final gridPaint = Paint()
      ..color = theme.border.withValues(alpha: 0.55)
      ..strokeWidth = 1;

    // Available chart curve height (leaving 26px for date labels at bottom)
    final h = size.height - 28;

    // Draw horizontal grid lines
    const gridLines = 4;
    final yStep = h / gridLines;
    for (int i = 0; i <= gridLines; i++) {
      final y = i * yStep;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), gridPaint);
    }

    if (tokensData.isEmpty) return;

    double maxVal = 1.0;
    for (final v in [...tokensData, ...prescriptionsData, ...dispensaryData]) {
      if (v > maxVal) maxVal = v;
    }

    // Leave comfortable margin at top so point number badges never clip off
    List<double> normalize(List<double> raw) {
      return raw.map((v) => (1.0 - ((v / maxVal) * 0.68 + 0.16)).clamp(0.06, 0.94)).toList();
    }

    final normTokens = normalize(tokensData);
    final normPresc = normalize(prescriptionsData);
    final normDisp = normalize(dispensaryData);

    // Draw curves
    _drawSmoothCurve(canvas, size, h, normTokens, tokensColor, true);
    _drawSmoothCurve(canvas, size, h, normPresc, prescriptionsColor, true);
    _drawSmoothCurve(canvas, size, h, normDisp, dispensaryColor, true);

    // Draw bottom date labels
    if (dateLabels.isNotEmpty) {
      final int step = (dateLabels.length / 7).ceil().clamp(1, 10);
      final double xStep = size.width / (dateLabels.length - 1).clamp(1, 9999);

      for (int i = 0; i < dateLabels.length; i += step) {
        final tp = TextPainter(
          text: TextSpan(
            text: dateLabels[i],
            style: TextStyle(
              fontSize: 9.5,
              fontWeight: FontWeight.w600,
              color: theme.textSecondary.withValues(alpha: 0.85),
            ),
          ),
          textDirection: ui.TextDirection.ltr,
        )..layout();
        final double xPos = (i * xStep - (tp.width / 2)).clamp(2.0, size.width - tp.width - 2.0);
        tp.paint(canvas, Offset(xPos, size.height - 14));
      }
    }

    // Draw numbers on each point
    _drawPointNumbers(canvas, size, h, normTokens, normPresc, normDisp);

    // Draw hover indicator & inspection card if active
    _drawHoverTooltip(canvas, size, h, normTokens, normPresc, normDisp);
  }

  void _drawPointNumbers(
    Canvas canvas,
    Size size,
    double h,
    List<double> normTokens,
    List<double> normPresc,
    List<double> normDisp,
  ) {
    final int n = tokensData.length;
    if (n == 0) return;
    final double xStep = size.width / (n - 1).clamp(1, 9999);

    for (int i = 0; i < n; i++) {
      if (hoveredIndex == i) continue; // Hover tooltip renders full breakdown

      final x = i * xStep;
      final tVal = tokensData[i].toInt();
      final pVal = prescriptionsData[i].toInt();
      final dVal = dispensaryData[i].toInt();

      final yT = normTokens[i] * h;
      final yP = normPresc[i] * h;
      final yD = normDisp[i] * h;
      final minY = [yT, yP, yD].reduce((a, b) => a < b ? a : b);

      // Case 1: All three are zero
      if (tVal == 0 && pVal == 0 && dVal == 0) {
        _paintBadge(
          canvas: canvas,
          size: size,
          x: x,
          y: yT - 8,
          text: '0',
          textColor: theme.textMuted.withValues(alpha: 0.55),
          bgColor: Colors.transparent,
          borderColor: Colors.transparent,
          isZero: true,
        );
        continue;
      }

      // Case 2: All three series are equal and > 0
      if (tVal == pVal && pVal == dVal) {
        _paintBadge(
          canvas: canvas,
          size: size,
          x: x,
          y: yT - 16,
          text: '$tVal',
          textColor: theme.textPrimary,
          bgColor: theme.surfaceSunken,
          borderColor: tokensColor.withValues(alpha: 0.70),
          isBold: true,
        );
        continue;
      }

      // Case 3: Only one series has activity (> 0)
      if (tVal > 0 && pVal == 0 && dVal == 0) {
        _paintBadge(
          canvas: canvas,
          size: size,
          x: x,
          y: yT - 15,
          text: 'T: $tVal',
          textColor: tokensColor,
          bgColor: theme.surface,
          borderColor: tokensColor.withValues(alpha: 0.60),
          isBold: true,
        );
        continue;
      }
      if (pVal > 0 && tVal == 0 && dVal == 0) {
        _paintBadge(
          canvas: canvas,
          size: size,
          x: x,
          y: yP - 15,
          text: 'Rx: $pVal',
          textColor: prescriptionsColor,
          bgColor: theme.surface,
          borderColor: prescriptionsColor.withValues(alpha: 0.60),
          isBold: true,
        );
        continue;
      }
      if (dVal > 0 && tVal == 0 && pVal == 0) {
        _paintBadge(
          canvas: canvas,
          size: size,
          x: x,
          y: yD - 15,
          text: 'D: $dVal',
          textColor: dispensaryColor,
          bgColor: theme.surface,
          borderColor: dispensaryColor.withValues(alpha: 0.60),
          isBold: true,
        );
        continue;
      }

      // Case 4: Multiple non-zero values that differ:
      // Render clean, non-overlapping multi-value pill above highest point
      final spans = <InlineSpan>[];
      if (tVal > 0) {
        spans.add(TextSpan(
          text: 'T:$tVal',
          style: TextStyle(
            color: tokensColor,
            fontWeight: FontWeight.w800,
            fontSize: 9.5,
          ),
        ));
      }
      if (pVal > 0) {
        if (spans.isNotEmpty) spans.add(const TextSpan(text: '  ', style: TextStyle(fontSize: 8)));
        spans.add(TextSpan(
          text: 'Rx:$pVal',
          style: TextStyle(
            color: prescriptionsColor,
            fontWeight: FontWeight.w800,
            fontSize: 9.5,
          ),
        ));
      }
      if (dVal > 0) {
        if (spans.isNotEmpty) spans.add(const TextSpan(text: '  ', style: TextStyle(fontSize: 8)));
        spans.add(TextSpan(
          text: 'D:$dVal',
          style: TextStyle(
            color: dispensaryColor,
            fontWeight: FontWeight.w800,
            fontSize: 9.5,
          ),
        ));
      }

      final tp = TextPainter(
        text: TextSpan(children: spans),
        textDirection: ui.TextDirection.ltr,
      )..layout();

      final pillW = tp.width + 10;
      final pillH = tp.height + 4;
      final pillX = (x - pillW / 2).clamp(4.0, size.width - pillW - 4.0);
      final pillY = (minY - 17).clamp(3.0, size.height - pillH - 3.0);

      final rrect = RRect.fromRectAndRadius(
        Rect.fromLTWH(pillX, pillY, pillW, pillH),
        const Radius.circular(6),
      );
      canvas.drawRRect(
        rrect,
        Paint()..color = theme.surfaceSunken,
      );
      canvas.drawRRect(
        rrect,
        Paint()
          ..color = theme.border.withValues(alpha: 0.85)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.0,
      );

      tp.paint(
        canvas,
        Offset(pillX + (pillW - tp.width) / 2, pillY + (pillH - tp.height) / 2),
      );
    }
  }

  void _drawHoverTooltip(
    Canvas canvas,
    Size size,
    double h,
    List<double> normTokens,
    List<double> normPresc,
    List<double> normDisp,
  ) {
    if (hoveredIndex == null) return;
    final int idx = hoveredIndex!;
    if (idx < 0 || idx >= tokensData.length) return;

    final double xStep = size.width / (tokensData.length - 1).clamp(1, 9999);
    final double x = idx * xStep;

    // 1. Vertical indicator line
    final linePaint = Paint()
      ..color = theme.brand.withValues(alpha: 0.43)
      ..strokeWidth = 1.5
      ..style = PaintingStyle.stroke;
    canvas.drawLine(Offset(x, 0), Offset(x, h), linePaint);

    final tVal = tokensData[idx].toInt();
    final pVal = prescriptionsData[idx].toInt();
    final dVal = dispensaryData[idx].toInt();

    final yT = normTokens[idx] * h;
    final yP = normPresc[idx] * h;
    final yD = normDisp[idx] * h;

    // Highlight circles on each series dot
    final ringPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.0;

    ringPaint.color = tokensColor;
    canvas.drawCircle(Offset(x, yT), 5.5, ringPaint);
    ringPaint.color = prescriptionsColor;
    canvas.drawCircle(Offset(x, yP), 5.5, ringPaint);
    ringPaint.color = dispensaryColor;
    canvas.drawCircle(Offset(x, yD), 5.5, ringPaint);

    // 2. Floating Tooltip Card
    final dateStr = idx < dateLabels.length ? dateLabels[idx] : '';
    final tooltipSpan = TextSpan(
      children: [
        if (dateStr.isNotEmpty)
          TextSpan(
            text: '$dateStr\n',
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w800,
              color: theme.textPrimary,
            ),
          ),
        TextSpan(
          text: 'Tokens: $tVal  ',
          style: TextStyle(
            fontSize: 10,
            fontWeight: FontWeight.w700,
            color: tokensColor,
          ),
        ),
        TextSpan(
          text: 'Rx: $pVal  ',
          style: TextStyle(
            fontSize: 10,
            fontWeight: FontWeight.w700,
            color: prescriptionsColor,
          ),
        ),
        TextSpan(
          text: 'Disp: $dVal',
          style: TextStyle(
            fontSize: 10,
            fontWeight: FontWeight.w700,
            color: dispensaryColor,
          ),
        ),
      ],
    );

    final tp = TextPainter(
      text: tooltipSpan,
      textAlign: TextAlign.center,
      textDirection: ui.TextDirection.ltr,
    )..layout();

    final cardW = tp.width + 16;
    final cardH = tp.height + 12;
    final cardX = (x - cardW / 2).clamp(6.0, size.width - cardW - 6.0);
    final minY = [yT, yP, yD].reduce((a, b) => a < b ? a : b);
    var cardY = minY - cardH - 12;
    if (cardY < 4) cardY = minY + 16;

    final rrect = RRect.fromRectAndRadius(
      Rect.fromLTWH(cardX, cardY, cardW, cardH),
      const Radius.circular(8),
    );

    canvas.drawRRect(
      rrect.shift(const Offset(0, 3)),
      Paint()
        ..color = theme.textPrimary.withValues(alpha: 0.20)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5),
    );

    canvas.drawRRect(
      rrect,
      Paint()..color = theme.surface,
    );

    canvas.drawRRect(
      rrect,
      Paint()
        ..color = theme.brand.withValues(alpha: 0.45)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2,
    );

    tp.paint(
      canvas,
      Offset(cardX + (cardW - tp.width) / 2, cardY + (cardH - tp.height) / 2),
    );
  }

  void _paintBadge({
    required Canvas canvas,
    required Size size,
    required double x,
    required double y,
    required String text,
    required Color textColor,
    required Color bgColor,
    required Color borderColor,
    bool isZero = false,
    bool isBold = false,
  }) {
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          fontSize: isZero ? 8.5 : (isBold ? 10.5 : 9.5),
          fontWeight: isZero ? FontWeight.w500 : (isBold ? FontWeight.w900 : FontWeight.w800),
          color: textColor,
          letterSpacing: -0.2,
        ),
      ),
      textDirection: ui.TextDirection.ltr,
    )..layout();

    final pillW = tp.width + (isZero ? 4 : 8);
    final pillH = tp.height + (isZero ? 2 : 4);
    final pillX = (x - pillW / 2).clamp(3.0, size.width - pillW - 3.0);
    final pillY = (y - pillH / 2).clamp(2.0, size.height - pillH - 2.0);

    if (bgColor != Colors.transparent) {
      final rrect = RRect.fromRectAndRadius(
        Rect.fromLTWH(pillX, pillY, pillW, pillH),
        const Radius.circular(6),
      );
      canvas.drawRRect(rrect, Paint()..color = bgColor);
      if (borderColor != Colors.transparent) {
        canvas.drawRRect(
          rrect,
          Paint()
            ..color = borderColor
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.0,
        );
      }
    }

    tp.paint(
      canvas,
      Offset(pillX + (pillW - tp.width) / 2, pillY + (pillH - tp.height) / 2),
    );
  }

  void _drawSmoothCurve(Canvas canvas, Size size, double h, List<double> normalizedPoints, Color color, bool fillArea) {
    if (normalizedPoints.isEmpty) return;

    final xStep = size.width / (normalizedPoints.length - 1).clamp(1, 9999);

    final path = Path();
    final fillPath = Path();

    path.moveTo(0, normalizedPoints[0] * h);
    fillPath.moveTo(0, h);
    fillPath.lineTo(0, normalizedPoints[0] * h);

    for (int i = 0; i < normalizedPoints.length - 1; i++) {
      final x1 = i * xStep;
      final y1 = normalizedPoints[i] * h;
      final x2 = (i + 1) * xStep;
      final y2 = normalizedPoints[i + 1] * h;

      final cx1 = x1 + (x2 - x1) / 2;
      final cy1 = y1;
      final cx2 = x1 + (x2 - x1) / 2;
      final cy2 = y2;

      path.cubicTo(cx1, cy1, cx2, cy2, x2, y2);
      fillPath.cubicTo(cx1, cy1, cx2, cy2, x2, y2);
    }

    fillPath.lineTo(size.width, h);
    fillPath.close();

    if (fillArea) {
      final gradientPaint = Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            color.withValues(alpha: 0.22),
            color.withValues(alpha: 0.0),
          ],
        ).createShader(Rect.fromLTWH(0, 0, size.width, h));
      canvas.drawPath(fillPath, gradientPaint);
    }

    final strokePaint = Paint()
      ..color = color
      ..strokeWidth = 2.5
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    canvas.drawPath(path, strokePaint);

    // Draw dots
    final dotPaint = Paint()..color = color;
    final dotRing = Paint()..color = theme.surface;
    for (int i = 0; i < normalizedPoints.length; i++) {
      final x = i * xStep;
      final y = normalizedPoints[i] * h;
      canvas.drawCircle(Offset(x, y), 3.6, dotRing);
      canvas.drawCircle(Offset(x, y), 2.5, dotPaint);
    }
  }

  @override
  bool shouldRepaint(covariant _PerformanceMultiLinePainter oldDelegate) {
    return oldDelegate.theme != theme ||
        oldDelegate.tokensColor != tokensColor ||
        oldDelegate.prescriptionsColor != prescriptionsColor ||
        oldDelegate.dispensaryColor != dispensaryColor ||
        oldDelegate.hoveredIndex != hoveredIndex ||
        oldDelegate.tokensData != tokensData ||
        oldDelegate.prescriptionsData != prescriptionsData ||
        oldDelegate.dispensaryData != dispensaryData ||
        oldDelegate.dateLabels != dateLabels;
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
  late final bool isChild = p['isChild'] == true ||
      ((p['guardianCnic'] ?? '').toString().isNotEmpty && (p['patientCnic'] ?? p['cnic'] ?? '').toString().isEmpty);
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
      : [visits > 1 ? '$visits+ Visits' : '1st Visit', if (days > 1) '$days d course'].join(' · ');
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