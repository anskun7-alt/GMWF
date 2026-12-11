// lib/services/stock/stock_month_book.dart
//
// Month-wise stock book: per pool, per month, per batch — how much was added, dispensed,
// corrected. It is the durable history behind Report › Medicine ledger (month-wise view).
//
//   • Filled from stock movements as they are applied (StockLedger._apply). A movement is
//     applied at most once per PC, so a figure is never counted twice. The movement list
//     itself is pruned after 21 days; this book is kept.
//   • Packaging (envelopes, empty bottles) that was needed but not in stock is noted per
//     month as "short", so it can be counted later.
//   • One-time backfill from the movements still on this PC (`stock_month_book_backfill_v1`).
//   • Per PC: a PC that never received a movement (installed later, away for weeks) does not
//     have it here. The LAN server PC has the fullest book.

import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';

import '../local_storage_service.dart';
import 'stock_ledger.dart';
import 'stock_movement.dart';

/// One medicine (all its batches) in one month.
class StockMonthRow {
  final String name;
  double added = 0;
  double dispensed = 0;

  /// Net of corrections and counts (can be negative).
  double adjusted = 0;
  double returned = 0;

  /// Damaged / expired / lost units taken off (positive), stock audit plan part 10.
  double removed = 0;

  /// Packaging needed but not in stock.
  double short = 0;

  /// Stock moved between two batches of this medicine by "Merge batches" (out of one, into
  /// the other). Not added, not dispensed and not a correction: for the medicine as a whole
  /// it is always 0; for one batch it is what came in (+) or went out (−).
  double merged = 0;

  StockMonthRow(this.name);

  double get net => added + returned + adjusted + merged - dispensed - removed;
}

class StockMonthBook {
  StockMonthBook._();

  static const String boxName = 'stock_month_book_v1';
  static const String _backfillFlag = 'stock_month_book_backfill_v1';

  static String monthKey(DateTime at) {
    final l = at.toLocal();
    return '${l.year.toString().padLeft(4, '0')}-${l.month.toString().padLeft(2, '0')}';
  }

  static Future<Box> _open() async =>
      Hive.isBoxOpen(boxName) ? Hive.box(boxName) : await Hive.openBox(boxName);

  static double _num(dynamic v) => v is num ? v.toDouble() : double.tryParse(v?.toString() ?? '') ?? 0.0;

  /// Adds newly applied movements to the book. Never throws.
  static Future<void> onApplied(List<StockMovement> moves, {bool backfill = false}) async {
    if (moves.isEmpty) return;
    try {
      final box = await _open();
      final changed = <String, Map<String, dynamic>>{};
      // A movement older than the kept list may be a replay of one already counted and since
      // pruned (its quantity is inside the base). Leave it out rather than count it twice.
      final oldest = DateTime.now().subtract(StockLedger.keepMoves);
      for (final m in moves) {
        if (!backfill && m.at.isBefore(oldest)) continue;
        final month = m.month.isNotEmpty ? m.month : monthKey(m.at);
        final key = '${m.pool}|$month|${m.medicineId}';
        final raw = changed[key] ?? box.get(key);
        final rec = raw is Map
            ? Map<String, dynamic>.from(raw)
            : <String, dynamic>{'pool': m.pool, 'month': month, 'medicineId': m.medicineId};
        if (m.name.trim().isNotEmpty) rec['name'] = m.name;
        switch (m.kind) {
          case StockMoveKind.restock:
            rec['added'] = _num(rec['added']) + m.delta;
          case StockMoveKind.dispense:
            rec['dispensed'] = _num(rec['dispensed']) - m.delta;
          case StockMoveKind.returned:
            rec['returned'] = _num(rec['returned']) + m.delta;
          case StockMoveKind.adjust:
          case StockMoveKind.count:
            // A merge of two batches is booked on its own line ("merged"), so it never
            // shows as stock added, dispensed or corrected.
            if (isMergeMove(m)) {
              rec['merged'] = _num(rec['merged']) + m.delta;
            } else if (m.delta < 0 && (m.ref.startsWith('removed|') || m.ref.trim().toLowerCase().startsWith('expired:'))) {
              // Damaged / expired / lost (stock audit plan part 10): its own line, never a correction.
              rec['removed'] = _num(rec['removed']) - m.delta;
            } else {
              rec['adjusted'] = _num(rec['adjusted']) + m.delta;
            }
        }
        rec['lastAt'] = m.at.toIso8601String();
        changed[key] = rec;
      }
      await box.putAll(changed);
    } catch (e) {
      debugPrint('[StockMonthBook] onApplied failed: $e');
    }
  }

