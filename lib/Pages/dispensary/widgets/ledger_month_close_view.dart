// Report › Medicine ledger › "Month close" (stock audit plan part 13, user 2026-12-11:
// "those details about month close and everything will only be displayed in the report").
//
// One closed month: per medicine Opening → Came → Dispensed → Damaged / expired / lost →
// Corrected → Closing, as saved when the month closed (StockMonthClose, never rewritten).
// Below it, in red / amber:
//   • "Not carried over": a medicine whose Opening this month ≠ its Closing last month.
//   • "Changed after the month was closed": worked out again from today's records, the
//     Closing differs (a late entry from an offline desk, a figure change with no entry).
// Download = Excel / PDF of all three tables (LedgerExport, plain words).

import 'package:flutter/material.dart';
import 'package:gmwf/design/design_system.dart';
import 'package:gmwf/services/stock/ledger_export.dart';
import 'package:gmwf/services/stock/stock_day_book.dart';
import 'package:gmwf/services/stock/stock_month_close.dart';
import 'package:gmwf/widgets/gmwf_empty_state.dart';
import 'package:gmwf/widgets/gmwf_loading.dart';
import 'package:gmwf/widgets/gmwf_select.dart';
import 'package:gmwf_ui/gmwf_ui.dart' show GIcons, GEmptyIllustrationKind;
import 'package:intl/intl.dart';

import 'ledger_download_button.dart';

class LedgerMonthCloseView extends StatefulWidget {
  const LedgerMonthCloseView({
    super.key,
    required this.branchLabel,
    required this.pools,
    required this.batches,
    this.codeOf,
  });

  final String branchLabel;
  final Set<String> pools;

  /// This PC's batches of [pools], deleted ones included (for "changed after close").
  final List<Map<String, dynamic>> batches;
  final String Function(Map<String, dynamic> batch)? codeOf;

  @override
  State<LedgerMonthCloseView> createState() => _LedgerMonthCloseViewState();
}

class _LedgerMonthCloseViewState extends State<LedgerMonthCloseView> {
  List<String>? _months;
  String? _month;
  bool _loading = true;
  StockMonthCloseRecord? _rec;
  List<StockCarryGap> _gaps = const [];
  List<StockLateChange> _late = const [];
  bool _prevClosed = false;

  @override
  void initState() {
    super.initState();
    _loadMonths();
  }

  @override
  void didUpdateWidget(covariant LedgerMonthCloseView old) {
    super.didUpdateWidget(old);
    if (old.pools.join(',') != widget.pools.join(',')) _loadMonths();
  }

  Future<void> _loadMonths() async {
    setState(() => _loading = true);
    final m = await StockMonthCloseJoin.months(widget.pools);
    if (!mounted) return;
    _months = m;
    _month = (_month != null && m.contains(_month)) ? _month : (m.isEmpty ? null : m.first);
    await _loadMonth();
  }

  Future<void> _loadMonth() async {
    final month = _month;
    if (month == null) {
      if (mounted) setState(() => _loading = false);
      return;
    }
    setState(() => _loading = true);
    final rec = await StockMonthCloseJoin.load(widget.pools, month);
    final prev = await StockMonthCloseJoin.load(widget.pools, StockMonthClose.previousMonth(month));
    var late = const <StockLateChange>[];
    if (rec != null) {
      final s = StockMonthClose.monthStart(month);
      final moves = await StockDayBook.loadSince(s, widget.pools);
      final now = StockMonthClose.compute(
        month: month,
        batches: widget.batches,
        moves: moves,
        fullFrom: StockDayBook.firstFullDay(),
        codeOf: widget.codeOf,
      );
      late = StockMonthClose.changedAfterClose(rec, now);
    }
    if (!mounted) return;
    setState(() {
      _rec = rec;
      _prevClosed = prev != null;
      _gaps = rec == null ? const [] : StockMonthClose.carryGaps(rec, prev);
      _late = late;
      _loading = false;
    });
  }

  static String monthLabel(String key) => DateFormat('MMMM yyyy').format(StockMonthClose.monthStart(key));

  static String _n(double v) => v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(1);

  static String _signed(double v) => v > 0 ? '+${_n(v)}' : _n(v);

