// How many lines of the Quran a student has memorised (user, 2026-12-05: "hifz-complete students
// show only ~5k lines — check and fix").
//
// The screens used `prevHifzLines + student.currentLines`, where `currentLines` is a running
// counter: each day's log stored "yesterday's counter (from the cached student) + today's new
// lines". When the cached counter was old or 0 (download of an older copy, another PC / phone,
// a copy under another branch) the counter started again from a low number (real days: 106 → 47,
// 92 → 18). Before September the log held each DAY's lines in `currentLines`, and those days
// were never added up at all.
//
// Rule now: lines memorised here = the sum of each day's NEW lines in the daily log
//   * `sabakLines` when the entry has it (the "Sabak (Lines)" field = that day's new lines);
//   * otherwise, for days before [dailyFormatUntil], that day's `currentLines` (the old daily
//     figure; a value above [maxOldDailyLines] is a typed total, not a day, and is skipped);
// across every branch (the log is found by student id, so a transfer keeps the lines).
// Total = lines before joining (`prevHifzLines`, hifz only) + lines here, at most [fullLines].
// A student whose status is "Hifz completed" always has [fullLines].
//
// The running counter is still written (older builds read it); no screen should trust it.

import 'dart:async';

import 'package:hive/hive.dart';

/// New lines of [studentId] in a period of [logs] (each map: 'dateKey' yyyy-MM-dd + one entry
/// per student id): 'Daily' = the latest day that has the student, 'Weekly' = the 7 days up to
/// the latest log day, otherwise ('Monthly') the 30 days up to it.
int madrassaPeriodLines(String studentId, List<Map<String, dynamic>> logs, String timeframe) {
  if (logs.isEmpty) return 0;
  final sorted = List<Map<String, dynamic>>.from(logs)
    ..sort((a, b) => (a['dateKey'] ?? '').toString().compareTo((b['dateKey'] ?? '').toString()));
  if (timeframe == 'Daily') {
    for (var i = sorted.length - 1; i >= 0; i--) {
      final e = sorted[i][studentId];
      if (e is Map) return MadrassaHifzProgress.dayLines((sorted[i]['dateKey'] ?? '').toString(), e);
    }
    return 0;
  }
  final latest = DateTime.tryParse((sorted.last['dateKey'] ?? '').toString()) ?? DateTime.now();
  final start = latest.subtract(Duration(days: timeframe == 'Weekly' ? 6 : 29));
  final startIso = '${start.year.toString().padLeft(4, '0')}-${start.month.toString().padLeft(2, '0')}-${start.day.toString().padLeft(2, '0')}';
  var sum = 0;
  for (final log in sorted) {
    final iso = (log['dateKey'] ?? '').toString();
    if (iso.compareTo(startIso) < 0) continue;
    final e = log[studentId];
    if (e is Map) sum += MadrassaHifzProgress.dayLines(iso, e);
  }
  return sum;
}

class MadrassaHifzProgress {
  MadrassaHifzProgress._();

  /// The whole Quran in this madrassa's count (30 paras × 288 lines).
  static const int fullLines = 8640;
  static const int linesPerPara = 288;

  /// Days before this date stored the day's lines in `currentLines` (no `sabakLines`).
  static const String dailyFormatUntil = '2026-09-15';

  /// An old-format day above this is a total that was typed in, not one day's lines.
  static const int maxOldDailyLines = 200;

  static const Set<String> _completedStatuses = {'hifz_completed', 'hifz_complete', 'hifz_done'};

  static int _int(Object? v) =>
      v is num ? v.toInt() : (int.tryParse((v ?? '').toString().trim()) ?? 0);

  /// The new lines learnt on one day ([dayIso] = yyyy-MM-dd).
  static int dayLines(String dayIso, Map entry) {
    if (entry['sabakLines'] != null) {
      final s = _int(entry['sabakLines']);
      return s < 0 ? 0 : s;
    }
    if (entry['currentLines'] != null && dayIso.compareTo(dailyFormatUntil) < 0) {
      final c = _int(entry['currentLines']);
      return (c < 0 || c > maxOldDailyLines) ? 0 : c;
    }
    return 0;
  }

  /// The day (yyyy-MM-dd) of a daily-log key (`<branch>__yyyy-MM-dd`, or the date alone).
  static String dayOfLogKey(Object key) {
    final s = key.toString();
    final last = s.contains('__') ? s.split('__').last : s;
    return last.length >= 10 ? last.substring(0, 10) : last;
  }

  /// Lines learnt here per student id, from a whole daily-log box (or any map of
  /// day key → {studentId: entry}). One entry per student per day: the same day stored under
  /// two branch keys counts once (the larger figure).
  static Map<String, int> linesHereByStudent(Iterable<MapEntry<dynamic, dynamic>> days) {
    final perDay = <String, Map<String, int>>{}; // studentId -> day -> lines
    for (final d in days) {
      final day = d.value;
      if (day is! Map) continue;
      final iso = dayOfLogKey(d.key);
      day.forEach((sid, e) {
        if (e is! Map) return;
        final n = dayLines(iso, e);
        if (n <= 0) return;
        final m = perDay.putIfAbsent(sid.toString(), () => <String, int>{});
        if (n > (m[iso] ?? 0)) m[iso] = n;
      });
    }
    return {
      for (final e in perDay.entries) e.key: e.value.values.fold(0, (a, b) => a + b),
    };
  }

