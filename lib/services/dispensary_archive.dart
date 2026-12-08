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
// Memory (2026-12-07): the two archive boxes are opened as Hive LAZY boxes: only their keys are
// in memory, a record is read from disk when asked for. (Measured with 60,000 tokens + 60,000
// prescriptions: ~810 MB as normal boxes, ~70 MB lazy.) A file written by the old normal-box
// code opens as a lazy box unchanged. If something else already opened an archive box as a
// normal box in this run, it is used as it is (Hive cannot open one name both ways).
//
// To find records without reading them, each archive box has a small side box
// (`<archive>_idx`, same keys) holding one short line per record: its day, the first / last
// day found in any of its date fields, branch, serial, patient name and id-like values (CNIC,
// patient id, phone). The line is written when a record is archived; records archived by an
// older build are indexed once, in small pieces ([ensureIndexed]).
//
// Reading:
//  - by key: [historyGetAsync] (main copy first, then the archive). [historyGet] is the
//    synchronous form: for an archived record it answers from a small memory of recently read
//    records; when the record is not there yet it returns null, reads it in the background and
//    bumps [revision].
//  - by day: [archivedKeysForDay] (keys only) + [readArchived].
//  - by patient / search text: [archivedEntriesWhere] with a test on the index line.
//  - by date range: [archivedEntriesInRange]; [mayHoldRange] says at once when the archive
//    cannot hold the range (every "today / this month" reader).
//  - everything: [forEachArchived] / [historyEntriesAll] (reads the whole archive from disk in
//    pieces; only for exports and one-off counts).
//  Today / recent readers (desk queues, LAN catch-up, today counts) keep reading the main box
//  directly: nothing they need is ever archived.
//
// Writes always go to the main box (unchanged). An old visit written again (a late edit, a
// re-download) simply lives in the main box again and wins over its archived copy; the next
// run moves it back. Deletes of archived records ([deleteFromArchive]) remove both copies.
//
// LAN and cloud: unchanged. Nothing here sends, uploads or downloads anything.

import 'package:gmwf/utils/quiet_log.dart';
import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'local_storage_service.dart';

/// The index line of one archived record (see the file header). Values are trimmed copies of
/// the record's fields; use them only to decide which records to READ, then check the record.
class ArchiveRow {
  ArchiveRow(this.key, this._raw);

  static const String sep = '\u001f';
  static const String version = '1';

  final dynamic key;
  final String _raw;
  late final List<String> _f = _raw.split(sep);

  String _at(int i) => i < _f.length ? _f[i] : '';

  /// The day [DispensaryArchive.archivedKeysForDay] files the record under ("ddMMyy" or '').
  String get dayKey => _at(1);

  /// First / last day (yyyymmdd) found in any date field, serial or key; null when none.
  int? get minDay => int.tryParse(_at(2));
  int? get maxDay => int.tryParse(_at(3));

  /// A date field held text that could not be read as a date: range readers always read it.
  bool get uncertainDay => _at(4).contains('u');

  /// The stored value is not a record (Map).
  bool get notARecord => _at(4).contains('n');

  String get branchId => _at(5);
  String get serial => _at(6);
  String get id => _at(7);

  /// `patientName ?? name`, trimmed, original case.
  String get name => _at(8);

  /// Every id-like value: serial, id, token serial / number, patient id, CNICs, phones (also
  /// those inside an embedded `prescription` / `data`). Trimmed, original case.
  Iterable<String> get ids sync* {
    for (var i = 6; i < _f.length; i++) {
      if (i == 8) continue;
      if (_f[i].isNotEmpty) yield _f[i];
    }
  }

  /// Key + every indexed value, lower case: for "contains" searches.
  late final String text = '${key.toString()}$sep$_raw'.toLowerCase();

  /// True when the record may belong to a day in [lo]..[hi] (yyyymmdd, already padded).
  bool mayBeInRange(int lo, int hi) {
    if (uncertainDay) return true;
    final a = minDay, b = maxDay;
    if (a == null || b == null) return true;
    return a <= hi && b >= lo;
  }
}

class _Store {
  _Store(this.name, this.base, this.idx);

  final String name;
  final BoxBase base;
  final Box idx;

  bool get lazy => base is LazyBox;
  bool get isOpen => base.isOpen && idx.isOpen;

