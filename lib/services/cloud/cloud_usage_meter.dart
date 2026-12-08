// lib/services/cloud/cloud_usage_meter.dart
//
// Counts this PC's Firestore writes per kind (collection path with the ids
// taken out), so we know WHO uses the daily free quota (plan:
// docs/CACHE_AND_QUOTA_PLAN_2026-12-04.md, A2). Kept per day in `app_flags`
// (`cloud_usage_<yyyy-mm-dd>`, last 14 days) and written to gmwf_sync.log
// once an hour. Counting only: nothing is sent or blocked.
//
// Also counted (2026-12-05): writes skipped because they were identical to what this PC
// last delivered (`cloud_skipped_<yyyy-mm-dd>`), and writes made straight through the
// Firestore SDK by code that does not go through CloudDb (stock transactions, …) — those
// call [recordWrites] themselves.

import 'package:gmwf/utils/quiet_log.dart';
import 'package:flutter/foundation.dart';
import 'package:hive/hive.dart';

import 'sync_log.dart';

/// Today's cloud use on this PC, for a status line or a dialog.
class CloudUsageToday {
  const CloudUsageToday({
    required this.day,
    required this.totalWrites,
    required this.writesByKind,
    required this.totalSkipped,
    required this.skippedByKind,
  });

  /// `yyyy-mm-dd` (this PC's local date).
  final String day;
  final int totalWrites;

  /// Kind → writes, biggest first (kind = collection path with ids as `*`).
  final List<MapEntry<String, int>> writesByKind;

  /// Writes left out because nothing had changed since this PC last sent that document.
  final int totalSkipped;
  final List<MapEntry<String, int>> skippedByKind;

  /// One short plain line, e.g. "Cloud use today: 812 writes (saved 140) · tokens 400 · users 30".
  String shortLine({int top = 3}) {
    final parts = <String>[
      'Cloud use today: $totalWrites writes${totalSkipped > 0 ? ' (saved $totalSkipped)' : ''}',
      for (final e in writesByKind.take(top)) '${e.key} ${e.value}',
    ];
    return parts.join(' · ');
  }
}

class CloudUsageMeter {
  CloudUsageMeter._();

  static final Map<String, int> _today = {};
  static final Map<String, int> _skippedToday = {};
  static String _day = '';
  static DateTime? _lastLogAt;
  static DateTime? _lastSaveAt;

  /// `branches/gujrat/entries/123` → `branches/*/entries`;
  /// `users/abc` → `users`. Collection names stay, ids become `*`.
  @visibleForTesting
  static String kindOf(String path) {
    var p = path;
    final i = p.indexOf('/documents/');
    if (i >= 0) p = p.substring(i + 11);
    final parts = p.split('/').where((s) => s.isNotEmpty).toList();
    final out = <String>[];
    for (var k = 0; k < parts.length; k += 2) {
      final coll = parts[k];
      // keep the collection; its document id (if followed by more) is '*'
      out.add(k + 2 < parts.length ? '$coll/*' : coll);
    }
    return out.join('/');
  }

  static String _dayKey(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  /// Record one successful write per path. Code that writes through the Firestore SDK
  /// directly (not CloudDb) calls this itself after the write was accepted.
  static void recordWrites(Iterable<String> paths, {DateTime? now}) {
    final t = now ?? DateTime.now();
    _ensureDay(t);
    for (final p in paths) {
      final k = kindOf(p);
      _today[k] = (_today[k] ?? 0) + 1;
    }
    _afterChange(t);
  }

  /// Record writes that were NOT sent because they were identical to what this PC last
  /// delivered for that document (CloudDb fingerprints).
  static void recordSkipped(Iterable<String> paths, {DateTime? now}) {
    final t = now ?? DateTime.now();
    _ensureDay(t);
    for (final p in paths) {
      final k = kindOf(p);
      _skippedToday[k] = (_skippedToday[k] ?? 0) + 1;
    }
    _afterChange(t, log: false);
  }

  static void _ensureDay(DateTime t) {
    final day = _dayKey(t);
    if (day != _day) _loadDay(day);
  }

  static void _afterChange(DateTime t, {bool log = true}) {
    if (_lastSaveAt == null || t.difference(_lastSaveAt!) > const Duration(minutes: 2)) {
      _lastSaveAt = t;
      _save();
    }
    if (log && (_lastLogAt == null || t.difference(_lastLogAt!) >= const Duration(hours: 1))) {
      _lastLogAt = t;
      SyncLog.write('[CloudUsage] $_day ${summary()}');
    }
  }

  static List<MapEntry<String, int>> _sorted(Map<String, int> m) =>
      m.entries.toList()..sort((a, b) => b.value.compareTo(a.value));

  /// Today's counts, biggest first: "total 812 | branches/*/entries 400 | users 30 …".
  static String summary({int top = 12}) {
    final list = _sorted(_today);
    final total = list.fold<int>(0, (s, e) => s + e.value);
    final skipped = _skippedToday.values.fold<int>(0, (s, v) => s + v);
    return [
      'total $total',
      for (final e in list.take(top)) '${e.key} ${e.value}',
      if (skipped > 0) 'unchanged skipped $skipped',
    ].join(' | ');
  }

  static Map<String, int> get today => Map.unmodifiable(_today);

  /// Today's writes and skipped writes by kind on this PC. Plain data for a status line or
  /// the Connection & sync dialog ([CloudUsageToday.shortLine] gives one short line).
  static CloudUsageToday todayUsage({DateTime? now}) {
    _ensureDay(now ?? DateTime.now());
    final writes = _sorted(_today);
    final skipped = _sorted(_skippedToday);
    return CloudUsageToday(
      day: _day,
      totalWrites: writes.fold<int>(0, (s, e) => s + e.value),
      writesByKind: List.unmodifiable(writes),
      totalSkipped: skipped.fold<int>(0, (s, e) => s + e.value),
      skippedByKind: List.unmodifiable(skipped),
    );
  }

  @visibleForTesting
  static void resetForTest() {
    _today.clear();
    _skippedToday.clear();
    _day = '';
    _lastLogAt = null;
    _lastSaveAt = null;
  }

  static Box? get _box => Hive.isBoxOpen('app_flags') ? Hive.box('app_flags') : null;

  static void _readInto(Map<String, int> into, Object? raw) {
    if (raw is Map) {
      raw.forEach((k, v) => into['$k'] = (v is int) ? v : int.tryParse('$v') ?? 0);
    }
  }

  static void _loadDay(String day) {
    if (_day.isNotEmpty) _save();
    _day = day;
    _today.clear();
    _skippedToday.clear();
    try {
      _readInto(_today, _box?.get('cloud_usage_$day'));
      _readInto(_skippedToday, _box?.get('cloud_skipped_$day'));
    } catch (e, st) { logQuiet(e, st, 'cloud_usage_meter#1'); }
  }

  static void _save() {
    final box = _box;
    if (box == null || _day.isEmpty) return;
    try {
      box.put('cloud_usage_$_day', Map<String, int>.from(_today));
      if (_skippedToday.isNotEmpty) box.put('cloud_skipped_$_day', Map<String, int>.from(_skippedToday));
      // keep 14 days of each
      for (final prefix in const ['cloud_usage_', 'cloud_skipped_']) {
        final old = box.keys.whereType<String>().where((k) => k.startsWith(prefix)).toList()..sort();
        while (old.length > 14) {
          box.delete(old.removeAt(0));
        }
      }
    } catch (e, st) { logQuiet(e, st, 'cloud_usage_meter#2'); }
  }
}
