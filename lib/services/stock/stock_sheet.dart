// lib/services/stock/stock_sheet.dart
//
// Stock sheet (Report › Medicine ledger › Stock sheet, user 2026-12-10): for each medicine and
// a chosen period — Opening · Added · Given · Corrected · Closing — plus every change in that
// period that was not dispensing (who added / corrected what, when).
//
// How the figures are found (stock is never stored per day):
//   • Closing  = the batch's figure on this PC now − every change made AFTER the period.
//   • Opening  = Closing − the changes made IN the period.
//   So "Closing of yesterday" = "Opening of today", always.
//   • Added = stock added + stock returned to the shelf. Given = dispensed.
//     Corrected = approved edits and stock counts (can be + or −). A merge of two batches of
//     one medicine moves stock between them and is not shown (it is 0 for the medicine).
//   • Batches are added together per medicine (same name, form and strength), like the
//     inventory. The true figure is used (it can be below 0; screens show 0).
//   • Only changes kept on this PC count: every change from StockDayBook.firstFullDay, only
//     dispensing before that. A period starting earlier is marked [complete] = false.
//   • A deleted batch stays in: its units leave through a "Batch deleted" removal (2026-12-11).

import 'stock_base_log.dart';
import 'stock_movement.dart';
import 'stock_month_book.dart';
import 'stock_move_class.dart';
import 'stock_removal.dart';
import 'stock_reader.dart';

/// One change that was not dispensing.
class StockSheetChange {
  final DateTime at;
  final StockMoveKind kind;
  final double delta;
  final String by;
  final String ref;

  const StockSheetChange({
    required this.at,
    required this.kind,
    required this.delta,
    required this.by,
    required this.ref,
  });

  /// "Added", "Returned", "Corrected", "Counted".
  String get label => switch (kind) {
    StockMoveKind.restock => 'Added',
    StockMoveKind.returned => 'Returned',
    StockMoveKind.count => ref.trim().toLowerCase().startsWith('expired:') ? 'Expired (written off)' : 'Counted',
    StockMoveKind.adjust => ref.startsWith(StockRemoval.refPrefix)
        ? StockRemovalReason.label(ref.substring(StockRemoval.refPrefix.length).split('|').first)
        : StockBaseLog.isBaseChangeRef(ref)
            ? 'Figure changed with no entry'
            : 'Corrected',
    StockMoveKind.dispense => 'Given',
  };

  /// Where a figure change with no entry came from ('' for normal changes).
  String get baseChangeText => StockBaseLog.isBaseChangeRef(ref) ? StockBaseLog.describeRef(ref) : '';
}

class StockSheetRow {
  final String key;
  final String name;
  final String form;
  final String dose;
  final String code;
  double opening = 0;
  double added = 0;
  double given = 0;
  double corrected = 0;

  /// Damaged / expired / lost units taken off (positive), stock audit plan part 10.
  double removed = 0;
  double closing = 0;

  /// Moved between two batches of this medicine (merge): 0 for the medicine as a whole.
  double merged = 0;
  final List<StockSheetChange> changes = [];

  StockSheetRow({required this.key, required this.name, required this.form, required this.dose, required this.code});

  bool get hasActivity => added != 0 || given != 0 || removed != 0 || corrected != 0 || changes.isNotEmpty;

  /// The figures say there was less than nothing at the start: a change happened outside the
  /// stock movements (an old build, a figure set by hand) — worth a physical count.
  bool get openingBelowZero => opening < -0.0001;
}

class StockSheet {
  final DateTime from;
  final DateTime to;

  /// First day with every change kept on this PC.
  final DateTime fullFrom;
  final List<StockSheetRow> rows;

  const StockSheet({required this.from, required this.to, required this.fullFrom, required this.rows});

  /// False when the period starts before [fullFrom]: additions / corrections may be missing.
  bool get complete => !from.isBefore(fullFrom);

  double get opening => rows.fold(0.0, (s, r) => s + r.opening);
  double get added => rows.fold(0.0, (s, r) => s + r.added);
  double get given => rows.fold(0.0, (s, r) => s + r.given);
  double get corrected => rows.fold(0.0, (s, r) => s + r.corrected);
  double get removed => rows.fold(0.0, (s, r) => s + r.removed);
  double get closing => rows.fold(0.0, (s, r) => s + r.closing);

  /// Every change that was not dispensing, newest first, with its medicine.
  List<({StockSheetRow row, StockSheetChange change})> get changes {
    final out = [
      for (final r in rows)
        for (final c in r.changes) (row: r, change: c),
    ]..sort((a, b) => b.change.at.compareTo(a.change.at));
    return out;
  }

