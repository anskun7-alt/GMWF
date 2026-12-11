// lib/pages/dispensary/widgets/ledger_stock_sheet_view.dart
//
// Report › Medicine ledger › Stock sheet (user, 2026-12-10: "how will I know the difference in
// total stock from yesterday or the start of the month, when added or anything").
//
// For a period (Today / Yesterday / This month / Last month / any dates) each medicine shows
//   Opening + Added − Given ± Corrected = Closing
// and every change that was not dispensing (who added or corrected what, when) is listed
// below. Download (Excel or PDF) gives the same sheet in plain words with an empty "Shelf count" column and the
// difference worked out, for the shelf count. Figures: StockSheet (lib/services/stock).

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:gmwf/design/design_system.dart';
import 'package:gmwf/services/stock/stock_day_book.dart';
import 'package:gmwf/services/stock/stock_ledger.dart';
import 'package:gmwf/services/stock/stock_movement.dart';
import 'package:gmwf/services/stock/ledger_export.dart';
import 'package:gmwf/services/stock/stock_base_log.dart';
import 'package:gmwf/services/stock/stock_removal.dart';
import 'package:gmwf/services/stock/stock_sheet.dart';
import 'package:gmwf/widgets/gmwf_dialog.dart';
import 'package:gmwf/widgets/gmwf_empty_state.dart';
import 'package:gmwf/widgets/gmwf_loading.dart';
import 'package:gmwf/widgets/gmwf_pickers.dart';
import 'package:gmwf_ui/gmwf_ui.dart' show GIcons, GEmptyIllustrationKind;
import 'package:intl/intl.dart';

import 'ledger_download_button.dart';

String _q(double v) {
  if (v == v.roundToDouble()) return v.toStringAsFixed(0);
  return v.toStringAsFixed(3).replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
}

String _signed(double v) => v > 0 ? '+${_q(v)}' : _q(v);

enum _Period { today, yesterday, thisMonth, lastMonth, custom }

enum _Show { all, active, changed }

class LedgerStockSheetView extends StatefulWidget {
  const LedgerStockSheetView({
    super.key,
    required this.branchId,
    required this.branchLabel,
    required this.pools,
    required this.batches,
    this.onlyMedicineIds,
    this.codeOf,
    this.moves,
    this.now,
    this.fullFrom,
  });

  /// Tests only: movements instead of this PC's day book, today, and the first full day.
  final List<StockMovement>? moves;
  final DateTime? now;
  final DateTime? fullFrom;

  final String branchId;

  /// Shown in the export ("Gujrat", "Karachi · Saddar").
  final String branchLabel;

  /// Stock pool keys (branch, or branch/camp).
  final Set<String> pools;

  /// This PC's batches of those pools (names already cleaned by the ledger).
  final List<Map<String, dynamic>> batches;

  /// Only these batches (one medicine picked in the ledger); null = all medicines.
  final Set<String>? onlyMedicineIds;

  /// Shown code of a batch ("TAB-064").
  final String Function(Map<String, dynamic> batch)? codeOf;

  @override
  State<LedgerStockSheetView> createState() => _LedgerStockSheetViewState();
}

class _LedgerStockSheetViewState extends State<LedgerStockSheetView> {
  _Period _period = _Period.today;
  DateTimeRange? _custom;
  _Show _show = _Show.all;

  List<StockMovement>? _moves;
  String _movesFor = '';
  int _seq = 0;
  StreamSubscription<Set<String>>? _sub;
  Timer? _debounce;

  DateTime get _today {
    final n = widget.now ?? DateTime.now();
    return DateTime(n.year, n.month, n.day);
  }

  DateTimeRange get _range {
    final t = _today;
    switch (_period) {
      case _Period.today:
        return DateTimeRange(start: t, end: t);
      case _Period.yesterday:
        final y = t.subtract(const Duration(days: 1));
        return DateTimeRange(start: y, end: y);
      case _Period.thisMonth:
        return DateTimeRange(start: DateTime(t.year, t.month, 1), end: t);
      case _Period.lastMonth:
        return DateTimeRange(start: DateTime(t.year, t.month - 1, 1), end: DateTime(t.year, t.month, 0));
      case _Period.custom:
        return _custom ?? DateTimeRange(start: t, end: t);
    }
  }

  String get _loadKey {
    final p = widget.pools.toList()..sort();
    return '${_range.start.toIso8601String()}|${p.join(',')}';
  }

