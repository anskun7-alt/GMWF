// lib/pages/office/finance_overview_dashboard.dart
//
// Finance overview (redesign 2026-12-05, user: "needs better redesign and
// smaller tagline"): four stat tiles (bank, cash, spent this month, staff
// loans), the month's money in / out with the net, the accounts, and the
// recent ledger entries with plain names ("Salary", "Loan repayment").
// Colours come only from the user's app theme (`context.comfort`).
// Look only: every figure is read exactly as before from
// FinanceLedgerStorage.getDashboardMetrics / getOrgBankAccounts /
// getAllJournalEntries in _loadDashboardData (unchanged).

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart' hide AppToast;
import 'package:intl/intl.dart';
import '../../services/branch_operations_fund.dart';
import '../../services/finance_ledger_storage.dart';
import 'branch_operations_money.dart' show BranchFundsHqCard;
import '../../widgets/bank_logo_widget.dart';
import '../../widgets/erp/office_erp.dart';
import '../../widgets/gmwf_empty_state.dart';
import '../../widgets/gmwf_loading.dart';
import '../../widgets/gmwf_pickers.dart' show GmwfDates;
import '../../widgets/gmwf_stat_tile.dart';
import 'shared_finance_components.dart';

/// Plain names for ledger codes shown on the overview (display only; the
/// stored codes are unchanged).
abstract final class FinanceOverviewLabels {
  /// "LOAN_REPAYMENT" → "Loan repayment", "PAYROLL_PAYOUT" → "Salary".
  static String source(String code) {
    final k = code.trim().toUpperCase();
    return switch (k) {
      'PAYROLL' || 'PAYROLL_PAYOUT' || 'SALARY' => 'Salary',
      'PAYROLL_VOID' => 'Salary reversed',
      'EXPENSE' => 'Expense',
      'EXPENSE_VOID' => 'Expense reversed',
      'DONATION' => 'Donation',
      'LOAN_DISBURSEMENT' => 'Loan given',
      'LOAN_REPAYMENT' => 'Loan repayment',
      'BANK_TRANSFER' => 'Bank transfer',
      'OPENING_BALANCE' => 'Opening balance',
      'ADJUSTMENT' => 'Adjustment',
      _ => _sentence(k),
    };
  }

  static IconData sourceIcon(String code) {
    final k = code.trim().toUpperCase();
    if (k.startsWith('PAYROLL') || k == 'SALARY') return GIcons.salary;
    if (k.startsWith('EXPENSE')) return GIcons.expense;
    if (k == 'DONATION') return GIcons.donation;
    if (k.startsWith('LOAN')) return GIcons.cheque;
    if (k == 'BANK_TRANSFER') return GIcons.bank;
    if (k == 'OPENING_BALANCE') return GIcons.ledger;
    return GIcons.edit;
  }

  static Color sourceTone(GComfortColors c, String code) {
    final k = code.trim().toUpperCase();
    if (k.endsWith('_VOID')) return c.textMuted;
    if (k.startsWith('PAYROLL') || k == 'SALARY') return c.info;
    if (k.startsWith('EXPENSE')) return c.danger;
    if (k == 'DONATION') return c.success;
    if (k.startsWith('LOAN')) return c.warning;
    return c.textSecondary;
  }

  /// One name per department, whatever spelling the entry carries
  /// ("ADM", "ADMIN", "Administration Staff" → "Admin").
  static String department(String? raw) {
    final k = (raw ?? '').trim().toUpperCase();
    if (k.isEmpty || k == 'ADM' || k == 'ADMIN' || k.startsWith('ADMINISTRATION')) return 'Admin';
    if (k == 'OFF' || k == 'OFFICE') return 'Office';
    if (k == 'DST' || k.startsWith('DASTERKH') || k.startsWith('DASTARKH')) return 'Dasterkhwaan';
    if (k == 'DSP' || k.startsWith('DISPENSARY')) return 'Dispensary';
    if (k == 'MDR' || k.startsWith('MADRASSA') || k.startsWith('MADRASA')) return 'Madrassa';
    if (k == 'SCH' || k.startsWith('SCHOOL')) return 'School';
    return _sentence(k);
  }

