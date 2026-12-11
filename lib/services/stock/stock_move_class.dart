// lib/services/stock/stock_move_class.dart
//
// One rule for every stock report (stock audit plan part 10, user 2026-12-11): each movement
// is one of
//   came       new stock or returned to the shelf
//   dispensed  given to a patient
//   removed    damaged / expired / lost / returned to supplier (approved removal, or an
//              expired batch written off)
//   corrected  edits, counts, approved quantity changes, figure changes with no entry
//   merged     moved between two batches of one medicine (left out of medicine totals)

import 'stock_month_book.dart';
import 'stock_movement.dart';
import 'stock_removal.dart';

enum StockMoveClass { came, dispensed, removed, corrected, merged }

class StockMoveClasses {
  StockMoveClasses._();

  static StockMoveClass of(StockMovement m) {
    if (StockMonthBook.isMergeMove(m)) return StockMoveClass.merged;
    if (StockRemoval.isRemoval(m) || isExpiredWriteOff(m)) return StockMoveClass.removed;
    return switch (m.kind) {
      StockMoveKind.restock || StockMoveKind.returned => StockMoveClass.came,
      StockMoveKind.dispense => StockMoveClass.dispensed,
      StockMoveKind.count || StockMoveKind.adjust => StockMoveClass.corrected,
    };
  }

  /// An expired batch written off from Med Inventory › Expiry (ref "expired: …").
  static bool isExpiredWriteOff(StockMovement m) =>
      m.delta < 0 && m.ref.trim().toLowerCase().startsWith('expired:');

  /// Why units were removed: "Damaged", "Expired", "Lost / missing" …; '' when not a removal.
  static String removalReason(StockMovement m) {
    if (StockRemoval.isRemoval(m)) return StockRemovalReason.label(StockRemoval.reasonOf(m));
    if (isExpiredWriteOff(m)) return StockRemovalReason.label(StockRemovalReason.expired);
    return '';
  }
}