  // Recently read records (lazy boxes only), oldest first.
  final LinkedHashMap<dynamic, dynamic> cache = LinkedHashMap<dynamic, dynamic>();
  final Set<dynamic> wanted = <dynamic>{};
  bool loading = false;

  bool indexed = false;
  Future<void>? indexing;

  // Built from the index lines, dropped when the archive changes.
  Map<String, List<dynamic>>? dayIndex;
  int? maxDay;
  bool anyUndated = false;

  Future<dynamic> read(dynamic key) async =>
      lazy ? await (base as LazyBox).get(key) : (base as Box).get(key);

  void remember(dynamic key, dynamic value) {
    if (!lazy) return;
    cache.remove(key);
    cache[key] = value;
    while (cache.length > DispensaryArchive.memoryRecords) {
      cache.remove(cache.keys.first);
    }
  }

  void changed(Iterable<dynamic> keys) {
    for (final k in keys) {
      cache.remove(k);
    }
    dayIndex = null;
    maxDay = null;
    anyUndated = false;
  }

  ArchiveRow? row(dynamic key) {
    final r = idx.get(key);
    return r is String ? ArchiveRow(key, r) : null;
  }
}

/// See [DispensaryArchive.readerFor].
class HistoryBoxReader {
  HistoryBoxReader._(this._keys, this._get, this._length);
  final Iterable<dynamic> Function() _keys;
  final dynamic Function(dynamic key) _get;
  final int Function() _length;

