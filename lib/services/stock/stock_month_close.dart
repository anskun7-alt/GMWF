// lib/services/stock/stock_month_close.dart
//
// Month close (stock audit plan part 13, user 2026-12-11: "in the next month those that
// survived in previous … we need complete audit so nothing goes like we do not know what
// happened").
//
//   • After a month ends, each pool's month is CLOSED once on this PC: per medicine Opening,
//     Came, Dispensed, Damaged / expired / lost, Corrected, Closing (the stock sheet rule,
//     StockSheet.build), saved in box `stock_month_close_v1` under `<pool>|yyyy-MM` and never
//     rewritten.
//   • Carry-forward: a month's Opening must equal the closed month before's Closing. Any
//     difference is listed (`carryGaps`), never absorbed.
//   • Changed after close: the month is worked out again from today's records; a medicine
//     whose Closing is now different (a late dispense from an offline desk, a figure change)
//     is listed with both figures (`changedAfterClose`). The stored close stays as it was.
//   • Only months this PC holds every stock change for are closed (from
//     StockDayBook.firstFullDay; a month starting before it is skipped and says so).
// Per PC, like the other stock books (the LAN server PC holds the fullest record). Nothing
// on the LAN or the cloud.

import 'dart:io' show Platform;

import 'package:hive/hive.dart';
import 'package:gmwf/utils/quiet_log.dart';

import '../local_storage_service.dart';
import 'stock_day_book.dart';
import 'stock_ledger.dart';
import 'stock_movement.dart';
import 'stock_pool.dart';
import 'stock_reader.dart';
import 'stock_sheet.dart';

class StockCloseRow {
  StockCloseRow({
    required this.key,
    required this.name,
    this.form = '',
    this.dose = '',
    this.code = '',
    this.opening = 0,
    this.came = 0,
    this.dispensed = 0,
    this.removed = 0,
    this.corrected = 0,
    this.closing = 0,
  });

  final String key;
  final String name;
  final String form;
  final String dose;
  final String code;
  double opening;
  double came;
  double dispensed;
  double removed;
  double corrected;
  double closing;

  Map<String, dynamic> toMap() => {
        'key': key,
        'name': name,
        'form': form,
        'dose': dose,
        'code': code,
        'opening': opening,
        'came': came,
        'dispensed': dispensed,
        'removed': removed,
        'corrected': corrected,
        'closing': closing,
      };

  static double _n(Object? v) => v is num ? v.toDouble() : double.tryParse('${v ?? ''}') ?? 0;

  static StockCloseRow fromMap(Map m) => StockCloseRow(
        key: '${m['key'] ?? ''}',
        name: '${m['name'] ?? ''}',
        form: '${m['form'] ?? ''}',
        dose: '${m['dose'] ?? ''}',
        code: '${m['code'] ?? ''}',
        opening: _n(m['opening']),
        came: _n(m['came']),
        dispensed: _n(m['dispensed']),
        removed: _n(m['removed']),
        corrected: _n(m['corrected']),
        closing: _n(m['closing']),
      );

  static StockCloseRow fromSheet(StockSheetRow r) => StockCloseRow(
        key: r.key,
        name: r.name,
        form: r.form,
        dose: r.dose,
        code: r.code,
        opening: r.opening,
        came: r.added,
        dispensed: r.given,
        removed: r.removed,
        corrected: r.corrected + r.merged,
        closing: r.closing,
      );
}

class StockMonthCloseRecord {
  StockMonthCloseRecord({
    required this.pool,
    required this.month,
    required this.closedAt,
    this.closedOnPc = '',
    this.closedBy = '',
    required this.rows,
  });

  final String pool;

  /// yyyy-MM.
  final String month;
  final DateTime closedAt;
  final String closedOnPc;
  final String closedBy;
  final List<StockCloseRow> rows;

  double sum(double Function(StockCloseRow r) f) => rows.fold(0.0, (s, r) => s + f(r));

  Map<String, dynamic> toMap() => {
        'pool': pool,
        'month': month,
        'closedAt': closedAt.toIso8601String(),
        'closedOnPc': closedOnPc,
        'closedBy': closedBy,
        'rows': [for (final r in rows) r.toMap()],
      };

  static StockMonthCloseRecord? fromMap(Object? v) {
    if (v is! Map) return null;
    final at = DateTime.tryParse('${v['closedAt'] ?? ''}');
    if (at == null) return null;
    return StockMonthCloseRecord(
      pool: '${v['pool'] ?? ''}',
      month: '${v['month'] ?? ''}',
      closedAt: at,
      closedOnPc: '${v['closedOnPc'] ?? ''}',
      closedBy: '${v['closedBy'] ?? ''}',
      rows: [
        for (final r in (v['rows'] as List? ?? const []))
          if (r is Map) StockCloseRow.fromMap(r),
      ],
    );
  }
}

