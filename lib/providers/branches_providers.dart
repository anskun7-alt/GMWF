// lib/providers/branches_providers.dart
//
// Traditional Riverpod providers (no code-generation) for the Branches screen.
// Each provider is intentionally narrow: it manages one piece of state so that
// only the widgets that depend on it rebuild when it changes.

import 'package:gmwf/utils/quiet_log.dart';
import 'package:gmwf/services/branch_records.dart';
import 'package:gmwf/services/branch_desk_settings.dart';
import 'dart:async';
import 'dart:io';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:hive_flutter/hive_flutter.dart';

import '../services/branch_directory.dart';
import '../services/local_storage_service.dart';
import '../services/serial_branch.dart';
import '../services/dispensary_archive.dart';
import '../services/patient_record_rules.dart';
import '../services/patient_insights.dart';
import '../services/serials_service.dart';
import '../services/token_day_money.dart';
import '../services/visit_number.dart';
import '../services/camp_session_service.dart';
import '../services/quota_service.dart';
import '../services/network_health_service.dart';
import '../services/firestore_rest_service.dart';
import 'branch_records_day_index.dart';
import '../services/branch_lock.dart';
import '../services/branch_scope.dart';

import 'package:rxdart/rxdart.dart';
import 'package:flutter/foundation.dart';
import '../realtime/realtime_manager.dart';

// ─────────────────────────────────────────────────────────────────────────────
// 1. Branches list – streams all branches from local Hive storage.
//    If a specific branchId is provided (supervisor mode) it filters to that one.
// ─────────────────────────────────────────────────────────────────────────────

/// Holds the optional branchId for single-branch (supervisor) mode.
/// Set this from the widget before watching [branchesListProvider].
final singleBranchIdProvider = StateProvider<String?>((ref) => null);

/// Holds the active branchId tab selected externally (e.g. from Dashboard performance table).
final selectedBranchTabIdProvider = StateProvider<String?>((ref) => null);

List<Map<String, dynamic>> _getLocalBranchesList(String? singleId) {
  // One clean list (BranchDirectory): no 'global' / 'main', no duplicate spellings, camps
  // fold into their branch. "All Branches" is added only as the FIRST TAB — a filter that
  // shows every branch together — never as a branch of its own.
  final merged = <Map<String, dynamic>>[
    for (final b in BranchDirectory.list()) Map<String, dynamic>.from(b),
  ];

  // Branch lock (user, 2026-12-04): non-HQ users only ever get their own branch.
  if (singleId == null && !BranchLock.canPickOtherBranches()) {
    final own = BranchScope.homeBranch();
    if (own != null && own.isNotEmpty) singleId = own;
  }

  if (singleId != null) {
    final want = BranchDirectory.canonical(singleId) ?? singleId.toLowerCase();
    merged.retainWhere((b) => (b['id'] ?? '').toString().toLowerCase() == want);
  }

  if (singleId == null && merged.length > 1) {
    merged.insert(0, {'id': 'all', 'name': 'All Branches'});
  }
  return merged;
}

bool _cloudBranchDiscoveryDone = false;

/// Adds branches registered in Firestore that this PC doesn't know yet. Runs once
/// per app session (it reran a whole-collection read on every provider rebuild,
/// including each Sync tap). Branches live under 'branch:$id' (saveLocalBranch);
/// this used to write {id,name} stubs under the plain id, which overwrote a
/// branch's facilities/status in branch management, revived offboarded and
/// deleted branches, and showed legacy ids like 'jalalpur_jattan' as a second tab.
Future<void> _discoverCloudBranchesOnce() async {
  if (_cloudBranchDiscoveryDone) return;
  _cloudBranchDiscoveryDone = true;
  try {
    if (!Hive.isBoxOpen(LocalStorageService.branchesBox)) return;

    // Copies the old code left under plain ids ({id, name} stubs included) are joined
    // into the one record per branch and moved to `local_branches_merged` — not erased.
    await BranchRecords.migrate();

    final snap = await FirebaseFirestore.instance.collection('branches').get().timeout(const Duration(seconds: 8));
    for (final doc in snap.docs) {
      final rawId = doc.id.toLowerCase().trim();
      if (rawId.isEmpty || rawId == 'all' || rawId == 'global') continue;
      // Legacy/alias doc ids (old spellings, camps) fold into another branch.
      if (LocalStorageService.sanitizeBranchId(rawId, fallback: rawId) != rawId) continue;
      final data = doc.data();
      final status = (data['status'] ?? '').toString().toLowerCase();
      if (data['isOffboarded'] == true || data['isDeleted'] == true ||
          status == 'offboarded' || status == 'deleted' || status == 'inactive') {
        continue;
      }
      // Known under any of the keys in use: never overwrite its config.
      if (BranchRecords.has(rawId)) continue;
      final name = (data['name'] ?? data['title'] ?? rawId).toString();
      // The whole cloud record, not an {id, name} stub (a stub read as "all settings default").
      await BranchDeskSettings.mergeCloudRecord(rawId, {...data, 'name': name});
    }
  } catch (_) {
    _cloudBranchDiscoveryDone = false; // offline: try again on the next rebuild
  }
}

/// Streams the list of branches as [{id, name}] maps, sorted by name, backed by local Hive storage.
final branchesListProvider =
    StreamProvider<List<Map<String, dynamic>>>((ref) async* {
  final singleId = ref.watch(singleBranchIdProvider);
  yield _getLocalBranchesList(singleId);

  // Background cloud discovery for newly registered branches in Firestore
  unawaited(_discoverCloudBranchesOnce());

  final streams = <Stream<dynamic>>[];
  try {
    if (Hive.isBoxOpen(LocalStorageService.branchesBox)) {
      streams.add(Hive.box(LocalStorageService.branchesBox).watch());
    }
  } catch (e, st) { logQuiet(e, st, 'branches_providers#1'); }
  try {
    if (Hive.isBoxOpen('local_branches')) {
      streams.add(Hive.box('local_branches').watch());
    }
  } catch (e, st) { logQuiet(e, st, 'branches_providers#2'); }

  if (streams.isNotEmpty) {
    await for (final _ in Rx.merge(streams).debounceTime(const Duration(milliseconds: 200))) {
      yield _getLocalBranchesList(singleId);
    }
  }
});

// ─────────────────────────────────────────────────────────────────────────────
// 2. Date range filter
// ─────────────────────────────────────────────────────────────────────────────