  Iterable<dynamic> get keys => _keys();
  int get length => _length();
  dynamic get(dynamic key) => _get(key);
}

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

  /// Archived records kept in memory after being read (per archive box).
  static const int memoryRecords = 3000;

  /// Bumped when an archive box opens, its index is ready, a record asked for through
  /// [historyGet] has been read, or a move finishes, so history screens can rebuild.
  static final ValueNotifier<int> revision = ValueNotifier<int>(0);

  static bool _running = false;
  static final Map<String, _Store> _stores = {};
  static Future<void>? _opening;

  static String? archiveBoxFor(String mainBox) {
    if (mainBox == LocalStorageService.entriesBox) return entriesArchiveBox;
    if (mainBox == LocalStorageService.prescriptionsBox) return prescriptionsArchiveBox;
    return null;
  }

  static String indexBoxFor(String archiveBox) => '${archiveBox}_idx';

  // ───────────────────────────── opening ─────────────────────────────

  /// Opens both archive boxes (lazy: keys only) and their index boxes, and starts indexing
  /// records that have no index line yet. History screens should await this once and listen
  /// to [revision].
  static Future<void> ensureOpen() {
    final running = _opening;
    if (running != null) return running;
    final job = _open();
    _opening = job;
    // (Cleared after completion, never inside the job: a job that finishes without waiting
    // would otherwise be stored as "still opening" for ever.)
    job.whenComplete(() {
      if (identical(_opening, job)) _opening = null;
    });
    return job;
  }

  static Future<void> _open() async {
    var opened = false;
    for (final name in const [entriesArchiveBox, prescriptionsArchiveBox]) {
      final cur = _stores[name];
      if (cur != null && cur.isOpen) continue;
      _stores.remove(name);
      try {
        final BoxBase base = Hive.isBoxOpen(name) ? _alreadyOpen(name) : await Hive.openLazyBox(name);
        final idxName = indexBoxFor(name);
        final idx = Hive.isBoxOpen(idxName) ? Hive.box(idxName) : await Hive.openBox(idxName);
        _stores[name] = _Store(name, base, idx);
        opened = true;
      } catch (e) {
        debugPrint('[DispensaryArchive] could not open $name: $e');
      }
    }
    if (opened) revision.value++;
    for (final s in _stores.values) {
      if (s.isOpen && !s.indexed) unawaited(_index(s));
    }
  }

  /// A box of that name is open already: as a lazy box (ours), or as a normal box when other
  /// code opened it first (then it is used as it is: all its records are in memory anyway).
  static BoxBase _alreadyOpen(String name) {
    try {
      return Hive.lazyBox(name);
    } catch (_) {
      return Hive.box(name);
    }
  }

  static _Store? _store(String mainBox) {
    final name = archiveBoxFor(mainBox);
    if (name == null) return null;
    final s = _stores[name];
    if (s != null && s.isOpen) return s;
    if (s != null) _stores.remove(name);
    return null;
  }

  static _Store? _storeOrOpen(String mainBox) {
    final s = _store(mainBox);
    if (s == null && archiveBoxFor(mainBox) != null) unawaited(ensureOpen());
    return s;
  }

  /// True when the archive of [mainBox] is open.
  static bool isReady(String mainBox) => _store(mainBox) != null;

  /// True when every archived record of [mainBox] has its index line.
  static bool isIndexed(String mainBox) => _store(mainBox)?.indexed ?? false;

  /// Completes when the archives are open and fully indexed. Fast after the first time; the
  /// first time on a PC with an archive from an older build it reads every archived record
  /// once (in small pieces).
  static Future<void> ensureIndexed() async {
    await ensureOpen();
    for (final s in _stores.values.toList()) {
      if (s.isOpen && !s.indexed) await _index(s);
    }
  }

  static Future<void> _index(_Store s) {
    final running = s.indexing;
    if (running != null) return running;
    final job = _buildIndex(s);
    s.indexing = job;
    job.whenComplete(() {
      if (identical(s.indexing, job)) s.indexing = null;
    });
    return job;
  }

  static Future<void> _buildIndex(_Store s) async {
    // (one block kept for the try)
    {
      try {
        final stale = [
          for (final k in s.idx.keys)
            if (!s.base.containsKey(k)) k,
        ];
        if (stale.isNotEmpty) await s.idx.deleteAll(stale);
        final missing = <dynamic>[];
        final vPrefix = '${ArchiveRow.version}${ArchiveRow.sep}';
        for (final k in s.base.keys) {
          final r = s.idx.get(k);
          if (r is! String || !r.startsWith(vPrefix)) missing.add(k);
        }
        for (var i = 0; i < missing.length; i += chunk) {
          if (!s.isOpen) return;
          final end = i + chunk > missing.length ? missing.length : i + chunk;
          final batch = <dynamic, dynamic>{};
          for (var j = i; j < end; j++) {
            final k = missing[j];
            if (!s.base.containsKey(k)) continue;
            batch[k] = rowFor(k, await s.read(k));
          }
          if (!s.isOpen) return;
          if (batch.isNotEmpty) await s.idx.putAll(batch);
          await Future<void>.delayed(const Duration(milliseconds: 2));
        }
        if (missing.isNotEmpty || stale.isNotEmpty) {
          debugPrint('[DispensaryArchive] ${s.name}: indexed ${missing.length}, dropped ${stale.length}');
        }
        s.changed(const []);
        s.indexed = true;
        revision.value++;
      } catch (e) {
        debugPrint('[DispensaryArchive] indexing ${s.name} failed (will retry): $e');
      }
    }
  }

  // ───────────────────────────── index lines ─────────────────────────────

  static const List<String> _dateFields = [
    'dateKey', 'date', 'createdAt', 'timestamp', 'time', 'visitDate', 'updatedAt',
    'dispensedAt', 'completedAt', 'lastUpdatedAt',
  ];
  static const List<String> _idFields = [
    'tokenSerial', 'tokenNumber', 'patientId', 'cnic', 'patientCnic', 'guardianCnic',
    'displayCnic', 'tokenCnic', 'patient_cnic', 'guardian_cnic', 'patient_id', 'phone',
    'patientPhone',
  ];
  static final RegExp _sixDigits = RegExp(r'(?<!\d)(\d{6})(?!\d)');
  static final RegExp _dmy = RegExp(r'^(\d{1,2})[-/.](\d{1,2})[-/.](\d{4})');

  static DateTime? _fromDdMMyy(String s) {
    final m = RegExp(r'^(\d{2})(\d{2})(\d{2})$').firstMatch(s);
    if (m == null) return null;
    final d = int.parse(m[1]!), mo = int.parse(m[2]!), y = 2000 + int.parse(m[3]!);
    if (mo < 1 || mo > 12 || d < 1 || d > 31) return null;
    return DateTime(y, mo, d);
  }

  static DateTime? _anyDate(dynamic v) {
    if (v == null) return null;
    if (v is DateTime) return v;
    if (v is int) return v > 100000000000 ? DateTime.fromMillisecondsSinceEpoch(v) : null;
    if (v is! String) {
      try {
        final d = (v as dynamic).toDate();
        if (d is DateTime) return d;
      } catch (e, st) { logQuiet(e, st, 'dispensary_archive#1'); }
    }
    var s = v.toString().trim();
    if (s.isEmpty) return null;
    if (s.contains('_')) s = s.split('_').first.trim();
    final dd = _fromDdMMyy(s);
    if (dd != null) return dd;
    final iso = DateTime.tryParse(s);
    if (iso != null) return iso;
    final m = _dmy.firstMatch(s);
    if (m != null) {
      final d = int.parse(m[1]!), mo = int.parse(m[2]!), y = int.parse(m[3]!);
      if (mo >= 1 && mo <= 12 && d >= 1 && d <= 31) return DateTime(y, mo, d);
    }
    return null;
  }

  static int _ymd(DateTime d) => d.year * 10000 + d.month * 100 + d.day;

  /// The index line for one archived record.
  @visibleForTesting
  static String rowFor(dynamic key, dynamic value) {
    const sep = ArchiveRow.sep;
    if (value is! Map) return [ArchiveRow.version, '', '', '', 'n'].join(sep);
    final rec = value;
    String clean(dynamic v) {
      if (v == null) return '';
      var s = v.toString().trim();
      if (s.contains(sep)) s = s.replaceAll(sep, ' ');
      return s.length > 160 ? s.substring(0, 160) : s;
    }

    // Day: the same rule the day lookup always used.
    final dk = (rec['dateKey'] ?? '').toString().trim();
    var dayKey = dk;
    if (!RegExp(r'^\d{6}$').hasMatch(dk)) {
      final d = visitDayOf(key, rec);
      dayKey = d == null ? '' : _ddMMyy(d);
    }

    // First / last day in any date field.
    int? lo, hi;
    var uncertain = false;
    void take(DateTime? d) {
      if (d == null || d.year < 2015 || d.year > 2100) return;
      final n = _ymd(d);
      if (lo == null || n < lo!) lo = n;
      if (hi == null || n > hi!) hi = n;
    }

    for (final f in _dateFields) {
      final v = rec[f];
      if (v == null) continue;
      final d = _anyDate(v);
      if (d != null) {
        take(d);
      } else if ((f == 'dateKey' || f == 'date') && v.toString().trim().isNotEmpty) {
        uncertain = true;
      }
    }
    for (final src in [rec['serial'], rec['tokenSerial'], rec['id'], rec['tokenNumber'], key]) {
      if (src == null) continue;
      for (final m in _sixDigits.allMatches(src.toString())) {
        take(_fromDdMMyy(m[1]!));
      }
    }

    final serial = clean(rec['serial']);
    final id = clean(rec['id']);
    final seen = <String>{serial, id, ''};
    final more = <String>[];
    void addIds(Map m, {bool top = false}) {
      for (final f in _idFields) {
        final s = clean(m[f]);
        if (seen.add(s)) more.add(s);
      }
      if (!top) {
        final s = clean(m['id']);
        if (seen.add(s)) more.add(s);
      }
    }

    addIds(rec, top: true);
    for (final nested in [rec['prescription'], rec['data']]) {
      if (nested is Map) addIds(nested);
    }

    return [
      ArchiveRow.version,
      dayKey,
      lo?.toString() ?? '',
      hi?.toString() ?? '',
      uncertain ? 'u' : '',
      clean(rec['branchId']),
      serial,
      id,
      clean(rec['patientName'] ?? rec['name']),
      ...more,
    ].join(sep);
  }

  // ───────────────────────────── reading ─────────────────────────────

  /// Keys of [mainBox], then the archived keys that are not in the main box. Keys only.
  static Iterable<dynamic> historyKeys(String mainBox) sync* {
    if (!Hive.isBoxOpen(mainBox)) return;
    final main = Hive.box(mainBox);
    yield* main.keys;
    final s = _storeOrOpen(mainBox);
    if (s == null) return;
    for (final k in s.base.keys) {
      if (!main.containsKey(k)) yield k;
    }
  }

  static int historyLength(String mainBox) => historyKeys(mainBox).length;

  /// Archived keys of [mainBox] that are not also in the main box. Keys only.
  static Iterable<dynamic> archivedKeys(String mainBox, {bool includeMainKeys = false}) sync* {
    final s = _storeOrOpen(mainBox);
    if (s == null) return;
    final main = !includeMainKeys && Hive.isBoxOpen(mainBox) ? Hive.box(mainBox) : null;
    for (final k in s.base.keys) {
      if (main == null || !main.containsKey(k)) yield k;
    }
  }

  /// Number of archived records of [mainBox] (including ones that are also in the main box).
  static int archivedCount(String mainBox) => _store(mainBox)?.base.length ?? 0;

  /// True when [key] is in the archive of [mainBox].
  static bool isArchivedKey(String mainBox, dynamic key) => _store(mainBox)?.base.containsKey(key) ?? false;

  /// Main copy first, then the archived one. Synchronous: an archived record that has not
  /// been read in this run yet comes back as null; it is then read in the background and
  /// [revision] is bumped (a screen listening to it finds the record on its next build).
  /// Code that can wait should call [historyGetAsync] or [readArchived] instead.
  static dynamic historyGet(String mainBox, dynamic key) {
    if (Hive.isBoxOpen(mainBox)) {
      final v = Hive.box(mainBox).get(key);
      if (v != null) return v;
    }
    return peekArchived(mainBox, key);
  }

  /// The archived record under [key], if it is in memory (see [historyGet]).
  static dynamic peekArchived(String mainBox, dynamic key) {
    final s = _storeOrOpen(mainBox);
    if (s == null || !s.base.containsKey(key)) return null;
    if (!s.lazy) return (s.base as Box).get(key);
    if (s.cache.containsKey(key)) {
      final v = s.cache.remove(key);
      s.cache[key] = v;
      return v;
    }
    s.wanted.add(key);
    if (!s.loading) {
      s.loading = true;
      unawaited(() async {
        try {
          while (s.wanted.isNotEmpty && s.isOpen) {
            final keys = s.wanted.take(chunk).toList();
            s.wanted.removeAll(keys);
            for (final k in keys) {
              if (!s.base.containsKey(k)) continue;
              s.remember(k, await s.read(k));
            }
          }
        } catch (e) {
          debugPrint('[DispensaryArchive] background read failed: $e');
          s.wanted.clear();
        } finally {
          s.loading = false;
        }
        revision.value++;
      }());
    }
    return null;
  }

  /// A read-only view of a box by NAME for synchronous lookups that work on either a main box
  /// or an archive box: a main box answers as usual; an archive box gives its keys and, for a
  /// record, what [peekArchived] gives. Null when the box is not open.
  static HistoryBoxReader? readerFor(String boxName) {
    for (final main in [LocalStorageService.entriesBox, LocalStorageService.prescriptionsBox]) {
      if (archiveBoxFor(main) == boxName) {
        final s = _storeOrOpen(main);
        return s == null ? null : HistoryBoxReader._(() => s.base.keys, (k) => peekArchived(main, k), () => s.base.length);
      }
    }
    if (!Hive.isBoxOpen(boxName)) return null;
    final box = Hive.box(boxName);
    return HistoryBoxReader._(() => box.keys, box.get, () => box.length);
  }

  /// Reads into memory every archived token / prescription whose key holds [serial] (with or
  /// without its session letter), so the synchronous lookups by serial find them.
  static Future<void> preloadForSerial(String serial) async {
    final s = serial.trim().toUpperCase();
    if (s.isEmpty) return;
    final core = RegExp(r'\d{6}[A-Z]?-.*$').firstMatch(s)?.group(0) ?? s;
    final wanted = <String>{
      s,
      core,
      core.replaceFirstMapped(RegExp(r'^(\d{6})[A-Z]-'), (m) => '${m[1]}-'),
    };
    await ensureOpen();
    for (final main in [LocalStorageService.entriesBox, LocalStorageService.prescriptionsBox]) {
      final st = _store(main);
      if (st == null || !st.lazy) continue;
      final keys = <dynamic>[];
      for (final k in st.base.keys) {
        final ku = k.toString().toUpperCase();
        if (wanted.any(ku.contains)) keys.add(k);
      }
      if (keys.isNotEmpty) await readArchived(main, keys, skipMainKeys: false);
    }
  }

  /// Main copy first, then the archived one (read from disk when needed).
  static Future<dynamic> historyGetAsync(String mainBox, dynamic key) async {
    if (Hive.isBoxOpen(mainBox)) {
      final v = Hive.box(mainBox).get(key);
      if (v != null) return v;
    }
    if (_store(mainBox) == null) await ensureOpen();
    final s = _store(mainBox);
    if (s == null || !s.base.containsKey(key)) return null;
    if (s.lazy && s.cache.containsKey(key)) return s.cache[key];
    final v = await s.read(key);
    s.remember(key, v);
    return v;
  }

  /// Reads the archived records under [keys] (in that order), a piece at a time. Keys that
  /// are also in the main box are skipped (the main copy wins and the caller reads it there),
  /// unless [skipMainKeys] is false. Records read are kept for [historyGet] / [peekArchived]
  /// when [remember] is true.
  static Future<Map<dynamic, dynamic>> readArchived(
    String mainBox,
    Iterable<dynamic> keys, {
    bool skipMainKeys = true,
    bool remember = true,
  }) async {
    final out = <dynamic, dynamic>{};
    if (_store(mainBox) == null) await ensureOpen();
    final s = _store(mainBox);
    if (s == null) return out;
    final main = skipMainKeys && Hive.isBoxOpen(mainBox) ? Hive.box(mainBox) : null;
    final slice = Stopwatch()..start();
    for (final k in keys) {
      if (!s.isOpen) break;
      if (main != null && main.containsKey(k)) continue;
      if (!s.base.containsKey(k)) continue;
      if (s.lazy && s.cache.containsKey(k)) {
        out[k] = s.cache[k];
      } else {
        final v = await s.read(k);
        if (remember) s.remember(k, v);
        out[k] = v;
      }
      if (slice.elapsedMilliseconds >= 6) {
        await Future<void>.delayed(Duration.zero);
        slice.reset();
      }
    }
    return out;
  }

  /// Archived keys of [mainBox] (not also in the main box) whose index line passes [test],
  /// in archive order. Reads no record. Waits for the index.
  static Future<List<dynamic>> archivedKeysWhere(
    String mainBox,
    bool Function(ArchiveRow row) test, {
    bool skipMainKeys = true,
  }) async {
    await ensureIndexed();
    final s = _store(mainBox);
    if (s == null) return const [];
    final main = skipMainKeys && Hive.isBoxOpen(mainBox) ? Hive.box(mainBox) : null;
    final out = <dynamic>[];
    final slice = Stopwatch()..start();
    var n = 0;
    for (final k in s.base.keys.toList(growable: false)) {
      if (main != null && main.containsKey(k)) continue;
      final row = s.row(k);
      // No index line (should not happen once indexed): read it rather than miss it.
      if (row == null || test(row)) out.add(k);
      if (++n % 256 == 0 && slice.elapsedMilliseconds >= 6) {
        await Future<void>.delayed(Duration.zero);
        if (!s.isOpen) break;
        slice.reset();
      }
    }
    return out;
  }

  /// The archived records (not also in the main box) whose index line passes [test]. Only
  /// those records are read from disk. The caller still checks each record itself.
  static Future<List<MapEntry<dynamic, dynamic>>> archivedEntriesWhere(
    String mainBox,
    bool Function(ArchiveRow row) test, {
    bool remember = true,
    bool skipMainKeys = true,
  }) async {
    final keys = await archivedKeysWhere(mainBox, test, skipMainKeys: skipMainKeys);
    if (keys.isEmpty) return const [];
    final got = await readArchived(mainBox, keys, remember: remember, skipMainKeys: skipMainKeys);
    return got.entries.toList(growable: false);
  }

  /// A text search reaches the archive only with at least this many letters / digits.
  static const int minSearchChars = 3;
  static final RegExp _letterOrDigit = RegExp(r'[\p{L}\p{N}]', unicode: true);

  /// True when [query] is long enough to also search older (archived) history: 3 or more
  /// letters / digits after trimming. A serial or a CNIC always is. Shorter queries would
  /// match (and read from disk) most of the archive.
  static bool searchReachesArchive(String query) =>
      _letterOrDigit.allMatches(query.trim()).length >= minSearchChars;

  /// The archived records of [mainBox] whose index line (key, serial, name, CNIC, patient id,
  /// phone) holds [query]; dashes and spaces are ignored for numbers, as the search screens do.
  /// Empty, without opening or reading the archive, when the query is too short
  /// ([searchReachesArchive]). The caller still applies its own match to each record.
  static Future<List<MapEntry<dynamic, dynamic>>> searchArchivedByText(String mainBox, String query) async {
    if (!searchReachesArchive(query)) return const [];
    final q = query.toLowerCase().trim();
    final qClean = q.replaceAll('-', '').replaceAll(' ', '');
    return archivedEntriesWhere(
      mainBox,
      (row) =>
          row.text.contains(q) ||
          (qClean.isNotEmpty && row.text.replaceAll('-', '').replaceAll(' ', '').contains(qClean)),
      remember: false,
    );
  }

  /// False when no archived record of [mainBox] can belong to a day on or after [from]:
  /// readers of today / this week / this month skip the archive at once. True when unsure.
  static bool mayHoldRange(String mainBox, DateTime from) {
    final s = _storeOrOpen(mainBox);
    if (archiveBoxFor(mainBox) == null) return false;
    if (s == null || !s.indexed) return true;
    if (s.base.isEmpty) return false;
    _dayIndexOf(s);
    if (s.anyUndated) return true;
    final max = s.maxDay;
    if (max == null) return true;
    return _ymd(from.subtract(const Duration(days: 1))) <= max;
  }

  /// The archived records (not also in the main box) that may belong to a day in
  /// [from]..[to] (a day of slack on both sides; the caller applies its own date rule).
  static Future<List<MapEntry<dynamic, dynamic>>> archivedEntriesInRange(
    String mainBox,
    DateTime from,
    DateTime to, {
    bool Function(ArchiveRow row)? where,
  }) async {
    if (archiveBoxFor(mainBox) == null) return const [];
    await ensureIndexed();
    if (!mayHoldRange(mainBox, from)) return const [];
    final lo = _ymd(from.subtract(const Duration(days: 1)));
    final hi = _ymd(to.add(const Duration(days: 1)));
    return archivedEntriesWhere(
      mainBox,
      (r) => r.mayBeInRange(lo, hi) && (where == null || where(r)),
      remember: false,
    );
  }

  /// Every (key, record) of the main box (in memory, as always), then the archived ones that
  /// may belong to a day in [from]..[to]. For readers that count / list a day or a date range
  /// and apply their own date rule to each record. Returns at once (main box only) when the
  /// archive cannot hold the range.
  static Future<List<MapEntry<dynamic, dynamic>>> historyEntriesInRange(
    String mainBox,
    DateTime from,
    DateTime to,
  ) async {
    final out = <MapEntry<dynamic, dynamic>>[];
    if (!Hive.isBoxOpen(mainBox)) return out;
    final main = Hive.box(mainBox);
    for (final k in main.keys.toList(growable: false)) {
      out.add(MapEntry(k, main.get(k)));
    }
    if (from.isAfter(to)) {
      final t = from;
      from = to;
      to = t;
    }
    // Nothing newer than the archive age is ever archived: skip without waiting for the index.
    final newest = DateTime.now().subtract(const Duration(days: archiveAfterDays - 14));
    if (from.isAfter(newest)) return out;
    out.addAll(await archivedEntriesInRange(mainBox, from, to));
    return out;
  }

  /// The records of [historyEntriesInRange].
  static Future<List<dynamic>> historyValuesInRange(String mainBox, DateTime from, DateTime to) async =>
      [for (final e in await historyEntriesInRange(mainBox, from, to)) e.value];

  /// Calls [visit] for every archived record of [mainBox] that is not also in the main box
  /// (optionally only those whose index line passes [where]). Reads from disk in pieces and
  /// keeps nothing in memory; [visit] returning false stops.
  static Future<void> forEachArchived(
    String mainBox,
    FutureOr<bool?> Function(dynamic key, dynamic value) visit, {
    bool Function(ArchiveRow row)? where,
  }) async {
    if (archiveBoxFor(mainBox) == null) return;
    final List<dynamic> keys;
    if (where != null) {
      keys = await archivedKeysWhere(mainBox, where);
    } else {
      if (_store(mainBox) == null) await ensureOpen();
      keys = archivedKeys(mainBox).toList(growable: false);
    }
    final s = _store(mainBox);
    if (s == null) return;
    final main = Hive.isBoxOpen(mainBox) ? Hive.box(mainBox) : null;
    final slice = Stopwatch()..start();
    for (final k in keys) {
      if (!s.isOpen) return;
      if (!s.base.containsKey(k)) continue;
      if (main != null && main.isOpen && main.containsKey(k)) continue;
      final v = (s.lazy && s.cache.containsKey(k)) ? s.cache[k] : await s.read(k);
      if (await visit(k, v) == false) return;
      if (slice.elapsedMilliseconds >= 6) {
        await Future<void>.delayed(Duration.zero);
        slice.reset();
      }
    }
  }

  /// Every (key, record) of [mainBox] plus the archived ones whose key is not in the main
  /// box. Reads the WHOLE archive from disk: only for exports, repairs and tests.
  static Future<List<MapEntry<dynamic, dynamic>>> historyEntriesAll(String mainBox) async {
    final out = <MapEntry<dynamic, dynamic>>[];
    if (!Hive.isBoxOpen(mainBox)) return out;
    final main = Hive.box(mainBox);
    for (final k in main.keys.toList(growable: false)) {
      out.add(MapEntry(k, main.get(k)));
    }
    await forEachArchived(mainBox, (k, v) {
      out.add(MapEntry(k, v));
      return true;
    });
    return out;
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

  static String _ddMMyy(DateTime d) =>
      '${d.day.toString().padLeft(2, '0')}${d.month.toString().padLeft(2, '0')}${(d.year % 100).toString().padLeft(2, '0')}';

  // Archived keys per day ("ddMMyy"), from the index lines (no record is read). Rebuilt when
  // the archive changes, which only happens during a move or a delete.
  static Map<String, List<dynamic>> _dayIndexOf(_Store s) {
    final cur = s.dayIndex;
    if (cur != null) return cur;
    final m = <String, List<dynamic>>{};
    int? max;
    var undated = false;
    for (final k in s.base.keys) {
      final row = s.row(k);
      if (row == null) {
        undated = true;
        continue;
      }
      if (row.notARecord) continue;
      (m[row.dayKey] ??= []).add(k);
      final hi = row.maxDay;
      if (hi == null || row.uncertainDay) {
        undated = true;
      } else if (max == null || hi > max) {
        max = hi;
      }
    }
    s.maxDay = max;
    s.anyUndated = undated;
    return s.dayIndex = m;
  }

  /// Keys of archived records of [mainBox] whose day is [dayKey] ("ddMMyy"), and that are not
  /// also in the main box (the main copy wins and is found by the caller's own index).
  /// Empty for a day newer than the archive age. Keys only: read the records with
  /// [readArchived]. While the archive is still opening / indexing it is empty, and
  /// [revision] is bumped when it is ready ([ensureIndexed] waits for that).
  static List<dynamic> archivedKeysForDay(String mainBox, String dayKey) {
    if (!mayBeArchived(dayKey)) return const [];
    final s = _storeOrOpen(mainBox);
    if (s == null) return const [];
    if (!s.indexed) {
      unawaited(_index(s));
      return const [];
    }
    final idx = _dayIndexOf(s);
    final main = Hive.isBoxOpen(mainBox) ? Hive.box(mainBox) : null;
    return [
      for (final k in idx[dayKey] ?? const [])
        if (main == null || !main.containsKey(k)) k,
    ];
  }

  /// A listenable that fires on main-box changes and on archive changes (open, indexed,
  /// move, delete, background read).
  static Listenable historyListenable(String mainBox) {
    final parts = <Listenable>[revision];
    if (Hive.isBoxOpen(mainBox)) parts.add(Hive.box(mainBox).listenable());
    return Listenable.merge(parts);
  }

  /// Removes [keys] from the archive of [mainBox] too (for real deletes, e.g. data cleanup),
  /// so a deleted visit does not come back from the archive.
  static Future<void> deleteFromArchive(String mainBox, Iterable<dynamic> keys) async {
    final s = _store(mainBox);
    if (s == null) return;
    final list = keys.toList();
    await s.base.deleteAll(list);
    await s.idx.deleteAll(list);
    s.changed(list);
    revision.value++;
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
    final main = await LocalStorageService.ensureBoxOpen(mainName);
    if (_store(mainName) == null) await ensureOpen();
    final s = _store(mainName);
    if (s == null) throw StateError('archive of $mainName is not open');
    final arch = s.base;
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
        // Index lines for the piece (a line missing after a crash is written on the next start).
        await s.idx.putAll({for (final e in batch.entries) e.key: rowFor(e.key, e.value)});
        s.changed(batch.keys);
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
      } catch (e, st) { logQuiet(e, st, 'dispensary_archive#2'); }
      LocalStorageService.invalidateLocalEntriesCache();
    }
    return moved;
  }
}
