// lib/services/stock/stock_shelf_count.dart
//
// Shelf count (stock audit plan parts 4 / 4b, user 2026-12-14: "in app where do we write
// today's physical? display yesterday and today's on the app and previous as well").
//
//   • Per pool, per day, per medicine (StockReader.groupKey = name + form + strength, batches
//     added together): what the SHELF held and what the APP showed at the moment it was typed.
//   • RECORD ONLY (decision D6): typing a shelf figure never changes the app figure. A gap stays
//     visible until someone explains it (Change stock › Shelf count is the approved way to fix).
//   • Stored on this PC in box `stock_shelf_counts_v1` (`<pool>|yyyy-MM-dd`), kept for good, and
//     sent to the cloud as ONE document per pool per day
//     (`branches/<b>/stock_shelf_counts/<collection>_<yyyyMMdd>`, lines merged one by one), so
//     HQ and other PCs see the same counts. Unsent days wait in `app_settings` →
//     `stock_shelf_counts_pending` and go with every stock upload pass.
//   • Earlier counts kept in the Excel stock tracker can be imported (`importTracker`).
//   • A line typed on this PC is never replaced by an older copy; an imported line never
//     replaces a typed one.

import 'dart:async';
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:excel/excel.dart' as xl;
import 'package:hive/hive.dart';
import 'package:intl/intl.dart';
import 'package:gmwf/utils/quiet_log.dart';

import '../cloud/cloud_db.dart';
import '../local_storage_service.dart';
import '../quota_service.dart';
import 'ledger_export.dart';
import 'stock_pool.dart';
import 'stock_reader.dart';

/// One medicine on one count day.
class ShelfCountLine {
  ShelfCountLine({
    required this.key,
    required this.name,
    this.form = '',
    this.dose = '',
    this.code = '',
    this.app,
    required this.shelf,
    this.note = '',
    required this.at,
    this.by = '',
    this.source = 'app',
  });

  /// StockReader.groupKey (or `code:TAB-070` for an imported code this PC does not stock).
  final String key;
  final String name;
  final String form;
  final String dose;

  /// Display barcode ("TAB-002").
  final String code;

  /// The app figure when the shelf figure was typed (null = not known).
  final double? app;
  final double shelf;
  final String note;
  final DateTime at;
  final String by;

  /// 'app' (typed in the app) or 'excel' (imported from the tracker).
  final String source;

  double? get gap => app == null ? null : shelf - app!;

  Map<String, dynamic> toMap() => {
        'key': key,
        'name': name,
        'form': form,
        'dose': dose,
        'code': code,
        if (app != null) 'app': app,
        'shelf': shelf,
        'note': note,
        'at': at.toIso8601String(),
        'by': by,
        'source': source,
      };

  static double? _n(Object? v) => v is num ? v.toDouble() : double.tryParse('${v ?? ''}');

  static ShelfCountLine? fromMap(Object? v) {
    if (v is! Map) return null;
    final shelf = _n(v['shelf']);
    final at = DateTime.tryParse('${v['at'] ?? ''}');
    final key = '${v['key'] ?? ''}';
    if (shelf == null || at == null || key.isEmpty) return null;
    return ShelfCountLine(
      key: key,
      name: '${v['name'] ?? ''}',
      form: '${v['form'] ?? ''}',
      dose: '${v['dose'] ?? ''}',
      code: '${v['code'] ?? ''}',
      app: _n(v['app']),
      shelf: shelf,
      note: '${v['note'] ?? ''}',
      at: at,
      by: '${v['by'] ?? ''}',
      source: '${v['source'] ?? 'app'}',
    );
  }

  /// Which of two copies of one line to keep: a typed line beats an imported one, then the
  /// newer one wins.
  static ShelfCountLine pick(ShelfCountLine a, ShelfCountLine b) {
    if (a.source != b.source) return a.source == 'app' ? a : b;
    return b.at.isAfter(a.at) ? b : a;
  }
}

/// A medicine the shelf count lists: what the app holds now.
class ShelfMedicine {
  ShelfMedicine({required this.key, required this.name, this.form = '', this.dose = '', this.code = ''});
  final String key;
  final String name;
  final String form;
  final String dose;
  final String code;
  double appNow = 0;
}

/// One row of the count screen / report.
class ShelfCountRow {
  ShelfCountRow({required this.med, this.today, this.previous = const []});
  final ShelfMedicine med;

  /// The line on the chosen day (null = not counted yet).
  final ShelfCountLine? today;

