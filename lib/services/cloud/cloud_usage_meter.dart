// lib/services/cloud/cloud_usage_meter.dart
//
// Counts this PC's Firestore writes per kind (collection path with the ids
// taken out), so we know WHO uses the daily free quota (plan:
// docs/CACHE_AND_QUOTA_PLAN_2026-12-04.md, A2). Kept per day in `app_flags`
// (`cloud_usage_<yyyy-mm-dd>`, last 14 days) and written to gmwf_sync.log
// once an hour. Counting only: nothing is sent or blocked.

import 'package:flutter/foundation.dart';
import 'package:hive/hive.dart';

import 'sync_log.dart';

class CloudUsageMeter {
  CloudUsageMeter._();

  static final Map<String, int> _today = {};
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

  /// Record one successful write per path.
  static void recordWrites(Iterable<String> paths, {DateTime? now}) {
    final t = now ?? DateTime.now();
    final day = _dayKey(t);
    if (day != _day) {
      _loadDay(day);
    }
    for (final p in paths) {
      final k = kindOf(p);
      _today[k] = (_today[k] ?? 0) + 1;
    }
    if (_lastSaveAt == null || t.difference(_lastSaveAt!) > const Duration(minutes: 2)) {
      _lastSaveAt = t;
      _save();
    }
    if (_lastLogAt == null || t.difference(_lastLogAt!) >= const Duration(hours: 1)) {
      _lastLogAt = t;
      SyncLog.write('[CloudUsage] $day ${summary()}');
    }
  }

  /// Today's counts, biggest first: "total 812 | branches/*/entries 400 | users 30 …".
  static String summary({int top = 12}) {
    final list = _today.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    final total = list.fold<int>(0, (s, e) => s + e.value);
    return ['total $total', for (final e in list.take(top)) '${e.key} ${e.value}'].join(' | ');
  }

  static Map<String, int> get today => Map.unmodifiable(_today);

  @visibleForTesting
  static void resetForTest() {
    _today.clear();
    _day = '';
    _lastLogAt = null;
    _lastSaveAt = null;
  }

  static Box? get _box => Hive.isBoxOpen('app_flags') ? Hive.box('app_flags') : null;

  static void _loadDay(String day) {
    if (_day.isNotEmpty) _save();
    _day = day;
    _today.clear();
    try {
      final raw = _box?.get('cloud_usage_$day');
      if (raw is Map) {
        raw.forEach((k, v) => _today['$k'] = (v is int) ? v : int.tryParse('$v') ?? 0);
      }
    } catch (_) {}
  }

  static void _save() {
    final box = _box;
    if (box == null || _day.isEmpty) return;
    try {
      box.put('cloud_usage_$_day', Map<String, int>.from(_today));
      // keep 14 days
      final old = box.keys
          .whereType<String>()
          .where((k) => k.startsWith('cloud_usage_'))
          .toList()
        ..sort();
      while (old.length > 14) {
        box.delete(old.removeAt(0));
      }
    } catch (_) {}
  }
}
