// lib/services/attendance_day_index.dart
//
// Staff attendance records grouped by date ("yyyy-MM-dd") and by month ("yyyy-MM").
// Caching pass 2026-12-04 (docs/CACHE_AND_QUOTA_PLAN_2026-12-04.md, L3/L4):
// `getAttendanceForDate` went through EVERY attendance record once per employee
// (employees × all records per refresh) and `getPayrollAttendanceSummary` went
// through all of them once per employee per month.
//
// The index holds KEYS; each read takes the current value from Hive.
// Same records, same order: each bucket keeps the box's own order, so callers
// that merge records in that order get exactly the results they got before.
// Never stale: rebuilt on the next read after any put / delete in the box (box.watch),
// after the box is reopened, or when its size changes.

import 'dart:async';

import 'package:hive/hive.dart';

class AttendanceDayIndex {
  AttendanceDayIndex._();

  static Box? _box;
  static StreamSubscription? _watch;
  static int _generation = 0;
  static String _builtStamp = '';
  // Keys only: values are read live (attendance is written from many places and Hive's
  // change events arrive a moment later, so a stored value could be old).
  static Map<String, List<dynamic>> _byDate = const {};
  static Map<String, List<dynamic>> _byMonth = const {};

  /// Times the index was built (tests).
  static int builds = 0;

  static void _attach(Box box) {
    if (identical(box, _box)) return;
    _watch?.cancel();
    _box = box;
    _generation++;
    _watch = box.watch().listen((_) => _generation++);
  }

  static void _ensure(Box box) {
    _attach(box);
    final stamp = '$_generation|${box.length}';
    if (stamp == _builtStamp) return;
    builds++;
    final byDate = <String, List<dynamic>>{};
    final byMonth = <String, List<dynamic>>{};
    for (final k in box.keys) {
      final v = box.get(k);
      if (v is! Map) continue;
      final d = v['date']?.toString() ?? '';
      (byDate[d] ??= <dynamic>[]).add(k);
      if (d.length >= 7) (byMonth[d.substring(0, 7)] ??= <dynamic>[]).add(k);
    }
    _byDate = byDate;
    _byMonth = byMonth;
    _builtStamp = stamp;
  }

  /// Records whose `date` is exactly [dateStr], in box order.
  static List<Map> onDate(Box box, String dateStr) {
    _ensure(box);
    return _live(box, _byDate[dateStr]);
  }

  /// Current values of [keys]; callers still check `date` themselves.
  static List<Map> _live(Box box, List<dynamic>? keys) {
    if (keys == null) return const [];
    return [for (final k in keys) if (box.get(k) case final Map v) v];
  }

  /// Records whose `date` starts with [monthKey] ("yyyy-MM"), in box order.
  /// For any other prefix length it falls back to a filter over all records.
  static List<Map> inMonth(Box box, String monthKey) {
    _ensure(box);
    if (monthKey.length == 7) return _live(box, _byMonth[monthKey]);
    return [
      for (final v in box.values)
        if (v is Map && (v['date']?.toString() ?? '').startsWith(monthKey)) v
    ];
  }

  static void clearForTest() {
    _watch?.cancel();
    _watch = null;
    _box = null;
    _builtStamp = '';
    builds = 0;
  }
}
