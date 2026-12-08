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
import '../services/dispensary_archive.dart';
import '../services/patient_record_rules.dart';
import '../services/serials_service.dart';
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
  String? _subscribedTodayKey;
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
      _todaySubscription?.cancel();
      // The notifier instance survives a rebuild (date-range change), so forget
      // the old subscription or _setupTodayListener will skip re-subscribing.
      _subscribedTodayKey = null;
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
    state = state.copyWith(isSyncing: true, clearError: true, records: [], localLoaded: false);

    final days = _dateStrings(start, end);
    final todayKey = DateFormat('ddMMyy').format(DateTime.now());

    final initialList = <Map<String, dynamic>>[];
    final missingDays = <String>[];

    for (final day in days) {
      if (day == todayKey) {
        missingDays.add(day);
        continue;
      }
      final cached =
          LocalStorageService.getBranchDayCache(branchId, day, 'dispensary');
      if (cached != null && cached.isNotEmpty) {
        initialList.addAll(cached);
      } else {
        missingDays.add(day);
      }
    }

    // Emit cached data immediately so the UI is not blank while we fetch
    state = state.copyWith(records: List.from(initialList));

    if (missingDays.isEmpty) {
      state = state.copyWith(isSyncing: false, localLoaded: true);
      await _computeVisitsAndEmit(initialList);
      return;
    }

    // Show this PC's own records for the missing days at once (2026-12-03, user:
    // "takes a lot of time"); the cloud pass below then replaces them with the
    // same result as before. Nothing waits on the network for this step.
    try {
      await _emitLocalSnapshot(missingDays, todayKey, initialList, gen);
    } catch (e) {
      debugPrint('[DispensaryNotifier] local snapshot note: $e');
    }
    if (gen != _loadGen) return;
    if (!state.localLoaded) state = state.copyWith(localLoaded: true);

    await _runBackgroundSync(missingDays, todayKey, initialList, gen);
  }

  /// Local-only rows (Hive on this PC, no cloud, no network enrichment) for the
  /// days that are not in the day cache, merged with the cached days and shown
  /// straight away. Interim only: the cloud pass emits the final list.
  Future<void> _emitLocalSnapshot(
    List<String> missingDays,
    String todayKey,
    List<Map<String, dynamic>> cachedList,
    int gen,
  ) async {
    final displayFormat = DateFormat('dd MMM yyyy');
    final todayDisplayStr =
        displayFormat.format(LocalStorageService.parseDdMMyy(todayKey));
    final localByDay = <String, List<Map<String, dynamic>>>{};
    final local = <Map<String, dynamic>>[];
    for (final day in missingDays) {
      final docs = await _fetchDispensaryDocsForDay(day, localOnly: true);
      if (gen != _loadGen) return;
      localByDay[day] = docs;
      final enriched = _fallbackEnrich(docs);
      for (final d in enriched) {
        d['dispenseDate'] = day == todayKey
            ? todayDisplayStr
            : displayFormat.format(_parseDispensedAt(d['dispensedAt'], day));
        d['type'] = _resolveType(d);
      }
      local.addAll(enriched);
    }
    final list = <Map<String, dynamic>>[
      for (final d in cachedList) Map<String, dynamic>.from(d),
      ...local,
    ];
    await _computeVisits(list, localOnly: true, localByDay: localByDay);
    if (gen != _loadGen) return;
    state = state.copyWith(records: list, localLoaded: true);
  }

  // ── Internal helpers ────────────────────────────────────────────────────────

  Future<void> _runBackgroundSync(
    List<String> missingDays,
    String todayKey,
    List<Map<String, dynamic>> currentList,
    int gen,
  ) async {
    try {
      final hasToday = missingDays.contains(todayKey);
      final pastMissing = missingDays.where((d) => d != todayKey).toList();

      if (hasToday) {
        // With past days still to fetch, today's first pass does not emit on its
        // own: that interim list (cached days + today) would drop the past days
        // the local snapshot already shows. The emit after the past days below
        // carries the same final list as before.
        await _setupTodayListener(todayKey, currentList, emitFirst: pastMissing.isEmpty);
      } else {
        _todaySubscription?.cancel();
        _subscribedTodayKey = null;
      }

      if (pastMissing.isNotEmpty) {
        // Fetch raw docs for all past missing days in parallel
        final Map<String, List<Map<String, dynamic>>> rawDocsMap = {};
        await Future.wait(pastMissing.map((day) async {
          try {
            final docs = await _fetchDispensaryDocsForDay(day);
            for (final d in docs) {
              d['_syncDayKey'] = day;
            }
            rawDocsMap[day] = docs;
          } catch (e) {
            state = state.copyWith(
                error: 'Failed to fetch raw docs for day $day: $e');
          }
        }));

        final allRawDocs = rawDocsMap.values.expand((l) => l).toList();

        List<Map<String, dynamic>> enrichedAll;
        try {
          enrichedAll =
              await LocalStorageService.enrichRawDocs(branchId, allRawDocs);
        } catch (_) {
          enrichedAll = _fallbackEnrich(allRawDocs);
        }

        final displayFormat = DateFormat('dd MMM yyyy');
        final enrichedByDay = <String, List<Map<String, dynamic>>>{};
        for (final d in enrichedAll) {
          final day = d['_syncDayKey'] as String? ?? todayKey;
          d.remove('_syncDayKey');
          d['dispenseDate'] = displayFormat
              .format(_parseDispensedAt(d['dispensedAt'], day));
          d['type'] = _resolveType(d);
          enrichedByDay.putIfAbsent(day, () => []).add(d);
        }

        for (final day in pastMissing) {
          final dayEnriched = enrichedByDay[day] ?? [];
          if (dayEnriched.isNotEmpty) {
            await LocalStorageService.putBranchDayCache(
                branchId, day, 'dispensary', dayEnriched);
          }
          currentList.addAll(dayEnriched);
        }

        if (gen != _loadGen) return;
        await _computeVisitsAndEmit(currentList);
      }
    } catch (e) {
      state = state.copyWith(error: 'Background sync failed: $e');
    } finally {
      if (gen == _loadGen) state = state.copyWith(isSyncing: false);
    }
  }

  Future<void> _setupTodayListener(
      String todayKey, List<Map<String, dynamic>> currentList,
      {bool emitFirst = true}) async {
    // One-shot fetch first to populate immediately
    await _fetchAndMergeToday(todayKey, currentList, emit: emitFirst);

    if (_subscribedTodayKey == todayKey) return; // already subscribed

    _todaySubscription?.cancel();
    _subscribedTodayKey = todayKey;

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
          .listen((_) async {
        try {
          await _fetchAndMergeToday(todayKey, List.from(state.records));
        } catch (e) {
          debugPrint('[DispensaryNotifier] today local listener notice: $e');
        }
      });
    }
  }

  Future<void> _fetchAndMergeToday(
      String todayKey, List<Map<String, dynamic>> currentList,
      {bool emit = true}) async {
    try {
      final rawDocs = await _fetchDispensaryDocsForDay(todayKey);

      List<Map<String, dynamic>> enrichedToday;
      try {
        enrichedToday =
            await LocalStorageService.enrichRawDocs(branchId, rawDocs);
      } catch (_) {
        enrichedToday = _fallbackEnrich(rawDocs);
      }

      final displayFormat = DateFormat('dd MMM yyyy');
      final todayDisplayStr =
          displayFormat.format(LocalStorageService.parseDdMMyy(todayKey));
      for (final d in enrichedToday) {
        d['dispenseDate'] = todayDisplayStr;
        d['type'] = _resolveType(d);
      }

      currentList.removeWhere((item) => item['dispenseDate'] == todayDisplayStr);
      currentList.addAll(enrichedToday);
      if (emit) await _computeVisitsAndEmit(currentList);
    } catch (e) {
      debugPrint('[DispensaryNotifier] _fetchAndMergeToday error: $e');
    }
  }

  Future<void> _computeVisitsAndEmit(
      List<Map<String, dynamic>> list) async {
    await _computeVisits(list);
    state = state.copyWith(records: List.from(list));
  }

  /// Sets `totalVisits` on every record (visits over the rolling 8-day window).
  /// [localOnly]: days not in the day cache are read from this PC only (no
  /// cloud, no network enrichment) — used for the instant local snapshot;
  /// [localByDay] reuses days that snapshot already read.
  Future<void> _computeVisits(
    List<Map<String, dynamic>> list, {
    bool localOnly = false,
    Map<String, List<Map<String, dynamic>>>? localByDay,
  }) async {
    try {
      final visitCountMap = <String, int>{};

      // When no date filter — compute visit count over rolling 7-day window
      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day);
      final visitStart = today.subtract(const Duration(days: 7));
      final visitDays =
          _dateStrings(visitStart, today.add(const Duration(days: 1)));

      final dayDocsList = await Future.wait(visitDays.map((day) async {
        try {
          final cached =
              LocalStorageService.getBranchDayCache(branchId, day, 'dispensary');
          if (cached != null) return cached;
          if (localOnly) {
            return localByDay?[day] ??
                await _fetchDispensaryDocsForDay(day, localOnly: true);
          }
          return await _fetchDispensaryDocsCached(day);
        } catch (_) {
          return <Map<String, dynamic>>[];
        }
      }));

      for (final dayDocs in dayDocsList) {
        for (final doc in dayDocs) {
          final pid = _resolvePatientId(doc);
          if (pid.isEmpty) continue;
          visitCountMap.update(pid, (v) => v + 1, ifAbsent: () => 1);
        }
      }

      for (final e in list) {
        final pid = e['patientId']?.toString() ?? '';
        e['totalVisits'] = visitCountMap[pid] ?? 0;
      }
    } catch (e) {
      debugPrint('[DispensaryNotifier] rolling visits calculation note: $e');
    }
  }

  Future<List<Map<String, dynamic>>> _fetchDispensaryDocsCached(
      String dayKey) async {
    try {
      final cached =
          LocalStorageService.getBranchDayCache(branchId, dayKey, 'dispensary');
      if (cached != null && cached.isNotEmpty) return cached;
      final docs = await _fetchDispensaryDocsForDay(dayKey);
      if (docs.isEmpty) return docs;
      List<Map<String, dynamic>> enriched;
      try {
        enriched = await LocalStorageService.enrichRawDocs(branchId, docs);
      } catch (_) {
        enriched = _fallbackEnrich(docs);
      }
      final displayFormat = DateFormat('dd MMM yyyy');
      for (final d in enriched) {
        d['dispenseDate'] =
            displayFormat.format(_parseDispensedAt(d['dispensedAt'], dayKey));
        d['type'] = _resolveType(d);
      }
      if (enriched.isNotEmpty) {
        await LocalStorageService.putBranchDayCache(
            branchId, dayKey, 'dispensary', enriched);
      }
      return enriched;
    } catch (e) {
      debugPrint('[DispensaryNotifier] _fetchDispensaryDocsCached note for $dayKey: $e');
      return const <Map<String, dynamic>>[];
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
        final exSerial = (merged['serial'] ?? '').toString();
        final inSerial = (incoming['serial'] ?? '').toString();
        if (inSerial.length > exSerial.length) {
          merged['serial'] = inSerial;
        }
        combined[targetKey] = merged;
      }
    }

    // 1. Cached day records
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

    // 5. Enrich missing patient demographics from local_patients (patientsBox)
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

    // 6. Network sync with Firestore to fill in any online registered tokens / remote updates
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

      // Quota Protection: skip Firestore if the day is fully cached, or if it
      // was fetched recently — even when that fetch found no records, since
      // empty days are never written to the day cache and the today-listener
      // re-runs this for the last 8 days on every LAN message.
      final cachedDay = LocalStorageService.getBranchDayCache(targetBranchId, dayKey, 'dispensary');
      if (isRecentlyFetched || (cachedDay != null && cachedDay.isNotEmpty && isPastDay)) {
        return combined.values.toList();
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
          } catch (e, st) { logQuiet(e, st, 'branches_providers#12'); }
        }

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

        bool newlyDownloaded = false;
        for (final d in allCandidateDocs) {
          final originBranch = d['branchId']?.toString() ?? targetBranchId;
          d['branchId'] ??= originBranch;
          final docId = (d['serial'] ?? d['id'] ?? '').toString();
          final status = (d['status'] ?? d['dispenseStatus'] ?? '').toString().toLowerCase().trim();
          final isDeleted = d['isDeleted'] == true ||
              status == 'deleted' ||
              status == 'void' ||
              status == 'cancelled';
          if (!isDeleted && docId.isNotEmpty) {
            mergeIntoCombined(d, keyHint: docId);
            newlyDownloaded = true;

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
                    d.forEach((k, v) {
                      if (v != null && v.toString().isNotEmpty) mergedE[k] = v;
                    });
                    eBox.put(eKey, mergedE);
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
