// lib/pages/office/loans_tab.dart
//
// Staff loans / advances. Rebuilt 2026-12-02 on the Office ERP kit
// (lib/widgets/erp/office_erp.dart): slim control row (Issue Loan) · stat
// strip · toolbar (search, branch, department, status show/hide) · dense
// sortable table · loan record panel on the right (bottom sheet on narrow
// screens) with the statement PDF, repayment, write-off and void actions.
// Hosted by finance_page.dart, which draws the title, so this tab never draws
// its own title bar. Loan figures come from the same expressions as before
// (_loanFigures, moved unchanged out of the old detail view). Colours come
// from context.comfort only.

import 'package:gmwf/services/branch_lock.dart';
import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart' hide AppToast;
import 'package:gmwf/utils/debounced_box_listenable.dart';
import 'package:gmwf/widgets/erp/office_erp.dart';
import 'package:intl/intl.dart';
import 'package:hive_flutter/hive_flutter.dart';
import '../../services/local_storage_service.dart';
import '../../services/finance_loans_storage.dart';
import '../../services/finance_local_storage.dart';
import '../../services/finance_ledger_storage.dart';
import '../../services/permission_service.dart';

import 'finance_report_helper.dart';
import 'shared_widgets.dart';

class LoansTab extends StatefulWidget {
  final String branchId;
  final String userRole;
  final String departmentFilter;

  const LoansTab({
    super.key,
    required this.branchId,
    required this.userRole,
    this.departmentFilter = 'all',
  });

  @override
  State<LoansTab> createState() => _LoansTabState();
}

/// The figures of one loan. Same expressions as the old detail view.
typedef _LoanFigures = ({int pMinor, int paidMinor, int outstandingMinor, bool isClosed, List<Map<String, dynamic>> activePayments});

class _LoansTabState extends State<LoansTab> {
  final _searchCtrl = TextEditingController();
  String _searchQuery = '';
  String _selectedBranchFilter = 'all';
  String _selectedDeptFilter = 'all';
  String? _selectedLoanId;
  Set<String> _hiddenStatus = OfficeErpPickFilter.loadHidden('loans_status');

  bool get _isBranchScopedUser {
    final role = LocalStorageService.getActiveUserRole();
    // Branch lock (user, 2026-12-04): every non-HQ role is limited to its own branch.
    return role == 'branch manager' || role == 'supervisor' || role == 'bm' || !BranchLock.canPickOtherBranches();
  }

  @override
  void initState() {
    super.initState();
    _selectedDeptFilter = widget.departmentFilter;
    if (_isBranchScopedUser) {
      _selectedBranchFilter = BranchLock.scopeBranch(widget.branchId.isNotEmpty ? widget.branchId : 'karachi');
    }
    _searchCtrl.addListener(() {
      setState(() => _searchQuery = _searchCtrl.text.toLowerCase().trim());
    });
  }

  @override
  void didUpdateWidget(LoansTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_isBranchScopedUser) {
      _selectedBranchFilter = BranchLock.scopeBranch(widget.branchId.isNotEmpty ? widget.branchId : 'karachi');
    } else if (oldWidget.branchId != widget.branchId) {
      _selectedBranchFilter = 'all';
      _selectedDeptFilter = widget.departmentFilter;
    } else if (oldWidget.departmentFilter != widget.departmentFilter) {
      _selectedDeptFilter = widget.departmentFilter;
    }
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  String _formatPaisa(int paisa) {
    return NumberFormat.currency(symbol: 'PKR ', decimalDigits: 0).format(paisa / 100);
  }

  int _parsePaisa(String value) {
    final clean = value.replaceAll(RegExp(r'[^\d.]'), '');
    final val = double.tryParse(clean) ?? 0.0;
    return (val * 100).round();
  }

  /// Principal, paid, outstanding and closed state of one loan (moved unchanged
  /// from the old detail view; the table, the stat strip and the panel all use it).
  _LoanFigures _loanFigures(Map<String, dynamic> loan) {
    final payments = List<Map<String, dynamic>>.from(
      (loan['payments'] as List? ?? []).map((e) => Map<String, dynamic>.from(e as Map)),
    );
    final activePayments = payments.where((p) => p['isVoided'] != true).toList();
    final activeRepayments = activePayments.where((p) => p['type'] != 'topup' && p['type'] != 'loan_issue').toList();

    final pMinor = (loan['principalMinor'] as num?)?.toInt() ?? 0;
    int paidMinor = 0;
    for (final p in activeRepayments) {
      paidMinor += (p['amountMinor'] as num?)?.toInt() ?? 0;
    }
    final outstandingMinor = (pMinor - paidMinor).clamp(0, 9999999999);
    final isClosed = loan['status'] == 'closed' || outstandingMinor <= 0;
    return (pMinor: pMinor, paidMinor: paidMinor, outstandingMinor: outstandingMinor, isClosed: isClosed, activePayments: activePayments);
  }

