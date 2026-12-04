// lib/services/dispensary_archive.dart
//
// Archive for old dispensary history (`archive_v1`, user approval 2026-12-04: "old tokens /
// prescriptions may be archived after 6 months — move, never delete").
//
// Why: Hive keeps a whole box in memory and every token write wakes the screens that scan the
// tokens box. On a busy PC `local_entries` is ~53 MB and `local_prescriptions` ~36 MB, almost
// all of it visits older than a few weeks that only the history screens look at.
//
// What it does:
//  - Tokens (`LocalStorageService.entriesBox`) and prescriptions (`prescriptionsBox`) whose
//    visit day is more than [archiveAfterDays] days ago are MOVED to `local_entries_archive` /
//    `local_prescriptions_archive`, under the same Hive key. Archive first (flushed), then the
//    copy in the main box is removed. A crash in between leaves the record in both boxes, and
//    every reader below prefers the main copy, so nothing is lost or shown twice.
//  - A record is moved only when it is certainly in the cloud: not pending, and synced with
//    proof (`hasCloudUploadProof`) or marked synced / downloaded from the cloud (the app's
//    existing rule for records older than the 60-day proof window). A record whose day cannot
//    be told, a "-COLLISION-" record, or one still waiting to upload stays where it is.
//  - Runs once per PC (`app_flags` → `archive_v1`), then again at most every
//    [rerunEveryDays] days so new old visits keep moving. Small pieces with event-loop turns
//    in between, so the screen never freezes.
//
// Reading: history readers (patient history, reports over a chosen range, data cleanup, …)
// go through [historyValues] / [historyEntries] / [historyGet], which return main + archive
// (main wins for the same key). Today / recent readers (desk queues, LAN catch-up, today
// counts) keep reading the main box directly: nothing they need is ever archived.
//
// Writes always go to the main box (unchanged). An old visit written again (a late edit, a
// re-download) simply lives in the main box again and wins over its archived copy; the next
// run moves it back. Deletes of archived records (`deleteEverywhere`) remove both copies.
//
// LAN and cloud: unchanged. Nothing here sends, uploads or downloads anything.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'local_storage_service.dart';

class DispensaryArchive {
  DispensaryArchive._();

  static const String flagKey = 'archive_v1';
  static const String reportKey = 'archive_v1_report';
  static const String entriesArchiveBox = 'local_entries_archive';
  static const String prescriptionsArchiveBox = 'local_prescriptions_archive';

  /// About six months.
  static const int archiveAfterDays = 183;
  static const int rerunEveryDays = 30;

  /// Records handled between two event-loop turns while moving.
  static const int chunk = 150;

  /// Bumped when an archive box opens or a move finishes, so history screens can rebuild.
  static final ValueNotifier<int> revision = ValueNotifier<int>(0);

  static bool _running = false;

  static String? archiveBoxFor(String mainBox) {
    if (mainBox == LocalStorageService.entriesBox) return entriesArchiveBox;
    if (mainBox == LocalStorageService.prescriptionsBox) return prescriptionsArchiveBox;
    return null;
  }

  // ───────────────────────────── reading ─────────────────────────────

  /// Opens both archive boxes (if they exist on disk they are read; else created empty).
  /// History screens should await this once (e.g. in initState) and listen to [revision].
  static Future<void> ensureOpen() async {
    var opened = false;
    for (final name in const [entriesArchiveBox, prescriptionsArchiveBox]) {
      if (Hive.isBoxOpen(name)) continue;
      try {
        await Hive.openBox(name);
        opened = true;
      } catch (e) {
        debugPrint('[DispensaryArchive] could not open $name: $e');
      }
    }
    if (opened) revision.value++;
  }

  static Box? _archive(String mainBox) {
    final name = archiveBoxFor(mainBox);
    if (name == null || !Hive.isBoxOpen(name)) return null;
    return Hive.box(name);
  }

  /// True when the archive of [mainBox] is open (or there is nothing to open).
  static bool isReady(String mainBox) => _archive(mainBox) != null;

  /// Every (key, record) of [mainBox] plus the archived ones whose key is not in the main box.
  /// When the archive is not open yet only the main box is returned and opening starts; the
  /// screen rebuilds through [revision].
  static Iterable<MapEntry<dynamic, dynamic>> historyEntries(String mainBox) sync* {
    if (!Hive.isBoxOpen(mainBox)) return;
    final main = Hive.box(mainBox);
    for (final k in main.keys) {
      yield MapEntry(k, main.get(k));
    }
    final arch = _archive(mainBox);
    if (arch == null) {
      if (archiveBoxFor(mainBox) != null) unawaited(ensureOpen());
      return;
    }
    for (final k in arch.keys) {
      if (main.containsKey(k)) continue;
      yield MapEntry(k, arch.get(k));
    }
  }

  static Iterable<dynamic> historyValues(String mainBox) =>
      historyEntries(mainBox).map((e) => e.value);

  static Iterable<dynamic> historyKeys(String mainBox) =>
      historyEntries(mainBox).map((e) => e.key);