/// Opening of a month that does not match the month before's Closing.
class StockCarryGap {
  StockCarryGap(this.row, this.previousClosing);
  final StockCloseRow row;
  final double previousClosing;
  double get difference => row.opening - previousClosing;
}

/// A medicine whose Closing, worked out again today, differs from the stored close.
class StockLateChange {
  StockLateChange({required this.key, required this.name, required this.stored, required this.now});
  final String key;
  final String name;
  final double stored;
  final double now;
  double get difference => now - stored;
}

class StockMonthClose {
  StockMonthClose._();

  static const String boxName = 'stock_month_close_v1';

  /// Tests: an in-memory store instead of Hive.
  static Map<String, Map<String, dynamic>>? memory;

  static String monthKey(DateTime d) => '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}';

  static DateTime monthStart(String key) {
    final p = key.split('-');
    return DateTime(int.tryParse(p.first) ?? 2000, p.length > 1 ? int.tryParse(p[1]) ?? 1 : 1);
  }

  static String previousMonth(String key) {
    final s = monthStart(key);
    return monthKey(DateTime(s.year, s.month - 1));
  }

  static String _key(String pool, String month) => '${pool.toLowerCase()}|$month';

  static Future<Box> _open() async => Hive.isBoxOpen(boxName) ? Hive.box(boxName) : Hive.openBox(boxName);

  static Future<StockMonthCloseRecord?> get(String pool, String month) async {
    try {
      final mem = memory;
      if (mem != null) return StockMonthCloseRecord.fromMap(mem[_key(pool, month)]);
      return StockMonthCloseRecord.fromMap((await _open()).get(_key(pool, month)));
    } catch (e, st) {
      logQuiet(e, st, 'stock_month_close#get');
      return null;
    }
  }

  /// Closed months of [pool], newest first.
  static Future<List<String>> closedMonths(String pool) async {
    final prefix = '${pool.toLowerCase()}|';
    Iterable<dynamic> keys;
    try {
      keys = memory?.keys ?? (await _open()).keys;
    } catch (e, st) {
      logQuiet(e, st, 'stock_month_close#keys');
      return const [];
    }
    return [
      for (final k in keys)
        if (k.toString().startsWith(prefix)) k.toString().substring(prefix.length),
    ]..sort((a, b) => b.compareTo(a));
  }

  static Future<void> _put(StockMonthCloseRecord r) async {
    final mem = memory;
    if (mem != null) {
      mem[_key(r.pool, r.month)] = r.toMap();
      return;
    }
    final box = await _open();
    await box.put(_key(r.pool, r.month), r.toMap());
    await box.flush();
  }

  /// Works out [month] of one pool from today's records (StockSheet rule). Pure.
  static List<StockCloseRow> compute({
    required String month,
    required List<Map<String, dynamic>> batches,
    required Iterable<StockMovement> moves,
    required DateTime fullFrom,
    String Function(Map<String, dynamic> batch)? nameOf,
    String Function(Map<String, dynamic> batch)? codeOf,
  }) {
    final s = monthStart(month);
    final sheet = StockSheet.build(
      from: s,
      to: DateTime(s.year, s.month + 1, 0),
      batches: batches,
      moves: moves,
      fullFrom: fullFrom,
      nameOf: nameOf,
      codeOf: codeOf,
    );
    return [for (final r in sheet.rows) StockCloseRow.fromSheet(r)];
  }

  /// The months that can be closed: from the first month this PC holds every change of
  /// (that month only when the full record starts on its 1st) up to last month.
  static List<String> closableMonths({required DateTime fullFrom, DateTime? now}) {
    final today = now ?? DateTime.now();
    var m = fullFrom.day == 1 ? DateTime(fullFrom.year, fullFrom.month) : DateTime(fullFrom.year, fullFrom.month + 1);
    final lastClosable = DateTime(today.year, today.month - 1);
    final out = <String>[];
    while (!m.isAfter(lastClosable)) {
      out.add(monthKey(m));
      m = DateTime(m.year, m.month + 1);
    }
    return out;
  }

  /// Closes every closable month of [pool] that is not closed yet. Returns the months closed
  /// now. Never throws. [batches] / [moves] / [fullFrom] / [now] are for tests.
  static Future<List<String>> closeDue(
    StockPool pool, {
    List<Map<String, dynamic>>? batches,
    List<StockMovement>? moves,
    DateTime? fullFrom,
    DateTime? now,
    String Function(Map<String, dynamic> batch)? nameOf,
    String Function(Map<String, dynamic> batch)? codeOf,
  }) async {
    final done = <String>[];
    try {
      final from = fullFrom ?? StockDayBook.firstFullDay(now: now);
      final wanted = closableMonths(fullFrom: from, now: now);
      if (wanted.isEmpty) return done;
      final already = (await closedMonths(pool.key)).toSet();
      final todo = wanted.where((m) => !already.contains(m)).toList();
      if (todo.isEmpty) return done;
      if (batches == null) await StockLedger.ensureOpen();
      final b = batches ?? StockReader.batches(pool, includeDeleted: true);
      final mv = moves ?? await StockDayBook.loadSince(monthStart(todo.first), {pool.key}, now: now);
      for (final month in todo) {
        final rows = compute(month: month, batches: b, moves: mv, fullFrom: from, nameOf: nameOf, codeOf: codeOf);
        await _put(StockMonthCloseRecord(
          pool: pool.key,
          month: month,
          closedAt: now ?? DateTime.now(),
          closedOnPc: _pcName(),
          closedBy: _user(),
          rows: rows,
        ));
        done.add(month);
      }
    } catch (e, st) {
      logQuiet(e, st, 'stock_month_close#closeDue');
    }
    return done;
  }