  /// Reference prefix of the two movements of a batch merge (StockActions.mergeBatches).
  static const String mergeRefPrefix = 'merge|';

  static bool isMergeMove(StockMovement m) => m.ref.startsWith(mergeRefPrefix);

  /// Notes packaging (envelope / empty bottle) that a dispense needed but the shelf did not have.
  static Future<void> noteShort(String pool, String name, double units, {DateTime? at}) async {
    if (units <= 0) return;
    try {
      final box = await _open();
      final month = monthKey(at ?? DateTime.now());
      final key = '${pool.toLowerCase()}|$month|short:${name.toLowerCase()}';
      final raw = box.get(key);
      final rec = raw is Map
          ? Map<String, dynamic>.from(raw)
          : <String, dynamic>{'pool': pool.toLowerCase(), 'month': month, 'medicineId': 'short:$name', 'name': name};
      rec['short'] = _num(rec['short']) + units;
      await box.put(key, rec);
    } catch (e) {
      debugPrint('[StockMonthBook] noteShort failed: $e');
    }
  }

  /// Once per PC: fills the book from the movements this PC still has.
  static bool _backfillChecked = false;

  static Future<void> backfillOnce() async {
    if (_backfillChecked) return;
    _backfillChecked = true;
    try {
      final flags = await LocalStorageService.ensureBoxOpen('app_flags');
      if (flags.containsKey(_backfillFlag)) return;
      await StockLedger.ensureOpen();
      final box = await _open();
      if (box.isEmpty) {
        final moves = <StockMovement>[];
        final movesBox = Hive.box(StockLedger.movesBoxName);
        for (final v in movesBox.values) {
          final m = StockMovement.fromMap(v);
          if (m != null) moves.add(m);
        }
        await onApplied(moves, backfill: true);
      }
      await flags.put(_backfillFlag, DateTime.now().toIso8601String());
    } catch (e) {
      debugPrint('[StockMonthBook] backfill failed: $e');
    }
  }

  /// Month ("yyyy-MM", newest first) → medicines of that month, for the given pools.
  /// [nameOf] gives the display name of a batch (so batches of one medicine are added
  /// together); [onlyMedicineIds] limits the result to one medicine's batches.
  static Map<String, List<StockMonthRow>> months({
    required Set<String> pools,
    String Function(String pool, String medicineId, String storedName)? nameOf,
    Set<String>? onlyMedicineIds,
  }) {
    final out = <String, Map<String, StockMonthRow>>{};
    if (!Hive.isBoxOpen(boxName)) return {};
    final box = Hive.box(boxName);
    final wanted = pools.map((p) => p.toLowerCase()).toSet();
    for (final v in box.values) {
      if (v is! Map) continue;
      final pool = (v['pool'] ?? '').toString();
      if (!wanted.contains(pool)) continue;
      final id = (v['medicineId'] ?? '').toString();
      final isShort = id.startsWith('short:');
      if (onlyMedicineIds != null && (isShort || !onlyMedicineIds.contains(id))) continue;
      final stored = (v['name'] ?? '').toString();
      var name = isShort ? stored : (nameOf?.call(pool, id, stored) ?? stored);
      if (name.trim().isEmpty) name = 'Unknown medicine';
      final month = (v['month'] ?? '').toString();
      final row = out.putIfAbsent(month, () => {}).putIfAbsent(name.toLowerCase(), () => StockMonthRow(name));
      row.added += _num(v['added']);
      row.dispensed += _num(v['dispensed']);
      row.adjusted += _num(v['adjusted']);
      row.returned += _num(v['returned']);
      row.removed += _num(v['removed']);
      row.merged += _num(v['merged']);
      row.short += _num(v['short']);
    }
    final keys = out.keys.toList()..sort((a, b) => b.compareTo(a));
    return {
      for (final k in keys)
        k: (out[k]!.values.toList()..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()))),
    };
  }
}