  /// The list's own closed rule (unchanged): only the stored status.
  static bool _listClosed(Map<String, dynamic> loan) => loan['status'] == 'closed';

  static String _issuedText(Map<String, dynamic> loan) {
    final raw = loan['dateIssued'];
    final d = raw == null ? null : DateTime.tryParse(raw.toString());
    return d == null ? '' : DateFormat('yyyy-MM-dd').format(d);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final permissionService = PermissionService();
    final loanAccess = permissionService.getLoanAccess(widget.userRole);

    final allLoans = FinanceLoansStorage.getAllLoansForBranch(widget.branchId, activeOnly: false);
    final filtered = allLoans.where((loan) {
      final name = (loan['employeeName'] ?? '').toString().toLowerCase();
      if (!name.contains(_searchQuery)) return false;

      if (_selectedBranchFilter != 'all') {
        final empId = loan['employeeId'] as String;
        final emp = FinanceLocalStorage.getEmployee(empId);
        final branchId = emp?['branchId']?.toString() ?? 'unknown';
        if (branchId != _selectedBranchFilter) return false;
      }

      if (_selectedDeptFilter != 'all') {
        final empId = loan['employeeId'] as String;
        final emp = FinanceLocalStorage.getEmployee(empId);
        final dept = emp?['department']?.toString() ?? 'Other';
        final cleanDept = dept.trim().isEmpty ? 'Other' : dept.trim();
        if (cleanDept.toLowerCase() != _selectedDeptFilter.toLowerCase()) return false;
      }
      return true;
    }).toList();

    // Status show / hide (new): Active / Closed by the list's own rule.
    var closedCount = 0;
    for (final l in filtered) {
      if (_listClosed(l)) closedCount++;
    }
    final shown = [
      for (final l in filtered)
        if (!_hiddenStatus.contains(_listClosed(l) ? 'closed' : 'active')) l,
    ];
    final figures = {for (final l in shown) l['id']?.toString() ?? '': _loanFigures(l)};
    var outstandingTotal = 0;
    for (final f in figures.values) {
      outstandingTotal += f.outstandingMinor;
    }

    final wide = OfficeErp.wide(context);
    Map<String, dynamic>? selected;
    if (_selectedLoanId != null) {
      for (final l in shown) {
        if (l['id']?.toString() == _selectedLoanId) {
          selected = l;
          break;
        }
      }
    }

    final canIssue = loanAccess == FinanceAccess.full || loanAccess == FinanceAccess.requestOnly;

    return Scaffold(
      backgroundColor: c.background,
      body: OfficeErpOuterHeader(
        child: OfficeErpPage(
          title: 'Loans',
          subtitle: 'Staff loans and advances',
          actions: [
            if (canIssue)
              FilledButton.icon(
                onPressed: () => _showIssueLoanDialog(loanAccess),
                icon: const Icon(GIcons.add, size: 16),
                label: const Text('Issue Loan'),
              ),
          ],
          stats: OfficeErpStatStrip([
            OfficeErpStat(label: 'Loans', value: '${filtered.length}', icon: GIcons.money),
            OfficeErpStat(
              label: 'Active',
              value: '${filtered.length - closedCount}',
              icon: GIcons.time,
              color: c.warning,
              onTap: () => setState(() => _hiddenStatus = {'closed'}),
            ),
            OfficeErpStat(
              label: 'Paid off / closed',
              value: '$closedCount',
              icon: GIcons.checkCircle,
              color: c.textSecondary,
              onTap: () => setState(() => _hiddenStatus = {'active'}),
            ),
            OfficeErpStat(
              label: 'Outstanding (shown loans)',
              value: _formatPaisa(outstandingTotal),
              icon: GIcons.salary,
              color: c.info,
            ),
          ]),
          child: OfficeErpMasterDetail(
            master: OfficeErpCard(
              toolbar: _buildToolbar(filtered.length - closedCount, closedCount),
              child: _buildTable(shown, figures, selected, wide, loanAccess),
            ),
            detail: (wide && selected != null)
                ? _buildLoanDetails(selected['id'].toString(), loanAccess, onClose: () => setState(() => _selectedLoanId = null))
                : null,
          ),
        ),
      ),
    );
  }

