// lib/services/stock/stock_medicine_history.dart
//
// Medicine history (Report › Medicine ledger › Medicine history, user 2026-12-11: "per
// medicine when how much was added and when dispensed on which date and when again added or
// dispensed and so on"). For ONE medicine (its batches added together, like the inventory and
// the stock sheet) and a period: every day with a change, and inside it every change in time
// order, each with the balance right after it.
//
// The balance is found like the stock sheet (StockSheet): the figure on this PC now, minus
// every change made after a moment. So the last balance of a day is the next day's opening,
// and the closing of the period equals the stock sheet's closing for the same days.
// Stock moved between two batches of this medicine (merge) changes nothing and is left out.
// Only changes kept on this PC count (StockDayBook.firstFullDay; before that only dispensing).

import 'stock_day_book.dart';
import 'stock_month_book.dart';
import 'stock_move_class.dart';
import 'stock_movement.dart';
import 'stock_removal.dart';
import 'stock_reader.dart';

class StockHistoryEntry {
  final DateTime at;
  final String pool;
  final StockMoveKind kind;
  final double delta;
  final String by;
  final String ref;

  /// Units of this medicine right after this change.
  final double balanceAfter;

  const StockHistoryEntry({
    required this.at,
    this.pool = '',
    required this.kind,
    required this.delta,
    required this.by,
    required this.ref,
    required this.balanceAfter,
  });

  String get label => switch (kind) {
    StockMoveKind.restock => 'Added',
    StockMoveKind.returned => 'Returned',
    StockMoveKind.count => ref.trim().toLowerCase().startsWith('expired:') ? 'Expired' : 'Counted',
    StockMoveKind.adjust => ref.startsWith(StockRemoval.refPrefix)
        ? StockRemovalReason.label(ref.substring(StockRemoval.refPrefix.length).split('|').first)
        : 'Corrected',
    StockMoveKind.dispense => 'Given',
  };

  /// The token serial of a dispense ("101226-GUJ-012"), else ''.
  String get tokenSerial {
    if (kind != StockMoveKind.dispense) return '';
    return StockDayBook.parseRef(ref)?.serial ?? '';
  }
}

class StockHistoryDay {
  final DateTime day;
  final double opening;
  double added = 0;
  double given = 0;
  double corrected = 0;

  /// Damaged / expired / lost units taken off (positive).
  double removed = 0;
  final List<StockHistoryEntry> entries = [];

  StockHistoryDay(this.day, this.opening);

  double get closing => entries.isEmpty ? opening : entries.last.balanceAfter;

  /// Patients served this day (dispenses with a token; lines of one token count once).
  int get patients => entries.map((e) => e.tokenSerial).where((s) => s.isNotEmpty).toSet().length;
}

class StockMedicineHistory {
  final String key;
  final String name;
  final String form;
  final String dose;
  final DateTime from;
  final DateTime to;
  final DateTime fullFrom;
  final double opening;
  final double closing;
  final List<StockHistoryDay> days;

  const StockMedicineHistory({
    required this.key,
    required this.name,
    required this.form,
    required this.dose,
    required this.from,
    required this.to,
    required this.fullFrom,
    required this.opening,
    required this.closing,
    required this.days,
  });

  bool get complete => !from.isBefore(fullFrom);
  double get added => days.fold(0.0, (s, d) => s + d.added);
  double get given => days.fold(0.0, (s, d) => s + d.given);
  double get corrected => days.fold(0.0, (s, d) => s + d.corrected);
  double get removed => days.fold(0.0, (s, d) => s + d.removed);
  int get patients => days.fold(0, (s, d) => s + d.patients);

  /// The balance went below 0 at some point: a figure changed without a recorded entry, or
  /// medicine was given before its stock was entered.
  bool get wentBelowZero =>
      opening < -0.0001 || days.any((d) => d.entries.any((e) => e.balanceAfter < -0.0001));

  static DateTime _day(DateTime d) {
    final l = d.toLocal();
    return DateTime(l.year, l.month, l.day);
  }

  static double _num(Object? v) => v is num ? v.toDouble() : double.tryParse(v?.toString() ?? '') ?? 0.0;