  /// Para estimate from lines memorised (user, 2026-12-10: "estimate in which para the
  /// student is by calculating the lines"): [linesPerPara] lines a para. [done] = whole paras
  /// memorised, [now] = the para being learnt (done + 1, at most 30; 30 when all are done),
  /// [into] = lines into that para. An estimate: real paras differ a little in length, and
  /// it counts paras, whichever end the student started from.
  static ({int done, int now, int into, bool all}) paraEstimate(int lines) {
    final l = lines < 0 ? 0 : (lines > fullLines ? fullLines : lines);
    final done = l ~/ linesPerPara;
    if (done >= 30) return (done: 30, now: 30, into: linesPerPara, all: true);
    return (done: done, now: done + 1, into: l - done * linesPerPara, all: false);
  }

  /// Short label: "Para ~12 (8 done)" / "پارہ ~12 (8 مکمل)"; "All 30 paras" when finished.
  static String paraLabel(int lines, {bool urdu = false}) {
    final p = paraEstimate(lines);
    if (p.all) return urdu ? 'تمام 30 پارے' : 'All 30 paras';
    return urdu ? 'پارہ ~${p.now} (${p.done} مکمل)' : 'Para ~${p.now} (${p.done} done)';
  }

  static bool isHifzCompleted(Map? student) =>
      _completedStatuses.contains((student?['status'] ?? '').toString().trim().toLowerCase());

  static bool isNazra(Map? student) {
    final p = (student?['program'] ?? student?['class'] ?? '').toString().toLowerCase();
    return student?['isNazra'] == true || p.contains('nazra') || p.contains('ناظرہ');
  }

  /// Lines memorised before joining (0 for nazra students).
  static int linesBefore(Map? student) => isNazra(student) ? 0 : _int(student?['prevHifzLines']);

  /// Total memorised: before joining + here, at most [fullLines]; "Hifz completed" = [fullLines].
  static int total(Map? student, int linesHere) {
    if (isHifzCompleted(student)) return fullLines;
    final t = linesBefore(student) + linesHere;
    return t > fullLines ? fullLines : (t < 0 ? 0 : t);
  }

  // ── Cached reading of the daily-log box ─────────────────────────────────────────────────
  // One pass over the box, rebuilt only after the box changes (rule: cache, cleared on the
  // exact box changes that affect it).

  static Box? _box;
  static StreamSubscription? _watch;
  static Map<String, int>? _cache;

  static Map<String, int> _byStudent(Box logs) {
    if (!identical(_box, logs)) {
      _watch?.cancel();
      _box = logs;
      _cache = null;
      _watch = logs.watch().listen((_) => _cache = null);
    }
    return _cache ??= linesHereByStudent(logs.toMap().entries);
  }

  /// Lines learnt here by [studentId], read from the open daily-log box [logs].
  static int linesHere(Box? logs, String studentId) {
    if (logs == null || !logs.isOpen) return 0;
    final id = studentId.contains('__std__') ? studentId.split('__std__').last.trim() : studentId.trim();
    return _byStudent(logs)[id] ?? 0;
  }

  /// Total memorised for [student] (needs its `id`), read from the open daily-log box [logs].
  static int totalFor(Box? logs, Map student, {String? studentId}) =>
      total(student, linesHere(logs, studentId ?? (student['id'] ?? '').toString()));

  /// The daily-log box when open (`local_madrassa_logs`), else null.
  static Box? get openLogs =>
      Hive.isBoxOpen('local_madrassa_logs') ? Hive.box('local_madrassa_logs') : null;

  /// Total memorised for [student], read from the app's daily-log box.
  static int of(Map student, {String? studentId}) => totalFor(openLogs, student, studentId: studentId);

  /// Lines learnt here by [student], read from the app's daily-log box.
  static int hereOf(Map student, {String? studentId}) =>
      linesHere(openLogs, studentId ?? (student['id'] ?? '').toString());

  /// Lines per day over the last 4 weeks that have logs for [studentId] (any branch): the new
  /// lines of those days ÷ the days from the first such day to the latest. [fallback] when
  /// there are fewer than 2 days or the window is under a week.
  static double recentPace(String studentId, {double fallback = 0, Box? logs, DateTime? now}) {
    final box = logs ?? openLogs;
    if (box == null) return fallback;
    final id = studentId.contains('__std__') ? studentId.split('__std__').last.trim() : studentId.trim();
    final today = now ?? DateTime.now();
    final from = today.subtract(const Duration(days: 27));
    String iso(DateTime d) =>
        '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    final fromIso = iso(from);
    final perDay = <String, int>{};
    for (final k in box.keys) {
      final day = dayOfLogKey(k);
      if (day.compareTo(fromIso) < 0) continue;
      final v = box.get(k);
      if (v is! Map || v[id] is! Map) continue;
      final n = dayLines(day, v[id] as Map);
      if (n > (perDay[day] ?? -1)) perDay[day] = n;
    }
    if (perDay.length < 2) return fallback;
    final days = perDay.keys.toList()..sort();
    final first = DateTime.tryParse(days.first);
    final last = DateTime.tryParse(days.last);
    if (first == null || last == null) return fallback;
    final span = last.difference(first).inDays + 1;
    if (span < 7) return fallback;
    return perDay.values.fold<int>(0, (a, b) => a + b) / span;
  }

  /// For tests.
  static void resetCache() {
    _watch?.cancel();
    _watch = null;
    _box = null;
    _cache = null;
  }
}