  /// Earlier counts, newest first: (date, line).
  final List<({String date, ShelfCountLine line})> previous;

  ({String date, ShelfCountLine line})? get last => previous.isEmpty ? null : previous.first;

  /// App figure on the chosen day: the figure typed with the count, else the app now.
  double get appToday => today?.app ?? med.appNow;

  /// How much the app went down / up since the last count (null = no earlier count).
  double? get appChange {
    final l = last;
    if (l == null || l.line.app == null) return null;
    return appToday - l.line.app!;
  }

  double? get shelfChange {
    final l = last;
    if (l == null || today == null) return null;
    return today!.shelf - l.line.shelf;
  }

  /// Shelf change − app change: below 0 = more went off the shelf than the app gave out.
  double? get extra {
    final a = appChange, s = shelfChange;
    if (a == null || s == null) return null;
    return s - a;
  }
}

class ImportTrackerResult {
  ImportTrackerResult({this.days = const [], this.lines = 0, this.skippedTyped = 0, this.unknownCodes = const []});
  final List<String> days;
  final int lines;
  final int skippedTyped;
  final List<String> unknownCodes;
}

class StockShelfCount {
  StockShelfCount._();

  static const String boxName = 'stock_shelf_counts_v1';
  static const String pendingKey = 'stock_shelf_counts_pending';

  static final _dayFmt = DateFormat('yyyy-MM-dd');
  static String dayOf(DateTime d) => _dayFmt.format(d);
  static String showDay(String day) {
    final d = DateTime.tryParse(day);
    return d == null ? day : DateFormat('dd-MM-yyyy').format(d);
  }

  static String _key(String pool, String day) => '${pool.toLowerCase()}|$day';

  static Future<Box> _box() async =>
      Hive.isBoxOpen(boxName) ? Hive.box(boxName) : await Hive.openBox(boxName);

  /// Changes on every save / import / download (screens listen to it).
  static final StreamController<void> _changes = StreamController<void>.broadcast();
  static Stream<void> get changes => _changes.stream;

  static String _who() {
    try {
      return LocalStorageService.getActiveUsername();
    } catch (_) {
      return '';
    }
  }

  // ── reading ─────────────────────────────────────────────────────────────

  /// Every line of [day] in [pools] (several pools: figures of one medicine added together).
  static Future<Map<String, ShelfCountLine>> linesOn(Set<String> pools, String day) async {
    final box = await _box();
    final out = <String, ShelfCountLine>{};
    for (final p in pools) {
      final v = box.get(_key(p, day));
      if (v is! Map || v['lines'] is! Map) continue;
      for (final raw in (v['lines'] as Map).values) {
        final l = ShelfCountLine.fromMap(raw);
        if (l == null) continue;
        final had = out[l.key];
        out[l.key] = had == null
            ? l
            : ShelfCountLine(
                key: l.key,
                name: l.name,
                form: l.form,
                dose: l.dose,
                code: l.code.isNotEmpty ? l.code : had.code,
                app: (had.app == null && l.app == null) ? null : (had.app ?? 0) + (l.app ?? 0),
                shelf: had.shelf + l.shelf,
                note: [had.note, l.note].where((s) => s.isNotEmpty).join(' · '),
                at: l.at.isAfter(had.at) ? l.at : had.at,
                by: had.by == l.by ? l.by : [had.by, l.by].where((s) => s.isNotEmpty).join(', '),
                source: had.source == 'app' || l.source == 'app' ? 'app' : 'excel',
              );
      }
    }
    return out;
  }

  /// Days with at least one count in [pools], newest first.
  static Future<List<String>> days(Set<String> pools) async {
    final box = await _box();
    final set = <String>{};
    final want = {for (final p in pools) p.toLowerCase()};
    for (final k in box.keys) {
      final s = k.toString();
      final i = s.lastIndexOf('|');
      if (i <= 0) continue;
      if (!want.contains(s.substring(0, i))) continue;
      final v = box.get(k);
      if (v is Map && v['lines'] is Map && (v['lines'] as Map).values.any((l) => ShelfCountLine.fromMap(l) != null)) {
        set.add(s.substring(i + 1));
      }
    }
    return set.toList()..sort((a, b) => b.compareTo(a));
  }

