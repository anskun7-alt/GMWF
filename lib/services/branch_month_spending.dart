// lib/services/branch_month_spending.dart
//
// What ONE branch used in one month, from that branch's own ledger entries
// only (user, 2026-12-09: a branch manager sees their own branch and nothing
// of the main accounts or other branches). Read only; nothing is posted.
//
// Rule:
// * Only entries whose branch is this branch. Entries for "all" (HQ / whole
//   organisation) and other branches are left out.
// * Salaries   = expense accounts (5xxx) of salary entries (PAYROLL…, SALARY),
//   debit − credit, so a reversed salary takes itself back out.
// * Expenses   = expense accounts (5xxx) of every other entry, debit − credit.
// * Loans given = staff-loan account 1040 debits of LOAN_DISBURSEMENT entries.
// * Used = salaries + expenses + loans given.

import 'finance_ledger_storage.dart';
import 'request_cloud_feed.dart';

class BranchMonthSpending {
  final int salariesPaisa;
  final int expensesPaisa;
  final int loansGivenPaisa;
  final int entries;

  /// Expense amounts per category name (from the entry description / department).
  final Map<String, int> expensesByWhat;

  const BranchMonthSpending({
    required this.salariesPaisa,
    required this.expensesPaisa,
    required this.loansGivenPaisa,
    required this.entries,
    this.expensesByWhat = const {},
  });

  int get usedPaisa => salariesPaisa + expensesPaisa + loansGivenPaisa;

  static bool isOwnBranch(Object? entryBranch, String branch) {
    final e = RequestCloudFeed.canonicalBranch(entryBranch?.toString());
    final b = RequestCloudFeed.canonicalBranch(branch);
    if (e.isEmpty || b.isEmpty || e == 'all' || e == 'global') return false;
    return e == b;
  }

  /// Works on raw stored entries (testable without Hive).
  static BranchMonthSpending fromRaw(Iterable<Object?> raw, {required String branch, required String month}) {
    var salaries = 0, expenses = 0, loans = 0, count = 0;
    final byWhat = <String, int>{};
    for (final v in raw) {
      if (v is! Map) continue;
      if (!isOwnBranch(v['branchId'], branch)) continue;
      if (!(v['date']?.toString() ?? '').startsWith(month)) continue;
      final source = (v['sourceType'] ?? '').toString().trim().toUpperCase();
      final isSalary = source.startsWith('PAYROLL') || source == 'SALARY';
      final lines = v['lines'];
      if (lines is! List) continue;
      var touched = false;
      for (final l in lines) {
        if (l is! Map) continue;
        final code = l['accountCode']?.toString() ?? '';
        final debit = (l['debit'] as num?)?.toInt() ?? 0;
        final credit = (l['credit'] as num?)?.toInt() ?? 0;
        if (code.startsWith('5')) {
          touched = true;
          if (isSalary) {
            salaries += debit - credit;
          } else {
            expenses += debit - credit;
            final what = headingOf(code);
            byWhat[what] = (byWhat[what] ?? 0) + debit - credit;
          }
        } else if (code == '1040' && source == 'LOAN_DISBURSEMENT') {
          touched = true;
          loans += debit;
        }
      }
      if (touched) count++;
    }
    byWhat.removeWhere((_, v) => v == 0);
    return BranchMonthSpending(
      salariesPaisa: salaries,
      expensesPaisa: expenses,
      loansGivenPaisa: loans,
      entries: count,
      expensesByWhat: byWhat,
    );
  }

  /// Plain name of an expense account (the ledger's 5000 headings).
  static String headingOf(String code) => switch (code) {
        '5010' => 'Salaries',
        '5020' => 'Bills (electricity, gas, water, internet)',
        '5030' => 'Food & kitchen',
        '5040' => 'Medicines & medical supplies',
        '5050' => 'Madrassa & school supplies',
        '5060' => 'Repairs',
        '5070' => 'Fuel & transport',
        _ => 'Other',
      };

  /// This PC's ledger for [branch] and [month] (yyyy-MM).
  static BranchMonthSpending forBranch(String branch, String month) =>
      fromRaw(FinanceLedgerStorage.journalBox.values, branch: branch, month: month);
}