  static DateTime _day(DateTime d) {
    final l = d.toLocal();
    return DateTime(l.year, l.month, l.day);
  }

  static double _num(Object? v) => v is num ? v.toDouble() : double.tryParse(v?.toString() ?? '') ?? 0.0;

  static const List<String> _formOrder = [
    'tablet',
    'capsule',
    'syrup',
    'suspension',
    'drops',
    'injection',
    'infusion',
    'syringe',
    'nebulization',
  ];

  static int _formRank(String form) {
    final f = StockReader.canonicalForm(form);
    final i = _formOrder.indexOf(f);
    return i < 0 ? _formOrder.length : i;
  }

  /// [batches] = this PC's batches of the pools (StockReader.batches; deleted ones included for reports).
  /// [moves] = every kept movement of those pools from [from] on (StockDayBook.loadSince).
  /// [nameOf] / [codeOf] give the name and the shown code ("TAB-064") of a batch.
  static StockSheet build({
    required DateTime from,
    required DateTime to,
    required List<Map<String, dynamic>> batches,
    required Iterable<StockMovement> moves,
    required DateTime fullFrom,
    String Function(Map<String, dynamic> batch)? nameOf,
    String Function(Map<String, dynamic> batch)? codeOf,
    Set<String>? onlyMedicineIds,
  }) {
    var start = _day(from);
    var lastDay = _day(to);
    if (lastDay.isBefore(start)) {
      final t = start;
      start = lastDay;
      lastDay = t;
    }
    final end = DateTime(lastDay.year, lastDay.month, lastDay.day + 1);

    final rowOf = <String, StockSheetRow>{}; // pool|medicineId → row
    final rows = <String, StockSheetRow>{};
    final afterEnd = <String, double>{};
    for (final b in batches) {
      final id = (b['medicineId'] ?? b['id'] ?? '').toString();
      final pool = (b['pool'] ?? '').toString().toLowerCase();
      if (id.isEmpty) continue; // deleted batches too: their units and history stay in the report
      if (onlyMedicineIds != null && !onlyMedicineIds.contains(id)) continue;
      final key = StockReader.groupKey(b);
      final row = rows.putIfAbsent(
        key,
        () => StockSheetRow(
          key: key,
          name: (nameOf?.call(b) ?? (b['name'] ?? '').toString()).trim(),
          form: (b['type'] ?? b['dosageForm'] ?? '').toString().trim(),
          dose: (b['dose'] ?? '').toString().trim(),
          code: (codeOf?.call(b) ?? '').trim(),
        ),
      );
      rowOf['$pool|$id'] = row;
      row.closing += _num(b['quantityRaw'] ?? b['quantity']);
    }

    final seen = <String>{};
    for (final m in moves) {
      if (!seen.add(m.opId)) continue;
      final row = rowOf['${m.pool}|${m.medicineId}'];
      if (row == null) continue;
      if (!m.at.isBefore(end)) {
        afterEnd[row.key] = (afterEnd[row.key] ?? 0) + m.delta;
        continue;
      }
      if (m.at.isBefore(start)) continue;
      if (StockMonthBook.isMergeMove(m)) {
        row.merged += m.delta;
        continue;
      }
      switch (StockMoveClasses.of(m)) {
        case StockMoveClass.dispensed:
          row.given -= m.delta;
          continue;
        case StockMoveClass.came:
          row.added += m.delta;
        case StockMoveClass.removed:
          // Damaged / expired / lost (stock audit plan part 10), never a "correction".
          row.removed -= m.delta;
        case StockMoveClass.corrected:
        case StockMoveClass.merged:
          row.corrected += m.delta;
      }
      row.changes.add(StockSheetChange(at: m.at, kind: m.kind, delta: m.delta, by: m.by, ref: m.ref));
    }

    for (final r in rows.values) {
      r.closing -= afterEnd[r.key] ?? 0;
      r.opening = r.closing - (r.added - r.given - r.removed + r.corrected + r.merged);
      r.changes.sort((a, b) => a.at.compareTo(b.at));
    }

    final list =
        rows.values.where((r) => r.hasActivity || r.closing.abs() > 0.0001 || r.opening.abs() > 0.0001).toList()
          ..sort((a, b) {
            final f = _formRank(a.form).compareTo(_formRank(b.form));
            if (f != 0) return f;
            final n = a.name.toLowerCase().compareTo(b.name.toLowerCase());
            return n != 0 ? n : a.dose.compareTo(b.dose);
          });
    return StockSheet(from: start, to: lastDay, fullFrom: _day(fullFrom), rows: list);
  }
}
