// lib/pages/office/payroll_tab.dart
//
// Monthly payroll. Rebuilt 2026-12-02 on the Office ERP kit
// (lib/widgets/erp/office_erp.dart): slim control row (month, Board / Ledger
// tabs) · lock banner · stat strip (paid count, disbursed, pending) · toolbar
// (search, department and status show/hide) · dense sortable table · employee
// pay panel on the right (bottom sheet on narrow screens) with Process Salary,
// Issue Loan, Log Repayment and Reverse Payout.
// Hosted by finance_page.dart, which draws the title, so this tab never draws
// its own title bar. Every figure comes from the payroll calculator rows and
// the same expressions as before (the per-row values were moved unchanged into
// _payRowsFor; the totals loop is unchanged). Colours come from context.comfort.

import 'package:gmwf/utils/debounced_box_listenable.dart';
import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart' hide AppToast;
import 'package:gmwf/design/components/app_toast.dart';
import 'package:gmwf/widgets/erp/office_erp.dart';
import 'package:flutter/services.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:intl/intl.dart';
import '../../theme/role_theme_provider.dart';
import '../../services/finance_local_storage.dart';
import '../../services/finance_loans_storage.dart';
import '../../services/finance_ledger_storage.dart';
import '../../services/local_storage_service.dart';

import '../../services/permission_service.dart';
import '../../services/payroll_calculator_service.dart';
import '../../services/payroll_payout_rules.dart';
import '../../services/salary_security.dart';
import 'package:collection/collection.dart';
import 'shared_widgets.dart';

class PayrollTab extends StatefulWidget {
  final String branchId;
  final String monthKey;
  final ValueChanged<String> onMonthChanged;
  final String userRole;
  final String departmentFilter;

  const PayrollTab({
    super.key,
    required this.branchId,
    required this.monthKey,
    required this.onMonthChanged,
    required this.userRole,
    this.departmentFilter = 'all',
  });

  @override
  State<PayrollTab> createState() => _PayrollTabState();
}

/// One employee's payroll row with every displayed value computed once (same
/// expressions as the old card).
class _PayRow {
  _PayRow({
    required this.order,
    required this.item,
    required this.empId,
    required this.emp,
    required this.branchName,
    required this.dept,
    required this.payouts,
    required this.isPaid,
    required this.netPayDisplay,
    required this.baseSalary,
    required this.baseSalaryEarned,
    required this.absenceDeductions,
    required this.overtimeBonusTotal,
    required this.totalDays,
    required this.totalEmployedDays,
    required this.workingDays,
    required this.absentDays,
    required this.unpaidLeaves,
    required this.paidDaysStr,
    required this.sundayOvertimeDays,
    required this.advance,
    required this.presentDates,
    required this.absentDates,
    required this.paidLeaveDates,
  });

  /// Position in the old grouped order (branch, then department).
  final int order;
  final Map<String, dynamic> item;
  final String empId;
  final Map<String, dynamic> emp;
  final String branchName;
  final String dept;
  final List<Map<String, dynamic>> payouts;
  final bool isPaid;
  final double netPayDisplay;
  final double baseSalary;
  final double baseSalaryEarned;
  final double absenceDeductions;
  final double overtimeBonusTotal;
  final int totalDays;
  final int totalEmployedDays;
  final double workingDays;
  final double absentDays;
  final double unpaidLeaves;
  final String paidDaysStr;
  final double sundayOvertimeDays;
  final double advance;
  final List presentDates;
  final List absentDates;
  final List paidLeaveDates;

  /// Two (or more) live payments for this month: a person must reverse one.
  bool get paidTwice => payouts.length > 1;

  String get name => emp['name']?.toString() ?? '';
  String get role => emp['role']?.toString() ?? '';
  String get department => emp['department']?.toString() ?? '';
  String get camp => emp['camp']?.toString() ?? '';
}

class _PayrollTabState extends State<PayrollTab> {
  final TextEditingController _ledgerSearchCtrl = TextEditingController();
  final TextEditingController _payrollSearchCtrl = TextEditingController();
  String _selectedLedgerEmployeeId = 'all';
  String _selectedBranchFilter = 'all';
  String _selectedDeptFilter = 'all';
  bool _showLedger = false;
  List<Map<String, dynamic>>? _calculatedPayroll;
  bool _isCalculating = false;

  // ERP view state (display only).
  String? _selectedEmpId;
  String? _selectedLedgerId;
  Set<String> _hiddenDepts = OfficeErpPickFilter.loadHidden('payroll_department');
  Set<String> _hiddenPayStatus = OfficeErpPickFilter.loadHidden('payroll_status');
  Set<String> _hiddenLedgerTypes = OfficeErpPickFilter.loadHidden('payroll_ledger_type');
  Set<String> _hiddenLedgerStatus = OfficeErpPickFilter.loadHidden('payroll_ledger_status');

  @override
  void initState() {
    super.initState();
    _selectedDeptFilter = widget.departmentFilter;
    _runPayrollCalculation();
  }

