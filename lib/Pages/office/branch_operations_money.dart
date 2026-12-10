// lib/pages/office/branch_operations_money.dart
//
// Branch money, kept simple for non-technical staff (user, 2026-12-09):
//
// * [BranchFinanceOverview] — what a Branch Manager / Supervisor sees on the
//   Finance overview: the money HQ gave the branch this month, how much is used
//   and how much is left, where it went, and the branch's last entries. Only
//   the branch's own ledger entries; never the main (HQ) accounts, their
//   balances or other branches.
// * [BranchFundsHqCard] — on HQ's Finance overview: every branch's monthly
//   money with used / left, and "Set amount".
// * [showSetBranchFundDialog] — HQ sets a branch's amount from a month on.
//
// Figures: [BranchOperationsFund] (what HQ set) and [BranchMonthSpending]
// (what the branch used, from its own entries).

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gmwf_ui/gmwf_ui.dart' hide AppToast;
import 'package:intl/intl.dart';

import '../../services/branch_month_spending.dart';
import '../../services/branch_operations_fund.dart';
import '../../services/finance_ledger_storage.dart';
import '../../services/finance_local_storage.dart';
import '../../services/local_storage_service.dart';
import '../../services/request_cloud_feed.dart';
import '../../widgets/erp/office_erp.dart';
import '../../widgets/gmwf_dialog.dart';
import '../../widgets/gmwf_empty_state.dart';
import '../../widgets/gmwf_notify.dart';
import '../../widgets/gmwf_pickers.dart' show GmwfDates;
import '../../widgets/gmwf_select.dart';
import '../../widgets/gmwf_stat_tile.dart';
import 'finance_overview_dashboard.dart' show FinanceOverviewLabels;

final NumberFormat _pkr = NumberFormat.currency(symbol: 'Rs ', decimalDigits: 0);

/// "Rs 9,032" / "−Rs 9,032".
String _rs(num rupees) {
  final s = _pkr.format(rupees.abs());
  return rupees < 0 ? '−$s' : s;
}

String _monthTitle(String month) {
  final d = DateTime.tryParse('$month-01');
  return d == null ? month : DateFormat('MMMM yyyy').format(d);
}

String _shiftMonth(String month, int by) {
  final d = DateTime.tryParse('$month-01') ?? DateTime.now();
  return BranchOperationsFund.monthKey(DateTime(d.year, d.month + by));
}

// ═══════════════════════════════════════════════════════════════════════════
// Branch view
// ═══════════════════════════════════════════════════════════════════════════

class BranchFinanceOverview extends StatefulWidget {
  final String branchId;

  /// Opens another Finance section (5 = Expenses, 3 = Payroll, 4 = Loans).
  final void Function(int tabIndex) onNavigateToTab;

  const BranchFinanceOverview({super.key, required this.branchId, required this.onNavigateToTab});

  @override
  State<BranchFinanceOverview> createState() => _BranchFinanceOverviewState();
}

class _BranchFinanceOverviewState extends State<BranchFinanceOverview> {
  static const int _tabPayroll = 3;
  static const int _tabLoans = 4;
  static const int _tabExpenses = 5;