  /// Main copy first, then the archived one.
  static dynamic historyGet(String mainBox, dynamic key) {
    if (Hive.isBoxOpen(mainBox)) {
      final v = Hive.box(mainBox).get(key);
      if (v != null) return v;
    }
    return _archive(mainBox)?.get(key);
  }

  /// False when [serialOrDateKey] starts with a day ("ddMMyy…") newer than the archive age
  /// (minus a margin): such a record is never in the archive, so a lookup that missed the main
  /// box need not scan the archive. True when the day cannot be told.
  static bool mayBeArchived(String serialOrDateKey, {DateTime? now}) {
    final m = RegExp(r'^\s*(\d{2})(\d{2})(\d{2})').firstMatch(serialOrDateKey);
    if (m == null) return true;
    final mo = int.parse(m[2]!), d = int.parse(m[1]!);
    if (mo < 1 || mo > 12 || d < 1 || d > 31) return true;
    final day = DateTime(2000 + int.parse(m[3]!), mo, d);
    final at = now ?? DateTime.now();
    return at.difference(day).inDays > archiveAfterDays - 14;
  }

  // Archived keys per day ("ddMMyy"), per archive box. Keys only (values are read live); rebuilt
  // when the archive box changes. The archive only changes during a move, so this is cheap.
  static final Map<String, Map<String, List<dynamic>>> _dayIndex = {};
  static final Map<String, StreamSubscription> _dayIndexWatch = {};

  static String _ddMMyy(DateTime d) =>
      '${d.day.toString().padLeft(2, '0')}${d.month.toString().padLeft(2, '0')}${(d.year % 100).toString().padLeft(2, '0')}';

  /// Keys of archived records of [mainBox] whose day is [dayKey] ("ddMMyy"), and that are not
  /// also in the main box (the main copy wins and is found by the caller's own index).
  /// Empty for a day newer than the archive age.
  static List<dynamic> archivedKeysForDay(String mainBox, String dayKey) {
    if (!mayBeArchived(dayKey)) return const [];
    final arch = _archive(mainBox);
    if (arch == null) {
      if (archiveBoxFor(mainBox) != null) unawaited(ensureOpen());
      return const [];
    }
    final name = arch.name;
    _dayIndexWatch[name] ??= arch.watch().listen((_) => _dayIndex.remove(name), onError: (_) {});
    final idx = _dayIndex[name] ??= () {
      final m = <String, List<dynamic>>{};
      for (final k in arch.keys) {
        final v = arch.get(k);
        if (v is! Map) continue;
        final dk = (v['dateKey'] ?? '').toString().trim();
        final day = RegExp(r'^\d{6}$').hasMatch(dk) ? dk : (() {
          final d = visitDayOf(k, v);
          return d == null ? '' : _ddMMyy(d);
        })();
        (m[day] ??= []).add(k);
      }
      return m;
    }();
    final main = Hive.isBoxOpen(mainBox) ? Hive.box(mainBox) : null;
    return [
      for (final k in idx[dayKey] ?? const [])
        if (main == null || !main.containsKey(k)) k,
    ];
  }

  static int historyLength(String mainBox) => historyKeys(mainBox).length;

  /// A listenable that fires on main-box changes, archive-box changes and archive opening.
  static Listenable historyListenable(String mainBox) {
    final parts = <Listenable>[revision];
    if (Hive.isBoxOpen(mainBox)) parts.add(Hive.box(mainBox).listenable());
    final arch = _archive(mainBox);
    if (arch != null) parts.add(arch.listenable());
    return Listenable.merge(parts);
  }

  /// Removes [keys] from the archive of [mainBox] too (for real deletes, e.g. data cleanup),
  /// so a deleted visit does not come back from the archive.
  static Future<void> deleteFromArchive(String mainBox, Iterable<dynamic> keys) async {
    final arch = _archive(mainBox);
    if (arch == null) return;
    await arch.deleteAll(keys);
  }

  // ───────────────────────────── moving ─────────────────────────────

  /// The visit day of a token / prescription, or null when it cannot be told. When several
  /// fields disagree the NEWEST wins (keeps a record in the main box when in doubt).
  @visibleForTesting
  static DateTime? visitDayOf(dynamic key, Map rec) {
    DateTime? best;
    void take(DateTime? d) {
      if (d == null) return;
      if (d.year < 2015 || d.year > 2100) return;
      if (best == null || d.isAfter(best!)) best = d;
    }

    DateTime? fromDdMMyy(String s) {
      final m = RegExp(r'^(\d{2})(\d{2})(\d{2})$').firstMatch(s);
      if (m == null) return null;
      final d = int.parse(m[1]!), mo = int.parse(m[2]!), y = 2000 + int.parse(m[3]!);
      if (mo < 1 || mo > 12 || d < 1 || d > 31) return null;
      return DateTime(y, mo, d);
    }

    DateTime? fromAny(dynamic v) {
      if (v == null) return null;
      if (v is DateTime) return v;
      if (v is int) {
        if (v > 100000000000) return DateTime.fromMillisecondsSinceEpoch(v);
        return null;
      }
      final s = v.toString().trim();
      if (s.isEmpty) return null;
      final dd = fromDdMMyy(s);
      if (dd != null) return dd;
      return DateTime.tryParse(s);
    }

    take(fromAny(rec['dateKey']));
    for (final f in const ['createdAt', 'timestamp', 'time', 'date', 'visitDate', 'updatedAt', 'dispensedAt', 'completedAt']) {
      take(fromAny(rec[f]));
    }
    // Serial "ddMMyy-…" (record or key).
    for (final s in [rec['serial'], rec['tokenSerial'], key]) {
      if (s == null) continue;
      for (final part in s.toString().split('-')) {
        final d = fromDdMMyy(part.trim());
        if (d != null) {
          take(d);
          break;
        }
      }
    }
    return best;
  }