  static String _sentence(String k) {
    final words = k.replaceAll('_', ' ').trim().toLowerCase();
    if (words.isEmpty) return '—';
    return words[0].toUpperCase() + words.substring(1);
  }
}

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
  // Finance page section indexes (finance_page.dart `_sectionTitles`).
  static const int _tabLoans = 4;
  static const int _tabExpenses = 5;
  static const int _tabAudit = 6;
  static const int _tabReports = 7;

  final String _selectedMonth = DateFormat('yyyy-MM').format(DateTime.now());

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

  static final NumberFormat _pkr = NumberFormat.currency(symbol: 'PKR ', decimalDigits: 0);

  /// "PKR 9,032", and "−PKR 9,032" (a real minus sign) below zero.
  static String _money(double amt) {
    final s = _pkr.format(amt.abs());
    return amt < 0 ? '−$s' : s;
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

  String get _monthTitle {
    final d = DateTime.tryParse('$_selectedMonth-01');
    return d == null ? _selectedMonth : DateFormat('MMMM yyyy').format(d);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    if (_isLoading) {
      return Scaffold(
        backgroundColor: c.background,
        body: const GmwfLoading(
          message: 'Loading finance overview…',
          detail: 'Reading accounts and ledger entries on this PC',
        ),
      );
    }

    final bankCount = _orgAccounts.where((a) => a.accountCode != '1030').length;
    final stats = GmwfStatTileRow(tiles: [
      GmwfStatTile(
        icon: GIcons.bank,
        tone: c.info,
        value: _money(_totalBankBalance),
        valueColor: _totalBankBalance < 0 ? c.danger : null,
        label: 'Bank balance',
        hint: bankCount == 1 ? '1 account' : '$bankCount accounts',
        onTap: () => widget.onNavigateToTab(_tabReports),
      ),
      GmwfStatTile(
        icon: GIcons.money,
        tone: c.success,
        value: _money(_cashOnHand),
        valueColor: _cashOnHand < 0 ? c.danger : null,
        label: 'Cash in hand',
        hint: 'Petty cash',
        onTap: () => widget.onNavigateToTab(_tabExpenses),
      ),
      GmwfStatTile(
        icon: GIcons.trendDown,
        tone: c.danger,
        value: _money(_monthOutflow),
        label: 'Spent this month',
        hint: 'Salary + expenses',
        onTap: () => widget.onNavigateToTab(_tabExpenses),
      ),
      GmwfStatTile(
        icon: GIcons.cheque,
        tone: c.warning,
        value: _money(_loansReceivable),
        valueColor: _loansReceivable < 0 ? c.danger : null,
        label: 'Staff loans out',
        hint: 'Owed by staff',
        onTap: () => widget.onNavigateToTab(_tabLoans),
      ),
    ]);

    // Inside the Finance page its header already carries the tabs, filters and
    // "Manage accounts"; on its own the page keeps a short title and button.
    final inFinanceShell = OfficeErpOuterHeader.present(context);
    return Scaffold(
      backgroundColor: c.background,
      body: OfficeErpPage(
        title: 'Finance overview',
        subtitle: inFinanceShell ? null : 'Bank, cash and ledger at a glance',
        scroll: true,
        actions: [
          if (!inFinanceShell)
            OutlinedButton.icon(
              onPressed: widget.onOpenBankAccounts,
              icon: const Icon(GIcons.bank, size: 16),
              label: const Text('Manage accounts'),
            ),
        ],
        stats: stats,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            LayoutBuilder(builder: (context, box) {
              final flow = _buildMonthFlowCard(c);
              final stacked = box.maxWidth < 900;
              final accounts = _buildAccountsCard(c, stacked ? box.maxWidth : box.maxWidth - 360 - Gsp.sp3);
              if (stacked) {
                return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  flow,
                  const SizedBox(height: Gsp.sp3),
                  accounts,
                ]);
              }
              return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                SizedBox(width: 360, child: flow),
                const SizedBox(width: Gsp.sp3),
                Expanded(child: accounts),
              ]);
            }),
            // HQ gives each branch its monthly operations money (user, 2026-12-09).
            if (BranchOperationsFund.canSet(widget.userRole)) ...[
              const SizedBox(height: Gsp.sp3),
              const BranchFundsHqCard(),
            ],
            const SizedBox(height: Gsp.sp3),
            _buildJournalCard(c),
          ],
        ),
      ),
    );
  }

  // ── Section frame: icon tile, title, short line, optional action ──────────
  Widget _section(
    GComfortColors c, {
    required IconData icon,
    required Color tone,
    required String title,
    String? subtitle,
    Widget? action,
    required Widget child,
    EdgeInsetsGeometry padding = const EdgeInsets.all(Gsp.sp4),
  }) {
    return Container(
      decoration: BoxDecoration(color: c.surface, borderRadius: OfficeErp.radius, border: Border.all(color: c.border)),
      clipBehavior: Clip.antiAlias,
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(Gsp.sp4, Gsp.sp3, Gsp.sp3, Gsp.sp3),
          child: Row(children: [
            GModuleTile(icon: icon, color: tone, size: 30),
            const SizedBox(width: Gsp.sp3),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.body1Bold(c.textPrimary)),
                if (subtitle != null)
                  Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.caption(c.textMuted)),
              ]),
            ),
            if (action != null) ...[const SizedBox(width: Gsp.sp2), action],
          ]),
        ),
        Divider(height: 1, color: c.border),
        // Phones: a little less air inside every section.
        Padding(
          padding: MediaQuery.sizeOf(context).width < 600 ? const EdgeInsets.all(Gsp.sp3) : padding,
          child: child,
        ),
      ]),
    );
  }

  // ── This month: money in vs money out, and the net ────────────────────────
  Widget _buildMonthFlowCard(GComfortColors c) {
    final maxV = [_monthInflow, _monthOutflow, 1.0].reduce((a, b) => a > b ? a : b);
    final net = _monthInflow - _monthOutflow;
    final netTone = net < 0 ? c.danger : (net > 0 ? c.success : c.textSecondary);

    Widget bar(String label, IconData icon, double v, Color tone) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(children: [
              Icon(icon, size: 16, color: tone),
              const SizedBox(width: Gsp.sp2),
              Expanded(
                child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.body2(c.textSecondary)),
              ),
              const SizedBox(width: Gsp.sp2),
              Text(_money(v),
                  style: GText.body2Bold(c.textPrimary).copyWith(fontFeatures: const [FontFeature.tabularFigures()])),
            ]),
            const SizedBox(height: Gsp.sp2 - 2),
            ClipRRect(
              borderRadius: BorderRadius.circular(5),
              child: LinearProgressIndicator(
                value: (v / maxV).clamp(0.0, 1.0),
                minHeight: 10,
                color: tone,
                backgroundColor: c.surfaceSunken,
              ),
            ),
          ],
        );

    final nothingYet = _monthInflow == 0 && _monthOutflow == 0;
    return _section(
      c,
      icon: GIcons.calendar,
      tone: c.brand,
      title: 'This month',
      subtitle: _monthTitle,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        bar('Money in', GIcons.trendUp, _monthInflow, c.success),
        SizedBox(height: MediaQuery.sizeOf(context).width < 600 ? Gsp.sp3 : Gsp.sp4),
        bar('Money out', GIcons.trendDown, _monthOutflow, c.danger),
        SizedBox(height: MediaQuery.sizeOf(context).width < 600 ? Gsp.sp3 : Gsp.sp4),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2 + 2),
          decoration: BoxDecoration(
            color: netTone.withValues(alpha: 0.10),
            borderRadius: OfficeErp.radius,
            border: Border.all(color: netTone.withValues(alpha: 0.30)),
          ),
          child: Row(children: [
            Icon(net < 0 ? GIcons.trendDown : GIcons.trendUp, size: 16, color: netTone),
            const SizedBox(width: Gsp.sp2),
            Expanded(
              child: Text(nothingYet ? 'Nothing posted yet' : (net < 0 ? 'More out than in' : 'Net'),
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.body2(c.textSecondary)),
            ),
            const SizedBox(width: Gsp.sp2),
            Text('Net: ${_money(net)}',
                style: GText.body2Bold(netTone).copyWith(fontFeatures: const [FontFeature.tabularFigures()])),
          ]),
        ),
      ]),
    );
  }

  // ── Accounts ──────────────────────────────────────────────────────────────
  Widget _buildAccountsCard(GComfortColors c, double width) {
    final addButton = OutlinedButton.icon(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(0, 34),
        padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3),
        visualDensity: VisualDensity.compact,
      ),
      onPressed: widget.onOpenBankAccounts,
      icon: const Icon(GIcons.add, size: 16),
      label: const Text('Add account'),
    );
    return _section(
      c,
      icon: GIcons.bank,
      tone: c.info,
      title: 'Accounts',
      subtitle: _orgAccounts.length == 1 ? '1 account' : '${_orgAccounts.length} accounts',
      action: addButton,
      padding: const EdgeInsets.all(Gsp.sp3),
      child: _orgAccounts.isEmpty
          ? GmwfEmptyState(
              illustration: GEmptyIllustrationKind.finance,
              title: 'No accounts yet',
              message: 'Add the bank and cash accounts to see their balances here.',
              compact: true,
              action: FilledButton.icon(
                onPressed: widget.onOpenBankAccounts,
                icon: const Icon(GIcons.add, size: 16),
                label: const Text('Add account'),
              ),
            )
          : GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              // One account per row on phones, then as many ~300 px tiles as fit.
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: ((width - Gsp.sp3 * 2) / 330).floor().clamp(1, 4),
                mainAxisExtent: 64,
                crossAxisSpacing: Gsp.sp2,
                mainAxisSpacing: Gsp.sp2,
              ),
              itemCount: _orgAccounts.length,
              itemBuilder: (context, idx) => _accountTile(c, _orgAccounts[idx]),
            ),
    );
  }

  Widget _accountTile(GComfortColors c, OrgBankAccount acc) {
    final bal = (_accountBalancesPaisa[acc.accountCode] ?? 0) / 100.0;
    final isCash = acc.accountCode == '1030' || acc.bankName.trim().toLowerCase() == 'cash';
    final hasLogo = BankLogoWidget.getAssetForBank(acc.bankName) != null;
    final kind = isCash ? 'Cash' : acc.bankName;
    return Material(
      color: c.surface,
      borderRadius: OfficeErp.radius,
      child: InkWell(
        borderRadius: OfficeErp.radius,
        onTap: widget.onOpenBankAccounts,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2),
          decoration: BoxDecoration(
            borderRadius: OfficeErp.radius,
            border: Border.all(color: bal < 0 ? c.danger.withValues(alpha: 0.45) : c.border),
          ),
          child: Row(
            children: [
              if (hasLogo && !isCash)
                Container(
                  width: 38,
                  height: 38,
                  padding: const EdgeInsets.all(3),
                  decoration: BoxDecoration(
                    color: c.surfaceSunken,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: c.border),
                  ),
                  child: BankLogoWidget(bankName: acc.bankName, size: 30),
                )
              else
                GModuleTile(icon: isCash ? GIcons.money : GIcons.bank, color: isCash ? c.success : c.info, size: 38),
              const SizedBox(width: Gsp.sp3),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(acc.accountTitle,
                        maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.body2Bold(c.textPrimary)),
                    Text(kind, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.caption(c.textMuted)),
                  ],
                ),
              ),
              const SizedBox(width: Gsp.sp2),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 130),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: AlignmentDirectional.centerEnd,
                  child: Text(
                    _money(bal),
                    style: GText.body2Bold(bal < 0 ? c.danger : c.textPrimary)
                        .copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ── Recent ledger entries ─────────────────────────────────────────────────
  String _dmy(String ymd) {
    final d = DateTime.tryParse(ymd);
    return d == null ? ymd : GmwfDates.dmy(d);
  }

  Widget _sourceChip(GComfortColors c, String code) {
    final tone = FinanceOverviewLabels.sourceTone(c, code);
    return OfficeErpChip(FinanceOverviewLabels.source(code), color: tone, icon: FinanceOverviewLabels.sourceIcon(code));
  }

  Widget _deptChip(String? raw) {
    final name = FinanceOverviewLabels.department(raw);
    return OfficeErpChip(name, color: DepartmentChip.toneOf(context, name));
  }

  Widget _balancedChip(GComfortColors c, JournalEntry e) => e.isBalanced
      ? OfficeErpChip('Balanced', color: c.success, icon: GIcons.checkCircle)
      : OfficeErpChip('Not balanced', color: c.danger, icon: GIcons.warning);

  Widget _buildJournalCard(GComfortColors c) {
    final rows = _recentEntries;
    final viewAll = TextButton(
      onPressed: () => widget.onNavigateToTab(_tabAudit),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        const Text('View all entries'),
        const SizedBox(width: Gsp.sp1),
        Icon(GIcons.forward, size: 16, color: c.brand),
      ]),
    );

    return LayoutBuilder(builder: (context, box) {
      final phone = box.maxWidth < 640;
      final Widget body;
      if (rows.isEmpty) {
        body = const Padding(
          padding: EdgeInsets.symmetric(vertical: Gsp.sp3),
          child: GmwfEmptyState(
            illustration: GEmptyIllustrationKind.finance,
            title: 'No entries yet',
            message: 'Salaries, expenses and loans show here once they are posted.',
            compact: true,
          ),
        );
      } else if (phone) {
        body = Column(children: [
          for (final (i, e) in rows.indexed) ...[
            if (i > 0) Divider(height: 1, color: c.border),
            _entryListRow(c, e),
          ],
        ]);
      } else {
        // A fixed height for the (at most 10) rows, so the table can sit inside
        // the scrolling page.
        const rowH = 54.0;
        body = SizedBox(
          height: OfficeErp.headerHeight + rows.length * rowH + 40,
          child: OfficeErpTable<JournalEntry>(
            rows: rows,
            rowKey: (e) => e.id,
            rowHeight: rowH,
            pageSizes: const [10, 25],
            columns: [
              OfficeErpColumn(
                label: 'Entry',
                flex: 5,
                sortValue: (e) => FinanceOverviewLabels.source(e.sourceType),
                cell: (e) => Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _sourceChip(c, e.sourceType),
                    const SizedBox(height: 3),
                    Text(e.description.isEmpty ? '—' : e.description,
                        maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.caption(c.textSecondary)),
                  ],
                ),
              ),
              OfficeErpColumn(
                label: 'Department',
                flex: 2,
                hideBelow: 900,
                sortValue: (e) => FinanceOverviewLabels.department(e.departmentId),
                cell: (e) => _deptChip(e.departmentId),
              ),
              OfficeErpColumn(
                label: 'Branch',
                flex: 2,
                hideBelow: 1000,
                sortValue: (e) => e.branchId,
                cell: (e) => BranchChip(branchId: e.branchId),
              ),
              OfficeErpColumn(
                label: 'Date',
                flex: 3,
                sortValue: (e) => e.date,
                cell: (e) => OfficeErpCell.primary(context, _dmy(e.date), sub: 'by ${e.createdBy}'),
              ),
              OfficeErpColumn(
                label: 'Amount',
                flex: 3,
                numeric: true,
                sortValue: (e) => e.totalDebits,
                cell: (e) => Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    OfficeErpCell.mono(context, _money(e.totalDebits / 100.0)),
                    const SizedBox(height: 3),
                    _balancedChip(c, e),
                  ],
                ),
              ),
            ],
          ),
        );
      }

      return _section(
        c,
        icon: GIcons.ledger,
        tone: c.brand,
        title: 'Recent entries',
        subtitle: rows.isEmpty ? null : 'Last ${rows.length} posted',
        action: viewAll,
        padding: phone || rows.isEmpty ? const EdgeInsets.symmetric(horizontal: Gsp.sp3) : EdgeInsets.zero,
        child: body,
      );
    });
  }

  /// One entry on a phone: chip + description on the left, amount + date right.
  Widget _entryListRow(GComfortColors c, JournalEntry e) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: Gsp.sp2 + 2),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Wrap(spacing: Gsp.sp1, runSpacing: Gsp.sp1, children: [
              _sourceChip(c, e.sourceType),
              _deptChip(e.departmentId),
            ]),
            const SizedBox(height: 4),
            Text(e.description.isEmpty ? '—' : e.description,
                maxLines: 2, overflow: TextOverflow.ellipsis, style: GText.caption(c.textSecondary)),
          ]),
        ),
        const SizedBox(width: Gsp.sp3),
        Column(crossAxisAlignment: CrossAxisAlignment.end, mainAxisSize: MainAxisSize.min, children: [
          OfficeErpCell.mono(context, _money(e.totalDebits / 100.0)),
          const SizedBox(height: 2),
          Text(_dmy(e.date), style: GText.caption(c.textMuted)),
          const SizedBox(height: 4),
          _balancedChip(c, e),
        ]),
      ]),
    );
  }
}
