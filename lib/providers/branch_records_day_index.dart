// lib/providers/branch_records_day_index.dart
//
// Day index for the Branches overview "All Branch Patient Records" read path
// (DispensaryNotifier in branches_providers.dart). 2026-12-03, user: "the
// dispensary all branches patient record ... takes a lot of time".
//
// The notifier used to read the WHOLE token history (entries box), the whole
// prescriptions box and the whole dispensary box — copying every record — once
// per branch per day it showed: opening "Today" ran that scan ~9 times (today +
// the 8-day visit window), "All branches" ~9 × every branch. On 60,000 tokens
// that held the screen for 3.4 s (one branch) and 18 s (all branches), and again
// after every LAN message.
//
// This index remembers which keys belong to which day (keys only; values are
// always read live from the box). It is built once per box in small slices
// that let the screen draw between them, then kept current from the box's
// change events. A read returns exactly the keys the old full scan would have
// looked at for that day, in the same (Hive key) order, so the merge that
// follows gives the same records.
//
// Day field per box — the same expressions the old scan used:
//   entries:                 dateKey                    (match: == day)
//   dispensary/prescriptions: dateKey ?? date           (match: == day or empty)

import 'dart:async';

import 'package:hive_flutter/hive_flutter.dart';

/// Which day expression a box uses (see the file header).
enum BranchRecordsDayField { dateKeyOnly, dateKeyOrDate }

class BranchRecordsDayIndex {
  BranchRecordsDayIndex._(this.boxName, this.field);

  final String boxName;
  final BranchRecordsDayField field;

  static final Map<String, BranchRecordsDayIndex> _byBox = {};

  /// The shared index for [boxName] (one per box per app run).
  static BranchRecordsDayIndex of(String boxName, BranchRecordsDayField field) =>
      _byBox.putIfAbsent(boxName, () => BranchRecordsDayIndex._(boxName, field));

  /// Drops every index (tests reopen Hive between runs).
  static void resetAll() {
    for (final i in _byBox.values) {
      i._sub?.cancel();
    }
    _byBox.clear();
  }

  Box? _box; // the box instance the index was built from
  StreamSubscription<BoxEvent>? _sub;
  Future<void>? _building;
  Set<dynamic>? _touched; // keys changed by events while a build is running
  final Map<dynamic, String> _keyDay = {};
  final Map<String, Set<dynamic>> _keysByDay = {};

  /// The day value the old scan computed for [value].
  String dayOf(dynamic value) {
    if (value is! Map) return '';
    switch (field) {
      case BranchRecordsDayField.dateKeyOnly:
        return (value['dateKey'] ?? '').toString().trim();
      case BranchRecordsDayField.dateKeyOrDate:
        return (value['dateKey'] ?? value['date'] ?? '').toString().trim();
    }
  }

  void _apply(dynamic key, dynamic value, {bool deleted = false}) {
    final old = _keyDay.remove(key);
    if (old != null) {
      final set = _keysByDay[old];
      set?.remove(key);
      if (set != null && set.isEmpty) _keysByDay.remove(old);
    }
    // Only maps were ever looked at by the old scan.
    if (deleted || value is! Map) return;
    final day = dayOf(value);
    _keyDay[key] = day;
    (_keysByDay[day] ??= <dynamic>{}).add(key);
  }

  /// Hive's own key order (hive 2.2.3 `defaultKeyComparator`): ints first
  /// ascending, then strings by compareTo. The old scan walked `box.keys` in
  /// this order, and the merge keeps the first non-empty value it meets.
  static int hiveKeyOrder(dynamic a, dynamic b) {
    if (a is int) {
      if (b is int) return a.compareTo(b);
      return -1;
    }
    if (b is int) return 1;
    return a.toString().compareTo(b.toString());
  }