  /// The medicines of [pools] from the ledger's batches (deleted / merged ones left out), with
  /// the app figure now (every batch of the medicine added together, expired ones included:
  /// they are still on the shelf).
  static Map<String, ShelfMedicine> medicines(
    Set<String> pools,
    List<Map<String, dynamic>> batches, {
    String Function(Map<String, dynamic> batch)? codeOf,
  }) {
    final want = {for (final p in pools) p.toLowerCase()};
    final out = <String, ShelfMedicine>{};
    for (final b in batches) {
      if (b['deleted'] == true) continue;
      if ((b['mergedInto'] ?? '').toString().trim().isNotEmpty) continue;
      final pool = (b['pool'] ?? '').toString().toLowerCase();
      if (pool.isNotEmpty && !want.contains(pool)) continue;
      final name = (b['name'] ?? '').toString().trim();
      if (name.isEmpty) continue;
      final key = StockReader.groupKey(b);
      final m = out.putIfAbsent(
        key,
        () => ShelfMedicine(
          key: key,
          name: name,
          form: (b['type'] ?? b['dosageForm'] ?? '').toString().trim(),
          dose: (b['dose'] ?? b['strength'] ?? '').toString().trim(),
          code: (codeOf?.call(b) ?? '').trim(),
        ),
      );
      final q = b['quantityRaw'] ?? b['quantity'];
      m.appNow += q is num ? q.toDouble() : double.tryParse('${q ?? ''}') ?? 0;
    }
    return out;
  }

  /// Rows for [day]: every medicine the app holds plus every medicine counted that day or on
  /// one of the [keepPrevious] counts before it.
  static Future<List<ShelfCountRow>> rows({
    required Set<String> pools,
    required String day,
    required Map<String, ShelfMedicine> meds,
    int keepPrevious = 3,
  }) async {
    final allDays = await days(pools);
    final before = allDays.where((d) => d.compareTo(day) < 0).take(keepPrevious).toList();
    final today = await linesOn(pools, day);
    final prev = <String, Map<String, ShelfCountLine>>{
      for (final d in before) d: await linesOn(pools, d),
    };
    final all = Map<String, ShelfMedicine>.from(meds);
    void addFrom(ShelfCountLine l) {
      // An imported code-only line joins the medicine with that code.
      if (!all.containsKey(l.key)) {
        all[l.key] = ShelfMedicine(key: l.key, name: l.name, form: l.form, dose: l.dose, code: l.code);
      }
    }

    for (final l in today.values) {
      addFrom(l);
    }
    for (final m in prev.values) {
      for (final l in m.values) {
        addFrom(l);
      }
    }
    final out = <ShelfCountRow>[];
    for (final m in all.values) {
      out.add(ShelfCountRow(
        med: m,
        today: today[m.key],
        previous: [
          for (final d in before)
            if (prev[d]![m.key] case final l?) (date: d, line: l),
        ],
      ));
    }
    out.sort((a, b) {
      final c = _codeSort(a.med.code).compareTo(_codeSort(b.med.code));
      return c != 0 ? c : a.med.name.toLowerCase().compareTo(b.med.name.toLowerCase());
    });
    return out;
  }

  /// "TAB-002" → "002"; no code sorts last.
  static String _codeSort(String code) {
    final m = RegExp(r'(\d{3})').firstMatch(code);
    return m == null ? 'zzz' : m.group(1)!;
  }

  /// Joins the medicines found on this PC with the keys / codes used in stored lines, so a line
  /// imported by code ('code:TAB-070') sits on the medicine with that code when one exists.
  static String keyForCode(String code, Map<String, ShelfMedicine> meds) {
    final want = code.trim().toUpperCase();
    for (final m in meds.values) {
      if (m.code.trim().toUpperCase() == want) return m.key;
    }
    return 'code:$want';
  }

  // ── writing ─────────────────────────────────────────────────────────────

  /// Saves the shelf figure of one medicine for [day] in [pool]. [shelf] null = remove the line
  /// (a typing mistake). Record only: no stock figure changes.
  static Future<void> save({
    required StockPool pool,
    required String day,
    required ShelfMedicine med,
    required double? shelf,
    required double? app,
    String note = '',
    String? by,
    DateTime? at,
    String source = 'app',
  }) async {
    final box = await _box();
    final k = _key(pool.key, day);
    final cur = box.get(k);
    final rec = cur is Map ? Map<String, dynamic>.from(cur) : <String, dynamic>{'pool': pool.key, 'date': day};
    final lines = rec['lines'] is Map ? Map<String, dynamic>.from(rec['lines'] as Map) : <String, dynamic>{};
    final field = lineField(med.key);
    if (shelf == null) {
      // Kept as an empty mark so the removal reaches the cloud copy too.
      lines[field] = {'key': med.key, 'removed': true, 'at': (at ?? DateTime.now()).toIso8601String()};
    } else {
      lines[field] = ShelfCountLine(
        key: med.key,
        name: med.name,
        form: med.form,
        dose: med.dose,
        code: med.code,
        app: app,
        shelf: shelf,
        note: note,
        at: at ?? DateTime.now(),
        by: by ?? _who(),
        source: source,
      ).toMap();
    }
    rec['lines'] = lines;
    rec['updatedAt'] = DateTime.now().toIso8601String();
    await box.put(k, rec);
    await _markPending(k);
    _changes.add(null);
    unawaited(flush());
  }