  String _month = BranchOperationsFund.monthKey(DateTime.now());
  StreamSubscription? _journalSub;
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    BranchOperationsFund.revision.addListener(_changed);
    _journalSub = FinanceLedgerStorage.journalBox.watch().listen((_) {
      _debounce?.cancel();
      _debounce = Timer(const Duration(milliseconds: 300), _changed);
    });
    unawaited(BranchOperationsFund.refresh());
  }

  @override
  void dispose() {
    BranchOperationsFund.revision.removeListener(_changed);
    _journalSub?.cancel();
    _debounce?.cancel();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  bool get _isThisMonth => _month == BranchOperationsFund.monthKey(DateTime.now());

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final branchName = FinanceLocalStorage.getBranchName(widget.branchId);
    final fund = BranchOperationsFund.forMonth(widget.branchId, _month);
    final spent = BranchMonthSpending.forBranch(widget.branchId, _month);
    final given = fund?.amount;
    final used = spent.usedPaisa / 100.0;
    final left = given == null ? null : given - used;
    final recent = FinanceLedgerStorage.getAllJournalEntries(branchId: widget.branchId)
        .where((e) => BranchMonthSpending.isOwnBranch(e.branchId, widget.branchId))
        .take(8)
        .toList();

    final stats = GmwfStatTileRow(tiles: [
      GmwfStatTile(
        icon: GIcons.money,
        tone: c.brand,
        value: given == null ? 'Not set' : _rs(given),
        label: 'Given by HQ',
        hint: _monthTitle(_month),
      ),
      GmwfStatTile(
        icon: GIcons.trendDown,
        tone: c.warning,
        value: _rs(used),
        label: 'Used',
        hint: 'Salaries, expenses, loans',
      ),
      GmwfStatTile(
        icon: left != null && left < 0 ? GIcons.warning : GIcons.checkCircle,
        tone: left != null && left < 0 ? c.danger : c.success,
        value: left == null ? '—' : _rs(left),
        valueColor: left != null && left < 0 ? c.danger : null,
        label: left != null && left < 0 ? 'Over by' : 'Left',
        hint: left == null ? 'HQ has not set an amount' : (_isThisMonth ? 'For the rest of the month' : 'At month end'),
      ),
    ]);

    return Scaffold(
      backgroundColor: c.background,
      body: OfficeErpPage(
        title: 'Finance overview',
        subtitle: OfficeErpOuterHeader.present(context) ? null : '$branchName branch money',
        scroll: true,
        stats: stats,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _monthCard(c, branchName, given, used, left),
          const SizedBox(height: Gsp.sp3),
          LayoutBuilder(builder: (context, box) {
            final where = _whereItWent(c, spent);
            final entries = _lastEntries(c, recent);
            if (box.maxWidth < 900) {
              return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                where,
                const SizedBox(height: Gsp.sp3),
                entries,
              ]);
            }
            return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(child: where),
              const SizedBox(width: Gsp.sp3),
              Expanded(child: entries),
            ]);
          }),
        ]),
      ),
    );
  }

  Widget _card(GComfortColors c, {required IconData icon, required Color tone, required String title, String? subtitle, Widget? action, required Widget child}) {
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
                  Text(subtitle, maxLines: 2, overflow: TextOverflow.ellipsis, style: GText.caption(c.textMuted)),
              ]),
            ),
            if (action != null) ...[const SizedBox(width: Gsp.sp2), action],
          ]),
        ),
        Divider(height: 1, color: c.border),
        Padding(padding: const EdgeInsets.all(Gsp.sp4), child: child),
      ]),
    );
  }

  /// Month picker (◀ December 2026 ▶) + one bar: used out of given.
  Widget _monthCard(GComfortColors c, String branchName, int? given, double used, double? left) {
    final monthSwitch = Row(mainAxisSize: MainAxisSize.min, children: [
      IconButton(
        tooltip: 'Previous month',
        onPressed: () => setState(() => _month = _shiftMonth(_month, -1)),
        icon: const Icon(GIcons.back, size: 18),
      ),
      Text(_monthTitle(_month), style: GText.body2Bold(c.textPrimary)),
      IconButton(
        tooltip: 'Next month',
        onPressed: _isThisMonth ? null : () => setState(() => _month = _shiftMonth(_month, 1)),
        icon: const Icon(GIcons.forward, size: 18),
      ),
    ]);

    final Widget body;
    if (given == null) {
      body = Row(children: [
        Icon(GIcons.info, size: 18, color: c.info),
        const SizedBox(width: Gsp.sp2),
        Expanded(
          child: Text(
            'HQ has not set the monthly money for $branchName yet. What the branch used is still shown below.',
            style: GText.body2(c.textSecondary),
          ),
        ),
      ]);
    } else {
      final share = given <= 0 ? (used > 0 ? 1.0 : 0.0) : (used / given);
      final over = left != null && left < 0;
      final tone = over ? c.danger : (share >= 0.85 ? c.warning : c.success);
      body = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(
            child: Text(
              over
                  ? 'More used than HQ gave this month.'
                  : '${(share * 100).clamp(0, 100).round()}% of the money is used.',
              style: GText.body2Bold(tone),
            ),
          ),
          Text('${_rs(used)} of ${_rs(given)}', style: GText.body2(c.textSecondary)),
        ]),
        const SizedBox(height: Gsp.sp2),
        ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: LinearProgressIndicator(
            value: share.clamp(0.0, 1.0),
            minHeight: 12,
            color: tone,
            backgroundColor: c.surfaceSunken,
          ),
        ),
      ]);
    }

    return _card(
      c,
      icon: GIcons.calendar,
      tone: c.brand,
      title: 'Money for the month',
      subtitle: 'Set by HQ for $branchName',
      action: monthSwitch,
      child: body,
    );
  }

  Widget _whereItWent(GComfortColors c, BranchMonthSpending s) {
    final rows = <(String, int, IconData, Color, int?)>[
      ('Salaries', s.salariesPaisa, GIcons.salary, c.info, _tabPayroll),
      for (final e in (s.expensesByWhat.entries.toList()..sort((a, b) => b.value.compareTo(a.value))))
        (e.key, e.value, GIcons.expense, c.danger, _tabExpenses),
      if (s.loansGivenPaisa != 0) ('Loans given to staff', s.loansGivenPaisa, GIcons.cheque, c.warning, _tabLoans),
    ].where((r) => r.$2 != 0).toList();
    final top = rows.fold<int>(1, (m, r) => r.$2.abs() > m ? r.$2.abs() : m);

    return _card(
      c,
      icon: GIcons.chart,
      tone: c.accent,
      title: 'Where the money went',
      subtitle: _monthTitle(_month),
      action: OutlinedButton.icon(
        style: OutlinedButton.styleFrom(minimumSize: const Size(0, 34), visualDensity: VisualDensity.compact),
        onPressed: () => widget.onNavigateToTab(_tabExpenses),
        icon: const Icon(GIcons.add, size: 16),
        label: const Text('Add expense'),
      ),
      child: rows.isEmpty
          ? const GmwfEmptyState(
              illustration: GEmptyIllustrationKind.finance,
              title: 'Nothing used yet',
              message: 'Salaries and expenses of this branch show here once they are entered.',
              compact: true,
            )
          : Column(children: [
              for (final (i, r) in rows.indexed) ...[
                if (i > 0) const SizedBox(height: Gsp.sp3),
                InkWell(
                  borderRadius: OfficeErp.radius,
                  onTap: r.$5 == null ? null : () => widget.onNavigateToTab(r.$5!),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    Row(children: [
                      Icon(r.$3, size: 16, color: r.$4),
                      const SizedBox(width: Gsp.sp2),
                      Expanded(
                        child: Text(r.$1, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.body2(c.textSecondary)),
                      ),
                      Text(_rs(r.$2 / 100.0),
                          style: GText.body2Bold(c.textPrimary).copyWith(fontFeatures: const [FontFeature.tabularFigures()])),
                    ]),
                    const SizedBox(height: 6),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: LinearProgressIndicator(
                        value: (r.$2.abs() / top).clamp(0.0, 1.0),
                        minHeight: 8,
                        color: r.$4,
                        backgroundColor: c.surfaceSunken,
                      ),
                    ),
                  ]),
                ),
              ],
            ]),
    );
  }

  Widget _lastEntries(GComfortColors c, List<JournalEntry> rows) {
    return _card(
      c,
      icon: GIcons.ledger,
      tone: c.brand,
      title: 'Last entries',
      subtitle: 'This branch only',
      child: rows.isEmpty
          ? const GmwfEmptyState(
              illustration: GEmptyIllustrationKind.finance,
              title: 'No entries yet',
              message: 'Salaries, expenses and loans of this branch show here.',
              compact: true,
            )
          : Column(children: [
              for (final (i, e) in rows.indexed) ...[
                if (i > 0) Divider(height: Gsp.sp4, color: c.border),
                Row(children: [
                  GModuleTile(
                    icon: FinanceOverviewLabels.sourceIcon(e.sourceType),
                    color: FinanceOverviewLabels.sourceTone(c, e.sourceType),
                    size: 32,
                  ),
                  const SizedBox(width: Gsp.sp3),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                      Text(FinanceOverviewLabels.source(e.sourceType), style: GText.body2Bold(c.textPrimary)),
                      if (e.description.trim().isNotEmpty)
                        Text(e.description, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.caption(c.textMuted)),
                    ]),
                  ),
                  const SizedBox(width: Gsp.sp2),
                  Column(crossAxisAlignment: CrossAxisAlignment.end, mainAxisSize: MainAxisSize.min, children: [
                    Text(_rs(e.totalDebits / 100.0),
                        style: GText.body2Bold(c.textPrimary).copyWith(fontFeatures: const [FontFeature.tabularFigures()])),
                    Text(_dmy(e.date), style: GText.caption(c.textMuted)),
                  ]),
                ]),
              ],
            ]),
    );
  }

  static String _dmy(String ymd) {
    final d = DateTime.tryParse(ymd);
    return d == null ? ymd : GmwfDates.dmy(d);
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// HQ view
// ═══════════════════════════════════════════════════════════════════════════

/// Real branches this PC knows, one per canonical id.
List<({String id, String name})> _knownBranches() {
  final seen = <String>{};
  final out = <({String id, String name})>[];
  for (final b in FinanceLocalStorage.getAllKnownBranches()) {
    final id = RequestCloudFeed.canonicalBranch(b['id']?.toString());
    if (id.isEmpty || id == 'all' || id == 'global' || id == 'hq' || !seen.add(id)) continue;
    final name = (b['name'] ?? '').toString().trim();
    out.add((id: id, name: name.isEmpty ? FinanceLocalStorage.getBranchName(id) : name));
  }
  out.sort((a, b) => a.name.compareTo(b.name));
  return out;
}

class BranchFundsHqCard extends StatefulWidget {
  const BranchFundsHqCard({super.key});

  @override
  State<BranchFundsHqCard> createState() => _BranchFundsHqCardState();
}

class _BranchFundsHqCardState extends State<BranchFundsHqCard> {
  final String _month = BranchOperationsFund.monthKey(DateTime.now());

  @override
  void initState() {
    super.initState();
    BranchOperationsFund.revision.addListener(_changed);
    unawaited(BranchOperationsFund.refresh());
  }

  @override
  void dispose() {
    BranchOperationsFund.revision.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final branches = _knownBranches();
    final waiting = BranchOperationsFund.pendingCount();
    return Container(
      decoration: BoxDecoration(color: c.surface, borderRadius: OfficeErp.radius, border: Border.all(color: c.border)),
      clipBehavior: Clip.antiAlias,
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(Gsp.sp4, Gsp.sp3, Gsp.sp3, Gsp.sp3),
          child: Row(children: [
            GModuleTile(icon: GIcons.branch, color: c.brand, size: 30),
            const SizedBox(width: Gsp.sp3),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                Text('Monthly money for branches', style: GText.body1Bold(c.textPrimary)),
                Text(
                  waiting > 0
                      ? '${_monthTitle(_month)} · $waiting change${waiting == 1 ? '' : 's'} waiting to upload'
                      : '${_monthTitle(_month)} · each branch sees only its own',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GText.caption(waiting > 0 ? c.warning : c.textMuted),
                ),
              ]),
            ),
            const SizedBox(width: Gsp.sp2),
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(minimumSize: const Size(0, 34), visualDensity: VisualDensity.compact),
              onPressed: () => showSetBranchFundDialog(context),
              icon: const Icon(GIcons.edit, size: 16),
              label: const Text('Set amount'),
            ),
          ]),
        ),
        Divider(height: 1, color: c.border),
        if (branches.isEmpty)
          const Padding(
            padding: EdgeInsets.all(Gsp.sp4),
            child: GmwfEmptyState(
              illustration: GEmptyIllustrationKind.finance,
              title: 'No branches on this PC yet',
              message: 'Branches appear here once they are downloaded.',
              compact: true,
            ),
          )
        else
          for (final (i, b) in branches.indexed) ...[
            if (i > 0) Divider(height: 1, color: c.border),
            _row(c, b.id, b.name),
          ],
      ]),
    );
  }

  Widget _row(GComfortColors c, String id, String name) {
    final fund = BranchOperationsFund.forMonth(id, _month);
    final used = BranchMonthSpending.forBranch(id, _month).usedPaisa / 100.0;
    final given = fund?.amount;
    final left = given == null ? null : given - used;
    final over = left != null && left < 0;
    return InkWell(
      onTap: () => showSetBranchFundDialog(context, branch: id),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Gsp.sp4, vertical: Gsp.sp3),
        child: Row(children: [
          Expanded(flex: 3, child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.body2Bold(c.textPrimary))),
          Expanded(
            flex: 3,
            child: Text(given == null ? 'Not set' : _rs(given),
                style: GText.body2(given == null ? c.textMuted : c.textPrimary)),
          ),
          Expanded(flex: 3, child: Text('Used ${_rs(used)}', style: GText.body2(c.textSecondary))),
          Expanded(
            flex: 3,
            child: Text(
              left == null ? '—' : (over ? 'Over ${_rs(-left)}' : 'Left ${_rs(left)}'),
              textAlign: TextAlign.end,
              style: GText.body2Bold(left == null ? c.textMuted : (over ? c.danger : c.success)),
            ),
          ),
        ]),
      ),
    );
  }
}

