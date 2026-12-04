// lib/services/payroll_calculator_service.dart

import 'package:flutter/foundation.dart';
import 'finance_local_storage.dart';
import 'finance_loans_storage.dart';
import 'salary_security.dart';

class PayrollCalculatorService {
  static final PayrollCalculatorService _instance = PayrollCalculatorService._internal();
  factory PayrollCalculatorService() => _instance;
  PayrollCalculatorService._internal();

  /// Calculates payroll for all employees in a branch for a given month.
  /// First attempts to call the Cloud Function via REST API, then falls back to local computation.
  Future<List<Map<String, dynamic>>> calculatePayroll({
    required String branchId,
    required String monthKey,
  }) async {
    // Perform calculation locally to ensure local rules (such as Sunday pay eligibility) are correct.
    return _calculateOfflineFallback(branchId, monthKey);
  }

  /// Performs local offline payroll calculations using integer minor units (paisa) to avoid rounding drift.
  List<Map<String, dynamic>> _calculateOfflineFallback(String branchId, String monthKey) {
    debugPrint('[PayrollCalculatorService] Running offline payroll math for branch: $branchId, month: $monthKey');
    final employees = FinanceLocalStorage.getEmployees(branchId);
    final results = <Map<String, dynamic>>[];

    // Pre-index loans once for O(1) instant lookups across all employees
    final outstandingBalances = FinanceLoansStorage.getAllEmployeeOutstandingBalances();

    for (final emp in employees) {
      try {
        final employeeId = emp['localId'] as String;
        final employeeName = emp['name'] as String? ?? 'Unknown';

        // 1. Fetch attendance & salary details
        final summary = FinanceLocalStorage.getPayrollAttendanceSummary(employeeId, monthKey);
        
        final int totalDays = (summary['totalDays'] as num?)?.toInt() ?? 30;
        final int totalEmployedDays = (summary['totalEmployedDays'] as num?)?.toInt() ?? 0;
        final double absentDays = (summary['absentDays'] as num?)?.toDouble() ?? 0.0;
        final double unpaidLeaves = (summary['unpaidLeaves'] as num?)?.toDouble() ?? 0.0;
        final double sundayOvertimeDays = (summary['sundayOvertimeDays'] as num?)?.toDouble() ?? 0.0;
        final double holidayBonusDouble = (summary['holidayBonus'] as num?)?.toDouble() ?? 0.0;
        final double sundayOvertimeBonusDouble = (summary['sundayOvertimeBonus'] as num?)?.toDouble() ?? 0.0;
        final double absenceDeductionsDouble = (summary['absenceDeductions'] as num?)?.toDouble() ?? 0.0;
        final double fullMonthWeightedSalary = (summary['fullMonthWeightedSalary'] as num?)?.toDouble() ?? 0.0;
        final double workingDays = (summary['workingDays'] as num?)?.toDouble() ?? 0.0;

        // Base = the summary's earned salary (already day-by-day with the salary of
        // each day, joining / exit dates and forfeited off days). The old formula
        // pro-rated it a second time, took absences off twice and counted Sunday
        // overtime twice, so the board showed less than the payout dialog (2026-12-03).
        final double baseSalaryDouble = (summary['baseSalaryEarned'] as num?)?.toDouble() ?? 0.0;

        // 2. Convert to minor units (paisa)
        final baseSalaryMinor = (baseSalaryDouble * 100).round();
        final absenceDeductionsMinor = (absenceDeductionsDouble * 100).round();
        final holidayBonusMinor = (holidayBonusDouble * 100).round();
        final sundayOvertimeBonusMinor = (sundayOvertimeBonusDouble * 100).round();

        // 3. Compute Gross Salary
        final grossSalaryMinor = baseSalaryMinor + holidayBonusMinor + sundayOvertimeBonusMinor - absenceDeductionsMinor;

        // 4. Calculate outstanding advance/loans installment recovery (O(1) lookup)
        final double outstandingLoansTotalDouble = outstandingBalances[employeeId] ?? 0.0;
        final outstandingLoansTotalMinor = (outstandingLoansTotalDouble * 100).round();

        final monthlyInstallmentMinor = (expectedInstallment(employeeId, emp) * 100).round();

        int advanceInstallmentMinor = 0;
        if (outstandingLoansTotalMinor > 0) {
          advanceInstallmentMinor = monthlyInstallmentMinor < outstandingLoansTotalMinor
              ? monthlyInstallmentMinor
              : outstandingLoansTotalMinor;
        }

        if (advanceInstallmentMinor > grossSalaryMinor) {
          advanceInstallmentMinor = grossSalaryMinor.clamp(0, advanceInstallmentMinor);
        }

        // 5. Compute Net Salary
        // Salary security expected this month (same default the payout dialog fills).
        int securityMinor = 0;
        if (SalarySecurity.monthlyOf(emp) > 0) {
          final s = SalarySecurity.summarize(
            emp,
            FinanceLocalStorage.getLedgerEntries(branchId, employeeId: employeeId).cast<Map>(),
          );
          securityMinor = (SalarySecurity.suggestedDeduction(s) * 100).round();
          final room = grossSalaryMinor - advanceInstallmentMinor;
          if (securityMinor > room) securityMinor = room < 0 ? 0 : room;
        }

        final netSalaryMinor = grossSalaryMinor - advanceInstallmentMinor - securityMinor;

        // 6. Check if has attendance data (for paid status detection)
        final hasAttData = FinanceLocalStorage.hasAttendanceDataForMonth(employeeId, monthKey);

        results.add({
          'employeeId': employeeId,
          'employeeName': employeeName,
          'baseSalaryEarnedMinor': baseSalaryMinor,
          'absenceDeductionsMinor': absenceDeductionsMinor,
          'holidayBonusMinor': holidayBonusMinor,
          'sundayOvertimeBonusMinor': sundayOvertimeBonusMinor,
          'grossSalaryMinor': grossSalaryMinor,
          'advanceInstallmentMinor': advanceInstallmentMinor,
          'netSalaryMinor': netSalaryMinor,
          // Legacy fields for UI binding compatibility
          'baseSalaryEarned': baseSalaryMinor / 100.0,
          'absenceDeductions': absenceDeductionsMinor / 100.0,
          'holidayBonus': holidayBonusMinor / 100.0,
          'sundayOvertimeBonus': sundayOvertimeBonusMinor / 100.0,
          'grossSalary': grossSalaryMinor / 100.0,
          'advanceInstallment': advanceInstallmentMinor / 100.0,
          'netSalary': netSalaryMinor / 100.0,
          'securityDeduction': securityMinor / 100.0,
          'isCalculatedByServer': false,
          // Pre-computed attendance summary for UI (avoids re-fetching in build)
          'fullMonthWeightedSalary': fullMonthWeightedSalary,
          'totalDays': totalDays,
          'totalEmployedDays': totalEmployedDays,
          'workingDays': workingDays,
          'absentDays': absentDays,
          'unpaidLeaves': unpaidLeaves,
          'sundayOvertimeDays': sundayOvertimeDays,
          'hasAttendanceData': hasAttData,
          'presentDates': summary['presentDates'] ?? [],
          'absentDates': summary['absentDates'] ?? [],
          'paidLeaveDates': summary['paidLeaveDates'] ?? [],
          // Employee metadata for UI (avoids re-fetching in build)
          'empName': employeeName,
          'empRole': emp['role']?.toString() ?? 'Employee',
          'empDepartment': emp['department']?.toString() ?? 'Other',
          'empCamp': FinanceLocalStorage.getEmployeeCampDisplay(emp).isNotEmpty ? FinanceLocalStorage.getEmployeeCampDisplay(emp) : (emp['camp']?.toString() ?? ''),
          'empBranchId': emp['branchId']?.toString() ?? branchId,
          'empIsActive': emp['isActive'] ?? true,
          'empCurrentSalary': FinanceLocalStorage.currentSalaryOf(emp),
          'daysElapsed': totalEmployedDays,
        });
      } catch (e, stack) {
        debugPrint('[PayrollCalculatorService] Error processing employee ${emp['localId']}: $e\n$stack');
      }
    }

    return results;
  }

  /// The loan instalment expected this month: the sum of each active fixed loan's
  /// own instalment; the employee form's "monthly installment" only when no loan
  /// carries one. The board and the payout dialog both use this (they disagreed).
  static double expectedInstallment(String employeeId, Map<String, dynamic> emp) {
    double sum = 0;
    for (final loan in FinanceLoansStorage.getActiveLoansForEmployee(employeeId)) {
      if ((loan['repaymentType'] ?? 'fixed').toString() != 'fixed') continue;
      final inst = (loan['usualInstallment'] as num?)?.toDouble() ?? 0.0;
      final bal = FinanceLoansStorage.getLoanBalance(loan);
      sum += inst < bal ? inst : bal;
    }
    if (sum > 0) return sum;
    return (emp['monthlyAdvanceInstallment'] as num?)?.toDouble() ?? 0.0;
  }
}