  /// Makes sure the index matches the box. Builds it the first time (in slices
  /// of [sliceKeys] keys with a real event-loop turn between them, so the UI
  /// thread never blocks for the whole history) and lets pending change events
  /// land before a read.
  ///
  /// Returns false when the index could not be made current (box closed, build
  /// failed): the caller then reads the box the old way (full scan).
  Future<bool> ensure({int sliceKeys = 4000}) async {
    if (!Hive.isBoxOpen(boxName)) return false;
    final box = Hive.box(boxName);
    if (!identical(box, _box)) {
      // First use, or the box was closed and reopened: start over.
      await _sub?.cancel();
      _sub = null;
      _keyDay.clear();
      _keysByDay.clear();
      _building = null;
      _box = box;
    }
    // Listen first, so writes made while the index is being built are not missed.
    _sub ??= box.watch().listen((e) {
      _touched?.add(e.key);
      _apply(e.key, e.value, deleted: e.deleted);
    }, onError: (_) {});
    _building ??= _build(box, sliceKeys);
    try {
      await _building;
    } catch (_) {
      // Never keep a failed build: the next call starts again.
      _building = null;
      _keyDay.clear();
      _keysByDay.clear();
      return false;
    }
    // Change events are delivered asynchronously; give queued ones their turn.
    await Future<void>.delayed(Duration.zero);
    if (_keyDay.length != _mapCount(box)) {
      // Should not happen; rebuild rather than read a stale index.
      _keyDay.clear();
      _keysByDay.clear();
      _building = _build(box, sliceKeys);
      try {
        await _building;
      } catch (_) {
        _building = null;
        return false;
      }
      if (_keyDay.length != _mapCount(box)) return false;
    }
    return true;
  }

  int? _mapCountCache;
  int? _mapCountForLength;

  // Non-map values are not indexed, so compare against the number of map values.
  // Cached per box length (a full count only when the length changed).
  int _mapCount(Box box) {
    if (_mapCountForLength == box.length && _mapCountCache != null) {
      return _mapCountCache!;
    }
    var n = 0;
    for (final v in box.values) {
      if (v is Map) n++;
    }
    _mapCountForLength = box.length;
    return _mapCountCache = n;
  }

  Future<void> _build(Box box, int sliceKeys) async {
    // keys and values come from the same keystore in the same order; copying both
    // lists up front is cheap (references) and avoids a lookup per key.
    final keys = box.keys.toList(growable: false);
    final values = box.values.toList(growable: false);
    final n = keys.length < values.length ? keys.length : values.length;
    final slice = Stopwatch()..start();
    _touched = <dynamic>{};
    for (var i = 0; i < n; i++) {
      // A key changed by an event since the copy was taken already holds its newer day.
      if (!_touched!.contains(keys[i])) _apply(keys[i], values[i]);
      // Give the screen a turn about every 6 ms (or [sliceKeys] keys).
      if ((i % 256 == 255 && slice.elapsedMilliseconds >= 6) || (i + 1) % sliceKeys == 0) {
        await Future<void>.delayed(Duration.zero);
        slice.reset();
        // A key read earlier may have been changed or deleted meanwhile; the
        // change events (listened to before the build) keep those current.
      }
    }
    _touched = null;
    _mapCountCache = _keyDay.length;
    _mapCountForLength = box.length;
  }

  /// Keys whose day equals [dayKey] (and, with [includeEmptyDay], keys with no
  /// day at all), in Hive key order. Call [ensure] first.
  List<dynamic> keysFor(String dayKey, {bool includeEmptyDay = false}) {
    final out = <dynamic>{
      ...?_keysByDay[dayKey],
      if (includeEmptyDay) ...?_keysByDay[''],
    }.toList()
      ..sort(hiveKeyOrder);
    return out;
  }

  /// [keysFor] when [ready] (the last [ensure] succeeded); otherwise every key of
  /// the box — the old full scan, which the caller's own day check then filters.
  List<dynamic> keysForOrAll(String dayKey, {required bool ready, bool includeEmptyDay = false}) {
    if (ready) return keysFor(dayKey, includeEmptyDay: includeEmptyDay);
    return Hive.isBoxOpen(boxName) ? Hive.box(boxName).keys.toList() : const [];
  }

  /// Number of indexed keys (tests).
  int get length => _keyDay.length;
}