  Future<void> _load() async {
    if (widget.moves != null) {
      _moves = widget.moves;
      _movesFor = _loadKey;
      return;
    }
    final seq = ++_seq;
    final key = _loadKey;
    final list = await StockDayBook.loadSince(_range.start, widget.pools);
    if (!mounted || seq != _seq) return;
    setState(() {
      _moves = list;
      _movesFor = key;
    });
  }

  @override
  void initState() {
    super.initState();
    _load();
    if (widget.moves != null) return;
    _sub = StockLedger.changes.listen((_) {
      _debounce?.cancel();
      _debounce = Timer(const Duration(milliseconds: 800), _load);
    });
  }

  @override
  void didUpdateWidget(covariant LedgerStockSheetView old) {
    super.didUpdateWidget(old);
    if (_loadKey != _movesFor) _load();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _sub?.cancel();
    super.dispose();
  }

  void _setPeriod(_Period p) {
    setState(() => _period = p);
    if (_loadKey != _movesFor) _load();
  }

  Future<void> _pickDates() async {
    final picked = await showGmwfDateRangePicker(
      context: context,
      initialDateRange: _range,
      firstDate: DateTime(2025),
      lastDate: _today,
      helpText: 'Stock sheet period',
    );
    if (picked == null || !mounted) return;
    setState(() {
      _custom = picked;
      _period = _Period.custom;
    });
    if (_loadKey != _movesFor) _load();
  }

  String _periodLabel(DateTimeRange r) {
    if (r.start == r.end) return GmwfDates.dayDmy(r.start);
    return '${GmwfDates.dmy(r.start)} to ${GmwfDates.dmy(r.end)}';
  }