  String _medName(StockCloseRow r) =>
      [r.name, if (r.form.isNotEmpty) r.form, if (r.dose.isNotEmpty) r.dose].join(' · ');

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    if (_loading && _months == null) return const GmwfLoading(message: 'Loading closed months…');
    final months = _months ?? const [];
    if (months.isEmpty) {
      return GmwfEmptyState(
        illustration: GEmptyIllustrationKind.inventory,
        title: 'No month closed yet',
        message: 'A month is closed by itself after it ends, once this PC holds every stock change '
            'of that month. Its figures are then kept and carried into the next month.',
      );
    }
    final rec = _rec;
    final narrow = MediaQuery.sizeOf(context).width < 700;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      children: [
        Wrap(spacing: 10, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
          SizedBox(
            width: 220,
            child: GmwfSelect<String>(
              label: 'Month',
              value: _month!,
              items: [for (final m in months) GmwfSelectItem(m, monthLabel(m))],
              onChanged: (v) {
                _month = v;
                _loadMonth();
              },
            ),
          ),
          if (rec != null)
            LedgerDownloadButton(report: () async => _report(rec)),
          if (rec != null)
            Text(
              'Closed ${DateFormat('dd-MM-yyyy, hh:mm a').format(rec.closedAt)}'
              '${rec.closedOnPc.isEmpty ? '' : ' on ${rec.closedOnPc}'}',
              style: TextStyle(fontSize: 12, color: c.textMuted),
            ),
        ]),
        const SizedBox(height: 12),
        if (_loading) const LinearProgressIndicator(minHeight: 2),
        if (rec != null) ...[
          _summary(rec),
          const SizedBox(height: 12),
          _problems(),
          const SizedBox(height: 12),
          _table(rec, narrow),
        ],
      ],
    );
  }

  Widget _summary(StockMonthCloseRecord r) {
    final c = context.comfort;
    Widget tile(String label, double v, Color tone, {bool signed = false}) => Container(
          width: 150,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: tone.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: tone.withValues(alpha: 0.25)),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label, style: TextStyle(fontSize: 11.5, color: c.textSecondary), maxLines: 1, overflow: TextOverflow.ellipsis),
            const SizedBox(height: 2),
            Text(signed ? _signed(v) : _n(v),
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: c.textPrimary)),
          ]),
        );
    return Wrap(spacing: 8, runSpacing: 8, children: [
      tile('Stock at start', r.sum((x) => x.opening), c.info),
      tile('Came in', r.sum((x) => x.came), c.success),
      tile('Given to patients', r.sum((x) => x.dispensed), c.brand),
      tile('Damaged, expired, lost', r.sum((x) => x.removed), c.danger),
      tile('Corrected', r.sum((x) => x.corrected), c.warning, signed: true),
      tile('Stock at end', r.sum((x) => x.closing), c.info),
    ]);
  }

  Widget _problems() {
    final c = context.comfort;
    if (_gaps.isEmpty && _late.isEmpty) {
      return _note(
        c.success,
        GIcons.checkCircle,
        _prevClosed
            ? 'Every medicine started this month with exactly what last month ended with, and nothing changed after the close.'
            : 'Nothing changed after this month was closed. (The month before is not closed on this PC, so the carry-over could not be checked.)',
      );
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (_gaps.isNotEmpty) ...[
        _note(c.danger, GIcons.warning,
            '${_gaps.length} medicine(s) did not start this month with what last month ended with.'),
        for (final g in _gaps)
          _line('${_medName(g.row)}: last month ended ${_n(g.previousClosing)}, this month started '
              '${_n(g.row.opening)} (${_signed(g.difference)})'),
        const SizedBox(height: 8),
      ],
      if (_late.isNotEmpty) ...[
        _note(c.warning, GIcons.history,
            '${_late.length} medicine(s) changed after the month was closed (late entries from a PC that was offline, or a figure change with no entry). See Medicine history for each change.'),
        for (final l in _late)
          _line('${l.name}: closed at ${_n(l.stored)}, now ${_n(l.now)} (${_signed(l.difference)})'),
      ],
    ]);
  }

  Widget _note(Color tone, IconData icon, String text) {
    final c = context.comfort;
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: tone.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: tone.withValues(alpha: 0.3)),
      ),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(icon, size: 18, color: tone),
        const SizedBox(width: 8),
        Expanded(child: Text(text, style: TextStyle(fontSize: 12.5, color: c.textPrimary))),
      ]),
    );
  }

  Widget _line(String text) => Padding(
        padding: const EdgeInsetsDirectional.only(start: 28, top: 4),
        child: Text(text, style: TextStyle(fontSize: 12, color: context.comfort.textSecondary)),
      );

  Widget _table(StockMonthCloseRecord r, bool narrow) {
    final c = context.comfort;
    final gapKeys = {for (final g in _gaps) g.row.key};
    final lateKeys = {for (final l in _late) l.key};
    if (narrow) {
      return Column(children: [
        for (final row in r.rows)
          Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: c.surface,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: gapKeys.contains(row.key) ? c.danger : c.border),
            ),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(_medName(row), style: TextStyle(fontWeight: FontWeight.w700, color: c.textPrimary)),
              const SizedBox(height: 4),
              Text(
                'Start ${_n(row.opening)} · Came ${_n(row.came)} · Given ${_n(row.dispensed)} · '
                'Damaged ${_n(row.removed)} · Corrected ${_signed(row.corrected)} · End ${_n(row.closing)}'
                '${lateKeys.contains(row.key) ? ' · changed after close' : ''}',
                style: TextStyle(fontSize: 12, color: c.textSecondary),
              ),
            ]),
          ),
      ]);
    }
    TableRow head() => TableRow(
          decoration: BoxDecoration(color: c.surfaceSunken),
          children: [
            for (final h in ['Medicine', 'Stock at start', 'Came in', 'Given', 'Damaged, expired, lost', 'Corrected', 'Stock at end'])
              Padding(
                padding: const EdgeInsets.all(8),
                child: Text(h, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: c.textSecondary)),
              ),
          ],
        );
    Widget cell(String t, {Color? color, bool bold = false}) => Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
          child: Text(t,
              style: TextStyle(fontSize: 12.5, color: color ?? c.textPrimary, fontWeight: bold ? FontWeight.w700 : null)),
        );
    return Container(
      decoration: BoxDecoration(border: Border.all(color: c.border), borderRadius: BorderRadius.circular(10)),
      clipBehavior: Clip.antiAlias,
      child: Table(
        columnWidths: const {0: FlexColumnWidth(3)},
        defaultColumnWidth: const FlexColumnWidth(1),
        border: TableBorder(horizontalInside: BorderSide(color: c.border.withValues(alpha: 0.5))),
        children: [
          head(),
          for (final row in r.rows)
            TableRow(children: [
              cell(_medName(row), bold: true),
              cell(_n(row.opening), color: gapKeys.contains(row.key) ? c.danger : null),
              cell(_n(row.came)),
              cell(_n(row.dispensed)),
              cell(_n(row.removed), color: row.removed > 0 ? c.danger : null),
              cell(_signed(row.corrected)),
              cell(_n(row.closing), color: lateKeys.contains(row.key) ? c.warning : null, bold: true),
            ]),
        ],
      ),
    );
  }

  LedgerReport _report(StockMonthCloseRecord r) {
    final label = monthLabel(r.month);
    return LedgerReport(
      title: 'Month close: $label',
      place: widget.branchLabel,
      period: label,
      fileBase: 'GMWF_Month_close_${r.month}',
      notes: [
        'What this shows: every medicine\'s stock at the start of $label, what came in, what was given '
            'to patients, what was damaged, expired or lost, corrections, and the stock left at the end.',
        'How to read: Stock at start + Came in - Given - Damaged + Corrected = Stock at end. '
            'Stock at end is carried into next month as its Stock at start.',
        'Saved on ${DateFormat('dd-MM-yyyy').format(r.closedAt)} and never changed afterwards.',
      ],
      tables: [
        LedgerTable(
          title: 'Month close',
          headers: const ['Medicine', 'Stock at start', 'Came in', 'Given to patients', 'Damaged, expired or lost', 'Corrected', 'Stock at end'],
          widths: const [3, 1, 1, 1, 1.2, 1, 1],
          rows: [
            for (final x in r.rows) [_medName(x), x.opening, x.came, x.dispensed, x.removed, x.corrected, x.closing],
          ],
          totals: [
            'Total',
            r.sum((x) => x.opening),
            r.sum((x) => x.came),
            r.sum((x) => x.dispensed),
            r.sum((x) => x.removed),
            r.sum((x) => x.corrected),
            r.sum((x) => x.closing),
          ],
        ),
        LedgerTable(
          title: 'Not carried over',
          headers: const ['Medicine', 'Last month ended with', 'This month started with', 'Difference'],
          rows: [
            for (final g in _gaps) [_medName(g.row), g.previousClosing, g.row.opening, g.difference],
          ],
        ),
        LedgerTable(
          title: 'Changed after close',
          headers: const ['Medicine', 'Stock at end when closed', 'Stock at end worked out today', 'Difference'],
          rows: [
            for (final l in _late) [l.name, l.stored, l.now, l.difference],
          ],
        ),
      ],
    );
  }
}