  /// True when [rec] is certainly in the cloud (never move anything still to upload).
  @visibleForTesting
  static bool isSafelyUploaded(Map rec) {
    if (rec['pendingSync'] == true) return false;
    final status = (rec['syncStatus'] ?? '').toString().toLowerCase();
    if (status == 'pending' || status == 'failed' || status == 'error') return false;
    if (rec['synced'] == false) return false;
    if (LocalStorageService.hasCloudUploadProof(rec)) return true;
    return rec['synced'] == true || status == 'synced' || rec['downloadedFromCloud'] == true;
  }

  @visibleForTesting
  static bool shouldArchive(dynamic key, dynamic value, DateTime cutoff) {
    if (value is! Map) return false;
    if (key.toString().contains('-COLLISION-')) return false;
    if (!isSafelyUploaded(value)) return false;
    final day = visitDayOf(key, value);
    if (day == null) return false;
    return day.isBefore(cutoff);
  }

  /// Runs once per PC, then every [rerunEveryDays] days. Safe to call on every start. Never throws.
  static Future<Map<String, int>> runIfNeeded({bool force = false, DateTime? now}) async {
    final stats = <String, int>{};
    if (_running) return stats;
    _running = true;
    try {
      final flags = await LocalStorageService.ensureBoxOpen('app_flags');
      final last = DateTime.tryParse((flags.get(flagKey) ?? '').toString());
      final at = now ?? DateTime.now();
      if (!force && last != null && at.difference(last).inDays < rerunEveryDays) return stats;
      stats.addAll(await run(now: at));
      await flags.put(flagKey, DateTime.now().toIso8601String());
      await flags.put(reportKey, {'at': DateTime.now().toIso8601String(), 'stats': stats});
      debugPrint('[DispensaryArchive] done: $stats');
    } catch (e, st) {
      debugPrint('[DispensaryArchive] failed (will retry next start): $e\n$st');
    } finally {
      _running = false;
    }
    return stats;
  }

  static Future<Map<String, int>> run({DateTime? now}) async {
    final at = now ?? DateTime.now();
    final cutoff = DateTime(at.year, at.month, at.day).subtract(const Duration(days: archiveAfterDays));
    final stats = <String, int>{};
    await ensureOpen();
    for (final main in [LocalStorageService.entriesBox, LocalStorageService.prescriptionsBox]) {
      if (!Hive.isBoxOpen(main) && !LocalStorageService.roleUsesBox(main)) continue;
      final moved = await _move(main, cutoff);
      stats[main == LocalStorageService.entriesBox ? 'tokensMoved' : 'prescriptionsMoved'] = moved;
    }
    revision.value++;
    return stats;
  }

  static Future<int> _move(String mainName, DateTime cutoff) async {
    final archName = archiveBoxFor(mainName)!;
    final main = await LocalStorageService.ensureBoxOpen(mainName);
    final arch = Hive.isBoxOpen(archName) ? Hive.box(archName) : await Hive.openBox(archName);
    final keys = main.keys.toList();
    var moved = 0;
    for (var i = 0; i < keys.length; i += chunk) {
      final slice = keys.sublist(i, i + chunk > keys.length ? keys.length : i + chunk);
      final batch = <dynamic, dynamic>{};
      for (final k in slice) {
        final v = main.get(k);
        if (!shouldArchive(k, v, cutoff)) continue;
        final rec = Map<String, dynamic>.from(v as Map);
        rec['archivedAt'] = DateTime.now().toIso8601String();
        rec['archivedBy'] = flagKey;
        batch[k] = rec;
      }
      if (batch.isNotEmpty) {
        await arch.putAll(batch);
        await arch.flush();
        // Remove the main copy only if it is still the record we archived (a write may have
        // come in while this piece was being prepared).
        final toDelete = <dynamic>[];
        for (final k in batch.keys) {
          final cur = main.get(k);
          if (cur is Map && shouldArchive(k, cur, cutoff)) toDelete.add(k);
        }
        await main.deleteAll(toDelete);
        moved += toDelete.length;
      }
      await Future<void>.delayed(const Duration(milliseconds: 4));
    }
    if (moved > 0) {
      try {
        await main.compact();
      } catch (_) {}
      LocalStorageService.invalidateLocalEntriesCache();
    }
    return moved;
  }
}