  /// The medicines that can be picked: one per group key (name + form + strength), with the
  /// batches' figures added together. Sorted by name.
  static List<({String key, String name, String form, String dose, double qty})> medicines(
    List<Map<String, dynamic>> batches, {
    String Function(Map<String, dynamic> batch)? nameOf,
  }) {
    final out = <String, ({String key, String name, String form, String dose, double qty})>{};
    for (final b in batches) {
      if (b['deleted'] == true) continue;
      final id = (b['medicineId'] ?? b['id'] ?? '').toString();
      if (id.isEmpty) continue;
      final key = StockReader.groupKey(b);
      final q = _num(b['quantityRaw'] ?? b['quantity']);
      final old = out[key];
      out[key] = (
        key: key,
        name: old?.name ?? (nameOf?.call(b) ?? (b['name'] ?? '').toString()).trim(),
        form: old?.form ?? (b['type'] ?? b['dosageForm'] ?? '').toString().trim(),
        dose: old?.dose ?? (b['dose'] ?? '').toString().trim(),
        qty: (old?.qty ?? 0) + q,
      );
    }
    final list = out.values.toList()
      ..sort((a, b) {
        final n = a.name.toLowerCase().compareTo(b.name.toLowerCase());
        if (n != 0) return n;
        final f = a.form.toLowerCase().compareTo(b.form.toLowerCase());
        return f != 0 ? f : a.dose.compareTo(b.dose);
      });
    return list;
  }

  /// [batches] = this PC's batches of the pools; only those of [key] are used.
  /// [moves] = every kept movement of those pools from [from] on (StockDayBook.loadSince).
  static StockMedicineHistory build({
    required String key,
    required DateTime from,
    required DateTime to,
    required List<Map<String, dynamic>> batches,
    required Iterable<StockMovement> moves,
    required DateTime fullFrom,
    String Function(Map<String, dynamic> batch)? nameOf,
  }) {
    var start = _day(from);
    var lastDay = _day(to);
    if (lastDay.isBefore(start)) {
      final t = start;
      start = lastDay;
      lastDay = t;
    }
    final end = DateTime(lastDay.year, lastDay.month, lastDay.day + 1);

    final mine = <String>{}; // pool|medicineId of this medicine's batches
    var now = 0.0;
    String name = '', form = '', dose = '';
    for (final b in batches) {
      if (b['deleted'] == true) continue;
      final id = (b['medicineId'] ?? b['id'] ?? '').toString();
      if (id.isEmpty || StockReader.groupKey(b) != key) continue;
      final pool = (b['pool'] ?? '').toString().toLowerCase();
      mine.add('$pool|$id');
      now += _num(b['quantityRaw'] ?? b['quantity']);
      if (name.isEmpty) {
        name = (nameOf?.call(b) ?? (b['name'] ?? '').toString()).trim();
        form = (b['type'] ?? b['dosageForm'] ?? '').toString().trim();
        dose = (b['dose'] ?? '').toString().trim();
      }
    }

    final seen = <String>{};
    final inPeriod = <StockMovement>[];
    var afterEnd = 0.0;
    for (final m in moves) {
      if (!seen.add(m.opId)) continue;
      if (!mine.contains('${m.pool}|${m.medicineId}')) continue;
      if (StockMonthBook.isMergeMove(m)) continue;
      if (!m.at.isBefore(end)) {
        afterEnd += m.delta;
        continue;
      }
      if (m.at.isBefore(start)) continue;
      inPeriod.add(m);
    }
    inPeriod.sort((a, b) {
      final t = a.at.compareTo(b.at);
      return t != 0 ? t : a.opId.compareTo(b.opId);
    });

    final closing = now - afterEnd;
    final opening = closing - inPeriod.fold(0.0, (s, m) => s + m.delta);

    final days = <StockHistoryDay>[];
    var balance = opening;
    for (final m in inPeriod) {
      final d = _day(m.at);
      if (days.isEmpty || days.last.day != d) days.add(StockHistoryDay(d, balance));
      balance += m.delta;
      final day = days.last;
      switch (StockMoveClasses.of(m)) {
        case StockMoveClass.dispensed:
          day.given -= m.delta;
        case StockMoveClass.came:
          day.added += m.delta;
        case StockMoveClass.removed:
          day.removed -= m.delta;
        case StockMoveClass.corrected:
        case StockMoveClass.merged:
          day.corrected += m.delta;
      }
      day.entries.add(StockHistoryEntry(
        at: m.at,
        pool: m.pool,
        kind: m.kind,
        delta: m.delta,
        by: m.by,
        ref: m.ref,
        balanceAfter: balance,
      ));
    }

    return StockMedicineHistory(
      key: key,
      name: name,
      form: form,
      dose: dose,
      from: start,
      to: lastDay,
      fullFrom: _day(fullFrom),
      opening: opening,
      closing: closing,
      days: days,
    );
  }
}