  Widget _buildToolbar(int activeCount, int closedCount) {
    final c = context.comfort;
    final allEmployees = FinanceLocalStorage.getEmployees(widget.branchId);
    final depts = allEmployees
        .map((e) => e['department']?.toString() ?? 'Other')
        .map((dept) => dept.trim().isEmpty ? 'Other' : dept.trim())
        .where((dept) => dept.isNotEmpty);
    final sortedDepts = FinanceLedgerStorage.sortDepartmentsCanonical(depts);
    final deptOptions = ['all', ...sortedDepts];

    final branchesBox = Hive.box(LocalStorageService.branchesBox);
    final branchesList = branchesBox.values.map((v) => Map<String, dynamic>.from(v as Map)).toList();
    final branchNames = {
      'all': 'All Branches',
      for (final b in branchesList)
        b['id']?.toString() ?? '': b['name']?.toString() ?? (b['id']?.toString() ?? '')
    };
    final hasBranchFilter = widget.branchId == 'all';

    String safeDeptFilter = _selectedDeptFilter;
    if (!deptOptions.contains(safeDeptFilter)) {
      final matched = deptOptions.firstWhere(
        (d) => d.toLowerCase() == safeDeptFilter.toLowerCase(),
        orElse: () => 'all',
      );
      safeDeptFilter = matched;
    }

    return OfficeErpToolbar(
      search: _searchCtrl,
      searchHint: 'Search by employee...',
      filters: [
        if (hasBranchFilter)
          _isBranchScopedUser
              ? Tooltip(
                  message: 'Your branch',
                  child: OfficeErpChip(
                    branchNames[_selectedBranchFilter] ?? _selectedBranchFilter.toUpperCase(),
                    icon: GIcons.lock,
                    color: c.brand,
                  ),
                )
              : OfficeErpFilter<String>(
                  label: 'Branch',
                  width: 180,
                  value: branchNames.containsKey(_selectedBranchFilter) ? _selectedBranchFilter : 'all',
                  options: branchNames,
                  onChanged: (val) => setState(() => _selectedBranchFilter = val),
                ),
        OfficeErpFilter<String>(
          label: 'Department',
          width: 190,
          value: safeDeptFilter,
          options: {for (final d in deptOptions) d: d == 'all' ? 'All Departments' : d},
          onChanged: (val) => setState(() => _selectedDeptFilter = val),
        ),
        OfficeErpPickFilter(
          label: 'Status',
          width: 150,
          options: const {'active': 'Active', 'closed': 'Paid off / closed'},
          counts: {'active': activeCount, 'closed': closedCount},
          hidden: _hiddenStatus,
          storageKey: 'loans_status',
          onChanged: (v) => setState(() => _hiddenStatus = v),
        ),
      ],
    );
  }

  Widget _statusChip(Map<String, dynamic> loan) {
    final c = context.comfort;
    return _listClosed(loan)
        ? OfficeErpChip('Paid off / closed', color: c.textSecondary, icon: GIcons.checkCircle)
        : OfficeErpChip('Active', color: c.success);
  }