class DateRange {
  final DateTime? start;
  final DateTime? end;
  const DateRange({this.start, this.end});
  bool get isToday => start == null && end == null;
  DateRange copyWith({DateTime? start, DateTime? end}) =>
      DateRange(start: start ?? this.start, end: end ?? this.end);
}

final branchDateRangeProvider =
    StateProvider<DateRange>((ref) => const DateRange());

// ─────────────────────────────────────────────────────────────────────────────
// 3. Dispensary-list filter chips
// ─────────────────────────────────────────────────────────────────────────────

/// Selected type filter: null = All, 'zakat', 'non-zakat', 'gmwf'
final branchTypeFilterProvider = StateProvider<String?>((ref) => null);

/// Selected sub-dispensary facility filter: null = All, 'kapayya', 'haji_camp'
final branchSubDispensaryFilterProvider = StateProvider<String?>((ref) => null);

/// Selected shift filter: null = All, 'day', 'night'
final branchShiftFilterProvider = StateProvider<String?>((ref) => null);

final branchMultiDayFilterProvider = StateProvider<bool>((ref) => false);

final branchMultiVisitFilterProvider = StateProvider<bool>((ref) => false);

/// Selected stage filter: 'all', 'waiting_doctor', 'waiting_dispensary', 'dispensed'
final branchStageFilterProvider = StateProvider<String>((ref) => 'all');

/// Selected token category filter: 'all', 'vitals', 'normal'
final branchTokenCategoryFilterProvider = StateProvider<String>((ref) => 'all');

// ─────────────────────────────────────────────────────────────────────────────
// 4. Reverted-patient IDs  (patients whose frequent-flag has been dismissed)
// ─────────────────────────────────────────────────────────────────────────────

final revertedPatientIdsProvider =
    StateProvider<Set<String>>((ref) => const {});

// ─────────────────────────────────────────────────────────────────────────────
// 5. Per-branch dispensary data + sync/error state
//
//    We use a Notifier family so each branch has its own isolated state.
//    The notifier owns the full load + background-sync pipeline so branches.dart
//    never needs to touch ValueNotifier maps or StreamSubscription bookkeeping.
// ─────────────────────────────────────────────────────────────────────────────

class DispensaryState {
  final List<Map<String, dynamic>> records;
  final bool isSyncing;
  final String? error;

  /// True once this PC's own records for the range are in [records] (shown at
  /// once; the cloud check keeps running while [isSyncing]).
  final bool localLoaded;

  const DispensaryState({
    this.records = const [],
    this.isSyncing = false,
    this.error,
    this.localLoaded = true,
  });

  DispensaryState copyWith({
    List<Map<String, dynamic>>? records,
    bool? isSyncing,
    String? error,
    bool clearError = false,
    bool? localLoaded,
  }) =>
      DispensaryState(
        records: records ?? this.records,
        isSyncing: isSyncing ?? this.isSyncing,
        error: clearError ? null : (error ?? this.error),
        localLoaded: localLoaded ?? this.localLoaded,
      );
}