  StockSheet? _sheet() {
    final moves = _moves;
    if (moves == null) return null;
    final r = _range;
    return StockSheet.build(
      from: r.start,
      to: r.end,
      batches: widget.batches,
      moves: moves,
      fullFrom: widget.fullFrom ?? StockDayBook.firstFullDay(now: _today),
      nameOf: (b) => (b['name'] ?? '').toString(),
      codeOf: widget.codeOf,
      onlyMedicineIds: widget.onlyMedicineIds,
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final sheet = _sheet();
    if (sheet == null) return GmwfLoading(message: 'Working out the stock sheet…');
    final rows = sheet.rows.where((r) {
      switch (_show) {
        case _Show.all:
          return true;
        case _Show.active:
          return r.hasActivity;
        case _Show.changed:
          return r.changes.isNotEmpty;
      }
    }).toList();
    final belowZero = sheet.rows.where((r) => r.openingBelowZero).length;
    final changes = sheet.changes;

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _header(c, sheet),
          const SizedBox(height: 8),
          _totals(c, sheet),
          if (!sheet.complete) ...[
            const SizedBox(height: 8),
            _note(
              c,
              c.warning,
              c.warningBg,
              'This PC keeps every stock change only from ${GmwfDates.dmy(sheet.fullFrom)}. Before that only '
              'dispensing is kept, so Opening and Added for this period may be off. Pick a period from '
              '${GmwfDates.dmy(sheet.fullFrom)} on for exact figures.',
            ),
          ],
          if (belowZero > 0) ...[
            const SizedBox(height: 8),
            _note(
              c,
              c.danger,
              c.dangerBg,
              '$belowZero ${belowZero == 1 ? 'medicine starts' : 'medicines start'} below 0 (marked red). '
              'Its figure was changed without a recorded entry, or medicine was given before its stock was '
              'entered. Count it on the shelf.',
            ),
          ],
          const SizedBox(height: 10),
          _table(c, rows),
          const SizedBox(height: 14),
          _changesCard(c, changes),
          const SizedBox(height: 8),
          Text(
            'Figures are this PC\'s. The LAN server PC has every desk\'s changes; a desk that was off or '
            'not connected may miss some. Closing = the figure in the app now minus every change made after '
            'the period.',
            style: TextStyle(fontSize: 11, color: c.textMuted),
          ),
        ],
      ),
    );
  }

  // ── Header: period choice, show filter, export ─────────────────────────────

  Widget _header(GComfortColors c, StockSheet sheet) {
    Widget periodChip(_Period p, String label) {
      final on = _period == p;
      return ChoiceChip(
        label: Text(label),
        selected: on,
        onSelected: (_) => p == _Period.custom ? _pickDates() : _setPeriod(p),
        labelStyle: TextStyle(
          fontSize: 12,
          fontWeight: on ? FontWeight.w700 : FontWeight.w500,
          color: on ? c.brandStrong : c.textSecondary,
        ),
        selectedColor: c.brandSoft,
        backgroundColor: c.surfaceSunken,
        side: BorderSide(color: on ? c.brand : c.border),
        visualDensity: VisualDensity.compact,
        showCheckmark: false,
      );
    }

    Widget showChip(_Show s, String label) {
      final on = _show == s;
      return ChoiceChip(
        label: Text(label),
        selected: on,
        onSelected: (_) => setState(() => _show = s),
        labelStyle: TextStyle(
          fontSize: 11.5,
          fontWeight: on ? FontWeight.w700 : FontWeight.w500,
          color: on ? c.textPrimary : c.textSecondary,
        ),
        selectedColor: c.surfaceSunken,
        backgroundColor: c.surface,
        side: BorderSide(color: on ? c.borderStrong : c.border),
        visualDensity: VisualDensity.compact,
        showCheckmark: false,
      );
    }

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(GIcons.inventory, size: 18, color: c.brand),
              const SizedBox(width: 8),
              Expanded(
                child: Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: 'Stock sheet  ',
                        style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: c.textPrimary),
                      ),
                      TextSpan(
                        text: _periodLabel(_range),
                        style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: c.textSecondary),
                      ),
                    ],
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 8),
              LedgerDownloadButton(report: () async => _report(sheet)),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              periodChip(_Period.today, 'Today'),
              periodChip(_Period.yesterday, 'Yesterday'),
              periodChip(_Period.thisMonth, 'This month'),
              periodChip(_Period.lastMonth, 'Last month'),
              periodChip(_Period.custom, _period == _Period.custom ? 'Dates: ${_periodLabel(_range)}' : 'Pick dates…'),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Text('Show:', style: TextStyle(fontSize: 11.5, color: c.textMuted)),
              const SizedBox(width: 6),
              Expanded(
                child: Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    showChip(_Show.all, 'All medicines'),
                    showChip(_Show.active, 'Only with activity'),
                    showChip(_Show.changed, 'Added or corrected'),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            'How to read it: Opening + Added − Given − Damaged ± Corrected = Closing. The Closing of one day is the '
            'Opening of the next. Tap a medicine to see who added or corrected it.',
            style: TextStyle(fontSize: 11.5, color: c.textSecondary),
          ),
        ],
      ),
    );
  }

  Widget _totals(GComfortColors c, StockSheet s) {
    Widget tile(String label, String value, Color fg, String hint) => Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: c.border),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: c.textMuted),
            ),
            const SizedBox(height: 2),
            Text(
              value,
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: fg),
            ),
            Text(
              hint,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 10.5, color: c.textMuted),
            ),
          ],
        ),
      ),
    );
    const gap = SizedBox(width: 6);
    return Row(
      children: [
        tile('Opening', _q(s.opening), c.textPrimary, 'units at the start'),
        gap,
        tile('Added', '+${_q(s.added)}', c.success, 'stock entered'),
        gap,
        tile('Given', '−${_q(s.given)}', c.info, 'to patients'),
        gap,
        tile('Damaged', s.removed == 0 ? '0' : '−${_q(s.removed)}', s.removed == 0 ? c.textSecondary : c.danger, 'expired, lost'),
        gap,
        tile('Corrected', _signed(s.corrected), s.corrected == 0 ? c.textSecondary : c.warning, 'edits and counts'),
        gap,
        tile('Closing', _q(s.closing), c.brandStrong, 'units at the end'),
      ],
    );
  }

  Widget _note(GComfortColors c, Color fg, Color bg, String text) => Container(
    padding: const EdgeInsets.all(10),
    decoration: BoxDecoration(
      color: bg,
      borderRadius: BorderRadius.circular(10),
      border: Border.all(color: fg.withValues(alpha: 0.4)),
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(GIcons.info, size: 16, color: fg),
        const SizedBox(width: 8),
        Expanded(
          child: Text(text, style: TextStyle(fontSize: 12, color: c.textPrimary)),
        ),
      ],
    ),
  );

  // ── Table ──────────────────────────────────────────────────────────────────

  Widget _table(GComfortColors c, List<StockSheetRow> rows) {
    if (rows.isEmpty) {
      return const GmwfEmptyState(
        illustration: GEmptyIllustrationKind.activity,
        title: 'Nothing to show',
        message: 'No medicine matches this choice for the period.',
        compact: true,
      );
    }
    return LayoutBuilder(
      builder: (context, box) {
        final narrow = box.maxWidth < 720;
        return Container(
          decoration: BoxDecoration(
            color: c.surface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: c.border),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              if (!narrow) _headRow(c),
              for (var i = 0; i < rows.length; i++) narrow ? _narrowRow(c, rows[i], i) : _wideRow(c, rows[i], i),
            ],
          ),
        );
      },
    );
  }

  static const _numW = 84.0;

  Widget _headRow(GComfortColors c) {
    TextStyle st = TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: c.textSecondary);
    Widget n(String t) => SizedBox(
      width: _numW,
      child: Text(t, textAlign: TextAlign.right, style: st),
    );
    return Container(
      color: c.surfaceSunken,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      child: Row(
        children: [
          SizedBox(width: 74, child: Text('Code', style: st)),
          Expanded(child: Text('Medicine', style: st)),
          n('Opening'),
          n('Added'),
          n('Given'),
          n('Damaged'),
          n('Corrected'),
          n('Closing'),
        ],
      ),
    );
  }

  Widget _num(
    GComfortColors c,
    double v, {
    required Color color,
    String prefix = '',
    bool bold = false,
    bool zeroMuted = true,
  }) {
    final muted = zeroMuted && v == 0;
    return SizedBox(
      width: _numW,
      child: Text(
        muted ? '—' : '$prefix${_q(v)}',
        textAlign: TextAlign.right,
        style: TextStyle(
          fontSize: 13,
          fontWeight: bold ? FontWeight.w800 : FontWeight.w600,
          color: muted ? c.textMuted : color,
        ),
      ),
    );
  }

  Widget _wideRow(GComfortColors c, StockSheetRow r, int i) {
    return InkWell(
      onTap: () => _openRow(r),
      child: Container(
        decoration: BoxDecoration(
          color: i.isOdd ? c.surfaceSunken.withValues(alpha: 0.45) : null,
          border: Border(top: BorderSide(color: c.border.withValues(alpha: 0.6))),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          children: [
            SizedBox(
              width: 74,
              child: Text(
                r.code,
                style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: c.textSecondary),
              ),
            ),
            Expanded(child: _nameCell(c, r)),
            _num(c, r.opening, color: r.openingBelowZero ? c.danger : c.textPrimary, zeroMuted: false),
            _num(c, r.added, color: c.success, prefix: '+'),
            _num(c, r.given, color: c.info, prefix: '−'),
            _num(c, r.removed, color: c.danger, prefix: '−'),
            SizedBox(
              width: _numW,
              child: Text(
                r.corrected == 0 ? '—' : _signed(r.corrected),
                textAlign: TextAlign.right,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: r.corrected == 0 ? c.textMuted : c.warning,
                ),
              ),
            ),
            _num(c, r.closing, color: c.brandStrong, bold: true, zeroMuted: false),
          ],
        ),
      ),
    );
  }

  Widget _nameCell(GComfortColors c, StockSheetRow r) {
    final sub = [r.form, r.dose].where((s) => s.isNotEmpty).join(' · ');
    return Row(
      children: [
        Flexible(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                r.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: c.textPrimary),
              ),
              if (sub.isNotEmpty)
                Text(
                  sub,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: c.textMuted),
                ),
            ],
          ),
        ),
        if (r.changes.isNotEmpty) ...[
          const SizedBox(width: 6),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(color: c.warningBg, borderRadius: BorderRadius.circular(6)),
            child: Text(
              r.changes.length == 1 ? '1 change' : '${r.changes.length} changes',
              style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: c.warning),
            ),
          ),
        ],
      ],
    );
  }

  Widget _narrowRow(GComfortColors c, StockSheetRow r, int i) {
    Widget fig(String label, String v, Color color) => Expanded(
      child: Column(
        children: [
          Text(label, style: TextStyle(fontSize: 10, color: c.textMuted)),
          Text(
            v,
            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: color),
          ),
        ],
      ),
    );
    return InkWell(
      onTap: () => _openRow(r),
      child: Container(
        decoration: BoxDecoration(
          border: i == 0 ? null : Border(top: BorderSide(color: c.border.withValues(alpha: 0.6))),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                if (r.code.isNotEmpty) ...[
                  Text(
                    r.code,
                    style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: c.textSecondary),
                  ),
                  const SizedBox(width: 8),
                ],
                Expanded(child: _nameCell(c, r)),
              ],
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                fig('Opening', _q(r.opening), r.openingBelowZero ? c.danger : c.textPrimary),
                fig('Added', r.added == 0 ? '—' : '+${_q(r.added)}', r.added == 0 ? c.textMuted : c.success),
                fig('Given', r.given == 0 ? '—' : '−${_q(r.given)}', r.given == 0 ? c.textMuted : c.info),
                fig('Damaged', r.removed == 0 ? '—' : '−${_q(r.removed)}', r.removed == 0 ? c.textMuted : c.danger),
                fig('Corr.', r.corrected == 0 ? '—' : _signed(r.corrected), r.corrected == 0 ? c.textMuted : c.warning),
                fig('Closing', _q(r.closing), c.brandStrong),
              ],
            ),
          ],
        ),
      ),
    );
  }

  // ── Changes that were not dispensing ──────────────────────────────────────

  String _when(DateTime at) => DateFormat('dd-MM-yyyy, hh:mm a').format(at.toLocal());

  String _refText(String ref) {
    final r = ref.trim();
    if (r.isEmpty) return '';
    if (r.startsWith('req_') || r.startsWith('request|')) return 'approved request';
    if (r.startsWith(StockRemoval.refPrefix)) return StockRemoval.noteForRef(r);
    if (StockBaseLog.isBaseChangeRef(r)) return StockBaseLog.describeRef(r);
    return r;
  }

  Widget _changeLine(GComfortColors c, StockSheetChange ch, {String? medicine}) {
    final color = ch.delta >= 0 ? c.success : c.danger;
    final note = _refText(ch.ref);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 150,
            child: Text(_when(ch.at), style: TextStyle(fontSize: 12, color: c.textSecondary)),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text.rich(
                  TextSpan(
                    children: [
                      if (medicine != null)
                        TextSpan(
                          text: '$medicine  ',
                          style: TextStyle(fontWeight: FontWeight.w700, color: c.textPrimary),
                        ),
                      TextSpan(
                        text: '${ch.label} ',
                        style: TextStyle(color: c.textSecondary),
                      ),
                      TextSpan(
                        text: _signed(ch.delta),
                        style: TextStyle(fontWeight: FontWeight.w800, color: color),
                      ),
                    ],
                  ),
                  style: const TextStyle(fontSize: 12.5),
                ),
                Text(
                  [if (ch.by.isNotEmpty) 'by ${ch.by}', if (note.isNotEmpty) note].join(' · '),
                  style: TextStyle(fontSize: 11, color: c.textMuted),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _changesCard(GComfortColors c, List<({StockSheetRow row, StockSheetChange change})> changes) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(GIcons.history, size: 17, color: c.warning),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Added or corrected in this period (${changes.length})',
                  style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: c.textPrimary),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            'Every stock entry, approved edit and count — not dispensing. Use this to see who changed what.',
            style: TextStyle(fontSize: 11.5, color: c.textMuted),
          ),
          const SizedBox(height: 6),
          if (changes.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                'No stock was added or corrected in this period.',
                style: TextStyle(fontSize: 12.5, color: c.textSecondary),
              ),
            )
          else
            for (final e in changes) _changeLine(c, e.change, medicine: e.row.name),
        ],
      ),
    );
  }

  void _openRow(StockSheetRow r) {
    final c = context.comfort;
    final sub = [r.code, r.form, r.dose].where((s) => s.isNotEmpty).join(' · ');
    GmwfDialog.show<void>(
      context,
      icon: GIcons.inventory,
      title: r.name,
      subtitle: '$sub · ${_periodLabel(_range)}',
      maxWidth: 560,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _sumLine(c, 'Opening', _q(r.opening), r.openingBelowZero ? c.danger : c.textPrimary),
          _sumLine(c, 'Added', '+${_q(r.added)}', c.success),
          _sumLine(c, 'Given to patients', '−${_q(r.given)}', c.info),
          _sumLine(c, 'Damaged, expired or lost', '−${_q(r.removed)}', c.danger),
          _sumLine(c, 'Corrected (edits, counts)', _signed(r.corrected), c.warning),
          Divider(color: c.border),
          _sumLine(c, 'Closing', _q(r.closing), c.brandStrong, bold: true),
          if (r.openingBelowZero)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                'The opening is below 0: the figure was changed without a recorded entry, or medicine was given '
                'before its stock was entered. Count it on the shelf.',
                style: TextStyle(fontSize: 11.5, color: c.danger),
              ),
            ),
          const SizedBox(height: 12),
          Text(
            'Added or corrected',
            style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: c.textPrimary),
          ),
          if (r.changes.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text('Nothing in this period.', style: TextStyle(fontSize: 12, color: c.textMuted)),
            )
          else
            for (final ch in r.changes) _changeLine(c, ch),
          const SizedBox(height: 8),
          Text('Who received it is in the Day-wise view.', style: TextStyle(fontSize: 11, color: c.textMuted)),
        ],
      ),
    );
  }

  Widget _sumLine(GComfortColors c, String label, String value, Color color, {bool bold = false}) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 3),
    child: Row(
      children: [
        Expanded(
          child: Text(label, style: TextStyle(fontSize: 13, color: c.textSecondary)),
        ),
        Text(
          value,
          style: TextStyle(fontSize: 14, fontWeight: bold ? FontWeight.w800 : FontWeight.w700, color: color),
        ),
      ],
    ),
  );

  // ── Download (Excel / PDF, in plain words) ─────────────────────────────────

  LedgerReport _report(StockSheet sheet) {
    final r = _range;
    return LedgerReport(
      title: 'Stock sheet',
      place: widget.branchLabel,
      period: _periodLabel(r),
      fileBase: 'GMWF_Stock_sheet_${widget.branchId}_${DateFormat('yyyyMMdd').format(r.start)}'
          '${r.start == r.end ? '' : '-${DateFormat('yyyyMMdd').format(r.end)}'}',
      notes: [
        'What this shows: for every medicine, how much was in stock at the start of the period, how much '
        'came in, how much was given to patients, any corrections, and how much was left at the end.',
        'How to read a line: Stock at start + Added - Given to patients - Damaged, expired or lost + Corrected = Stock at end. '
        '"Corrected" is an approved edit or a shelf count (it can be a minus).',
        'For a shelf check: write what is really on the shelf under "Shelf count"; in Excel the difference '
        'is worked out for you (a minus means less on the shelf than the app shows).',
        if (!sheet.complete)
          'Note: this PC keeps every stock change only from ${GmwfDates.dmy(sheet.fullFrom)}; figures before '
          'that day may be off.',
      ],
      tables: [
        LedgerTable(
          title: 'Stock sheet',
          headers: const [
            'No.',
            'Code',
            'Medicine',
            'Form',
            'Strength',
            'Stock at start',
            'Added (new stock)',
            'Given to patients',
            'Damaged, expired or lost',
            'Corrected',
            'Stock at end (app)',
            'Shelf count',
            'Difference',
          ],
          widths: const [0.5, 0.9, 2.4, 0.9, 0.9, 1.0, 1.0, 1.0, 1.1, 1.0, 1.1, 1.0, 1.0],
          rows: [
            for (var i = 0; i < sheet.rows.length; i++)
              [
                i + 1,
                sheet.rows[i].code,
                sheet.rows[i].name,
                sheet.rows[i].form,
                sheet.rows[i].dose,
                sheet.rows[i].opening,
                sheet.rows[i].added,
                sheet.rows[i].given,
                sheet.rows[i].removed,
                sheet.rows[i].corrected,
                sheet.rows[i].closing,
                '',
                LedgerFormula((row) => 'IF(L$row="","",L$row-K$row)'),
              ],
          ],
          totals: [
            '',
            '',
            'All medicines',
            '',
            '',
            sheet.opening,
            sheet.added,
            sheet.given,
            sheet.removed,
            sheet.corrected,
            sheet.closing,
            '',
            '',
          ],
        ),
        LedgerTable(
          title: 'Stock added, removed or corrected',
          headers: const ['Date and time', 'Medicine', 'Code', 'What happened', 'Quantity (+ in / - out)', 'Done by', 'Note'],
          widths: const [1.5, 2.4, 0.9, 1.4, 1.2, 1.6, 1.4],
          rows: [
            for (final e in sheet.changes)
              [
                _when(e.change.at),
                e.row.name,
                e.row.code,
                switch (e.change.kind) {
                  StockMoveKind.restock => 'New stock added',
                  StockMoveKind.returned => 'Returned to the shelf',
                  StockMoveKind.count => e.change.label == 'Counted' ? 'Shelf counted, figure set' : e.change.label,
                  StockMoveKind.adjust => e.change.label,
                  StockMoveKind.dispense => 'Given to a patient',
                },
                e.change.delta,
                e.change.by,
                _refText(e.change.ref),
              ],
          ],
        ),
      ],
    );
  }
}