  /// Cloud-safe field name for a medicine key.
  static String lineField(String key) => key.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '_');

  static Future<void> _markPending(String k) async {
    try {
      if (!Hive.isBoxOpen('app_settings')) return;
      final box = Hive.box('app_settings');
      final list = ((box.get(pendingKey) as List?) ?? const []).map((e) => '$e').toSet()..add(k);
      await box.put(pendingKey, list.toList());
    } catch (e, st) {
      logQuiet(e, st, 'stock_shelf_count#pending');
    }
  }

  static bool _flushing = false;

  /// Sends every unsent count day to the cloud (one merged write per day). Never throws.
  static Future<void> flush() async {
    if (_flushing) return;
    _flushing = true;
    try {
      if (!Hive.isBoxOpen('app_settings')) return;
      if (QuotaService.isPausedForDailyReset) return;
      final settings = Hive.box('app_settings');
      final pending = ((settings.get(pendingKey) as List?) ?? const []).map((e) => '$e').toList();
      if (pending.isEmpty) return;
      final box = await _box();
      for (final k in pending) {
        final v = box.get(k);
        final i = k.lastIndexOf('|');
        final pool = i > 0 ? StockPool.fromKey(k.substring(0, i)) : null;
        if (v is! Map || pool == null) {
          await _done(k);
          continue;
        }
        final day = k.substring(i + 1);
        try {
          await CloudDb.instance.doc(cloudPath(pool, day)).set({
            'pool': pool.key,
            'branch': pool.branch,
            'camp': pool.camp ?? '',
            'date': day,
            'lines': v['lines'] ?? const {},
            'updatedAt': v['updatedAt'] ?? DateTime.now().toIso8601String(),
          }, SetOptions(merge: true)).timeout(const Duration(seconds: 12));
          await _done(k);
        } catch (e, st) {
          logQuiet(e, st, 'stock_shelf_count#flush');
          return; // try again on the next pass
        }
      }
    } finally {
      _flushing = false;
    }
  }

  static Future<void> _done(String k) async {
    try {
      final box = Hive.box('app_settings');
      final list = ((box.get(pendingKey) as List?) ?? const []).map((e) => '$e').toList()..remove(k);
      await box.put(pendingKey, list);
    } catch (e, st) {
      logQuiet(e, st, 'stock_shelf_count#done');
    }
  }

  static int pendingCount() {
    try {
      if (!Hive.isBoxOpen('app_settings')) return 0;
      return ((Hive.box('app_settings').get(pendingKey) as List?) ?? const []).length;
    } catch (_) {
      return 0;
    }
  }

  static String cloudPath(StockPool pool, String day) =>
      'branches/${pool.cloudBranch}/stock_shelf_counts/${pool.collection}_${day.replaceAll('-', '')}';

  /// Reads the counts made on other PCs (from [fromDay]) into this PC. Lines typed here and
  /// newer than the cloud copy stay. Returns false when the cloud could not be read.
  static Future<bool> download(Set<String> pools, {required String fromDay}) async {
    final byBranch = <String, Set<String>>{};
    for (final p in pools) {
      final pool = StockPool.fromKey(p);
      if (pool == null) continue;
      byBranch.putIfAbsent(pool.cloudBranch, () => {}).add(pool.key);
    }
    var ok = true;
    var changed = false;
    final box = await _box();
    for (final e in byBranch.entries) {
      try {
        final snap = await CloudDb.instance
            .collection('branches/${e.key}/stock_shelf_counts')
            .sdkRef
            .where('date', isGreaterThanOrEqualTo: fromDay)
            .get()
            .timeout(const Duration(seconds: 8));
        for (final d in snap.docs) {
          final data = d.data();
          final pool = '${data['pool'] ?? ''}'.toLowerCase();
          final day = '${data['date'] ?? ''}';
          if (!e.value.contains(pool) || day.isEmpty || data['lines'] is! Map) continue;
          final k = _key(pool, day);
          final cur = box.get(k);
          final rec = cur is Map ? Map<String, dynamic>.from(cur) : <String, dynamic>{'pool': pool, 'date': day};
          final lines = rec['lines'] is Map ? Map<String, dynamic>.from(rec['lines'] as Map) : <String, dynamic>{};
          var touched = false;
          (data['lines'] as Map).forEach((field, raw) {
            if (raw is! Map) return;
            final mine = lines['$field'];
            final theirAt = DateTime.tryParse('${raw['at'] ?? ''}');
            if (theirAt == null) return;
            if (mine is Map) {
              final myAt = DateTime.tryParse('${mine['at'] ?? ''}');
              final mineTyped = '${mine['source'] ?? 'app'}' == 'app';
              final theirsTyped = '${raw['source'] ?? 'app'}' == 'app';
              if (mineTyped && !theirsTyped) return;
              if (myAt != null && !theirAt.isAfter(myAt) && mineTyped == theirsTyped) return;
            }
            lines['$field'] = Map<String, dynamic>.from(raw);
            touched = true;
          });
          if (touched) {
            rec['lines'] = lines;
            await box.put(k, rec);
            changed = true;
          }
        }
      } catch (err, st) {
        logQuiet(err, st, 'stock_shelf_count#download');
        ok = false;
      }
    }
    if (changed) _changes.add(null);
    return ok;
  }

  // ── Excel stock tracker import ─────────────────────────────────────────

  /// Reads the "Stock Tracker" workbook (DAY blocks: Virtual (App) | Physical | …, one row per
  /// medicine with its barcode in column C) and saves every day that has a Physical figure as a
  /// count in [pool]. Two rows of one code are added together. Lines typed in the app are kept.
  static Future<ImportTrackerResult> importTracker(
    Uint8List bytes, {
    required StockPool pool,
    required Map<String, ShelfMedicine> meds,
    String? by,
  }) async {
    final parsed = parseTracker(bytes);
    final existing = <String, Map<String, ShelfCountLine>>{};
    var lines = 0, skipped = 0;
    final unknown = <String>{};
    for (final day in parsed.keys) {
      existing[day] = await linesOn({pool.key}, day);
      for (final row in parsed[day]!.values) {
        final key = keyForCode(row.code, meds);
        if (key.startsWith('code:')) unknown.add(row.code);
        final had = existing[day]![key];
        if (had != null && had.source == 'app') {
          skipped++;
          continue;
        }
        final m = meds[key] ?? ShelfMedicine(key: key, name: row.name, code: row.code);
        await save(
          pool: pool,
          day: day,
          med: m,
          shelf: row.shelf,
          app: row.app,
          by: by ?? 'Imported from the stock tracker',
          at: DateTime.parse('${day}T12:00:00'),
          source: 'excel',
        );
        lines++;
      }
    }
    return ImportTrackerResult(
      days: parsed.keys.toList()..sort(),
      lines: lines,
      skippedTyped: skipped,
      unknownCodes: unknown.toList()..sort(),
    );
  }

  /// day → code → figures. Pure (no Hive), so it can be tested on its own.
  static Map<String, Map<String, ({String code, String name, double? app, double shelf})>> parseTracker(
      Uint8List bytes) {
    final book = xl.Excel.decodeBytes(bytes);
    final sheet = book.tables['Stock Tracker'] ?? (book.tables.isEmpty ? null : book.tables.values.first);
    final out = <String, Map<String, ({String code, String name, double? app, double shelf})>>{};
    if (sheet == null) return out;
    final rows = sheet.rows;

    // Header row = the row whose cells say "Virtual (App)"; the row above holds the dates.
    var headerRow = -1;
    for (var r = 0; r < rows.length && headerRow < 0; r++) {
      for (final c in rows[r]) {
        if (_text(c?.value).toLowerCase().startsWith('virtual')) {
          headerRow = r;
          break;
        }
      }
    }
    if (headerRow < 1) return out;
    final blocks = <({int app, int shelf, String day})>[];
    final header = rows[headerRow];
    for (var col = 0; col < header.length; col++) {
      if (!_text(header[col]?.value).toLowerCase().startsWith('virtual')) continue;
      if (col + 1 >= header.length || !_text(header[col + 1]?.value).toLowerCase().startsWith('physical')) continue;
      final day = _dayOfCell(col < rows[headerRow - 1].length ? rows[headerRow - 1][col]?.value : null);
      if (day == null) continue;
      blocks.add((app: col, shelf: col + 1, day: day));
    }
    for (var r = headerRow + 1; r < rows.length; r++) {
      final row = rows[r];
      if (row.length < 3) continue;
      final code = _text(row[2]?.value).trim().toUpperCase();
      if (!RegExp(r'^[A-Z]{3}-\d{3}$').hasMatch(code)) continue;
      final name = _text(row[1]?.value).trim();
      for (final b in blocks) {
        final shelf = b.shelf < row.length ? _num(row[b.shelf]?.value) : null;
        if (shelf == null) continue;
        final app = b.app < row.length ? _num(row[b.app]?.value) : null;
        final day = out.putIfAbsent(b.day, () => {});
        final had = day[code];
        day[code] = had == null
            ? (code: code, name: name, app: app, shelf: shelf)
            : (
                code: code,
                name: had.name.isNotEmpty ? had.name : name,
                app: (had.app == null && app == null) ? null : (had.app ?? 0) + (app ?? 0),
                shelf: had.shelf + shelf,
              );
      }
    }
    return out;
  }

  static String _text(xl.CellValue? v) => switch (v) {
        null => '',
        xl.TextCellValue() => v.value.toString(),
        _ => v.toString(),
      };

  static double? _num(xl.CellValue? v) => switch (v) {
        xl.IntCellValue(:final value) => value.toDouble(),
        xl.DoubleCellValue(:final value) => value,
        xl.TextCellValue() => double.tryParse(v.value.toString().trim()),
        _ => null,
      };

  static String? _dayOfCell(xl.CellValue? v) {
    DateTime? d;
    switch (v) {
      case xl.DateCellValue(:final year, :final month, :final day):
        d = DateTime(year, month, day);
      case xl.DateTimeCellValue(:final year, :final month, :final day):
        d = DateTime(year, month, day);
      case xl.IntCellValue(:final value):
        d = DateTime(1899, 12, 30).add(Duration(days: value));
      case xl.DoubleCellValue(:final value):
        d = DateTime(1899, 12, 30).add(Duration(days: value.floor()));
      default:
        final t = _text(v);
        d = DateTime.tryParse(t);
        if (d == null) {
          try {
            d = DateFormat('dd-MM-yyyy').parseStrict(t);
          } catch (_) {}
        }
    }
    return d == null ? null : dayOf(d);
  }

  // ── report ───────────────────────────────────────────────────────────────

  static String _n(double? v) => v == null ? '' : LedgerExport.numText(v);

  /// Excel / PDF of one count day, in plain words.
  static LedgerReport report({
    required String place,
    required String day,
    required List<ShelfCountRow> rows,
    String fileTag = '',
  }) {
    // User, 2026-12-14: "way too complicated, make it easy and only show which has differences".
    final counted = rows.where((r) => r.today != null).toList();
    final gaps = counted.where((r) => (r.today!.gap ?? 0) != 0).toList()
      ..sort((a, b) => (b.today!.gap ?? 0).abs().compareTo((a.today!.gap ?? 0).abs()));
    final net = gaps.fold<double>(0, (s, r) => s + (r.today!.gap ?? 0));

    String since(ShelfCountRow r) {
      final x = r.extra;
      if (x == null || r.last == null) return '';
      final d = showDay(r.last!.date).substring(0, 5);
      if (x == 0) return 'Same as $d';
      return x < 0 ? '${_n(-x)} more gone since $d' : '${_n(x)} more on shelf since $d';
    }

    return LedgerReport(
      title: 'Stock differences: app vs shelf',
      place: place,
      period: showDay(day),
      fileBase: 'GMWF_Stock_differences_${fileTag.isEmpty ? place : fileTag}_${day.replaceAll('-', '')}',
      notes: [
        'Only medicines where the shelf count is different from the app. '
            'Difference = shelf minus app (minus = less on the shelf).',
        '${counted.length} medicines counted: ${counted.length - gaps.length} match (not listed), ${gaps.length} differ.',
      ],
      tables: [
        LedgerTable(
          title: '',
          headers: const ['Code', 'Medicine', 'App', 'Shelf', 'Difference', 'Since last count'],
          widths: const [1.1, 4, 1, 1, 1.2, 3],
          rows: [
            for (final r in gaps) [r.med.code, r.med.name, r.today!.app, r.today!.shelf, r.today!.gap, since(r)],
          ],
          totals: ['Total', '${gaps.length} medicines', '', '', net, ''],
        ),
      ],
    );
  }

}