  /// Closes due months for every pool of [branchId] (from the stock book start-up).
  static Future<void> closeDueForBranch(String branchId) async {
    for (final p in StockPool.allFor(branchId)) {
      await closeDue(p);
    }
  }

  /// Medicines whose Opening in [month] differs from their Closing in the closed month before.
  /// Empty when the month before is not closed (nothing to compare) — see [previousClosed].
  static List<StockCarryGap> carryGaps(StockMonthCloseRecord month, StockMonthCloseRecord? previous) {
    if (previous == null) return const [];
    final prevByKey = {for (final r in previous.rows) r.key: r.closing};
    final out = <StockCarryGap>[];
    for (final r in month.rows) {
      final prev = prevByKey[r.key] ?? 0;
      if ((r.opening - prev).abs() > 0.0001) out.add(StockCarryGap(r, prev));
    }
    // A medicine closed last month with stock that is missing this month entirely.
    final here = {for (final r in month.rows) r.key};
    for (final r in previous.rows) {
      if (!here.contains(r.key) && r.closing.abs() > 0.0001) {
        out.add(StockCarryGap(
            StockCloseRow(key: r.key, name: r.name, form: r.form, dose: r.dose, code: r.code), r.closing));
      }
    }
    return out;
  }

  /// Medicines of a stored close whose Closing is different when worked out again from
  /// [rowsNow] (compute() today).
  static List<StockLateChange> changedAfterClose(StockMonthCloseRecord stored, List<StockCloseRow> rowsNow) {
    final nowByKey = {for (final r in rowsNow) r.key: r};
    final out = <StockLateChange>[];
    for (final r in stored.rows) {
      final n = nowByKey[r.key]?.closing ?? 0;
      if ((n - r.closing).abs() > 0.0001) {
        out.add(StockLateChange(key: r.key, name: r.name, stored: r.closing, now: n));
      }
    }
    final storedKeys = {for (final r in stored.rows) r.key};
    for (final r in rowsNow) {
      if (!storedKeys.contains(r.key) && r.closing.abs() > 0.0001) {
        out.add(StockLateChange(key: r.key, name: r.name, stored: 0, now: r.closing));
      }
    }
    return out;
  }

  static String _pcName() {
    try {
      return Platform.localHostname;
    } catch (_) {
      return '';
    }
  }

  static String _user() {
    try {
      return LocalStorageService.getActiveUsername();
    } catch (_) {
      return '';
    }
  }
}

/// Several pools of one month (a branch with camps, "All camps") read as one close.
extension StockMonthCloseJoin on StockMonthClose {
  static StockMonthCloseRecord? join(List<StockMonthCloseRecord> parts) {
    if (parts.isEmpty) return null;
    if (parts.length == 1) return parts.first;
    final rows = <String, StockCloseRow>{};
    for (final p in parts) {
      for (final r in p.rows) {
        final t = rows.putIfAbsent(
            r.key, () => StockCloseRow(key: r.key, name: r.name, form: r.form, dose: r.dose, code: r.code));
        t.opening += r.opening;
        t.came += r.came;
        t.dispensed += r.dispensed;
        t.removed += r.removed;
        t.corrected += r.corrected;
        t.closing += r.closing;
      }
    }
    final first = parts.reduce((a, b) => a.closedAt.isBefore(b.closedAt) ? a : b);
    return StockMonthCloseRecord(
      pool: parts.map((p) => p.pool).join(', '),
      month: first.month,
      closedAt: first.closedAt,
      closedOnPc: first.closedOnPc,
      closedBy: first.closedBy,
      rows: rows.values.toList()..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase())),
    );
  }

  /// Every pool of [pools] closed for [month] (pools not closed that month are left out).
  static Future<StockMonthCloseRecord?> load(Set<String> pools, String month) async {
    final parts = <StockMonthCloseRecord>[];
    for (final p in pools) {
      final r = await StockMonthClose.get(p, month);
      if (r != null) parts.add(r);
    }
    return join(parts);
  }

  /// Months closed for any of [pools], newest first.
  static Future<List<String>> months(Set<String> pools) async {
    final all = <String>{};
    for (final p in pools) {
      all.addAll(await StockMonthClose.closedMonths(p));
    }
    return all.toList()..sort((a, b) => b.compareTo(a));
  }
}