  @override
  void didUpdateWidget(PayrollTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.monthKey != widget.monthKey || oldWidget.branchId != widget.branchId) {
      _selectedBranchFilter = 'all';
      _selectedDeptFilter = widget.departmentFilter;
      _selectedEmpId = null;
      _runPayrollCalculation();
    } else if (oldWidget.departmentFilter != widget.departmentFilter) {
      _selectedDeptFilter = widget.departmentFilter;
    }
  }

  Future<void> _runPayrollCalculation() async {
    if (!mounted) return;
    // 1. Immediately calculate and render from local cache with 0ms blocking
    try {
      final cachedRes = await PayrollCalculatorService().calculatePayroll(
        branchId: widget.branchId,
        monthKey: widget.monthKey,
      );
      if (mounted && cachedRes.isNotEmpty) {
        setState(() {
          _calculatedPayroll = cachedRes;
          _isCalculating = false;
        });
      } else if (mounted) {
        setState(() => _isCalculating = true);
      }
    } catch (_) {
      if (mounted) setState(() => _isCalculating = true);
    }

    // 2. Fetch fresh network updates in background without freezing UI
    Future.microtask(() async {
      try {
        await FinanceLocalStorage.downloadAttendance(widget.branchId, monthKey: widget.monthKey);
        final freshRes = await PayrollCalculatorService().calculatePayroll(
          branchId: widget.branchId,
          monthKey: widget.monthKey,
        );
        if (mounted) {
          setState(() {
            _calculatedPayroll = freshRes;
            _isCalculating = false;
          });
        }
      } catch (e) {
        if (mounted) setState(() => _isCalculating = false);
      }
    });
  }

  @override
  void dispose() {
    _ledgerSearchCtrl.dispose();
    _payrollSearchCtrl.dispose();
    super.dispose();
  }

  double _asNumDouble(dynamic val, [double fallback = 0.0]) {
    if (val == null) return fallback;
    if (val is num) return val.toDouble();
    if (val is String) return double.tryParse(val) ?? fallback;
    return fallback;
  }

  int _asNumInt(dynamic val, [int fallback = 0]) {
    if (val == null) return fallback;
    if (val is num) return val.toInt();
    if (val is String) return int.tryParse(val) ?? (_asNumDouble(val).toInt());
    return fallback;
  }

  bool get _isLocked => Hive.box(LocalStorageService.financeSettingsBox).get('month_lock_${widget.monthKey}') == true;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return Scaffold(
      backgroundColor: c.background,
      body: OfficeErpOuterHeader(
        child: _showLedger ? _buildLedgerTimelineView() : _buildPayrollBoard(),
      ),
    );
  }

  // ── Shared header controls (month + Board / Ledger tabs) ──────────────────

  List<Widget> _monthActions() {
    final c = context.comfort;
    final displayDate = DateFormat('yyyy-MM').parse(widget.monthKey);
    return [
      IconButton(
        tooltip: 'Previous month',
        icon: const Icon(GIcons.back, size: 18),
        onPressed: () {
          final prev = DateTime(displayDate.year, displayDate.month - 1);
          widget.onMonthChanged(DateFormat('yyyy-MM').format(prev));
        },
      ),
      Container(
        height: 34,
        padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3),
        decoration: BoxDecoration(color: c.surface, borderRadius: OfficeErp.radius, border: Border.all(color: c.border)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(GIcons.calendar, color: c.brand, size: 16),
          const SizedBox(width: Gsp.sp2),
          Text(DateFormat('MMMM yyyy').format(displayDate), style: GText.label(c.textPrimary)),
        ]),
      ),
      IconButton(
        tooltip: 'Next month',
        icon: const Icon(GIcons.forward, size: 18),
        onPressed: widget.monthKey == DateFormat('yyyy-MM').format(DateTime.now())
            ? null
            : () {
                final next = DateTime(displayDate.year, displayDate.month + 1);
                widget.onMonthChanged(DateFormat('yyyy-MM').format(next));
              },
      ),
    ];
  }

  Widget _viewTabs() => OfficeErpTabs(
        labels: const ['Board View', 'Ledger Logs'],
        icons: const [GIcons.salary, GIcons.ledger],
        selected: _showLedger ? 1 : 0,
        onChanged: (i) => setState(() => _showLedger = i == 1),
      );

  Widget _lockBanner() {
    final c = context.comfort;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2),
      decoration: BoxDecoration(
        color: c.warning.withValues(alpha: 0.10),
        borderRadius: OfficeErp.radius,
        border: Border.all(color: c.warning.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          Icon(GIcons.lock, color: c.warning, size: 16),
          const SizedBox(width: Gsp.sp2),
          Expanded(
            child: Text(
              'This period is locked and closed. All calculations and payouts are strictly read-only.',
              style: GText.caption(c.textPrimary).copyWith(fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }

  String _formatDayCount(double value) => value.toStringAsFixed(value % 1 == 0 ? 0 : 1);

  // ── Board ─────────────────────────────────────────────────────────────────

  Widget _buildPayrollBoard() {
    final c = context.comfort;
    if (_isCalculating) {
      return OfficeErpPage(
        title: 'Payroll',
        tabs: _viewTabs(),
        actions: _monthActions(),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircularProgressIndicator(color: c.brand),
              const SizedBox(height: 12),
              Text('Calculating payroll details...', style: GText.body2(c.textSecondary)),
            ],
          ),
        ),
      );
    }

    if (_calculatedPayroll == null) {
      return OfficeErpPage(
        title: 'Payroll',
        tabs: _viewTabs(),
        actions: _monthActions(),
        child: Center(
          child: FilledButton.icon(
            onPressed: _runPayrollCalculation,
            icon: const Icon(GIcons.refresh),
            label: const Text('Calculate Payroll'),
          ),
        ),
      );
    }

    final query = _payrollSearchCtrl.text.trim().toLowerCase();
    final filteredBySearch = _calculatedPayroll!.where((item) {
      final name = item['employeeName']?.toString().toLowerCase() ?? '';
      if (query.isNotEmpty && !name.contains(query)) return false;
      return true;
    }).toList();

    final list = filteredBySearch.where((item) {
      if (_selectedBranchFilter != 'all') {
        final empBranch = (item['empBranchId'] ?? '').toString().trim().toLowerCase();
        final selBranch = _selectedBranchFilter.trim().toLowerCase();
        final empNameBranch = FinanceLocalStorage.getBranchName(item['empBranchId']?.toString() ?? '').toLowerCase();
        final selNameBranch = FinanceLocalStorage.getBranchName(_selectedBranchFilter).toLowerCase();

        final matchCanonical = empNameBranch == selNameBranch;
        final matchClean = empBranch.replaceAll('branch_', '') == selBranch.replaceAll('branch_', '');
        final matchPrefix = empBranch.startsWith(selBranch) || selBranch.startsWith(empBranch);

        if (!matchCanonical && !matchClean && !matchPrefix) return false;
      }

      if (_selectedDeptFilter != 'all') {
        final dept = item['empDepartment']?.toString() ?? 'Other';
        final cleanDept = dept.trim().isEmpty ? 'Other' : dept.trim();
        if (cleanDept.toLowerCase() != _selectedDeptFilter.toLowerCase()) return false;
      }
      return true;
    }).toList();

    return ValueListenableBuilder(
      valueListenable: DebouncedBoxListenable.shared(FinanceLocalStorage.salaryLedgerBox),
      builder: (ctx, Box ledgerBox, _) {
        int paidCount = 0;
        double disbursedTotal = 0.0;
        double pendingTotal = 0.0;

        // Live payments per employee, earliest first (copies of one payment count
        // once; a second payment = "Paid twice — check"; 2026-12-05).
        final Map<String, List<Map<String, dynamic>>> payoutsByEmp =
            PayrollPayoutRules.livePaymentsByEmployee(ledgerBox.values, widget.monthKey);

        final curMonthStr = DateFormat('yyyy-MM').format(DateTime.now());
        final isPreviousMonth = widget.monthKey.compareTo(curMonthStr) < 0;

        for (final item in list) {
          final empId = item['employeeId']?.toString() ?? '';
          final netSalary = _asNumDouble(item['netSalary']);
          final payouts = payoutsByEmp[empId] ?? [];

          final isPaid = payouts.any((p) => p['isVoided'] != true && p['status'] != 'voided');

          if (isPaid) {
            paidCount++;
            final double amt = payouts.isNotEmpty
                ? _asNumDouble(payouts.first['amount'], netSalary)
                : netSalary;
            disbursedTotal += amt;
          } else {
            pendingTotal += netSalary;
          }
        }

        int unpaidCount = list.length - paidCount;

        final isLocked = _isLocked;
        final rows = _payRowsFor(list, payoutsByEmp, isPreviousMonth);
        return OfficeErpPage(
          title: 'Payroll',
          tabs: _viewTabs(),
          actions: _monthActions(),
          banner: isLocked ? _lockBanner() : null,
          stats: list.isEmpty
              ? null
              : OfficeErpStatStrip([
                  OfficeErpStat(
                    label: 'Disbursement',
                    value: '$paidCount / ${list.length} paid',
                    caption: '($unpaidCount pending)',
                    icon: GIcons.checkCircle,
                    color: c.success,
                  ),
                  OfficeErpStat(
                    label: 'Disbursed',
                    value: 'PKR ${_fmtCurrency(disbursedTotal)}',
                    icon: GIcons.salary,
                    color: c.success,
                  ),
                  OfficeErpStat(
                    label: 'Pending required',
                    value: 'PKR ${_fmtCurrency(pendingTotal)}',
                    icon: GIcons.time,
                    color: c.warning,
                  ),
                ]),
          child: _boardBody(rows, query, isLocked),
        );
      },
    );
  }

  /// The table rows, in the old grouped order (branch, then department), with
  /// each value computed by the same expressions as the old payroll card.
  List<_PayRow> _payRowsFor(
    List<Map<String, dynamic>> list,
    Map<String, List<Map<String, dynamic>>> payoutsByEmp,
    bool isPreviousMonth,
  ) {
    final grouped = <String, Map<String, List<Map<String, dynamic>>>>{};
    for (final item in list) {
      final branchId = item['empBranchId']?.toString() ?? 'unknown';
      final dept = item['empDepartment']?.toString() ?? 'Other';
      final cleanDept = dept.trim().isEmpty ? 'Other' : dept.trim();

      grouped.putIfAbsent(branchId, () => {});
      grouped[branchId]!.putIfAbsent(cleanDept, () => []);
      grouped[branchId]![cleanDept]!.add(item);
    }

    final sortedBranches = grouped.keys.toList()..sort((a, b) {
      if (a == 'unknown') return 1;
      if (b == 'unknown') return -1;
      return a.compareTo(b);
    });

    final rows = <_PayRow>[];
    for (final branchId in sortedBranches) {
      final depts = grouped[branchId]!;
      final sortedDepts = FinanceLedgerStorage.sortDepartmentsCanonical(depts.keys);
      final branchName = (Hive.box(LocalStorageService.branchesBox).get(branchId)?['name'] ?? branchId).toString();

      for (final deptName in sortedDepts) {
        final deptItems = depts[deptName]!;
        for (final item in deptItems) {
          try {
            final empId = item['employeeId']?.toString() ?? '';
            if (empId.isEmpty) continue;

            // Use pre-computed employee metadata from payroll calculator
            final emp = <String, dynamic>{
              'name': item['empName'] ?? item['employeeName'] ?? 'Staff',
              'role': item['empRole'] ?? 'Employee',
              'department': item['empDepartment'] ?? deptName,
              'camp': item['empCamp'] ?? '',
              'localId': empId,
              'isActive': item['empIsActive'] ?? true,
              'branchId': item['empBranchId'] ?? branchId,
              'currentSalary': item['empCurrentSalary'],
            };

            final payouts = payoutsByEmp[empId] ?? [];
            // Use pre-computed hasAttendanceData flag
            // Paid only when a payout (not reversed) exists. A past month with
            // attendance but no payout used to show PAID and hid Process (2026-12-03).
            final isPaid = payouts.any((p) => p['isVoided'] != true && p['status'] != 'voided');

            // Use pre-computed values from payroll calculator (no re-fetching)
            final double baseSalary = _asNumDouble(item['fullMonthWeightedSalary']);
            final double baseSalaryEarned = _asNumDouble(item['baseSalaryEarned']);
            final double absenceDeductions = _asNumDouble(item['absenceDeductions']);
            final double overtimeBonusTotal = _asNumDouble(item['holidayBonus']) + _asNumDouble(item['sundayOvertimeBonus']);
            final double netFromItem = _asNumDouble(item['netSalary']);
            final double netPayDisplay = isPaid
                ? (payouts.isNotEmpty ? _asNumDouble(payouts.first['amount'], netFromItem) : netFromItem)
                : netFromItem;

            final totalEmployed = _asNumDouble(item['totalEmployedDays'], 30);
            final absent = _asNumDouble(item['absentDays']);
            final unpaid = _asNumDouble(item['unpaidLeaves']);
            final paidDaysCalc = totalEmployed - absent - unpaid;

            final branchLabel = (Hive.box(LocalStorageService.branchesBox).get(emp['branchId']?.toString() ?? '')?['name'] ??
                    emp['branchId']?.toString() ??
                    '')
                .toString();

            rows.add(_PayRow(
              order: rows.length,
              item: item,
              empId: empId,
              emp: emp,
              branchName: branchLabel.isEmpty ? branchName : branchLabel,
              dept: deptName,
              payouts: payouts,
              isPaid: isPaid,
              netPayDisplay: netPayDisplay,
              baseSalary: baseSalary,
              baseSalaryEarned: baseSalaryEarned,
              absenceDeductions: absenceDeductions,
              overtimeBonusTotal: overtimeBonusTotal,
              totalDays: _asNumInt(item['totalDays'], 30),
              totalEmployedDays: _asNumInt(item['totalEmployedDays'], 30),
              workingDays: _asNumDouble(item['workingDays']),
              absentDays: absent,
              unpaidLeaves: unpaid,
              paidDaysStr: paidDaysCalc.toStringAsFixed(1).replaceAll('.0', ''),
              sundayOvertimeDays: _asNumDouble(item['sundayOvertimeDays']),
              advance: _asNumDouble(item['advanceInstallment']),
              presentDates: (item['presentDates'] as List?) ?? const [],
              absentDates: (item['absentDates'] as List?) ?? const [],
              paidLeaveDates: (item['paidLeaveDates'] as List?) ?? const [],
            ));
          } catch (e, stack) {
            debugPrint('[PayrollTab] Error rendering employee row: $e\n$stack');
          }
        }
      }
    }
    return rows;
  }

  Widget _boardBody(List<_PayRow> rows, String query, bool isLocked) {
    final wide = OfficeErp.wide(context);

    // Show / hide filters (display only; the totals above are not affected).
    final deptCounts = <String, int>{};
    var paid = 0;
    for (final r in rows) {
      deptCounts[r.dept] = (deptCounts[r.dept] ?? 0) + 1;
      if (r.isPaid) paid++;
    }
    final deptOptions = {for (final d in FinanceLedgerStorage.sortDepartmentsCanonical(deptCounts.keys)) d: d};
    final shown = [
      for (final r in rows)
        if (!_hiddenDepts.contains(r.dept) && !_hiddenPayStatus.contains(r.isPaid ? 'paid' : 'unpaid')) r,
    ];

    _PayRow? selected;
    if (_selectedEmpId != null) {
      for (final r in shown) {
        if (r.empId == _selectedEmpId) {
          selected = r;
          break;
        }
      }
    }

    return OfficeErpMasterDetail(
      master: OfficeErpCard(
        toolbar: OfficeErpToolbar(
          search: _payrollSearchCtrl,
          searchHint: 'Search payroll by employee name...',
          onSearch: (_) => setState(() {}),
          filters: [
            OfficeErpPickFilter(
              label: 'Department',
              options: deptOptions,
              counts: deptCounts,
              hidden: _hiddenDepts,
              storageKey: 'payroll_department',
              onChanged: (v) => setState(() => _hiddenDepts = v),
            ),
            OfficeErpPickFilter(
              label: 'Status',
              width: 150,
              options: const {'paid': 'Paid', 'unpaid': 'Unpaid'},
              counts: {'paid': paid, 'unpaid': rows.length - paid},
              hidden: _hiddenPayStatus,
              storageKey: 'payroll_status',
              onChanged: (v) => setState(() => _hiddenPayStatus = v),
            ),
          ],
        ),
        child: _payrollTable(shown, selected, wide, isLocked, query),
      ),
      detail: (wide && selected != null)
          ? _payPanel(selected, isLocked, onClose: () => setState(() => _selectedEmpId = null))
          : null,
    );
  }

  Widget _payStatusChip(_PayRow r) {
    final c = context.comfort;
    if (r.paidTwice) {
      final amounts = r.payouts.map((p) => _fmtCurrency(_asNumDouble(p['amount']))).join(' + ');
      return OfficeErpChip('Paid twice — check ($amounts)', color: c.danger, icon: Icons.warning_amber_rounded);
    }
    return r.isPaid
        ? OfficeErpChip('PAID', color: c.success, icon: Icons.check_circle_rounded)
        : OfficeErpChip('UNPAID', color: c.warning, icon: Icons.pending_actions_rounded);
  }

  Widget _money(String text, {Color? color, bool bold = false}) {
    final c = context.comfort;
    final style = bold ? GText.body2Bold(color ?? c.textPrimary) : GText.label(color ?? c.textPrimary);
    return Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: style.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
    );
  }

  Widget _payrollTable(List<_PayRow> rows, _PayRow? selected, bool wide, bool isLocked, String query) {
    final c = context.comfort;
    return OfficeErpTable<_PayRow>(
      rows: rows,
      rowKey: (r) => r.empId,
      selectedKey: selected?.empId,
      minWidth: 900,
      pageSizes: const [50, 100, 200],
      empty: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(Gsp.sp5),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              GEmptyIllustration(
                query.isNotEmpty ? GEmptyIllustrationKind.search : GEmptyIllustrationKind.people,
                size: 140,
                fallbackIcon: Icons.people_outline_rounded,
              ),
              const SizedBox(height: 12),
              Text(
                query.isNotEmpty ? 'No matching employees found.' : 'No active employees registered for this month.',
                style: GText.body2(c.textMuted),
              ),
            ],
          ),
        ),
      ),
      onRowTap: (r) {
        if (wide) {
          setState(() => _selectedEmpId = r.empId == _selectedEmpId ? null : r.empId);
        } else {
          OfficeErp.showDetail(context, (sheetCtx) => _payPanel(r, isLocked, onClose: () => Navigator.pop(sheetCtx)));
        }
      },
      columns: [
        OfficeErpColumn(
          label: 'Employee',
          flex: 5,
          sortValue: (r) => r.order,
          cell: (r) => OfficeErpCell.primary(context, r.name, sub: '${r.role} • ${r.department}'),
        ),
        OfficeErpColumn(
          label: 'Branch',
          flex: 2,
          hideBelow: 1100,
          sortValue: (r) => r.branchName.toLowerCase(),
          cell: (r) => OfficeErpCell.text(context, r.branchName),
        ),
        OfficeErpColumn(
          label: 'Paid days',
          flex: 1,
          numeric: true,
          hideBelow: 980,
          sortValue: (r) => double.tryParse(r.paidDaysStr) ?? 0,
          cell: (r) => OfficeErpCell.mono(context, r.paidDaysStr),
        ),
        OfficeErpColumn(
          label: 'Base salary',
          flex: 2,
          numeric: true,
          hideBelow: 860,
          sortValue: (r) => r.baseSalaryEarned,
          cell: (r) => _money('PKR ${_fmtCurrency(r.baseSalaryEarned)}', color: c.textSecondary),
        ),
        OfficeErpColumn(
          label: 'Deductions',
          flex: 2,
          numeric: true,
          hideBelow: 860,
          sortValue: (r) => r.absenceDeductions,
          cell: (r) => _money('-PKR ${_fmtCurrency(r.absenceDeductions)}', color: r.absenceDeductions > 0 ? c.danger : c.textMuted),
        ),
        OfficeErpColumn(
          label: 'Bonuses/OT',
          flex: 2,
          numeric: true,
          hideBelow: 1040,
          sortValue: (r) => r.overtimeBonusTotal,
          cell: (r) => _money('PKR ${_fmtCurrency(r.overtimeBonusTotal)}', color: c.textSecondary),
        ),
        OfficeErpColumn(
          label: 'Advance',
          flex: 2,
          numeric: true,
          hideBelow: 1040,
          sortValue: (r) => r.advance,
          cell: (r) => r.advance > 0 ? _money('PKR ${_fmtCurrency(r.advance)}', color: c.warning) : OfficeErpCell.text(context, '', muted: true),
        ),
        OfficeErpColumn(
          label: 'Net pay',
          flex: 2,
          numeric: true,
          sortValue: (r) => r.netPayDisplay,
          cell: (r) => _money('PKR ${_fmtCurrency(r.netPayDisplay)}', color: r.isPaid ? c.success : c.textPrimary, bold: true),
        ),
        OfficeErpColumn(
          label: 'Status',
          flex: 2,
          sortValue: (r) => r.isPaid ? 1 : 0,
          cell: _payStatusChip,
        ),
        OfficeErpColumn(
          label: '',
          width: 40,
          cell: (r) => r.isPaid
              ? const SizedBox.shrink()
              : IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: isLocked ? 'Period is locked' : 'Process Salary',
                  icon: Icon(Icons.payment, size: 18, color: isLocked ? c.textMuted : c.brand),
                  onPressed: isLocked ? null : () => _openPayoutDialog(context, r.empId, r.name, r.baseSalary, r.advance),
                ),
        ),
      ],
    );
  }

  /// The employee pay panel: every figure and action of the old payroll card.
  Widget _payPanel(_PayRow r, bool isLocked, {VoidCallback? onClose}) {
    final c = context.comfort;
    final t = RoleThemeScope.dataOf(context);
    final ps = PermissionService();
    final emp = r.emp;
    final totalDays = r.totalDays;
    final totalEmployedDays = r.totalEmployedDays;

    return OfficeErpDetailPanel(
      title: r.name,
      subtitle: '${r.role} • ${r.department}',
      onClose: onClose,
      leading: buildInitialsAvatar(context: context, name: r.name, theme: t, radius: 18),
      chips: [
        _payStatusChip(r),
        if (r.camp.isNotEmpty) OfficeErpChip(r.camp, color: c.info),
        if (r.branchName.isNotEmpty) OfficeErpChip(r.branchName, icon: GIcons.branch),
      ],
      actions: [
        // One primary action + the occasional ones (same rules as before).
        if (!r.isPaid) ...[
          FilledButton.icon(
            icon: const Icon(Icons.payment, size: 16),
            label: const Text('Process Salary'),
            onPressed: isLocked ? null : () => _openPayoutDialog(context, r.empId, r.name, r.baseSalary, r.advance),
          ),
          if (!isLocked) ...[
            OutlinedButton.icon(
              icon: const Icon(Icons.add_card, size: 16),
              label: const Text('Issue Loan'),
              onPressed: () => _openIssueLoanDialog(context, r.empId, r.name),
            ),
            if (r.advance > 0)
              OutlinedButton.icon(
                icon: const Icon(Icons.payments_outlined, size: 16),
                label: const Text('Log Repayment'),
                onPressed: () => _openLogRepaymentDialog(context, r.empId, r.name),
              ),
          ],
        ] else if (r.paidTwice && ps.hasPermission(widget.userRole, AppPermission.voidFinanceRecord)) ...[
          // Paid twice: one labelled button per payment; a person picks which to reverse.
          for (var i = 0; i < r.payouts.length; i++)
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(foregroundColor: c.danger),
              icon: const Icon(Icons.undo, size: 16),
              label: Text('Reverse payment ${i + 1} (PKR ${_fmtCurrency(_asNumDouble(r.payouts[i]['amount']))})'),
              onPressed: isLocked ? null : () => _showVoidDialog(context, PayrollPayoutRules.idOf(r.payouts[i])),
            ),
        ] else if (ps.hasPermission(widget.userRole, AppPermission.voidFinanceRecord))
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(foregroundColor: c.danger),
            icon: const Icon(Icons.undo, size: 16),
            label: const Text('Reverse Payout (Mark Unpaid)'),
            onPressed: isLocked ? null : () => _showVoidDialog(context, r.payouts.first['localId']),
          ),
      ],
      children: [
        if (r.paidTwice)
          OfficeErpFacts(title: 'Paid twice — check', facts: [
            ('What to do', 'This month was paid ${r.payouts.length} times (two PCs, or old records). Check with the cashier and reverse the wrong payment. Nothing is reversed automatically.'),
            for (var i = 0; i < r.payouts.length; i++)
              ('Payment ${i + 1}', PayrollPayoutRules.describePayment(r.payouts[i])),
          ]),
        OfficeErpFacts(title: 'Pay', facts: [
          (r.isPaid ? 'Net paid' : 'Net estimate', 'PKR ${_fmtCurrency(r.netPayDisplay)}'),
          ('Base Salary', 'PKR ${NumberFormat('#,###').format(r.baseSalaryEarned)}'),
          ('Deductions', '-PKR ${NumberFormat('#,###').format(r.absenceDeductions)}'),
          ('Bonuses/OT', 'PKR ${NumberFormat('#,###').format(r.overtimeBonusTotal)}'),
          if (r.advance > 0) ('Advance', 'PKR ${_fmtCurrency(r.advance)}'),
          if (!r.isPaid && totalEmployedDays < totalDays)
            ('Salary Rate', 'PKR ${_fmtCurrency((emp['currentSalary'] as num?)?.toDouble() ?? 0.0)}'),
        ]),
        OfficeErpFacts(title: 'Days', facts: [
          ('Period', totalEmployedDays < totalDays ? '$totalEmployedDays of $totalDays days counted so far' : 'Full month ($totalDays days)'),
          ('Pay for', '${r.paidDaysStr} days'),
          ('Worked', '${_formatDayCount(r.workingDays)} d'),
          ('Absent', '${_formatDayCount(r.absentDays)} abs'),
          ('Unpaid leave', '${_formatDayCount(r.unpaidLeaves)} unpaid lv'),
          if (r.sundayOvertimeDays > 0) ('Sunday OT', _formatDayCount(r.sundayOvertimeDays)),
        ]),
        if (r.absentDates.isNotEmpty || r.paidLeaveDates.isNotEmpty || r.presentDates.isNotEmpty)
          OfficeErpFacts(title: 'Dates', facts: [
            if (r.absentDates.isNotEmpty) ('Absent on', FinanceLocalStorage.formatDayRanges(r.absentDates)),
            if (r.paidLeaveDates.isNotEmpty) ('Leave on', FinanceLocalStorage.formatDayRanges(r.paidLeaveDates)),
            if (r.presentDates.isNotEmpty) ('Present on', FinanceLocalStorage.formatDayRanges(r.presentDates)),
          ]),
      ],
    );
  }

  static String _fmtCurrency(double amt) {
    return NumberFormat('#,###').format(amt);
  }

  // ── Ledger logs ───────────────────────────────────────────────────────────

  static String _ledgerTypeKey(Map<String, dynamic> e) {
    final type = e['type']?.toString();
    if (type == 'advance_payment') return 'advance';
    if (type == 'arrears_payment') return 'arrears';
    return 'payout';
  }

  static const Map<String, String> _ledgerTypeLabels = {
    'payout': 'Salary Payout',
    'advance': 'Advance Issue',
    'arrears': 'Arrears Paid',
  };

  Color _ledgerTone(String typeKey) {
    final c = context.comfort;
    switch (typeKey) {
      case 'advance':
        return c.warning;
      case 'arrears':
        return c.info;
      default:
        return c.success;
    }
  }

  IconData _ledgerIcon(String typeKey) {
    switch (typeKey) {
      case 'advance':
        return Icons.add_card;
      case 'arrears':
        return Icons.redo_outlined;
      default:
        return Icons.payments_outlined;
    }
  }

  static String _ledgerDate(Map<String, dynamic> e) {
    final d = DateTime.tryParse(e['date']?.toString() ?? '');
    return d == null ? '' : DateFormat('EEE, dd-MM-yyyy').format(d);
  }

  Widget _buildLedgerTimelineView() {
    final employees = FinanceLocalStorage.getEmployees(widget.branchId);
    final employeeOptions = <String, String>{'all': 'All Employees'};
    for (final emp in employees) {
      final id = emp['localId']?.toString() ?? '';
      final name = emp['name']?.toString() ?? 'Unknown';
      final role = emp['role']?.toString() ?? 'Staff';
      employeeOptions[id] = '$name ($role)';
    }

    return ValueListenableBuilder(
      valueListenable: DebouncedBoxListenable.shared(FinanceLocalStorage.salaryLedgerBox),
      builder: (ctx, Box box, _) {
        final c = context.comfort;
        final query = _ledgerSearchCtrl.text.trim().toLowerCase();
        final entries = FinanceLocalStorage.getLedgerEntries(widget.branchId).where((e) {
          if (_selectedLedgerEmployeeId != 'all' && e['employeeId'] != _selectedLedgerEmployeeId) {
            return false;
          }
          if (query.isNotEmpty) {
            final name = e['employeeName']?.toString().toLowerCase() ?? '';
            final note = e['note']?.toString().toLowerCase() ?? '';
            final type = e['type']?.toString().toLowerCase() ?? '';
            return name.contains(query) || note.contains(query) || type.contains(query);
          }
          return true;
        }).toList();

        final typeCounts = <String, int>{};
        var voided = 0;
        for (final e in entries) {
          final k = _ledgerTypeKey(e);
          typeCounts[k] = (typeCounts[k] ?? 0) + 1;
          if (e['isVoided'] == true) voided++;
        }
        final shown = [
          for (final e in entries)
            if (!_hiddenLedgerTypes.contains(_ledgerTypeKey(e)) &&
                !_hiddenLedgerStatus.contains(e['isVoided'] == true ? 'voided' : 'active'))
              e,
        ];

        final wide = OfficeErp.wide(context);
        Map<String, dynamic>? selected;
        if (_selectedLedgerId != null) {
          selected = shown.firstWhereOrNull((e) => e['localId']?.toString() == _selectedLedgerId);
        }

        return OfficeErpPage(
          title: 'Payroll',
          tabs: _viewTabs(),
          actions: _monthActions(),
          stats: OfficeErpStatStrip([
            OfficeErpStat(label: 'Ledger entries', value: '${entries.length}', icon: GIcons.ledger),
            OfficeErpStat(label: 'Salary payouts', value: '${typeCounts['payout'] ?? 0}', icon: Icons.payments_outlined, color: c.success),
            OfficeErpStat(label: 'Advances', value: '${typeCounts['advance'] ?? 0}', icon: Icons.add_card, color: c.warning),
            OfficeErpStat(label: 'Voided', value: '$voided', icon: GIcons.block, color: c.danger),
          ]),
          child: OfficeErpMasterDetail(
            master: OfficeErpCard(
              toolbar: OfficeErpToolbar(
                search: _ledgerSearchCtrl,
                searchHint: 'Search ledger logs...',
                onSearch: (_) => setState(() {}),
                filters: [
                  OfficeErpFilter<String>(
                    label: 'Employee',
                    width: 220,
                    value: _selectedLedgerEmployeeId,
                    options: employeeOptions,
                    onChanged: (val) => setState(() => _selectedLedgerEmployeeId = val),
                  ),
                  OfficeErpPickFilter(
                    label: 'Type',
                    width: 170,
                    options: _ledgerTypeLabels,
                    counts: typeCounts,
                    hidden: _hiddenLedgerTypes,
                    storageKey: 'payroll_ledger_type',
                    onChanged: (v) => setState(() => _hiddenLedgerTypes = v),
                  ),
                  OfficeErpPickFilter(
                    label: 'Status',
                    width: 150,
                    options: const {'active': 'Active', 'voided': 'Voided'},
                    counts: {'active': entries.length - voided, 'voided': voided},
                    hidden: _hiddenLedgerStatus,
                    storageKey: 'payroll_ledger_status',
                    onChanged: (v) => setState(() => _hiddenLedgerStatus = v),
                  ),
                ],
              ),
              child: _ledgerTable(shown, selected, wide),
            ),
            detail: (wide && selected != null)
                ? _ledgerPanel(selected, onClose: () => setState(() => _selectedLedgerId = null))
                : null,
          ),
        );
      },
    );
  }

  bool get _canVoidLedger => PermissionService().hasPermission(widget.userRole, AppPermission.voidFinanceRecord);

  Widget _ledgerTypeChip(Map<String, dynamic> e) {
    final c = context.comfort;
    final k = _ledgerTypeKey(e);
    final isVoid = e['isVoided'] == true;
    return OfficeErpChip(_ledgerTypeLabels[k]!, color: isVoid ? c.textMuted : _ledgerTone(k), icon: _ledgerIcon(k));
  }

  Widget _ledgerAmount(Map<String, dynamic> e) {
    final c = context.comfort;
    final isVoid = e['isVoided'] == true;
    final amount = (e['amount'] as num?)?.toDouble() ?? 0.0;
    return Text(
      'PKR ${NumberFormat('#,###').format(amount)}',
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: GText.body2Bold(isVoid ? c.textMuted : _ledgerTone(_ledgerTypeKey(e))).copyWith(
        fontFeatures: const [FontFeature.tabularFigures()],
        decoration: isVoid ? TextDecoration.lineThrough : null,
      ),
    );
  }

  Widget _ledgerTable(List<Map<String, dynamic>> rows, Map<String, dynamic>? selected, bool wide) {
    final c = context.comfort;
    final canVoid = _canVoidLedger;
    return OfficeErpTable<Map<String, dynamic>>(
      rows: rows,
      rowKey: (e) => e['localId']?.toString() ?? '${identityHashCode(e)}',
      selectedKey: selected?['localId']?.toString(),
      minWidth: 760,
      pageSizes: const [50, 100, 200],
      empty: Center(child: Text('No payroll records logged.', style: GText.body2(c.textMuted))),
      onRowTap: (e) {
        final id = e['localId']?.toString();
        if (wide) {
          setState(() => _selectedLedgerId = id == _selectedLedgerId ? null : id);
        } else {
          OfficeErp.showDetail(context, (sheetCtx) => _ledgerPanel(e, onClose: () => Navigator.pop(sheetCtx)));
        }
      },
      columns: [
        OfficeErpColumn(
          label: 'Date',
          flex: 2,
          sortValue: (e) => e['date']?.toString() ?? '',
          cell: (e) => OfficeErpCell.mono(context, _ledgerDate(e), color: e['isVoided'] == true ? c.textMuted : null),
        ),
        OfficeErpColumn(
          label: 'Employee',
          flex: 3,
          sortValue: (e) => (e['employeeName'] ?? '').toString().toLowerCase(),
          cell: (e) {
            final isVoid = e['isVoided'] == true;
            return Text(
              (e['employeeName'] ?? '').toString(),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: GText.body2Bold(isVoid ? c.textMuted : c.textPrimary).copyWith(decoration: isVoid ? TextDecoration.lineThrough : null),
            );
          },
        ),
        OfficeErpColumn(label: 'Type', flex: 2, sortValue: (e) => _ledgerTypeKey(e), cell: _ledgerTypeChip),
        OfficeErpColumn(
          label: 'Period',
          flex: 1,
          sortValue: (e) => (e['monthKey'] ?? '').toString(),
          cell: (e) => OfficeErpCell.mono(context, (e['monthKey'] ?? '').toString()),
        ),
        OfficeErpColumn(
          label: 'Note',
          flex: 3,
          hideBelow: 960,
          cell: (e) => Tooltip(
            message: e['isVoided'] == true ? 'Voided by ${e['voidedBy']}: ${e['voidReason']}' : '',
            child: OfficeErpCell.text(context, (e['note'] ?? '').toString(), muted: true),
          ),
        ),
        OfficeErpColumn(
          label: 'Amount',
          flex: 2,
          numeric: true,
          sortValue: (e) => (e['amount'] as num?)?.toDouble() ?? 0.0,
          cell: _ledgerAmount,
        ),
        OfficeErpColumn(
          label: '',
          width: 40,
          cell: (e) => (e['isVoided'] != true && canVoid)
              ? IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: 'Void',
                  icon: Icon(Icons.delete_forever_outlined, color: c.danger, size: 18),
                  onPressed: () => _showVoidDialog(context, e['localId']),
                )
              : const SizedBox.shrink(),
        ),
      ],
    );
  }

  Widget _ledgerPanel(Map<String, dynamic> e, {VoidCallback? onClose}) {
    final c = context.comfort;
    final k = _ledgerTypeKey(e);
    final isVoid = e['isVoided'] == true;
    final amount = (e['amount'] as num?)?.toDouble() ?? 0.0;
    final tone = isVoid ? c.textMuted : _ledgerTone(k);
    return OfficeErpDetailPanel(
      title: (e['employeeName'] ?? '').toString(),
      subtitle: '${_ledgerTypeLabels[k]} · PKR ${NumberFormat('#,###').format(amount)}',
      onClose: onClose,
      leading: Container(
        width: 36,
        height: 36,
        alignment: Alignment.center,
        decoration: BoxDecoration(color: tone.withValues(alpha: 0.12), borderRadius: OfficeErp.radius),
        child: Icon(_ledgerIcon(k), size: 18, color: tone),
      ),
      chips: [
        _ledgerTypeChip(e),
        if (isVoid) OfficeErpChip('Voided', color: c.danger, icon: GIcons.block),
      ],
      actions: [
        if (!isVoid && _canVoidLedger)
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(foregroundColor: c.danger),
            icon: const Icon(Icons.delete_forever_outlined, size: 16),
            label: const Text('Void'),
            onPressed: () => _showVoidDialog(context, e['localId']),
          ),
      ],
      children: [
        OfficeErpFacts(title: 'Entry', facts: [
          ('Amount', 'PKR ${NumberFormat('#,###').format(amount)}'),
          ('Type', _ledgerTypeLabels[k]!),
          ('Period', (e['monthKey'] ?? '').toString()),
          ('Date', _ledgerDate(e)),
          ('Note', (e['note'] ?? '').toString()),
        ]),
        if (isVoid)
          OfficeErpFacts(title: 'Voided', facts: [
            ('Voided by', '${e['voidedBy']}'),
            ('Reason', '${e['voidReason']}'),
          ]),
      ],
    );
  }

  /// Refusal shown when the month is already paid (who, when, which PC).
  Future<void> _showAlreadyPaidDialog(BuildContext context, String message) {
    return showDialog<void>(
      context: context,
      builder: (dCtx) {
        final c = dCtx.comfort;
        return AlertDialog(
          title: Row(children: [
            Icon(Icons.block_rounded, color: c.danger, size: 20),
            const SizedBox(width: 8),
            Expanded(child: Text('Already paid', style: TextStyle(color: c.textPrimary, fontWeight: FontWeight.bold))),
          ]),
          content: Text(message, style: TextStyle(color: c.textSecondary, fontSize: 13)),
          actions: [
            FilledButton(onPressed: () => Navigator.pop(dCtx), child: const Text('OK')),
          ],
        );
      },
    );
  }

  void _showVoidDialog(BuildContext context, String recordId) {
    final reasonController = TextEditingController();

    showDialog(
      context: context,
      builder: (ctx) {
        final c = ctx.comfort;
        return AlertDialog(
          title: Text('Void Financial Record', style: TextStyle(color: c.textPrimary, fontWeight: FontWeight.bold)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'WARNING: Voiding a financial ledger record will immediately adjust the employee\'s advance balance. This action is audited and cannot be undone.',
                style: TextStyle(color: c.textSecondary, fontSize: 13),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: reasonController,
                style: TextStyle(color: c.textPrimary, fontSize: 13),
                decoration: InputDecoration(
                  labelText: 'Reason for Voiding *',
                  labelStyle: TextStyle(color: c.textMuted, fontSize: 12),
                  enabledBorder: UnderlineInputBorder(borderSide: BorderSide(color: c.border)),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: c.danger, foregroundColor: c.onBrand),
              onPressed: () async {
                if (reasonController.text.trim().isEmpty) {
                  AppToast.showSnackBar(ctx, SnackBar(
                    content: const Text('Please enter a reason for voiding this transaction.'),
                    backgroundColor: c.danger,
                    behavior: SnackBarBehavior.floating,
                  ));
                  return;
                }
                try {
                  final curUser = LocalStorageService.getActiveUsername();

                  final note = await FinanceLocalStorage.voidLedgerEntry(
                    branchId: widget.branchId,
                    recordId: recordId,
                    voidedBy: curUser,
                    voidReason: reasonController.text.trim(),
                    approvedBy: curUser,
                  );

                  if (ctx.mounted) {
                    Navigator.pop(ctx);
                    AppToast.showSnackBar(context, SnackBar(
                      content: Text(note == null
                          ? 'Transaction voided and ledger recalculated.'
                          : 'Transaction voided. Note: $note.'),
                      backgroundColor: note == null ? c.success : c.warning,
                      behavior: SnackBarBehavior.floating,
                    ));
                  }
                } catch (e) {
                  AppToast.showSnackBar(ctx, SnackBar(
                    content: Text('Failed: $e'),
                    backgroundColor: c.danger,
                    behavior: SnackBarBehavior.floating,
                  ));
                }
              },
              child: const Text('Void Transaction', style: TextStyle(fontWeight: FontWeight.bold)),
            ),
          ],
        );
      },
    );
  }

  void _openIssueLoanDialog(BuildContext context, String employeeId, String employeeName) {
    final t = RoleThemeScope.dataOf(context);
    final amountController = TextEditingController();
    final usualController = TextEditingController();
    final noteController = TextEditingController();
    String repaymentType = 'fixed';

    showDialog(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (sheetCtx, setSheetState) {
            final c = sheetCtx.comfort;
            return AlertDialog(
              title: Text('Issue Loan - $employeeName', style: TextStyle(color: c.textPrimary, fontWeight: FontWeight.bold, fontSize: 16)),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  buildFormField(
                    controller: amountController,
                    label: 'Loan Amount (PKR) *',
                    icon: Icons.payments,
                    theme: t,
                    keyboardType: TextInputType.number,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  ),
                  const SizedBox(height: 10),
                  buildDropdownField(
                    label: 'Repayment Type *',
                    value: repaymentType == 'fixed' ? 'Fixed Monthly Installment' : 'Flexible (pay as able)',
                    items: const ['Fixed Monthly Installment', 'Flexible (pay as able)'],
                    onChanged: (val) => setSheetState(() {
                      repaymentType = val == 'Fixed Monthly Installment' ? 'fixed' : 'flexible';
                    }),
                    theme: t,
                  ),
                  const SizedBox(height: 10),
                  buildFormField(
                    controller: usualController,
                    label: repaymentType == 'fixed'
                        ? 'Monthly Installment (PKR) *'
                        : 'Usual Repayment Amount (PKR, optional reference)',
                    icon: Icons.calendar_view_month,
                    theme: t,
                    keyboardType: TextInputType.number,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  ),
                  const SizedBox(height: 10),
                  buildFormField(
                    controller: noteController,
                    label: 'Reason / Notes',
                    icon: Icons.note_alt_outlined,
                    theme: t,
                    maxLines: 2,
                  ),
                  const SizedBox(height: 6),
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: Text(
                      'A fixed loan''s monthly instalment is suggested as a deduction when salary is processed (you can change it there).\nCash repayments are logged with "Log Repayment".',
                      style: TextStyle(color: c.textMuted, fontSize: 11, fontStyle: FontStyle.italic),
                    ),
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Cancel'),
                ),
                FilledButton(
                  onPressed: () async {
                    final amt = double.tryParse(amountController.text.trim());
                    if (amt == null || amt <= 0) {
                      showCustomSnackBar(sheetCtx, 'Please enter a valid loan amount.', error: true);
                      return;
                    }
                    final usual = double.tryParse(usualController.text.trim()) ?? 0.0;
                    if (repaymentType == 'fixed' && usual <= 0) {
                      showCustomSnackBar(sheetCtx, 'Please enter the monthly installment amount.', error: true);
                      return;
                    }
                    try {
                      final curUser = LocalStorageService.getActiveUsername();
                      await FinanceLoansStorage.createLoan(
                        branchId: widget.branchId,
                        employeeId: employeeId,
                        employeeName: employeeName,
                        principal: amt,
                        repaymentType: repaymentType,
                        usualInstallment: usual,
                        reason: noteController.text.trim(),
                        performedBy: curUser,
                      );
                      if (ctx.mounted) {
                        Navigator.pop(ctx);
                        showCustomSnackBar(context, 'Loan of PKR ${NumberFormat('#,###').format(amt)} issued to $employeeName');
                      }
                    } catch (e) {
                      showCustomSnackBar(sheetCtx, 'Failed: $e', error: true);
                    }
                  },
                  child: const Text('Issue Loan', style: TextStyle(fontWeight: FontWeight.bold)),
                ),
              ],
            );
          },
        );
      },
    );
  }

  void _openLogRepaymentDialog(BuildContext context, String employeeId, String employeeName) {
    final t = RoleThemeScope.dataOf(context);
    final loans = FinanceLoansStorage.getActiveLoansForEmployee(employeeId);

    if (loans.isEmpty) {
      showCustomSnackBar(context, '$employeeName has no active loans.', error: true);
      return;
    }

    String selectedLoanId = loans.first['localId'].toString();
    final amountController = TextEditingController();
    final noteController = TextEditingController();

    showDialog(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (sheetCtx, setSheetState) {
            final selectedLoan = loans.firstWhere((l) => l['localId'] == selectedLoanId);
            final balance = FinanceLoansStorage.getLoanBalance(selectedLoan);

            final c = sheetCtx.comfort;
            return AlertDialog(
              title: Text('Log Repayment - $employeeName', style: TextStyle(color: c.textPrimary, fontWeight: FontWeight.bold, fontSize: 16)),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (loans.length > 1)
                    buildDropdownField(
                      label: 'Which Loan?',
                      value: '${selectedLoan['reason']} (PKR ${NumberFormat('#,###').format(balance)} left)',
                      items: loans.map((l) {
                        final b = FinanceLoansStorage.getLoanBalance(l);
                        return '${l['reason']} (PKR ${NumberFormat('#,###').format(b)} left)';
                      }).toList(),
                      onChanged: (val) {
                        final idx = loans.indexWhere((l) {
                          final b = FinanceLoansStorage.getLoanBalance(l);
                          return '${l['reason']} (PKR ${NumberFormat('#,###').format(b)} left)' == val;
                        });
                        if (idx != -1) setSheetState(() => selectedLoanId = loans[idx]['localId'].toString());
                      },
                      theme: t,
                    ),
                  Container(
                    margin: const EdgeInsets.symmetric(vertical: 8),
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(color: c.surfaceSunken, borderRadius: BorderRadius.circular(8), border: Border.all(color: c.border)),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text('Outstanding Balance', style: TextStyle(color: c.textSecondary, fontSize: 12)),
                        Text('PKR ${NumberFormat('#,###').format(balance)}',
                            style: TextStyle(color: c.textPrimary, fontWeight: FontWeight.bold, fontSize: 13)),
                      ],
                    ),
                  ),
                  if (selectedLoan['repaymentType'] == 'fixed')
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Text(
                        'Usual installment: PKR ${NumberFormat('#,###').format((selectedLoan['usualInstallment'] as num?)?.toDouble() ?? 0.0)}/month',
                        style: TextStyle(color: c.textMuted, fontSize: 11),
                      ),
                    ),
                  buildFormField(
                    controller: amountController,
                    label: 'Amount Paid Today (PKR) *',
                    icon: Icons.payments,
                    theme: t,
                    keyboardType: TextInputType.number,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  ),
                  const SizedBox(height: 10),
                  buildFormField(
                    controller: noteController,
                    label: 'Note (optional)',
                    icon: Icons.note_alt_outlined,
                    theme: t,
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Cancel'),
                ),
                FilledButton(
                  onPressed: () async {
                    final amt = double.tryParse(amountController.text.trim());
                    if (amt == null || amt <= 0) {
                      showCustomSnackBar(sheetCtx, 'Please enter a valid amount.', error: true);
                      return;
                    }
                    try {
                      final curUser = LocalStorageService.getActiveUsername();
                      await FinanceLoansStorage.recordPayment(
                        loanId: selectedLoanId,
                        amount: amt,
                        note: noteController.text.trim(),
                        performedBy: curUser,
                      );
                      if (ctx.mounted) {
                        Navigator.pop(ctx);
                        showCustomSnackBar(context, 'Repayment of PKR ${NumberFormat('#,###').format(amt)} logged.');
                      }
                    } catch (e) {
                      showCustomSnackBar(sheetCtx, 'Failed: $e', error: true);
                    }
                  },
                  child: const Text('Log Repayment', style: TextStyle(fontWeight: FontWeight.bold)),
                ),
              ],
            );
          },
        );
      },
    );
  }

  void _openPayoutDialog(
    BuildContext context,
    String employeeId,
    String employeeName,
    double baseSalary,
    double advanceBalance,
  ) {
    final t = RoleThemeScope.dataOf(context);

    // Compute payroll attendance summaries, including holidays and absence counts.
    final payrollSummary = FinanceLocalStorage.getPayrollAttendanceSummary(employeeId, widget.monthKey);
    final baseSalaryWeighted = (payrollSummary['fullMonthWeightedSalary'] as num).toDouble();
    final baseSalaryEarned = (payrollSummary['baseSalaryEarned'] as num).toDouble();
    final absentDays = (payrollSummary['absentDays'] as num).toDouble();
    final unpaidLeaves = (payrollSummary['unpaidLeaves'] as num).toDouble();
    final workingDays = (payrollSummary['workingDays'] as num).toDouble();
    final paidLeaves = (payrollSummary['paidLeaves'] as num).toDouble();
    final holidayWorkedDays = (payrollSummary['holidayWorkedDays'] as num).toDouble();
    final holidayCount = (payrollSummary['holidayCount'] as num).toInt();
    final totalDays = (payrollSummary['totalDays'] as num).toInt();
    final totalEmployedDays = (payrollSummary['totalEmployedDays'] as num).toInt();
    final sundayOvertimeDays = (payrollSummary['sundayOvertimeDays'] as num?)?.toDouble() ?? 0.0;
    final sundayOvertimeBonus = (payrollSummary['sundayOvertimeBonus'] as num?)?.toDouble() ?? 0.0;

    // Daily rate for average reference display
    final dailyRate = baseSalaryWeighted / totalDays;
    final absenceDeductions = (payrollSummary['absenceDeductions'] as num).toDouble();
    final holidayBonus = (payrollSummary['holidayBonus'] as num).toDouble();
    final overtimeBonusTotal = holidayBonus + sundayOvertimeBonus;

    final emp = FinanceLocalStorage.getEmployee(employeeId);
    final contractSalary = (emp?['currentSalary'] as num?)?.toDouble() ?? 0.0;
    final isCash = emp?['bankName'] == 'Cash' || emp?['bankName'] == null;
    String paymentMethod = isCash ? 'cash' : 'bank_transfer';
    String selectedAccountCode = isCash ? '1030' : '1010';

    final activeLoans = FinanceLoansStorage.getActiveLoansForEmployee(employeeId);
    final fixedLoan = activeLoans.firstWhereOrNull((l) => l['repaymentType'] == 'fixed');
    final flexibleLoan = activeLoans.firstWhereOrNull((l) => l['repaymentType'] == 'flexible');

    double defaultDeduction = 0.0;
    String defaultDeductionType = 'none';
    // Same instalment the board shows (PayrollCalculatorService.expectedInstallment),
    // so the board's net estimate and the payout agree. With any active loan the
    // deduction type starts as "loan", so an amount typed here repays the loan.
    if (activeLoans.isNotEmpty) {
      final outstanding = activeLoans.fold<double>(0.0, (s, l) => s + FinanceLoansStorage.getLoanBalance(l));
      defaultDeduction = PayrollCalculatorService.expectedInstallment(employeeId, emp ?? const {}).clamp(0.0, outstanding);
      defaultDeductionType = 'loan';
    }

    // Salary security: default monthly amount, never past the fixed target.
    final securitySummary = SalarySecurity.summarize(
      emp,
      FinanceLocalStorage.getLedgerEntries(widget.branchId, employeeId: employeeId).cast<Map>(),
    );
    final defaultSecurity = SalarySecurity.suggestedDeduction(securitySummary);
    final securityCtrl = TextEditingController(text: defaultSecurity.toStringAsFixed(0));

    // Controllers
    final otherDeductionsCtrl = TextEditingController(text: defaultDeduction > 0 ? defaultDeduction.toStringAsFixed(0) : '0');
    final arrearsCtrl = TextEditingController(text: '0');
    final overtimeBonusCtrl = TextEditingController(text: overtimeBonusTotal.toStringAsFixed(0));
    final noteCtrl = TextEditingController();
    String otherDeductionsType = defaultDeductionType;

    double netPaid = (baseSalaryEarned - absenceDeductions - defaultDeduction - defaultSecurity + overtimeBonusTotal).clamp(0.0, double.infinity);
    bool checkingPaid = false; // "Checking other PCs…" while the paid check runs

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: context.comfort.surface,
      clipBehavior: Clip.antiAlias,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (sheetCtx, setSheetState) {
            void updateCalculations() {
              final otherDed = double.tryParse(otherDeductionsCtrl.text) ?? 0.0;
              final arrs = double.tryParse(arrearsCtrl.text) ?? 0.0;
              final otBonus = double.tryParse(overtimeBonusCtrl.text) ?? 0.0;
              final sec = double.tryParse(securityCtrl.text) ?? 0.0;

              setSheetState(() {
                netPaid = (baseSalaryEarned - absenceDeductions - otherDed - sec + arrs + otBonus).clamp(0.0, double.infinity);
              });
            }

            final c = sheetCtx.comfort;

            return Padding(
              padding: EdgeInsets.only(bottom: MediaQuery.of(sheetCtx).viewInsets.bottom),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Header
                  Container(
                    padding: const EdgeInsets.fromLTRB(20, 16, 12, 14),
                    decoration: BoxDecoration(border: Border(bottom: BorderSide(color: c.border))),
                    child: Row(
                      children: [
                        Container(
                          width: 32,
                          height: 32,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: c.brand.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Icon(Icons.payment, color: c.brand, size: 18),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            'Process Payroll Payout',
                            style: Theme.of(sheetCtx).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700, color: c.textPrimary),
                          ),
                        ),
                        IconButton(icon: Icon(Icons.close, color: c.textSecondary), onPressed: () => Navigator.pop(sheetCtx)),
                      ],
                    ),
                  ),
                  // Body
                  Flexible(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(20),
                      child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('Employee: $employeeName', style: TextStyle(color: c.textPrimary, fontWeight: FontWeight.bold, fontSize: 14)),
                    Text('Payroll Period: ${widget.monthKey}', style: TextStyle(color: c.textSecondary, fontSize: 12)),
                    const SizedBox(height: 14),
                    if (totalEmployedDays < totalDays) ...[
                      _buildCalculationRow('Contract Base Salary', contractSalary, false, c),
                      _buildCalculationRow('Prorated Base Salary (Employed $totalEmployedDays/$totalDays days)', baseSalaryEarned, false, c),
                    ] else ...[
                      _buildCalculationRow('Base Salary', contractSalary, false, c),
                    ],
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4.0),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text('Automatically Detected Days', style: TextStyle(color: c.textSecondary, fontSize: 12)),
                          Text('${totalEmployedDays < totalDays ? "Employed: $totalEmployedDays" : "Total: $totalDays"} | Worked: ${_formatDayCount(workingDays)} | Paid Leaves: ${_formatDayCount(paidLeaves)}', style: TextStyle(color: c.textPrimary, fontSize: 12, fontWeight: FontWeight.bold)),
                        ],
                      ),
                    ),
                    _buildCalculationRow('Reference Salary Rate Per Day', dailyRate, false, c),
                    _buildCalculationRow('Absence Deductions (${absentDays + unpaidLeaves} days absent/unpaid)', absenceDeductions, true, c),
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4.0),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text('Overtime & Holiday details', style: TextStyle(color: c.textSecondary, fontSize: 12)),
                          Text('Holidays: $holidayCount | Worked: ${_formatDayCount(holidayWorkedDays)} | Sun OT: ${_formatDayCount(sundayOvertimeDays)}', style: TextStyle(color: c.textPrimary, fontSize: 11, fontWeight: FontWeight.bold)),
                        ],
                      ),
                    ),
                    const SizedBox(height: 10),
                    buildFormField(
                      controller: overtimeBonusCtrl,
                      label: 'Overtime & Holiday Bonus (PKR)',
                      icon: Icons.star_border,
                      theme: t,
                      keyboardType: TextInputType.number,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                      onChanged: (_) => updateCalculations(),
                    ),
                     const SizedBox(height: 10),
                     Divider(color: c.border, height: 1),
                     const SizedBox(height: 14),

                     if (activeLoans.isNotEmpty) ...[
                       Container(
                         padding: const EdgeInsets.all(12),
                         margin: const EdgeInsets.only(bottom: 14),
                         decoration: BoxDecoration(
                           color: c.brand.withValues(alpha: 0.06),
                           borderRadius: BorderRadius.circular(10),
                           border: Border.all(color: c.brand.withValues(alpha: 0.2)),
                         ),
                         child: Column(
                           crossAxisAlignment: CrossAxisAlignment.start,
                           children: [
                             Row(
                               children: [
                                 Icon(Icons.credit_card, size: 16, color: c.brand),
                                 const SizedBox(width: 6),
                                 Text('Active Loan/Advance detected', style: TextStyle(color: c.textPrimary, fontWeight: FontWeight.bold, fontSize: 13)),
                               ],
                             ),
                             const SizedBox(height: 6),
                             ...activeLoans.map((loan) {
                               final balance = FinanceLoansStorage.getLoanBalance(loan);
                               final isFixed = loan['repaymentType'] == 'fixed';
                               final usual = (loan['usualInstallment'] as num?)?.toDouble() ?? 0.0;
                               return Padding(
                                 padding: const EdgeInsets.only(bottom: 4),
                                 child: Text(
                                   '• ${loan['reason']}: PKR ${NumberFormat('#,###').format(balance)} outstanding (${isFixed ? "Fixed Installment: PKR ${NumberFormat('#,###').format(usual)}/mo" : "Flexible repayment"})',
                                   style: TextStyle(color: c.textSecondary, fontSize: 11),
                                 ),
                               );
                             }),
                             if (fixedLoan != null) ...[
                               const SizedBox(height: 8),
                               Text(
                                 'Fixed installment of PKR ${NumberFormat('#,###').format(defaultDeduction)} is automatically pre-filled below.',
                                 style: TextStyle(color: c.brand, fontSize: 11, fontWeight: FontWeight.bold),
                               ),
                             ],
                             if (fixedLoan == null && flexibleLoan != null) ...[
                               const SizedBox(height: 8),
                               Text(
                                 'This employee has a Flexible Loan. Would you like to deduct any amount towards this loan?',
                                 style: TextStyle(color: c.textSecondary, fontSize: 11, fontStyle: FontStyle.italic),
                               ),
                               const SizedBox(height: 6),
                               Row(
                                 children: [
                                   ElevatedButton(
                                     style: ElevatedButton.styleFrom(
                                       padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                       minimumSize: Size.zero,
                                       backgroundColor: c.brand.withValues(alpha: 0.1),
                                       foregroundColor: c.brand,
                                       elevation: 0,
                                     ),
                                     onPressed: () {
                                       setSheetState(() {
                                         otherDeductionsType = 'loan';
                                         otherDeductionsCtrl.text = '1000';
                                         updateCalculations();
                                       });
                                     },
                                     child: const Text('Deduct 1,000', style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold)),
                                   ),
                                   const SizedBox(width: 8),
                                   ElevatedButton(
                                     style: ElevatedButton.styleFrom(
                                       padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                       minimumSize: Size.zero,
                                       backgroundColor: c.brand.withValues(alpha: 0.1),
                                       foregroundColor: c.brand,
                                       elevation: 0,
                                     ),
                                     onPressed: () {
                                       setSheetState(() {
                                         otherDeductionsType = 'loan';
                                         otherDeductionsCtrl.text = '5000';
                                         updateCalculations();
                                       });
                                     },
                                     child: const Text('Deduct 5,000', style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold)),
                                   ),
                                   const SizedBox(width: 8),
                                   ElevatedButton(
                                     style: ElevatedButton.styleFrom(
                                       padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                       minimumSize: Size.zero,
                                       backgroundColor: c.textMuted.withValues(alpha: 0.1),
                                       foregroundColor: c.textSecondary,
                                       elevation: 0,
                                     ),
                                     onPressed: () {
                                       setSheetState(() {
                                         otherDeductionsType = 'none';
                                         otherDeductionsCtrl.text = '0';
                                         updateCalculations();
                                       });
                                     },
                                     child: const Text('No Deduction', style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold)),
                                   ),
                                 ],
                               ),
                             ],
                           ],
                         ),
                       ),
                     ],

                     // Input: Other deductions
                    buildFormField(
                      controller: otherDeductionsCtrl,
                      label: 'Other Deductions (Fine, tax, etc.)',
                      icon: Icons.money_off,
                      theme: t,
                      keyboardType: TextInputType.number,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                      onChanged: (_) => updateCalculations(),
                    ),
                    const SizedBox(height: 10),
                    buildDropdownField(
                      label: 'Deduction Type',
                      value: otherDeductionsType == 'loan' 
                          ? 'Loan Deduction' 
                          : (otherDeductionsType == 'security' ? 'Security Deduction' : 'None'),
                      items: ['None', 'Loan Deduction', 'Security Deduction'],
                      onChanged: (val) => setSheetState(() {
                        if (val == 'None') otherDeductionsType = 'none';
                        if (val == 'Loan Deduction') otherDeductionsType = 'loan';
                        if (val == 'Security Deduction') otherDeductionsType = 'security';
                      }),
                      theme: t,
                    ),
                    const SizedBox(height: 10),
                    // Salary security (one salary kept as security, collected in chunks)
                    buildFormField(
                      controller: securityCtrl,
                      label: securitySummary.settled
                          ? 'Security this month (already settled)'
                          : 'Security this month — held ${NumberFormat('#,###').format(securitySummary.held)} of ${NumberFormat('#,###').format(securitySummary.target)}',
                      icon: Icons.shield_outlined,
                      theme: t,
                      keyboardType: TextInputType.number,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                      onChanged: (_) => updateCalculations(),
                    ),

                    // Input: Arrears adjustment
                    buildFormField(
                      controller: arrearsCtrl,
                      label: 'Arrears / Bonuses Adjustment (Arrears add to net paid)',
                      icon: Icons.add_card,
                      theme: t,
                      keyboardType: TextInputType.number,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                      onChanged: (_) => updateCalculations(),
                    ),

                    buildDropdownField(
                      label: 'Disburse From Bank/Cash Account *',
                      value: selectedAccountCode == '1010' ? '1010 - Meezan Bank Main' :
                             (selectedAccountCode == '1020' ? '1020 - UBL Operating Account' :
                             (selectedAccountCode == '1050' ? '1050 - EasyPaisa Merchant' :
                             (selectedAccountCode == '1060' ? '1060 - JazzCash Merchant' : '1030 - Cash in Hand (Petty)'))),
                      items: [
                        '1010 - Meezan Bank Main',
                        '1020 - UBL Operating Account',
                        '1030 - Cash in Hand (Petty)',
                        '1050 - EasyPaisa Merchant',
                        '1060 - JazzCash Merchant',
                      ],
                      onChanged: (val) => setSheetState(() {
                        if (val != null && val.contains('1010')) { selectedAccountCode = '1010'; paymentMethod = 'bank_transfer'; }
                        else if (val != null && val.contains('1020')) { selectedAccountCode = '1020'; paymentMethod = 'bank_transfer'; }
                        else if (val != null && val.contains('1050')) { selectedAccountCode = '1050'; paymentMethod = 'easypaisa'; }
                        else if (val != null && val.contains('1060')) { selectedAccountCode = '1060'; paymentMethod = 'jazzcash'; }
                        else { selectedAccountCode = '1030'; paymentMethod = 'cash'; }
                      }),
                      theme: t,
                    ),

                    const SizedBox(height: 10),
                    buildFormField(
                      controller: noteCtrl,
                      label: 'Payroll Remarks / Notes',
                      icon: Icons.note_alt_outlined,
                      theme: t,
                      maxLines: 2,
                    ),

                    const SizedBox(height: 16),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(color: c.surfaceSunken, borderRadius: BorderRadius.circular(10), border: Border.all(color: c.border)),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text('NET PAID SALARY', style: TextStyle(color: c.textPrimary, fontWeight: FontWeight.bold, fontSize: 13)),
                          Text(
                            'PKR ${NumberFormat('#,###').format(netPaid)}',
                            style: TextStyle(color: c.success, fontWeight: FontWeight.bold, fontSize: 16),
                          ),
                        ],
                      ),
                    ),
                  ],
                      ),
                    ),
                  ),
                  // Footer
                  Container(
                    padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
                    decoration: BoxDecoration(border: Border(top: BorderSide(color: c.border))),
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 14),
                      ),
                      onPressed: checkingPaid ? null : () async {
                        final otherDed = double.tryParse(otherDeductionsCtrl.text.trim()) ?? 0.0;
                        final arrs = double.tryParse(arrearsCtrl.text.trim()) ?? 0.0;
                        final otBonus = double.tryParse(overtimeBonusCtrl.text.trim()) ?? 0.0;

                        // Already paid? This PC, and the cloud when it answers within a
                        // few seconds (offline still works; 2026-12-05).
                        setSheetState(() => checkingPaid = true);
                        PayoutCheck paidCheck;
                        try {
                          paidCheck = await FinanceLocalStorage.checkPayoutAllowed(
                            employeeId: employeeId,
                            monthKey: widget.monthKey,
                            branchIds: [widget.branchId, (emp?['branchId'] ?? '').toString()],
                            employeeName: employeeName,
                          );
                        } finally {
                          if (sheetCtx.mounted) setSheetState(() => checkingPaid = false);
                        }
                        if (!sheetCtx.mounted) return;
                        if (!paidCheck.allowed) {
                          await _showAlreadyPaidDialog(sheetCtx, paidCheck.message);
                          return;
                        }

                        // Double confirmation dialog with payout breakdown
                        final confirm = await showDialog<bool>(
                          context: sheetCtx,
                          builder: (confirmCtx) {
                            final cc = confirmCtx.comfort;
                            return AlertDialog(
                              title: Text('Confirm Salary Payout', style: TextStyle(color: cc.textPrimary, fontWeight: FontWeight.bold, fontSize: 16)),
                              content: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text('Are you sure you want to disburse salary for $employeeName?', style: TextStyle(color: cc.textSecondary, fontSize: 13)),
                                  const SizedBox(height: 12),
                                  Container(
                                    padding: const EdgeInsets.all(12),
                                    decoration: BoxDecoration(color: cc.surfaceSunken, borderRadius: BorderRadius.circular(12), border: Border.all(color: cc.border)),
                                    child: Column(
                                      children: [
                                        Row(
                                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                          children: [
                                            Text('Base Salary Earned:', style: TextStyle(color: cc.textMuted, fontSize: 11)),
                                            Text('PKR ${NumberFormat('#,###').format(baseSalaryEarned)}', style: TextStyle(color: cc.textPrimary, fontSize: 11, fontWeight: FontWeight.bold)),
                                          ],
                                        ),
                                        if (absenceDeductions > 0) ...[
                                          const SizedBox(height: 4),
                                          Row(
                                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                            children: [
                                              Text('Absence Deductions:', style: TextStyle(color: cc.textMuted, fontSize: 11)),
                                              Text('- PKR ${NumberFormat('#,###').format(absenceDeductions)}', style: TextStyle(color: cc.danger, fontSize: 11, fontWeight: FontWeight.bold)),
                                            ],
                                          ),
                                        ],
                                        if (otherDed > 0) ...[
                                          const SizedBox(height: 4),
                                          Row(
                                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                            children: [
                                              Text(otherDeductionsType == 'loan' ? 'Loan Deduction:' : (otherDeductionsType == 'security' ? 'Security Deduction:' : 'Other Deductions:'), style: TextStyle(color: cc.textMuted, fontSize: 11)),
                                              Text('- PKR ${NumberFormat('#,###').format(otherDed)}', style: TextStyle(color: cc.danger, fontSize: 11, fontWeight: FontWeight.bold)),
                                            ],
                                          ),
                                        ],
                                        if ((double.tryParse(securityCtrl.text) ?? 0) > 0) ...[
                                          const SizedBox(height: 4),
                                          Row(
                                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                            children: [
                                              Text('Salary Security:', style: TextStyle(color: cc.textMuted, fontSize: 11)),
                                              Text('- PKR ${NumberFormat('#,###').format(double.tryParse(securityCtrl.text) ?? 0)}', style: TextStyle(color: cc.danger, fontSize: 11, fontWeight: FontWeight.bold)),
                                            ],
                                          ),
                                        ],
                                        if (arrs > 0) ...[
                                          const SizedBox(height: 4),
                                          Row(
                                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                            children: [
                                              Text('Arrears / Adjustment:', style: TextStyle(color: cc.textMuted, fontSize: 11)),
                                              Text('+ PKR ${NumberFormat('#,###').format(arrs)}', style: TextStyle(color: cc.success, fontSize: 11, fontWeight: FontWeight.bold)),
                                            ],
                                          ),
                                        ],
                                        if (otBonus > 0) ...[
                                          const SizedBox(height: 4),
                                          Row(
                                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                            children: [
                                              Text('OT & Holiday Bonus:', style: TextStyle(color: cc.textMuted, fontSize: 11)),
                                              Text('+ PKR ${NumberFormat('#,###').format(otBonus)}', style: TextStyle(color: cc.success, fontSize: 11, fontWeight: FontWeight.bold)),
                                            ],
                                          ),
                                        ],
                                        const SizedBox(height: 8),
                                        Divider(color: cc.border, height: 1),
                                        const SizedBox(height: 8),
                                        Row(
                                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                          children: [
                                            Text('Net Disbursed Amount:', style: TextStyle(color: cc.textPrimary, fontSize: 12, fontWeight: FontWeight.bold)),
                                            Text('PKR ${NumberFormat('#,###').format(netPaid)}', style: TextStyle(color: cc.success, fontSize: 14, fontWeight: FontWeight.bold)),
                                          ],
                                        ),
                                      ],
                                    ),
                                  ),
                                  if (!paidCheck.cloudChecked) ...[
                                    const SizedBox(height: 10),
                                    Row(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Icon(Icons.wifi_off_rounded, size: 16, color: cc.warning),
                                        const SizedBox(width: 6),
                                        Expanded(
                                          child: Text(
                                            'Other PCs could not be checked (no internet). Only this PC\'s records were checked. Make sure nobody else is paying this salary.',
                                            style: TextStyle(color: cc.warning, fontSize: 11, fontWeight: FontWeight.w600),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ],
                                ],
                              ),
                              actions: [
                                TextButton(
                                  onPressed: () => Navigator.pop(confirmCtx, false),
                                  child: const Text('Cancel'),
                                ),
                                FilledButton(
                                  style: FilledButton.styleFrom(backgroundColor: cc.success, foregroundColor: cc.onBrand),
                                  onPressed: () => Navigator.pop(confirmCtx, true),
                                  child: const Text('Confirm & Disburse', style: TextStyle(fontWeight: FontWeight.bold)),
                                ),
                              ],
                            );
                          },
                        );

                        if (confirm != true) return;

                        try {
                          final curUser = LocalStorageService.getActiveUsername();

                          final ledgerData = {
                            'employeeId': employeeId,
                            'employeeName': employeeName,
                            'type': 'payout',
                            'amount': netPaid,
                            'monthKey': widget.monthKey,
                            'date': DateTime.now().toIso8601String(),
                            'advanceDeductions': otherDeductionsType == 'loan' ? otherDed : 0.0,
                            'absenceDeductions': absenceDeductions,
                            'holidayBonus': otBonus,
                            'holidayWorkedDays': holidayWorkedDays,
                            'sundayOvertimeDays': sundayOvertimeDays,
                            'sundayOvertimeBonus': 0.0,
                            'baseSalaryWeighted': baseSalaryWeighted,
                            'baseSalaryEarned': baseSalaryEarned,
                            'otherDeductions': otherDed,
                            'otherDeductionsType': otherDeductionsType,
                            'securityDeduction': double.tryParse(securityCtrl.text) ?? 0.0,
                            'advanceAdded': 0.0,
                            'paymentMethod': paymentMethod,
                            'accountCode': selectedAccountCode,
                            'note': noteCtrl.text.trim().isNotEmpty ? noteCtrl.text.trim() : 'Monthly salary processed.',
                          };

                          final payoutId = await FinanceLocalStorage.saveLedgerEntry(
                            branchId: widget.branchId,
                            data: ledgerData,
                            performedBy: curUser,
                          );
                          final savedPayout = FinanceLocalStorage.salaryLedgerBox.get(payoutId);
                          final payoutToken = savedPayout is Map ? savedPayout['paymentToken']?.toString() : null;
                          // First security collected: fix the target at today's salary.
                          final secTaken = double.tryParse(securityCtrl.text) ?? 0.0;
                          if (secTaken > 0 && ((emp?['securityTarget'] as num?) ?? 0) <= 0) {
                            await FinanceLocalStorage.setEmployeeFields(employeeId, {
                              'securityTarget': SalarySecurity.targetOf(emp),
                              'securityStartedAt': DateTime.now().toIso8601String(),
                            });
                          }
                          // Repayments taken from this salary are dated in the payroll
                          // month (last day, or today for the running month).
                          final monthEnd = DateTime(int.parse(widget.monthKey.substring(0, 4)), int.parse(widget.monthKey.substring(5, 7)) + 1, 0);
                          final repayDate = monthEnd.isAfter(DateTime.now()) ? DateTime.now() : monthEnd;

                          // Auto-apply loan repayment if type is loan and amount > 0
                          if (otherDeductionsType == 'loan' && otherDed > 0) {
                            double remainingToDeduct = otherDed;
                            for (final loan in activeLoans) {
                              if (remainingToDeduct <= 0.01) break;
                              final balance = FinanceLoansStorage.getLoanBalance(loan);
                              final deductFromThis = remainingToDeduct.clamp(0.0, balance);
                              if (deductFromThis > 0) {
                                await FinanceLoansStorage.recordPayment(
                                  loanId: loan['id'],
                                  amount: deductFromThis,
                                  note: 'Salary Deduction for Period ${widget.monthKey}',
                                  performedBy: curUser,
                                  date: repayDate,
                                  source: 'payroll',
                                  payoutId: payoutId,
                                  payoutToken: payoutToken,
                                );
                                remainingToDeduct -= deductFromThis;
                              }
                            }
                          }

                          if (sheetCtx.mounted) {
                            Navigator.pop(sheetCtx);
                            showCustomSnackBar(context, 'Salary processed successfully for $employeeName. Net Paid: PKR ${NumberFormat('#,###').format(netPaid)}');
                          }
                        } on PayoutAlreadyPaidException catch (e) {
                          if (sheetCtx.mounted) await _showAlreadyPaidDialog(sheetCtx, e.message);
                        } catch (e) {
                          showCustomSnackBar(sheetCtx, 'Failed: $e', error: true);
                        }
                      },

                      child: Text(checkingPaid ? 'Checking other PCs…' : 'Disburse Payout', style: const TextStyle(fontWeight: FontWeight.bold)),
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildCalculationRow(String label, double amount, bool isDeduction, GComfortColors c) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4.0),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: TextStyle(color: c.textSecondary, fontSize: 12)),
          Text(
            '${isDeduction ? "-" : ""} PKR ${NumberFormat('#,###').format(amount)}',
            style: TextStyle(color: isDeduction ? c.danger : c.textPrimary, fontSize: 13, fontWeight: FontWeight.bold),
          ),
        ],
      ),
    );
  }
}
