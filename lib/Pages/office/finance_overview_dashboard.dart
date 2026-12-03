// lib/pages/office/finance_overview_dashboard.dart
//
// Treasury overview on the Office ERP kit (2026-12-02): slim stat strip, the
// month's inflow / outflow bars, org bank accounts and the recent journal
// table. Colours come only from the user's app theme (`context.comfort`).
// Every figure is read exactly as before from
// FinanceLedgerStorage.getDashboardMetrics / getOrgBankAccounts /
// getAllJournalEntries in _loadDashboardData (unchanged).

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart' hide AppToast;
import 'package:intl/intl.dart';
import '../../services/finance_ledger_storage.dart';
import '../../widgets/bank_logo_widget.dart';
import '../../widgets/erp/office_erp.dart';
import 'shared_finance_components.dart';

class FinanceOverviewDashboard extends StatefulWidget {
  final String branchId;
  final String userRole;
  final Function(int tabIndex) onNavigateToTab;
  final VoidCallback onOpenBankAccounts;

  const FinanceOverviewDashboard({
    super.key,
    required this.branchId,
    required this.userRole,
    required this.onNavigateToTab,
    required this.onOpenBankAccounts,
  });

  @override
  State<FinanceOverviewDashboard> createState() => _FinanceOverviewDashboardState();
}

class _FinanceOverviewDashboardState extends State<FinanceOverviewDashboard> {
  String _selectedMonth = DateFormat('yyyy-MM').format(DateTime.now());

  List<OrgBankAccount> _orgAccounts = [];
  Map<String, int> _accountBalancesPaisa = {};
  double _totalBankBalance = 0.0;
  double _cashOnHand = 0.0;
  double _loansReceivable = 0.0;
  double _monthInflow = 0.0;
  double _monthOutflow = 0.0;
  List<JournalEntry> _recentEntries = [];
  bool _isLoading = true;

  StreamSubscription? _journalSub;
  StreamSubscription? _bankAccountsSub;
  Timer? _debounceTimer;

  String _fmtCurrency(double amt) {
    return NumberFormat.currency(symbol: 'PKR ', decimalDigits: 0).format(amt);
  }

  @override
  void initState() {
    super.initState();
    _loadDashboardData();
    _journalSub = FinanceLedgerStorage.journalBox.watch().listen((_) => _debouncedReload());
    _bankAccountsSub = FinanceLedgerStorage.bankAccountsBox.watch().listen((_) => _debouncedReload());
  }