  Widget _money(String text, {Color? color, bool strike = false}) {
    final c = context.comfort;
    return Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: GText.label(color ?? c.textPrimary).copyWith(
        fontFeatures: const [FontFeature.tabularFigures()],
        decoration: strike ? TextDecoration.lineThrough : null,
      ),
    );
  }

  Widget _buildTable(
    List<Map<String, dynamic>> rows,
    Map<String, _LoanFigures> figures,
    Map<String, dynamic>? selected,
    bool wide,
    FinanceAccess access,
  ) {
    final c = context.comfort;
    _LoanFigures f(Map<String, dynamic> l) => figures[l['id']?.toString() ?? ''] ?? _loanFigures(l);
    return OfficeErpTable<Map<String, dynamic>>(
      rows: rows,
      rowKey: (l) => l['id']?.toString() ?? '',
      selectedKey: selected?['id']?.toString(),
      minWidth: 760,
      pageSizes: const [50, 100, 200],
      empty: Center(child: Text('No loans found.', style: GText.body2(c.textMuted))),
      rowColor: (l) => _listClosed(l) ? c.surfaceSunken : null,
      onRowTap: (l) {
        final id = l['id']?.toString();
        if (id == null) return;
        if (wide) {
          setState(() => _selectedLoanId = id == _selectedLoanId ? null : id);
        } else {
          OfficeErp.showDetail(context, (sheetCtx) => _buildLoanDetails(id, access, onClose: () => Navigator.pop(sheetCtx)));
        }
      },
      columns: [
        OfficeErpColumn(
          label: 'Employee',
          flex: 4,
          sortValue: (l) => (l['employeeName'] ?? '').toString().toLowerCase(),
          cell: (l) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                (l['employeeName'] ?? 'Unknown Employee').toString(),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: GText.body2Bold(_listClosed(l) ? c.textSecondary : c.textPrimary)
                    .copyWith(decoration: _listClosed(l) ? TextDecoration.lineThrough : null),
              ),
              Text('Issued: ${_issuedText(l)}', maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.caption(c.textMuted)),
            ],
          ),
        ),
        OfficeErpColumn(
          label: 'Repayment',
          flex: 2,
          hideBelow: 900,
          sortValue: (l) => (l['repaymentType'] ?? '').toString(),
          cell: (l) => OfficeErpCell.text(context, l['repaymentType'] == 'fixed' ? 'Fixed' : 'Flexible'),
        ),
        OfficeErpColumn(
          label: 'Principal',
          flex: 2,
          numeric: true,
          sortValue: (l) => f(l).pMinor,
          cell: (l) => _money(_formatPaisa(f(l).pMinor), color: _listClosed(l) ? c.textMuted : null),
        ),
        OfficeErpColumn(
          label: 'Paid',
          flex: 2,
          numeric: true,
          hideBelow: 820,
          sortValue: (l) => f(l).paidMinor,
          cell: (l) => _money(_formatPaisa(f(l).paidMinor), color: c.textSecondary),
        ),
        OfficeErpColumn(
          label: 'Outstanding',
          flex: 2,
          numeric: true,
          sortValue: (l) => f(l).outstandingMinor,
          cell: (l) => _money(_formatPaisa(f(l).outstandingMinor), color: f(l).outstandingMinor > 0 ? c.warning : c.textMuted),
        ),
        OfficeErpColumn(
          label: 'Status',
          flex: 2,
          sortValue: (l) => _listClosed(l) ? 1 : 0,
          cell: _statusChip,
        ),
      ],
    );
  }

  /// The loan record panel. Reads the loan fresh from the box (as before) and
  /// rebuilds when the box changes, so it is current in the bottom sheet too.
  Widget _buildLoanDetails(String loanId, FinanceAccess access, {VoidCallback? onClose}) {
    return ValueListenableBuilder(
      valueListenable: DebouncedBoxListenable.shared(Hive.box(LocalStorageService.financeLoansBox)),
      builder: (context, Box box, _) {
        final c = context.comfort;
        // Reload fresh loan data from box
        final freshRaw = box.get(loanId);
        if (freshRaw == null) {
          return OfficeErpDetailPanel(
            title: 'Loan',
            onClose: onClose,
            children: [
              Padding(
                padding: const EdgeInsets.all(Gsp.sp5),
                child: Center(child: Text('Loan details unavailable.', style: GText.body2(c.textMuted))),
              ),
            ],
          );
        }
        final loan = Map<String, dynamic>.from(freshRaw);
        final fig = _loanFigures(loan);
        final pMinor = fig.pMinor;
        final paidMinor = fig.paidMinor;
        final outstandingMinor = fig.outstandingMinor;
        final isClosed = fig.isClosed;
        final activePayments = fig.activePayments;
        final canVoid = PermissionService().getLedgerVoidAccess(widget.userRole) == FinanceAccess.full;

        return OfficeErpDetailPanel(
          title: (loan['employeeName'] ?? 'Employee Details').toString(),
          subtitle: 'Repayment Type: ${loan['repaymentType'] == 'fixed' ? 'Fixed (Installments)' : 'Flexible'}',
          onClose: onClose,
          leading: Container(
            width: 36,
            height: 36,
            alignment: Alignment.center,
            decoration: BoxDecoration(color: c.brand.withValues(alpha: 0.12), borderRadius: OfficeErp.radius),
            child: Icon(Icons.credit_card_rounded, size: 18, color: c.brand),
          ),
          chips: [
            isClosed
                ? OfficeErpChip('Paid off / closed', color: c.textSecondary, icon: GIcons.checkCircle)
                : OfficeErpChip('Active', color: c.success),
          ],
          actions: [
            // Download Statement PDF Button
            OutlinedButton.icon(
              onPressed: () => FinanceReportHelper.exportLoanStatementPdf(loan),
              icon: const Icon(Icons.picture_as_pdf_rounded, size: 16),
              label: const Text('Download PDF'),
            ),
            if (!isClosed && (access == FinanceAccess.full || access == FinanceAccess.requestOnly)) ...[
              FilledButton.icon(
                onPressed: () => _showRecordRepaymentDialog(loan, outstandingMinor, access),
                icon: const Icon(Icons.payment, size: 16),
                label: const Text('Record Repayment'),
              ),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(foregroundColor: c.danger),
                onPressed: () => _showWriteOffDialog(loan),
                icon: const Icon(Icons.cancel_presentation_rounded, size: 16),
                label: const Text('Manual Close (Write-off)'),
              ),
            ],
          ],
          children: [
            // Closed loan notice
            if (isClosed)
              Container(
                margin: const EdgeInsets.only(top: Gsp.sp3),
                padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2),
                decoration: BoxDecoration(
                  color: c.success.withValues(alpha: 0.10),
                  borderRadius: OfficeErp.radius,
                  border: Border.all(color: c.success.withValues(alpha: 0.35)),
                ),
                child: Row(
                  children: [
                    Icon(Icons.check_circle_rounded, color: c.success, size: 18),
                    const SizedBox(width: Gsp.sp2),
                    Expanded(
                      child: Text(
                        'Loan fully repaid and closed — balance is 0 PKR',
                        style: GText.caption(c.textPrimary).copyWith(fontWeight: FontWeight.w600),
                      ),
                    ),
                  ],
                ),
              ),
            OfficeErpFacts(title: 'Balance', facts: [
              ('Principal', _formatPaisa(pMinor)),
              ('Total Paid', _formatPaisa(paidMinor)),
              ('Outstanding', _formatPaisa(outstandingMinor)),
            ]),
            OfficeErpFacts(title: 'Loan', facts: [
              ('Issued', _issuedText(loan)),
              ('Repayment', loan['repaymentType'] == 'fixed' ? 'Fixed (Installments)' : 'Flexible'),
              ('Reason', (loan['reason'] ?? '').toString()),
            ]),
            Padding(
              padding: const EdgeInsets.only(top: Gsp.sp4, bottom: Gsp.sp2),
              child: Text('Transaction History / Ledger'.toUpperCase(), style: GText.overline(c.textMuted)),
            ),
            if (activePayments.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: Gsp.sp4),
                child: Column(
                  children: [
                    const GEmptyIllustration(
                      GEmptyIllustrationKind.finance,
                      size: 110,
                      fallbackIcon: Icons.receipt_long_rounded,
                    ),
                    const SizedBox(height: Gsp.sp2),
                    Text('No transactions recorded yet.', style: GText.body2(c.textMuted)),
                  ],
                ),
              )
            else
              Container(
                decoration: BoxDecoration(borderRadius: OfficeErp.radius, border: Border.all(color: c.border)),
                child: Column(
                  children: [
                    for (final (i, pay) in activePayments.indexed) _paymentRow(loan, pay, first: i == 0, canVoid: canVoid),
                  ],
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _paymentRow(Map<String, dynamic> loan, Map<String, dynamic> pay, {required bool first, required bool canVoid}) {
    final c = context.comfort;
    final amt = (pay['amountMinor'] as num?)?.toInt() ?? 0;
    final date = DateTime.parse(pay['date']);
    final isTopup = pay['type'] == 'topup' || pay['type'] == 'loan_issue';
    final tone = isTopup ? c.danger : c.success;
    return Container(
      decoration: BoxDecoration(border: first ? null : Border(top: BorderSide(color: c.border))),
      padding: const EdgeInsetsDirectional.fromSTEB(Gsp.sp3, Gsp.sp2, Gsp.sp1, Gsp.sp2),
      child: Row(
        children: [
          Icon(isTopup ? Icons.arrow_upward : Icons.arrow_downward, color: tone, size: 16),
          const SizedBox(width: Gsp.sp2),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${isTopup ? "+" : "-"}${_formatPaisa(amt)}',
                  style: GText.body2Bold(isTopup ? c.danger : c.textPrimary)
                      .copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
                ),
                Text(
                  '${isTopup ? "Loan issued / Top-up" : "Repayment"} • Recorded by: ${pay['recordedBy']} on ${DateFormat('yyyy-MM-dd HH:mm').format(date)}',
                  style: GText.caption(c.textMuted),
                ),
              ],
            ),
          ),
          if (canVoid)
            TextButton.icon(
              style: TextButton.styleFrom(foregroundColor: c.danger, visualDensity: VisualDensity.compact),
              icon: const Icon(Icons.delete_outline, size: 14),
              label: const Text('Void'),
              onPressed: () => _showVoidRepaymentDialog(loan, pay),
            ),
        ],
      ),
    );
  }

  // ── Dialogs ────────────────────────────────────────────────────────────────

  void _showIssueLoanDialog(FinanceAccess access) {
    final employees = FinanceLocalStorage.getEmployees(widget.branchId);
    String? selectedEmpId;
    final principalCtrl = TextEditingController();
    final installmentCtrl = TextEditingController();
    final reasonCtrl = TextEditingController();
    String repaymentType = 'flexible';
    DateTime selectedDate = DateTime.now();

    showDialog(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(builder: (dialogCtx, setDState) {
          final isFixed = repaymentType == 'fixed';
          final c = dialogCtx.comfort;
          return AlertDialog(
            title: const Text('Issue New Loan / Advance', style: TextStyle(fontWeight: FontWeight.bold)),
            content: SingleChildScrollView(
              child: SizedBox(
                width: 450,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Select Employee', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
                    const SizedBox(height: 6),
                    Autocomplete<Map<String, dynamic>>(
                      optionsBuilder: (TextEditingValue textEditingValue) {
                        if (textEditingValue.text.isEmpty) {
                          return employees;
                        }
                        return employees.where((e) {
                          final name = (e['name'] ?? '').toString().toLowerCase();
                          return name.contains(textEditingValue.text.toLowerCase());
                        });
                      },
                      displayStringForOption: (e) => e['name']?.toString() ?? '',
                      onSelected: (e) => setDState(() => selectedEmpId = e['id'] as String?),
                      fieldViewBuilder: (context, controller, focusNode, onFieldSubmitted) {
                        return TextField(
                          controller: controller,
                          focusNode: focusNode,
                          style: const TextStyle(fontSize: 13),
                          decoration: InputDecoration(
                            border: const OutlineInputBorder(),
                            contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                            hintText: 'Search or select employee...',
                            suffixIcon: controller.text.isNotEmpty 
                                ? IconButton(
                                    icon: const Icon(Icons.clear, size: 16),
                                    onPressed: () {
                                      controller.clear();
                                      setDState(() => selectedEmpId = null);
                                    },
                                  )
                                : const Icon(Icons.arrow_drop_down, size: 20),
                          ),
                        );
                      },
                      optionsViewBuilder: (context, onSelected, options) {
                        final oc = context.comfort;
                        return Align(
                          alignment: AlignmentDirectional.topStart,
                          child: Material(
                            elevation: 4.0,
                            color: oc.surfaceRaised,
                            borderRadius: BorderRadius.circular(8),
                            child: Container(
                              width: 418,
                              constraints: const BoxConstraints(maxHeight: 200),
                              decoration: BoxDecoration(
                                border: Border.all(color: oc.border),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: ListView.builder(
                                padding: EdgeInsets.zero,
                                shrinkWrap: true,
                                itemCount: options.length,
                                itemBuilder: (BuildContext context, int index) {
                                  final option = options.elementAt(index);
                                  return ListTile(
                                    dense: true,
                                    title: Text(option['name']?.toString() ?? '', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: oc.textPrimary)),
                                    subtitle: Text('${option['role'] ?? ""} • ${option['branchId'] ?? ""}', style: TextStyle(fontSize: 11, color: oc.textSecondary)),
                                    onTap: () => onSelected(option),
                                  );
                                },
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                    const SizedBox(height: 16),
                    const Text('Principal Amount (PKR)', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
                    const SizedBox(height: 6),
                    TextField(
                      controller: principalCtrl,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      decoration: const InputDecoration(border: OutlineInputBorder(), hintText: '0.00'),
                    ),
                    const SizedBox(height: 16),
                    const Text('Repayment Type', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        Radio<String>(
                          value: 'flexible',
                          groupValue: repaymentType,
                          activeColor: c.brand,
                          onChanged: (val) => setDState(() => repaymentType = val!),
                        ),
                        const Text('Flexible'),
                        const SizedBox(width: 16),
                        Radio<String>(
                          value: 'fixed',
                          groupValue: repaymentType,
                          activeColor: c.brand,
                          onChanged: (val) => setDState(() => repaymentType = val!),
                        ),
                        const Text('Fixed Installments'),
                      ],
                    ),
                    if (isFixed) ...[
                      const SizedBox(height: 16),
                      const Text('Usual Installment Amount (PKR/month)', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
                      const SizedBox(height: 6),
                      TextField(
                        controller: installmentCtrl,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: const InputDecoration(border: OutlineInputBorder(), hintText: '0.00'),
                      ),
                    ],
                    const SizedBox(height: 16),
                    const Text('Reason / Note', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
                    const SizedBox(height: 6),
                    TextField(
                      controller: reasonCtrl,
                      decoration: const InputDecoration(border: OutlineInputBorder(), hintText: 'Reason for loan'),
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(dialogCtx), child: const Text('Cancel')),
              FilledButton(
                onPressed: () async {
                  if (selectedEmpId == null) {
                    showCustomSnackBar(context, 'Please select an employee.', error: true);
                    return;
                  }
                  final principal = _parsePaisa(principalCtrl.text);
                  if (principal <= 0) {
                    showCustomSnackBar(context, 'Please enter a valid loan principal amount.', error: true);
                    return;
                  }
                  final empRecord = employees.firstWhere((e) => e['id'] == selectedEmpId);
                  final empName = empRecord['name'] ?? 'Employee';
                  final empBranchId = empRecord['branchId']?.toString() ?? widget.branchId;

                  final isRequestOnly = access == FinanceAccess.requestOnly;

                  try {
                    if (isRequestOnly) {
                      // Append as a pending request events in settings box or send directly to syncQueue as pending approval
                      final pendingId = 'pending_loan_${DateTime.now().millisecondsSinceEpoch}';
                      await LocalStorageService.enqueueSync({
                        'type': 'request_loan_approval',
                        'branchId': empBranchId,
                        'data': {
                          'id': pendingId,
                          'employeeId': selectedEmpId,
                          'employeeName': empName,
                          'principalMinor': principal,
                          'repaymentType': repaymentType,
                          'usualInstallmentMinor': isFixed ? _parsePaisa(installmentCtrl.text) : 0,
                          'reason': reasonCtrl.text,
                          'requestedBy': LocalStorageService.getActiveUsername(),
                          'createdAt': DateTime.now().toUtc().toIso8601String(),
                        }
                      });
                      showCustomSnackBar(context, 'Loan request submitted for CEO approval.');
                    } else {
                      // Save directly
                      final loanId = await FinanceLoansStorage.createLoan(
                        branchId: empBranchId,
                        employeeId: selectedEmpId!,
                        employeeName: empName,
                        principal: principal / 100, // API expects double currently, we'll convert inside
                        repaymentType: repaymentType,
                        usualInstallment: isFixed ? _parsePaisa(installmentCtrl.text) / 100 : 0.0,
                        reason: reasonCtrl.text,
                        dateIssued: selectedDate,
                        performedBy: LocalStorageService.getActiveUsername(),
                      );
                      showCustomSnackBar(context, 'Loan successfully issued.');
                    }
                    Navigator.pop(dialogCtx);
                    setState(() {});
                  } catch (e) {
                    showCustomSnackBar(context, 'Error issuing loan: $e', error: true);
                  }
                },
                child: Text(access == FinanceAccess.requestOnly ? 'Submit Request' : 'Issue'),
              ),
            ],
          );
        });
      },
    );
  }

  void _showRecordRepaymentDialog(Map<String, dynamic> loan, int maxAmountMinor, FinanceAccess access) {
    final amountCtrl = TextEditingController();
    final noteCtrl = TextEditingController();

    showDialog(
      context: context,
      builder: (ctx) {
        final c = ctx.comfort;
        return AlertDialog(
          title: Text('Record Repayment — ${loan['employeeName']}', style: const TextStyle(fontWeight: FontWeight.bold)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Max Outstanding: ${_formatPaisa(maxAmountMinor)}', style: TextStyle(color: c.warning, fontWeight: FontWeight.bold)),
              const SizedBox(height: 16),
              const Text('Repayment Amount (PKR)', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
              const SizedBox(height: 6),
              TextField(
                controller: amountCtrl,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(border: OutlineInputBorder(), hintText: '0.00'),
              ),
              const SizedBox(height: 16),
              const Text('Note / Reference', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
              const SizedBox(height: 6),
              TextField(
                controller: noteCtrl,
                decoration: const InputDecoration(border: OutlineInputBorder(), hintText: 'Note details'),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(
              onPressed: () async {
                final amtMinor = _parsePaisa(amountCtrl.text);
                if (amtMinor <= 0) {
                  showCustomSnackBar(context, 'Please enter a valid repayment amount.', error: true);
                  return;
                }
                if (amtMinor > maxAmountMinor) {
                  showCustomSnackBar(context, 'Amount exceeds total outstanding balance.', error: true);
                  return;
                }

                final performedBy = LocalStorageService.getActiveUsername();

                try {
                  if (access == FinanceAccess.requestOnly) {
                    await LocalStorageService.enqueueSync({
                      'type': 'request_loan_repayment_approval',
                      'branchId': loan['branchId'] ?? widget.branchId,
                      'data': {
                        'id': 'pending_repay_${DateTime.now().millisecondsSinceEpoch}',
                        'loanId': loan['id'],
                        'employeeId': loan['employeeId'],
                        'employeeName': loan['employeeName'],
                        'amountMinor': amtMinor,
                        'note': noteCtrl.text,
                        'requestedBy': performedBy,
                        'createdAt': DateTime.now().toUtc().toIso8601String(),
                      }
                    });
                    showCustomSnackBar(context, 'Repayment request submitted for approval.');
                  } else {
                    await FinanceLoansStorage.recordPayment(
                      loanId: loan['id'],
                      amount: amtMinor / 100,
                      note: noteCtrl.text,
                      performedBy: performedBy,
                    );
                    showCustomSnackBar(context, 'Repayment recorded successfully.');
                  }
                  Navigator.pop(ctx);
                  setState(() {});
                } catch (e) {
                  showCustomSnackBar(context, 'Error recording repayment: $e', error: true);
                }
              },
              child: Text(access == FinanceAccess.requestOnly ? 'Submit Request' : 'Record'),
            ),
          ],
        );
      },
    );
  }

  void _showVoidRepaymentDialog(Map<String, dynamic> loan, Map<String, dynamic> payment) {
    final reasonCtrl = TextEditingController();

    showDialog(
      context: context,
      builder: (ctx) {
        final c = ctx.comfort;
        return AlertDialog(
          title: const Text('Void Repayment Entry', style: TextStyle(fontWeight: FontWeight.bold)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Amount: ${_formatPaisa((payment['amountMinor'] as num?)?.toInt() ?? 0)}', style: const TextStyle(fontWeight: FontWeight.bold)),
              const SizedBox(height: 12),
              const Text('A reason is required to void this transaction:', style: TextStyle(fontSize: 12)),
              const SizedBox(height: 6),
              TextField(
                controller: reasonCtrl,
                decoration: const InputDecoration(border: OutlineInputBorder(), hintText: 'Enter reason here...'),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: c.danger, foregroundColor: c.onBrand),
              onPressed: () async {
                final reason = reasonCtrl.text.trim();
                if (reason.isEmpty) {
                  showCustomSnackBar(context, 'Void reason is required.', error: true);
                  return;
                }

                // Check two-person rule for values above threshold (e.g. PKR 10,000)
                final amt = (payment['amountMinor'] as num?)?.toInt() ?? 0;
                final limit = 10000 * 100; // PKR 10,000 in paisa
                
                final userRole = LocalStorageService.getActiveUserRole();
                final bool isGlobalUser = userRole == 'admin' || userRole == 'hq manager' || userRole == 'manager' || userRole == 'ceo' || userRole == 'chairman';
                final isOverLimit = amt > limit && !isGlobalUser;

                final performedBy = LocalStorageService.getActiveUsername();

                try {
                  if (isOverLimit) {
                    // Queue for approval
                    await LocalStorageService.enqueueSync({
                      'type': 'request_void_repayment_approval',
                      'branchId': loan['branchId'] ?? widget.branchId,
                      'data': {
                        'id': 'pending_void_${DateTime.now().millisecondsSinceEpoch}',
                        'loanId': loan['id'],
                        'paymentId': payment['id'],
                        'amountMinor': amt,
                        'reason': reason,
                        'requestedBy': performedBy,
                        'createdAt': DateTime.now().toUtc().toIso8601String(),
                      }
                    });
                    showCustomSnackBar(context, 'Void request exceeds limit. Enqueued for CEO approval.');
                  } else {
                    await FinanceLoansStorage.voidPayment(
                      loanId: loan['id'],
                      paymentId: payment['id'],
                      performedBy: performedBy,
                      reason: reason,
                    );
                    showCustomSnackBar(context, 'Repayment successfully voided.');
                  }
                  Navigator.pop(ctx);
                  setState(() {});
                } catch (e) {
                  showCustomSnackBar(context, 'Error voiding repayment: $e', error: true);
                }
              },
              child: const Text('Confirm Void'),
            ),
          ],
        );
      },
    );
  }

  void _showWriteOffDialog(Map<String, dynamic> loan) {
    final reasonCtrl = TextEditingController();

    showDialog(
      context: context,
      builder: (ctx) {
        final c = ctx.comfort;
        return AlertDialog(
          title: const Text('Write-off / Close Loan Manually', style: TextStyle(fontWeight: FontWeight.bold)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('This action will manually close the loan and forgive the remaining balance. Approval requires Owner (CEO/Chairman) authorization.', style: TextStyle(fontSize: 12)),
              const SizedBox(height: 12),
              const Text('Reason for forgiveness:', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
              const SizedBox(height: 6),
              TextField(
                controller: reasonCtrl,
                decoration: const InputDecoration(border: OutlineInputBorder(), hintText: 'E.g., Medical relief, write-off...'),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: c.danger, foregroundColor: c.onBrand),
              onPressed: () async {
                final reason = reasonCtrl.text.trim();
                if (reason.isEmpty) {
                  showCustomSnackBar(context, 'Forgiveness reason is required.', error: true);
                  return;
                }

                final performedBy = LocalStorageService.getActiveUsername();

                try {
                  // Write-off requires Owner approval, queue as a request
                  await LocalStorageService.enqueueSync({
                    'type': 'request_loan_writeoff_approval',
                    'branchId': loan['branchId'] ?? widget.branchId,
                    'data': {
                      'id': 'pending_writeoff_${DateTime.now().millisecondsSinceEpoch}',
                      'loanId': loan['id'],
                      'employeeId': loan['employeeId'],
                      'employeeName': loan['employeeName'],
                      'reason': reason,
                      'requestedBy': performedBy,
                      'createdAt': DateTime.now().toUtc().toIso8601String(),
                    }
                  });
                  showCustomSnackBar(context, 'Write-off request submitted for CEO approval.');
                  Navigator.pop(ctx);
                  setState(() {});
                } catch (e) {
                  showCustomSnackBar(context, 'Error processing write-off: $e', error: true);
                }
              },
              child: const Text('Submit Request'),
            ),
          ],
        );
      },
    );
  }
}