class DispensaryNotifier
    extends AutoDisposeFamilyNotifier<DispensaryState, String> {
  StreamSubscription? _todaySubscription;
  // Bumped by every load(); a slower earlier load (e.g. "All Time") must not
  // overwrite the records of the range the user picked after it.
  int _loadGen = 0;
  static final Map<String, DateTime> _lastFirestoreFetch = {};
  static void clearFetchCache() {
    _lastFirestoreFetch.clear();
    try {
      if (Hive.isBoxOpen('branch_data_cache')) {
        final box = Hive.box('branch_data_cache');
        final emptyKeys = <dynamic>[];
        for (final k in box.keys) {
          final v = box.get(k);
          if (v is List && v.isEmpty) {
            emptyKeys.add(k);
          }
        }
        if (emptyKeys.isNotEmpty) {
          box.deleteAll(emptyKeys);
        }
      }
    } catch (e, st) { logQuiet(e, st, 'branches_providers#3'); }
  }

  // The branchId is available as `arg` from the family provider, normalized to lowercase.
  String get branchId => arg.toLowerCase().trim();

  @override
  DispensaryState build(String arg) {
    ref.onDispose(() {
      _stopTodayListener();
      _loadGen++; // a load still running belongs to the range that was left
    });

    final dateRange = ref.watch(branchDateRangeProvider);
    final DateTime effectiveStart;
    final DateTime effectiveEnd;
    if (dateRange.start != null && dateRange.end != null) {
      effectiveStart = dateRange.start!;
      effectiveEnd = dateRange.end!.add(const Duration(days: 1));
    } else {
      final now = DateTime.now();
      effectiveStart = DateTime(now.year, now.month, now.day);
      effectiveEnd = DateTime(now.year, now.month, now.day + 1);
    }

    Future.microtask(() => load(effectiveStart, effectiveEnd));
    return const DispensaryState(isSyncing: true, localLoaded: false);
  }

  // ── Public API ──────────────────────────────────────────────────────────────

  Future<void> load(DateTime start, DateTime end) async {
    final gen = ++_loadGen;
    _stopTodayListener();
    state = state.copyWith(isSyncing: true, clearError: true, records: [], localLoaded: false);

    final days = _dateStrings(start, end);
    final todayKey = DateFormat('ddMMyy').format(DateTime.now());

    // This PC's own records for every day of the range at once (2026-12-03, user: "takes a
    // lot of time"). Nothing waits on the network for this step.
    try {
      await _emitLocalSnapshot(days, gen);
    } catch (e) {
      debugPrint('[DispensaryNotifier] local snapshot note: $e');
    }
    if (gen != _loadGen) return;
    if (!state.localLoaded) state = state.copyWith(localLoaded: true);

    await _runBackgroundSync(days, todayKey, gen);
  }

  Future<void> _emitLocalSnapshot(List<String> days, int gen) async {
    final rows = <Map<String, dynamic>>[];
    final sw = Stopwatch()..start();
    for (final day in days) {
      rows.addAll(_dated(_fallbackEnrich(await _fetchDispensaryDocsForDay(day, localOnly: true)), day));
      if (gen != _loadGen) return;
      if (sw.elapsedMilliseconds > 12) {
        await Future<void>.delayed(Duration.zero); // a turn for the screen on a long range
        sw.reset();
      }
    }
    await _showDays(days, rows, gen);
  }

  // ── Internal helpers ────────────────────────────────────────────────────────

  /// Day of the range a row belongs to (ddMMyy).
  static const _dayField = '_recordDay';

  /// Marks rows with their day, and sets the date and type the screen shows.
  static List<Map<String, dynamic>> _dated(List<Map<String, dynamic>> rows, String day) {
    final f = DateFormat('dd MMM yyyy');
    final isToday = day == DateFormat('ddMMyy').format(DateTime.now());
    for (final d in rows) {
      d[_dayField] = day;
      d['dispenseDate'] = isToday
          ? f.format(LocalStorageService.parseDdMMyy(day))
          : f.format(_parseDispensedAt(d['dispensedAt'], day));
      d['type'] = _resolveType(d);
    }
    return rows;
  }

  /// Puts [rows] in place of the shown records of [days]; other days stay. Every result goes
  /// through here: one that belongs to a range the user has left is dropped. (Before, today's
  /// slow cloud pass landed after "yesterday" was picked: the page said 15 December and the
  /// medicines, categories and table were today's.)
  Future<void> _showDays(Iterable<String> days, List<Map<String, dynamic>> rows, int gen,
      {bool fresh = true}) async {
    final replaced = days.toSet();
    void show() {
      if (gen != _loadGen) return;
      state = state.copyWith(localLoaded: true, records: [
        for (final r in state.records)
          if (!replaced.contains(r[_dayField])) r,
        ...rows,
      ]);
    }

    // The first count of all visits takes a moment: the rows do not wait for it.
    if (!PatientVisitIndex.ready && rows.isNotEmpty) show();
    try {
      await VisitNumber.fill(rows, fresh: fresh);
    } catch (e, st) { logQuiet(e, st, 'branches_providers#15'); }
    show();
  }

  Future<void> _runBackgroundSync(List<String> days, String todayKey, int gen) async {
    try {
      if (days.contains(todayKey)) {
        _listenToday(todayKey, gen);
        await _refreshToday(todayKey, gen);
      }
      final past = days.where((d) => d != todayKey).toList();
      if (past.isEmpty || gen != _loadGen) return;

      final rowsOf = <String, List<Map<String, dynamic>>>{};
      final toEnrich = <Map<String, dynamic>>[];
      final changed = <String>[];
      await Future.wait(past.map((day) async {
        try {
          final docs = await _fetchDispensaryDocsForDay(day);
          for (final d in docs) {
            d[_dayField] = day;
          }
          // A day whose tokens were all looked up before needs no cloud lookups again.
          final known = {
            for (final d in LocalStorageService.getBranchDayCache(branchId, day, 'dispensary') ?? const <Map<String, dynamic>>[])
              _serialOf(d),
          };
          if (docs.every((d) => known.contains(_serialOf(d)))) {
            rowsOf[day] = _fallbackEnrich(docs);
          } else {
            changed.add(day);
            toEnrich.addAll(docs);
          }
        } catch (e) {
          if (gen == _loadGen) {
            state = state.copyWith(error: 'Failed to fetch raw docs for day $day: $e');
          }
        }
      }));
      if (gen != _loadGen) return;

      List<Map<String, dynamic>> enriched;
      try {
        enriched = await LocalStorageService.enrichRawDocs(branchId, toEnrich);
      } catch (_) {
        enriched = _fallbackEnrich(toEnrich);
      }
      for (final d in enriched) {
        rowsOf.putIfAbsent('${d[_dayField]}', () => []).add(d);
      }
      for (final e in rowsOf.entries) {
        _dated(e.value, e.key);
      }
      for (final day in changed) {
        final rows = rowsOf[day];
        if (rows != null && rows.isNotEmpty) {
          await LocalStorageService.putBranchDayCache(branchId, day, 'dispensary', rows);
        }
      }
      await _showDays(rowsOf.keys, [for (final r in rowsOf.values) ...r], gen);
    } catch (e) {
      if (gen == _loadGen) state = state.copyWith(error: 'Background sync failed: $e');
    } finally {
      if (gen == _loadGen) state = state.copyWith(isSyncing: false);
    }
  }

  static String _serialOf(Map d) =>
      TokenDayMoney.serialKey((d['serial'] ?? d['id'] ?? '').toString());

  void _stopTodayListener() {
    _todaySubscription?.cancel();
    _todaySubscription = null;
  }

  void _listenToday(String todayKey, int gen) {
    if (gen != _loadGen) return;
    _stopTodayListener();

    final streams = <Stream<dynamic>>[];
    try {
      if (Hive.isBoxOpen(LocalStorageService.dispensaryBox)) {
        streams.add(Hive.box(LocalStorageService.dispensaryBox).watch());
      }
    } catch (e, st) { logQuiet(e, st, 'branches_providers#4'); }
    try {
      streams.add(RealtimeManager().messageStream);
    } catch (e, st) { logQuiet(e, st, 'branches_providers#5'); }

    if (streams.isNotEmpty) {
      _todaySubscription = Rx.merge(streams)
          .debounceTime(const Duration(milliseconds: 300))
          .listen((_) => _refreshToday(todayKey, gen));
    }
  }

  Future<void> _refreshToday(String todayKey, int gen) async {
    try {
      final rawDocs = await _fetchDispensaryDocsForDay(todayKey);
      if (gen != _loadGen) return;
      List<Map<String, dynamic>> rows;
      try {
        rows = await LocalStorageService.enrichRawDocs(branchId, rawDocs);
      } catch (_) {
        rows = _fallbackEnrich(rawDocs);
      }
      await _showDays([todayKey], _dated(rows, todayKey), gen, fresh: false);
    } catch (e) {
      debugPrint('[DispensaryNotifier] today refresh note: $e');
    }
  }

  // Branch ids seen in the dispensary box, re-read only when the box size changes
  // (the "All branches" view read the whole box for every day it showed).
  static Set<String>? _dispBranchIds;
  static int _dispBranchIdsForLength = -1;
  static Box? _dispBranchIdsBox;

  static Set<String> _dispensaryBranchIds() {
    if (!Hive.isBoxOpen(LocalStorageService.dispensaryBox)) return const {};
    final box = Hive.box(LocalStorageService.dispensaryBox);
    if (_dispBranchIds != null &&
        identical(box, _dispBranchIdsBox) &&
        _dispBranchIdsForLength == box.length) {
      return _dispBranchIds!;
    }
    final ids = <String>{};
    for (final value in box.values) {
      if (value is Map) {
        final id = value['branchId']?.toString().toLowerCase().trim() ?? '';
        if (id.isNotEmpty && id != 'all' && id != 'global') ids.add(id);
      }
    }
    _dispBranchIdsBox = box;
    _dispBranchIdsForLength = box.length;
    return _dispBranchIds = ids;
  }

  static Set<String> _cloudBranchIds = const {};
  static DateTime? _cloudBranchIdsAt;

  /// [localOnly]: Hive on this PC only — no Firestore, no REST (instant snapshot).
  Future<List<Map<String, dynamic>>> _fetchDispensaryDocsForDay(
      String dayKey, {bool localOnly = false}) async {
    if (branchId != 'all' && branchId != 'global') {
      return _fetchDispensaryDocsForBranch(dayKey, branchId, localOnly: localOnly);
    }

    final branchIds = <String>{};
    // Seed with all known registered local branches
    for (final b in _getLocalBranchesList(null)) {
      final id = (b['id'] ?? '').toString().toLowerCase().trim();
      if (id.isNotEmpty && id != 'all' && id != 'global') {
        branchIds.add(id);
      }
    }
    branchIds.addAll(['karachi', 'gujrat', 'sialkot', 'rawalpindi', 'jalalpurjattan']);

    if (!localOnly) {
      try {
        final isDesktop = !kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS);
        final hasNet = isDesktop || !NetworkHealthService().isOffline;
        // Quota (2026-12-04): the branch list was read from the cloud once per
        // day shown (8+ per refresh, on every LAN message). Kept for 6 h now;
        // branches are added rarely and the local list is merged in anyway.
        final fresh = _cloudBranchIdsAt != null &&
            DateTime.now().difference(_cloudBranchIdsAt!) < const Duration(hours: 6);
        if (fresh) {
          branchIds.addAll(_cloudBranchIds);
        } else if (hasNet) {
          final snap = await FirebaseFirestore.instance
              .collection('branches')
              .get()
              .timeout(const Duration(seconds: 4));
          _cloudBranchIds = snap.docs.map((d) => d.id.toLowerCase().trim()).toSet();
          _cloudBranchIdsAt = DateTime.now();
          branchIds.addAll(_cloudBranchIds);
        }
      } catch (e, st) { logQuiet(e, st, 'branches_providers#6'); }
    }

    branchIds.addAll(_dispensaryBranchIds());

    final results = await Future.wait(
      branchIds.where((id) => id != 'all' && id != 'global').map(
            (id) => _fetchDispensaryDocsForBranch(dayKey, id, localOnly: localOnly),
          ),
    );
    final merged = <String, Map<String, dynamic>>{};
    for (final records in results) {
      for (final record in records) {
        final serial = (record['serial'] ?? record['id'] ?? '').toString().trim().toLowerCase();
        final key = '${record['branchId'] ?? ''}|$serial';
        if (serial.isNotEmpty) merged[key] = record;
      }
    }
    return merged.values.toList();
  }

  Future<List<Map<String, dynamic>>> _fetchDispensaryDocsForBranch(
      String dayKey, String targetBranchId, {bool localOnly = false}) async {
    // Only the keys of this day are visited (the old loops walked every record of
    // all three boxes, per branch, per day). Same keys, same order, same checks.
    final entriesIdx = BranchRecordsDayIndex.of(
        LocalStorageService.entriesBox, BranchRecordsDayField.dateKeyOnly);
    final dispIdx = BranchRecordsDayIndex.of(
        LocalStorageService.dispensaryBox, BranchRecordsDayField.dateKeyOrDate);
    final presIdx = BranchRecordsDayIndex.of(
        LocalStorageService.prescriptionsBox, BranchRecordsDayField.dateKeyOrDate);
    // If an index cannot be made current, that box is read the old way (all keys).
    var ready = const [false, false, false];
    try {
      ready = await Future.wait([entriesIdx.ensure(), dispIdx.ensure(), presIdx.ensure()]);
    } catch (e) {
      debugPrint('[DispensaryNotifier] day index note: $e');
    }
    final Map<String, Map<String, dynamic>> combined = {};
    final activeStatuses = {
      'waiting',
      'pending',
      'prescribed',
      'completed',
      'dispensed',
      'waiting_to_dispense',
      'waiting_for_dispense'
    };

    bool isMatchingBranch(String docBranchId, String targetId, String serial) {
      final b1 = LocalStorageService.sanitizeBranchId(docBranchId, fallback: docBranchId.toLowerCase().trim().replaceAll(' ', '_').replaceAll('-', '_'));
      final b2 = LocalStorageService.sanitizeBranchId(targetId, fallback: targetId.toLowerCase().trim().replaceAll(' ', '_').replaceAll('-', '_'));
      // A copy stored under a branch its number does not belong to is never a row.
      if (!SerialBranch.fits(serial, docBranchId) || !SerialBranch.fits(serial, targetId)) return false;
      if (b2 == 'all' || b2 == 'global' || b2.isEmpty) return true;

      final sUpper = serial.toUpperCase();
      if (b2 == 'karachi') {
        if (b1 == 'karachi' || b1.contains('saddar') || b1.contains('haji') || b1.contains('kap')) return true;
        if (sUpper.contains('SADD') || sUpper.contains('HAJI') || sUpper.contains('KAP') || sUpper.contains('HC') || sUpper.startsWith('KHI-')) return true;
      }
      if (b2 == 'gujrat') {
        if (b1 == 'gujrat' || b1 == 'grt' || b1 == 'gjt') return true;
        if (sUpper.contains('GRT') || sUpper.contains('GJT') || sUpper.startsWith('GUJRAT-')) return true;
      }
      if (b2 == 'sialkot') {
        if (b1 == 'sialkot' || b1 == 'skt') return true;
        if (sUpper.contains('SKT') || sUpper.startsWith('SIALKOT-')) return true;
      }
      if (b2 == 'jalalpurjattan') {
        if (b1 == 'jalalpurjattan' || b1.contains('jalalpur') || b1 == 'jlj' || b1 == 'jpj') return true;
        if (sUpper.contains('JLJ') || sUpper.contains('JPJ') || sUpper.startsWith('JALALPUR-')) return true;
      }
      if (b2 == 'rawalpindi') {
        if (b1 == 'rawalpindi' || b1 == 'rwp') return true;
        if (sUpper.contains('RWP') || sUpper.startsWith('RAWALPINDI-')) return true;
      }
      if (b1.isEmpty) {
        final otherTags = {
          'karachi': ['SADD', 'HAJI', 'KAP', 'HC', 'KHI'],
          'gujrat': ['GRT', 'GJT'],
          'sialkot': ['SKT'],
          'jalalpurjattan': ['JLJ', 'JPJ'],
          'rawalpindi': ['RWP'],
        };
        for (final entry in otherTags.entries) {
          if (entry.key != b2 && entry.value.any((t) => sUpper.contains(t))) {
            return false;
          }
        }
        final activeB = LocalStorageService.sanitizeBranchId(LocalStorageService.getActiveBranchId());
        return activeB == b2 || b2 == 'karachi';
      }
      return b1 == b2 || b1.contains(b2) || b2.contains(b1);
    }

    String cleanSerialKey(String raw) {
      var s = raw.trim().toLowerCase();
      for (final prefix in [
        'karachi-',
        'gujrat-',
        'sialkot-',
        'rawalpindi-',
        'grt-',
        'skt-',
        'rwp-',
      ]) {
        if (s.startsWith(prefix)) {
          s = s.substring(prefix.length);
          break;
        }
      }
      if (s.contains('_')) {
        final p = s.split('_');
        if (p.length > 2 &&
            (p[0] == 'karachi' || p[0] == 'gujrat' || p[0] == 'sialkot')) {
          s = p.sublist(2).join('_');
        }
      }
      return s;
    }

    String getNumericSuffix(String raw) {
      final parts = raw.trim().split(RegExp(r'[-_]'));
      return parts.isNotEmpty ? parts.last.toLowerCase() : raw.toLowerCase();
    }

    final fullToken = RegExp(r'(\d{6})([a-z]?)-([a-z]+)-(\d+)$');
    bool? sameFullToken(String a, String b) {
      final x = fullToken.firstMatch(a), y = fullToken.firstMatch(b);
      if (x == null || y == null) return null;
      return x[1] == y[1] &&
          (x[2] == y[2] || x[2]!.isEmpty || y[2]!.isEmpty) &&
          x[3] == y[3] &&
          int.parse(x[4]!) == int.parse(y[4]!);
    }

    bool isDispensed(Map d) =>
        '${d['dispenseStatus'] ?? ''}'.toLowerCase().trim() == 'dispensed' ||
        '${d['status'] ?? ''}'.toLowerCase().trim() == 'dispensed';

    void mergeIntoCombined(Map<String, dynamic> incoming, {String? keyHint}) {
      final rawS = (incoming['serial'] ?? incoming['id'] ?? keyHint ?? '').toString().trim().toLowerCase();
      if (rawS.isEmpty) return;
      final cleanS = cleanSerialKey(rawS);
      final numSuffix = getNumericSuffix(cleanS);

      // Find if an existing entry matches exact serial or numeric suffix with same camp
      String targetKey = cleanS;
      if (!combined.containsKey(targetKey)) {
        for (final k in combined.keys) {
          if (k == cleanS || k.endsWith('-$cleanS') || cleanS.endsWith('-$k')) {
            targetKey = k;
            break;
          }
          // Two full token numbers are compared as a whole: the morning 001 and the evening
          // 001 are two patients (they used to be joined into one row).
          final same = sameFullToken(k, cleanS);
          if (same == false) continue;
          if (same == true) {
            targetKey = k;
            break;
          }
          if (numSuffix.isNotEmpty && numSuffix.length >= 2) {
            final kSuffix = getNumericSuffix(k);
            if (kSuffix == numSuffix) {
              final kIsSadd = k.contains('sadd');
              final sIsSadd = cleanS.contains('sadd');
              final kIsHaji = k.contains('haji');
              final sIsHaji = cleanS.contains('haji');
              if ((kIsSadd && sIsSadd) || (kIsHaji && sIsHaji) || (!kIsSadd && !kIsHaji && !sIsSadd && !sIsHaji)) {
                targetKey = k;
                break;
              }
            }
          }
        }
      }

      final existing = combined[targetKey];
      if (existing == null) {
        combined[targetKey] = Map<String, dynamic>.from(incoming);
      } else {
        final merged = Map<String, dynamic>.from(existing);
        incoming.forEach((k, v) {
          if (v == null || v == '') return;
          // 'N/A' and '-' count as missing too: an earlier enrichment of a partial copy
          // stored displayCnic 'N/A' / name 'Unknown', and those used to block the real
          // values from the full cloud document.
          final isIncomingUnknown = LocalStorageService.isPlaceholderValue(v);
          final existingVal = merged[k];
          final isExistingUnknown = LocalStorageService.isPlaceholderValue(existingVal);

          if (isExistingUnknown && !isIncomingUnknown) {
            merged[k] = v;
          } else if (existingVal == null || existingVal.toString().trim().isEmpty) {
            merged[k] = v;
          }
        });
        // A dispensed copy says more than one still waiting.
        if (isDispensed(incoming) && !isDispensed(existing)) {
          for (final k in const ['status', 'dispenseStatus', 'dispensedAt', 'dispensedBy', 'dispenserName']) {
            if (!LocalStorageService.isPlaceholderValue(incoming[k])) merged[k] = incoming[k];
          }
        }
        final exSerial = (merged['serial'] ?? '').toString();
        final inSerial = (incoming['serial'] ?? '').toString();
        if (inSerial.length > exSerial.length) {
          merged['serial'] = inSerial;
        }
        combined[targetKey] = merged;
      }
    }

    // 2. Local entriesBox (receptionist registered patient entries with full patient data)
    try {
      if (Hive.isBoxOpen(LocalStorageService.entriesBox)) {
        // + visits of that day moved to the archive (dispensary_archive.dart).
        // The archive keeps keys only in memory: just that day's records are read from disk.
        if (DispensaryArchive.mayBeArchived(dayKey)) await DispensaryArchive.ensureIndexed();
        final archived = await DispensaryArchive.readArchived(
            LocalStorageService.entriesBox, DispensaryArchive.archivedKeysForDay(LocalStorageService.entriesBox, dayKey));
        final eBoxMain = Hive.box(LocalStorageService.entriesBox);
        for (final k in [...entriesIdx.keysForOrAll(dayKey, ready: ready[0]), ...archived.keys]) {
          final val = eBoxMain.get(k) ?? archived[k];
          if (val is Map) {
            final d = Map<String, dynamic>.from(val);
            final b = (d['branchId'] ?? '').toString().toLowerCase().trim();
            final s = (d['serial'] ?? k).toString();
            final dk = (d['dateKey'] ?? '').toString().trim();
            final status = (d['dispenseStatus'] ?? d['status'] ?? '').toString().toLowerCase().trim();
            final matchBranch = isMatchingBranch(b, targetBranchId, s);
            if (matchBranch && dk == dayKey && (status.isEmpty || activeStatuses.contains(status) || status.contains('waiting') || status.contains('prescribed') || status.contains('dispensed'))) {
              mergeIntoCombined(d, keyHint: k.toString());
            }
          }
        }
      }
    } catch (e, st) { logQuiet(e, st, 'branches_providers#8'); }

    // 3. Local dispensaryBox (dispense records)
    try {
      if (Hive.isBoxOpen(LocalStorageService.dispensaryBox)) {
        final dBox = Hive.box(LocalStorageService.dispensaryBox);
        for (final k in dispIdx.keysForOrAll(dayKey, ready: ready[1], includeEmptyDay: true)) {
          final val = dBox.get(k);
          if (val is Map) {
            final d = Map<String, dynamic>.from(val);
            d['branchId'] ??= targetBranchId;
            final b = (d['branchId'] ?? '').toString().toLowerCase().trim();
            final s = (d['serial'] ?? k).toString();
            final dk = (d['dateKey'] ?? d['date'] ?? '').toString().trim();
            final matchBranch = isMatchingBranch(b, targetBranchId, s);
            if (matchBranch && (dk == dayKey || dk.isEmpty)) {
              mergeIntoCombined(d, keyHint: k.toString());
            }
          }
        }
      }
    } catch (e, st) { logQuiet(e, st, 'branches_providers#9'); }

    // 4. Local prescriptionsBox (clinical consultation records & vitals)
    try {
      if (Hive.isBoxOpen(LocalStorageService.prescriptionsBox)) {
        if (DispensaryArchive.mayBeArchived(dayKey)) await DispensaryArchive.ensureIndexed();
        final archived = await DispensaryArchive.readArchived(
            LocalStorageService.prescriptionsBox, DispensaryArchive.archivedKeysForDay(LocalStorageService.prescriptionsBox, dayKey));
        final pBoxMain = Hive.box(LocalStorageService.prescriptionsBox);
        for (final k in [...presIdx.keysForOrAll(dayKey, ready: ready[2], includeEmptyDay: true), ...archived.keys]) {
          final val = pBoxMain.get(k) ?? archived[k];
          if (val is Map) {
            final d = Map<String, dynamic>.from(val);
            final b = (d['branchId'] ?? '').toString().toLowerCase().trim();
            final s = (d['serial'] ?? k).toString();
            final dk = (d['dateKey'] ?? d['date'] ?? '').toString().trim();
            final matchBranch = isMatchingBranch(b, targetBranchId, s);
            if (matchBranch && (dk == dayKey || dk.isEmpty)) {
              mergeIntoCombined(d, keyHint: k.toString());
            }
          }
        }
      }
    } catch (e, st) { logQuiet(e, st, 'branches_providers#10'); }

    // 5. The day as it was kept after an earlier look: fills gaps, never replaces this PC's
    // own records (it can be older, and it can hold only part of the day).
    try {
      final cached = LocalStorageService.getBranchDayCache(targetBranchId, dayKey, 'dispensary');
      if (cached != null) {
        for (final d in cached) {
          final map = Map<String, dynamic>.from(d);
          map['branchId'] ??= targetBranchId;
          mergeIntoCombined(map);
        }
      }
    } catch (e, st) { logQuiet(e, st, 'branches_providers#7'); }

    // 6. Enrich missing patient demographics from local_patients (patientsBox)
    try {
      if (Hive.isBoxOpen(LocalStorageService.patientsBox)) {
        final patBox = Hive.box(LocalStorageService.patientsBox);
        for (final entry in combined.values) {
          final pName = (entry['patientName'] ?? entry['name'] ?? '').toString().trim();
          final isUnknown = pName.isEmpty || pName.toLowerCase() == 'unknown' || pName.toLowerCase() == 'unknown patient';
          if (isUnknown) {
            final pCnic = (entry['patientCnic'] ?? entry['cnic'] ?? entry['guardianCnic'] ?? '').toString().replaceAll('-', '').replaceAll(' ', '').trim();
            final pId = (entry['patientId'] ?? entry['id'] ?? '').toString().trim();
            Map<String, dynamic>? foundPatient;
            // Any spelling (dashed / plain): the patient is kept under the dashed CNIC.
            if (pCnic.isNotEmpty && pCnic != '0000000000000') {
              foundPatient = PatientRecordRules.patientFor(patBox, pCnic);
            }
            if (foundPatient == null && pId.isNotEmpty) {
              foundPatient = PatientRecordRules.patientFor(patBox, pId);
            }
            if (foundPatient != null) {
              bool blank(dynamic v) {
                final s = v?.toString().trim().toLowerCase() ?? '';
                return s.isEmpty || s == 'unknown' || s == 'unknown patient' || s == 'n/a' || s == '-';
              }
              void fill(String key, dynamic v) {
                if (v != null && !blank(v) && blank(entry[key])) entry[key] = v;
              }
              final fName = foundPatient['name'] ?? foundPatient['patientName'];
              fill('patientName', fName);
              fill('name', fName);
              fill('patientCnic', foundPatient['cnic'] ?? foundPatient['patientCnic']);
              fill('cnic', foundPatient['cnic'] ?? foundPatient['patientCnic']);
              fill('patientPhone', foundPatient['phone'] ?? foundPatient['contactPhone']);
              fill('phone', foundPatient['phone'] ?? foundPatient['contactPhone']);
              fill('age', foundPatient['age'] ?? foundPatient['patientAge']);
              fill('gender', foundPatient['gender'] ?? foundPatient['patientGender']);
            }
          }
        }
      }
    } catch (e, st) { logQuiet(e, st, 'branches_providers#11'); }

    if (localOnly) return combined.values.toList();

    // 7. Network sync with Firestore to fill in any online registered tokens / remote updates
    try {
      if (QuotaService.isQuotaExhausted) {
        return combined.values.toList();
      }

      final todayKey = DateFormat('ddMMyy').format(DateTime.now());
      final isPastDay = dayKey != todayKey;

      final fetchKey = '$targetBranchId-$dayKey';
      final lastFetch = _lastFirestoreFetch[fetchKey];
      // Past days don't change, so an empty past day is re-read at most every
      // 6 h (Sync clears this map); today at most every 5 min.
      final isRecentlyFetched = lastFetch != null &&
          DateTime.now().difference(lastFetch) <
              (isPastDay ? const Duration(hours: 6) : const Duration(minutes: 5));

      // Quota Protection: skip Firestore if the day was fetched recently, or if it is a past
      // day the cloud holds nothing more of. A day used to count as complete as soon as any of
      // it was kept (14 Dec: 15 of 37 patients stayed on screen).
      if (isRecentlyFetched) return combined.values.toList();
      if (isPastDay) {
        final more = await cloudDayHasMore(targetBranchId, dayKey,
            tokens: combined.length,
            days: combined.values.fold(0, (a, d) => a + TokenDayMoney.daysOf(d)));
        // Not answered (no internet, LAN desk): only a day with nothing here is tried.
        if (!(more ?? combined.isEmpty)) return combined.values.toList();
      }

      final isDesktop = !kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS);
      final hasNetwork = isDesktop || !NetworkHealthService().isOffline;
      if (hasNetwork) {
        _lastFirestoreFetch[fetchKey] = DateTime.now();
        final candidateBranches = <String>{};
        if (targetBranchId.isEmpty || targetBranchId == 'all') {
          candidateBranches.addAll(['karachi', 'gujrat', 'sialkot', 'rawalpindi', 'jalalpurjattan', 'jalalpur_jattan']);
        } else {
          final canonical = LocalStorageService.sanitizeBranchId(targetBranchId, fallback: targetBranchId.toLowerCase().trim());
          // Jalalpur Jattan's older tokens are under 'jalalpur_jattan' (renamed in 61acae2).
          candidateBranches.addAll(CampSessionService.firestoreBranchIds(canonical));
        }

        var readFailed = false;
        final queues = ['zakat', 'non-zakat', 'gmwf'];
        final List<MapEntry<String, QueryDocumentSnapshot<Map<String, dynamic>>>> allFetchedDocs = [];

        for (final firestoreBranch in candidateBranches) {
          final dateDocIds = CampSessionService.getAllCampDateDocIds(
            branchId: firestoreBranch,
            dateKey: dayKey,
          );
          final serialDocs = await Future.wait<List<QueryDocumentSnapshot<Map<String, dynamic>>>>([
            for (final dateDocId in dateDocIds)
              for (final q in queues)
                FirebaseFirestore.instance
                    .collection('branches/$firestoreBranch/serials/$dateDocId/$q')
                    .get()
                    .timeout(const Duration(seconds: 12))
                    .then((snap) => snap.docs)
                    .catchError((e) {
                      readFailed = true;
                      if (QuotaService.isQuotaError(e)) {
                        QuotaService.recordQuotaExceeded(error: e);
                      }
                      return <QueryDocumentSnapshot<Map<String, dynamic>>>[];
                    }),
          ]);
          for (final docs in serialDocs) {
            for (final doc in docs) {
              allFetchedDocs.add(MapEntry(firestoreBranch, doc));
            }
          }

          // Also check direct dispensary collection writes (branches/$firestoreBranch/dispensary/$dayKey/$dayKey)
          try {
            final dispSnap = await FirebaseFirestore.instance
                .collection('branches/$firestoreBranch/dispensary/$dayKey/$dayKey')
                .get()
                .timeout(const Duration(seconds: 12));
            for (final doc in dispSnap.docs) {
              allFetchedDocs.add(MapEntry(firestoreBranch, doc));
            }
          } catch (e, st) {
            readFailed = true;
            logQuiet(e, st, 'branches_providers#12');
          }
        }
        // A past day that could not be read in full is tried again next time, not in 6 hours.
        if (readFailed && isPastDay) _lastFirestoreFetch.remove(fetchKey);

        final List<Map<String, dynamic>> allCandidateDocs = [];
        for (final entry in allFetchedDocs) {
          final d = Map<String, dynamic>.from(entry.value.data());
          d['id'] = entry.value.id;
          d['branchId'] ??= entry.key;
          allCandidateDocs.add(d);
        }

        // If SDK returned no docs (e.g. offline SDK, LanFirestoreGate, C++ Windows plugin timeouts), query via REST fallback:
        if (allCandidateDocs.isEmpty) {
          for (final firestoreBranch in candidateBranches) {
            final dateDocIds = CampSessionService.getAllCampDateDocIds(
              branchId: firestoreBranch,
              dateKey: dayKey,
            );
            final restFutures = <Future<List<Map<String, dynamic>>>>[];
            for (final dateDocId in dateDocIds) {
              for (final q in queues) {
                restFutures.add(FirestoreRestService.instance.fetchSerials(
                  branchId: firestoreBranch,
                  campDocKey: dateDocId,
                  queueType: q,
                ));
              }
            }
            restFutures.add(FirestoreRestService.instance.fetchDispensary(
              branchId: firestoreBranch,
              dateKey: dayKey,
            ));

            final restResults = await Future.wait(restFutures);
            for (final list in restResults) {
              allCandidateDocs.addAll(list);
            }
          }
        }

        for (final d in allCandidateDocs) {
          final originBranch = d['branchId']?.toString() ?? targetBranchId;
          d['branchId'] ??= originBranch;
          final docId = (d['serial'] ?? d['id'] ?? '').toString();
          final status = (d['status'] ?? d['dispenseStatus'] ?? '').toString().toLowerCase().trim();
          final isDeleted = d['isDeleted'] == true ||
              status == 'deleted' ||
              status == 'void' ||
              status == 'cancelled';
          // The cloud still holds other branches' tokens under this branch (CLAUDE.md 4zz-z20):
          // never a row here, and never stored on this PC again.
          if (!isDeleted && docId.isNotEmpty && SerialBranch.fits(docId, targetBranchId)) {
            mergeIntoCombined(d, keyHint: docId);

            // DOWNLOAD ONCE & PERSIST: Cache into local entriesBox so future reads use local Hive
            try {
              if (Hive.isBoxOpen(LocalStorageService.entriesBox)) {
                final eBox = Hive.box(LocalStorageService.entriesBox);
                final s = (d['serial'] ?? docId).toString().trim();
                final b = (d['branchId'] ?? targetBranchId).toString().toLowerCase().trim();
                if (s.isNotEmpty) {
                  final eKey = '$b-$s';
                  final existing = eBox.get(eKey);
                  if (existing is Map) {
                    final mergedE = Map<String, dynamic>.from(existing);
                    // A change still waiting to upload, or a newer copy here, stays.
                    final cloudWins = TokenDayMoney.cloudIsNewer(existing, d);
                    var changed = false;
                    d.forEach((k, v) {
                      if (v == null || v.toString().isEmpty) return;
                      if (!cloudWins && !LocalStorageService.isPlaceholderValue(mergedE[k])) return;
                      if ('${mergedE[k]}' == '$v') return;
                      mergedE[k] = v;
                      changed = true;
                    });
                    if (changed) eBox.put(eKey, mergedE);
                  } else {
                    eBox.put(eKey, d);
                  }
                }
              }
            } catch (e, st) { logQuiet(e, st, 'branches_providers#13'); }
          }
        }
      }
    } catch (e) {
      if (QuotaService.isQuotaError(e)) {
        QuotaService.recordQuotaExceeded(error: e);
      }
    }

    return combined.values.toList();
  }

  // ── Static utility helpers ──────────────────────────────────────────────────

  static List<String> _dateStrings(DateTime start, DateTime end) {
    final df = DateFormat('ddMMyy');
    final days = <String>[];
    for (var d = start; d.isBefore(end); d = d.add(const Duration(days: 1))) {
      days.add(df.format(d));
    }
    return days;
  }

  static DateTime _parseDispensedAt(dynamic raw, String dateKeyFallback) {
    if (raw is Timestamp) return raw.toDate();
    if (raw is String && raw.isNotEmpty) {
      try {
        return DateTime.parse(raw);
      } catch (e, st) { logQuiet(e, st, 'branches_providers#14'); }
    }
    try {
      return LocalStorageService.parseDdMMyy(dateKeyFallback);
    } catch (_) {
      return DateTime.now();
    }
  }

  static String _resolvePatientId(Map<String, dynamic> data) {
    for (final key in ['patientId', 'id', 'uid']) {
      final v = data[key]?.toString().trim() ?? '';
      if (v.isNotEmpty) return v;
    }
    return '';
  }

  static String _resolveType(Map<String, dynamic> data) {
    final raw =
        (data['queueType'] ?? data['type'] ?? '').toString().toLowerCase().trim();
    switch (raw) {
      case 'zakat':
        return 'zakat';
      case 'non-zakat':
        return 'non-zakat';
      case 'gmwf':
        return 'gmwf';
      default:
        return 'Unknown';
    }
  }

  static List<Map<String, dynamic>> _fallbackEnrich(
      List<Map<String, dynamic>> rawDocs) {
    String firstNonEmpty(List<dynamic> candidates) {
      for (final c in candidates) {
        final s = c?.toString().trim() ?? '';
        if (s.isNotEmpty && s != 'null' && s != 'N/A') return s;
      }
      return '';
    }

    return rawDocs.map((d) => {
          ...d,
          'name': firstNonEmpty([
            LocalStorageService.firstRealValue([d['patientName'], d['name'], d['fullName']]),
            'Unknown',
          ]),
          'phone': d['phone']?.toString() ?? 'N/A',
          'age': d['age']?.toString() ??
              d['patientAge']?.toString() ??
              'N/A',
          'gender': d['gender']?.toString() ??
              d['patientGender']?.toString() ??
              'N/A',
          'displayCnic': firstNonEmpty([
            LocalStorageService.firstRealValue([d['patientCnic'], d['cnic'], d['guardianCnic']]),
            'N/A',
          ]),
          'isChild':
              (d['guardianCnic'] ?? '').toString().isNotEmpty &&
                  (d['patientCnic'] ?? d['cnic'] ?? '').toString().isEmpty,
          'doctorName': firstNonEmpty(
              [d['doctorName'], d['prescribedBy'], 'Unknown']),
          'dispenserName': firstNonEmpty(
              [d['dispenserName'], d['dispensedBy'], 'Unknown']),
          'tokenBy': firstNonEmpty(
              [d['createdByName'], d['tokenBy'], d['createdBy'], 'Unknown']),
          'daysOfMedicine':
              (d['daysOfMedicine'] as num?)?.toInt() ?? 1,
          'frequentFlag': d['frequentFlag'] ?? false,
        }).toList();
  }
}