  @override
  void didUpdateWidget(FinanceOverviewDashboard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.branchId != widget.branchId) {
      _loadDashboardData();
    }
  }

  @override
  void dispose() {
    _debounceTimer?.cancel();
    _journalSub?.cancel();
    _bankAccountsSub?.cancel();
    super.dispose();
  }

  void _debouncedReload() {
    _debounceTimer?.cancel();
    _debounceTimer = Timer(const Duration(milliseconds: 300), () {
      if (mounted) _loadDashboardData();
    });
  }

  void _loadDashboardData() {
    final orgAccounts = FinanceLedgerStorage.getOrgBankAccounts();
    final metrics = FinanceLedgerStorage.getDashboardMetrics(
      monthKey: _selectedMonth,
      branchId: widget.branchId,
    );
    final balances = (metrics['balances'] as Map<String, int>?) ?? <String, int>{};

    double totalBank = 0.0;
    double cash = 0.0;
    for (final acc in orgAccounts) {
      final balPaisa = balances[acc.accountCode] ?? 0;
      final balPkr = balPaisa / 100.0;
      if (acc.accountCode == '1030') {
        cash += balPkr;
      } else {
        totalBank += balPkr;
      }
    }

    final loansPaisa = balances['1040'] ?? 0;
    final loans = loansPaisa / 100.0;

    final monthInflow = ((metrics['monthInflowPaisa'] as int? ?? 0) / 100.0);
    final monthOutflow = ((metrics['monthOutflowPaisa'] as int? ?? 0) / 100.0);

    final recent = FinanceLedgerStorage.getAllJournalEntries(
      branchId: widget.branchId,
      limit: 10,
    );

    if (mounted) {
      setState(() {
        _orgAccounts = orgAccounts;
        _accountBalancesPaisa = balances;
        _totalBankBalance = totalBank;
        _cashOnHand = cash;
        _loansReceivable = loans;
        _monthInflow = monthInflow;
        _monthOutflow = monthOutflow;
        _recentEntries = recent;
        _isLoading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    if (_isLoading) {
      return Scaffold(
        backgroundColor: c.background,
        body: Center(child: CircularProgressIndicator(color: c.brand)),
      );
    }

    final stats = OfficeErpStatStrip([
      OfficeErpStat(
        label: 'Total Bank Balance',
        value: _fmtCurrency(_totalBankBalance),
        caption: '${_orgAccounts.where((a) => a.accountCode != '1030').length} Active Bank Accounts',
        icon: GIcons.bank,
        color: c.info,
        onTap: () => widget.onNavigateToTab(6), // Reports / Reconcile
      ),
      OfficeErpStat(
        label: 'Cash in Hand (Petty)',
        value: _fmtCurrency(_cashOnHand),
        caption: 'Petty Cash Fund (COA: 1030)',
        icon: GIcons.money,
        color: c.success,
        onTap: () => widget.onNavigateToTab(4), // Expenses
      ),
      OfficeErpStat(
        label: 'This Month Outflow',
        value: _fmtCurrency(_monthOutflow),
        caption: 'Payroll & Operating Expenses ($_selectedMonth)',
        icon: GIcons.trendDown,
        color: c.danger,
        onTap: () => widget.onNavigateToTab(4), // Expenses
      ),
      OfficeErpStat(
        label: 'Loans Receivable',
        value: _fmtCurrency(_loansReceivable),
        caption: 'Active Staff Advances (COA: 1040)',
        icon: GIcons.salary,
        color: c.warning,
        onTap: () => widget.onNavigateToTab(3), // Loans
      ),
    ]);

    // Inside the Finance page its header already carries this description and
    // the "Manage Org Accounts" button (user, 2026-12-03: no extra row above
    // the figures); on its own the page keeps both.
    final inFinanceShell = OfficeErpOuterHeader.present(context);
    return Scaffold(
      backgroundColor: c.background,
      body: OfficeErpPage(
        title: 'Treasury & Financial Overview',
        subtitle: inFinanceShell ? null : 'Live double-entry general ledger summary & org bank accounts balance',
        scroll: true,
        actions: [
          if (!inFinanceShell)
            OutlinedButton.icon(
              onPressed: widget.onOpenBankAccounts,
              icon: const Icon(GIcons.bank, size: 16),
              label: const Text('Manage Org Accounts'),
            ),
        ],
        stats: stats,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            LayoutBuilder(builder: (context, box) {
              final flow = _buildMonthFlowCard(c);
              final accounts = _buildAccountsCard(c);
              if (box.maxWidth < 900) {
                return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  flow,
                  const SizedBox(height: Gsp.sp3),
                  accounts,
                ]);
              }
              return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                SizedBox(width: 340, child: flow),
                const SizedBox(width: Gsp.sp3),
                Expanded(child: accounts),
              ]);
            }),
            const SizedBox(height: Gsp.sp3),
            _buildJournalCard(c),
          ],
        ),
      ),
    );
  }

  // Month inflow vs outflow (both already loaded above), drawn as two bars in
  // the theme's chart colours.
  Widget _buildMonthFlowCard(GComfortColors c) {
    final maxV = [_monthInflow, _monthOutflow, 1.0].reduce((a, b) => a > b ? a : b);
    Widget bar(String label, double v, Color tone) => Padding(
          padding: const EdgeInsets.only(bottom: Gsp.sp3),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              Container(width: 8, height: 8, decoration: BoxDecoration(color: tone, borderRadius: BorderRadius.circular(2))),
              const SizedBox(width: Gsp.sp2),
              Expanded(child: Text(label, style: GText.caption(c.textSecondary))),
              Text(_fmtCurrency(v),
                  style: GText.label(c.textPrimary).copyWith(fontFeatures: const [FontFeature.tabularFigures()])),
            ]),
            const SizedBox(height: Gsp.sp1),
            ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: LinearProgressIndicator(
                value: (v / maxV).clamp(0.0, 1.0),
                minHeight: 8,
                color: tone,
                backgroundColor: c.surfaceSunken,
              ),
            ),
          ]),
        );
    return OfficeErpCard(
      title: 'This month',
      subtitle: _selectedMonth,
      expand: false,
      padding: const EdgeInsets.fromLTRB(Gsp.sp4, Gsp.sp3, Gsp.sp4, 0),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        bar('Inflow', _monthInflow, c.chart1),
        bar('Outflow', _monthOutflow, c.chart2),
      ]),
    );
  }

  Widget _buildAccountsCard(GComfortColors c) {
    return OfficeErpCard(
      title: 'Foundation Bank & Treasury Accounts',
      expand: false,
      actions: [
        TextButton(
          onPressed: widget.onOpenBankAccounts,
          child: const Text('+ Add Account'),
        ),
      ],
      padding: const EdgeInsets.all(Gsp.sp3),
      child: _orgAccounts.isEmpty
          ? Padding(
              padding: const EdgeInsets.all(Gsp.sp4),
              child: Center(child: Text('No accounts yet.', style: GText.body2(c.textMuted))),
            )
          : GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 300,
                mainAxisExtent: 60,
                crossAxisSpacing: Gsp.sp2,
                mainAxisSpacing: Gsp.sp2,
              ),
              itemCount: _orgAccounts.length,
              itemBuilder: (context, idx) {
                final acc = _orgAccounts[idx];
                final balPaisa = _accountBalancesPaisa[acc.accountCode] ?? 0;
                final balStr = _fmtCurrency(balPaisa / 100.0);

                return Container(
                  padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2),
                  decoration: BoxDecoration(
                    color: c.surface,
                    borderRadius: OfficeErp.radius,
                    border: Border.all(color: c.border),
                  ),
                  child: Row(
                    children: [
                      BankLogoWidget(bankName: acc.bankName, size: 30),
                      const SizedBox(width: Gsp.sp3),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Text(acc.accountTitle,
                                maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.caption(c.textSecondary)),
                            Text(balStr,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: GText.body2Bold(c.textPrimary)
                                    .copyWith(fontFeatures: const [FontFeature.tabularFigures()])),
                          ],
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
    );
  }

  Widget _buildJournalCard(GComfortColors c) {
    final rows = _recentEntries;
    // A fixed height for the (at most 10) rows, so the table can sit inside
    // the scrolling page.
    final tableHeight = OfficeErp.headerHeight + (rows.isEmpty ? 3 : rows.length) * OfficeErp.rowHeight + 40;
    return OfficeErpCard(
      title: 'Recent Double-Entry Journal Feed',
      expand: false,
      actions: [
        TextButton(
          onPressed: () => widget.onNavigateToTab(6), // Reports & Audit
          child: const Text('View All Ledger Entries ➔'),
        ),
      ],
      child: SizedBox(
        height: tableHeight,
        child: OfficeErpTable<JournalEntry>(
          rows: rows,
          rowKey: (e) => e.id,
          minWidth: 760,
          pageSizes: const [10, 25],
          empty: const AppEmptyState(icon: GIcons.ledger, title: 'No journal entries posted yet.', compact: true),
          columns: [
            OfficeErpColumn(
              label: 'Source',
              flex: 4,
              sortValue: (e) => e.sourceType,
              cell: (e) => OfficeErpCell.primary(context, e.sourceType, sub: e.description),
            ),
            OfficeErpColumn(
              label: 'Department',
              flex: 2,
              hideBelow: 900,
              sortValue: (e) => e.departmentId ?? 'ADMIN',
              cell: (e) => DepartmentChip(department: e.departmentId ?? 'ADMIN'),
            ),
            OfficeErpColumn(
              label: 'Branch',
              flex: 2,
              hideBelow: 1000,
              sortValue: (e) => e.branchId,
              cell: (e) => BranchChip(branchId: e.branchId),
            ),
            OfficeErpColumn(
              label: 'Posted',
              flex: 3,
              sortValue: (e) => e.date,
              cell: (e) => OfficeErpCell.primary(context, e.date, sub: 'Posted by ${e.createdBy}'),
            ),
            OfficeErpColumn(
              label: 'Amount',
              flex: 2,
              numeric: true,
              sortValue: (e) => e.totalDebits,
              cell: (e) => Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                mainAxisSize: MainAxisSize.min,
                children: [
                  OfficeErpCell.mono(context, _fmtCurrency(e.totalDebits / 100.0)),
                  Text('Balanced Dr = Cr', style: GText.caption(c.success).copyWith(fontSize: 10)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