/// HQ sets a branch's monthly money from a month on.
Future<void> showSetBranchFundDialog(BuildContext context, {String? branch}) async {
  final branches = _knownBranches();
  if (branches.isEmpty) return;
  final now = DateTime.now();
  final months = [for (var i = -1; i <= 3; i++) BranchOperationsFund.monthKey(DateTime(now.year, now.month + i))];
  var picked = branch != null && branches.any((b) => b.id == branch) ? branch : branches.first.id;
  var from = BranchOperationsFund.monthKey(now);
  final amountCtl = TextEditingController(
    text: BranchOperationsFund.forMonth(picked, from)?.amount.toString() ?? '',
  );
  final noteCtl = TextEditingController();
  var busy = false;
  String? error;

  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(builder: (ctx, setLocal) {
      final c = ctx.comfort;
      final current = BranchOperationsFund.forMonth(picked, from);
      Future<void> save() async {
        final amount = int.tryParse(amountCtl.text.replaceAll(',', '').trim());
        if (amount == null || amount < 0) {
          setLocal(() => error = 'Type the amount in rupees, for example 150000.');
          return;
        }
        setLocal(() {
          busy = true;
          error = null;
        });
        try {
          await BranchOperationsFund.set(
            branch: picked,
            fromMonth: from,
            amount: amount,
            by: LocalStorageService.getActiveUsername(),
            note: noteCtl.text,
          );
          if (ctx.mounted) Navigator.of(ctx).pop();
          GmwfNotify.saved(context, 'Monthly money for ${FinanceLocalStorage.getBranchName(picked)}');
        } catch (e) {
          setLocal(() {
            busy = false;
            error = 'Could not save: $e';
          });
        }
      }

      return GmwfDialog(
        icon: GIcons.money,
        title: 'Monthly money for a branch',
        subtitle: 'The branch sees this amount, what it used and what is left',
        actions: [
          TextButton(onPressed: busy ? null : () => Navigator.of(ctx).pop(), child: const Text('Cancel')),
          GmwfPrimaryButton(label: 'Save', busy: busy, busyLabel: 'Saving…', icon: GIcons.check, onPressed: busy ? null : save),
        ],
        body: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
          GmwfSelect<String>(
            label: 'Branch',
            value: picked,
            expand: true,
            height: 44,
            items: [for (final b in branches) GmwfSelectItem(b.id, b.name)],
            onChanged: (v) => setLocal(() {
              picked = v;
              amountCtl.text = BranchOperationsFund.forMonth(picked, from)?.amount.toString() ?? '';
            }),
          ),
          const SizedBox(height: Gsp.sp3),
          GmwfSelect<String>(
            label: 'From month',
            value: from,
            expand: true,
            height: 44,
            items: [for (final m in months) GmwfSelectItem(m, _monthTitle(m))],
            onChanged: (v) => setLocal(() => from = v),
          ),
          const SizedBox(height: Gsp.sp3),
          TextField(
            controller: amountCtl,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            decoration: const InputDecoration(labelText: 'Amount per month (Rs)', prefixText: 'Rs '),
          ),
          const SizedBox(height: Gsp.sp3),
          TextField(
            controller: noteCtl,
            decoration: const InputDecoration(labelText: 'Note (optional)'),
          ),
          const SizedBox(height: Gsp.sp3),
          Text(
            current == null
                ? 'Nothing set yet. The amount stays the same in the months after, until you change it.'
                : 'Now: ${_rs(current.amount)} from ${_monthTitle(current.fromMonth)}. '
                    'The new amount stays the same in the months after, until you change it.',
            style: GText.caption(c.textMuted),
          ),
          if (error != null) ...[
            const SizedBox(height: Gsp.sp2),
            Text(error!, style: GText.caption(c.danger)),
          ],
        ]),
      );
    }),
  );
  amountCtl.dispose();
  noteCtl.dispose();
}