/// Family provider: one [DispensaryNotifier] per branchId.
final dispensaryProvider = AutoDisposeNotifierProviderFamily<DispensaryNotifier,
    DispensaryState, String>(DispensaryNotifier.new);

/// Streams the serials count summary for a given branchId, automatically
/// reacting to date range, sub-dispensary, and shift changes.
final serialsSummaryProvider = StreamProvider.family<Map<String, int>, String>((ref, branchId) {
  final dateRange = ref.watch(branchDateRangeProvider);
  final subFilter = ref.watch(branchSubDispensaryFilterProvider);
  final shiftFilter = ref.watch(branchShiftFilterProvider);
  
  // Calculate effectiveStart and effectiveEnd
  final DateTime effectiveStart;
  final DateTime effectiveEnd;
  if (dateRange.start != null && dateRange.end != null) {
    effectiveStart = dateRange.start!;
    effectiveEnd = dateRange.end!.add(const Duration(days: 1));
  } else {
    final now = DateTime.now();
    effectiveStart = DateTime(now.year, now.month, now.day);
    effectiveEnd = DateTime(now.year, now.month, now.day + 1);
  }
  
  return serialsCountStream(
    branchId, 
    effectiveStart, 
    effectiveEnd, 
    subDispensary: subFilter,
    shift: shiftFilter,
  );
});

/// Streams the full breakdown matrix (Saddar vs Haji Camp, Day vs Night) for executive comparison.
final facilityShiftBreakdownProvider = StreamProvider.family<Map<String, Map<String, int>>, String>((ref, branchId) {
  final dateRange = ref.watch(branchDateRangeProvider);
  final DateTime effectiveStart;
  final DateTime effectiveEnd;
  if (dateRange.start != null && dateRange.end != null) {
    effectiveStart = dateRange.start!;
    effectiveEnd = dateRange.end!.add(const Duration(days: 1));
  } else {
    final now = DateTime.now();
    effectiveStart = DateTime(now.year, now.month, now.day);
    effectiveEnd = DateTime(now.year, now.month, now.day + 1);
  }

  return facilityShiftBreakdownStream(branchId, effectiveStart, effectiveEnd);
});
