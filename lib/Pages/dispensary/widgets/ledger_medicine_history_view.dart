// lib/pages/dispensary/widgets/ledger_medicine_history_view.dart
//
// Report › Medicine ledger › Medicine history (user, 2026-12-11: "per medicine when how much
// was added and when dispensed on which date and when again added or dispensed and so on").
//
// Pick one medicine and a period: the stock at the start, then one line per day with a change
// (stock at the start of the day, added, given, corrected, stock at the end of the day, how
// many patients). Tap a day for every change in it, in time order, with who did it and the
// stock right after. Download gives the same in Excel or PDF, in plain words.
// Figures: StockMedicineHistory (lib/services/stock).

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:gmwf/design/design_system.dart';
import 'package:gmwf/services/stock/ledger_export.dart';
import 'package:gmwf/services/stock/stock_base_log.dart';
import 'package:gmwf/services/stock/stock_removal.dart';
import 'package:gmwf/services/stock/stock_day_book.dart';
import 'package:gmwf/services/stock/stock_delivery.dart';
import 'package:gmwf/services/stock/stock_ledger.dart';
import 'package:gmwf/services/stock/stock_medicine_history.dart';
import 'package:gmwf/services/stock/stock_movement.dart';
import 'package:gmwf/widgets/gmwf_empty_state.dart';
import 'package:gmwf/widgets/gmwf_loading.dart';
import 'package:gmwf/widgets/gmwf_pickers.dart';
import 'package:gmwf/widgets/gmwf_select.dart';
import 'package:gmwf_ui/gmwf_ui.dart' show GIcons, GEmptyIllustrationKind;
import 'package:intl/intl.dart';

import 'ledger_download_button.dart';

String _q(double v) => LedgerExport.numText(v);
String _signed(double v) => v > 0 ? '+${_q(v)}' : _q(v);

enum _Period { thisMonth, lastMonth, last3, custom }

class LedgerMedicineHistoryView extends StatefulWidget {
  const LedgerMedicineHistoryView({
    super.key,
    required this.branchId,
    required this.branchLabel,
    required this.pools,
    required this.batches,
    this.initialKey,
    this.moves,
    this.now,
    this.fullFrom,
  });

  final String branchId;

  /// "Gujrat", "Karachi · Saddar".
  final String branchLabel;
  final Set<String> pools;

  /// This PC's batches of those pools (names already cleaned by the ledger).
  final List<Map<String, dynamic>> batches;

  /// Medicine picked at the top of the ledger (StockReader.groupKey of one of its batches).
  final String? initialKey;

  /// Tests only.
  final List<StockMovement>? moves;
  final DateTime? now;
  final DateTime? fullFrom;

  @override
  State<LedgerMedicineHistoryView> createState() => _LedgerMedicineHistoryViewState();
}

class _LedgerMedicineHistoryViewState extends State<LedgerMedicineHistoryView> {
  String? _key;
  _Period _period = _Period.thisMonth;
  DateTimeRange? _custom;
  final Set<DateTime> _open = {};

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
      case _Period.thisMonth:
        return DateTimeRange(start: DateTime(t.year, t.month, 1), end: t);
      case _Period.lastMonth:
        return DateTimeRange(start: DateTime(t.year, t.month - 1, 1), end: DateTime(t.year, t.month, 0));
      case _Period.last3:
        return DateTimeRange(start: DateTime(t.year, t.month - 2, 1), end: t);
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
    _key = widget.initialKey;
    _load();
    if (widget.moves != null) return;
    _sub = StockLedger.changes.listen((_) {
      _debounce?.cancel();
      _debounce = Timer(const Duration(milliseconds: 800), _load);
    });
  }

  @override
  void didUpdateWidget(covariant LedgerMedicineHistoryView old) {
    super.didUpdateWidget(old);
    if (widget.initialKey != old.initialKey && widget.initialKey != null) _key = widget.initialKey;
    if (_loadKey != _movesFor) _load();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _sub?.cancel();
    super.dispose();
  }

  void _setPeriod(_Period p) {
    setState(() {
      _period = p;
      _open.clear();
    });
    if (_loadKey != _movesFor) _load();
  }

  Future<void> _pickDates() async {
    final picked = await showGmwfDateRangePicker(
      context: context,
      initialDateRange: _range,
      firstDate: DateTime(2025),
      lastDate: _today,
      helpText: 'Medicine history period',
    );
    if (picked == null || !mounted) return;
    setState(() {
      _custom = picked;
      _period = _Period.custom;
      _open.clear();
    });
    if (_loadKey != _movesFor) _load();
  }

  String _periodLabel(DateTimeRange r) {
    if (r.start == r.end) return GmwfDates.dayDmy(r.start);
    return '${GmwfDates.dmy(r.start)} to ${GmwfDates.dmy(r.end)}';
  }

  static String _dayText(DateTime d) => DateFormat('EEE, dd-MM-yyyy').format(d);
  static String _timeText(DateTime d) => DateFormat('hh:mm a').format(d.toLocal());

  // Who a dispense was for (no token numbers on screen: user, 2026-12-10).
  final Map<String, StockDayPatient> _patients = {};

  StockDayPatient _patientOf(StockHistoryEntry e) {
    final serial = e.tokenSerial;
    if (serial.isEmpty) return StockDayPatient.unknown;
    return _patients.putIfAbsent('${e.pool}|$serial', () {
      final slash = e.pool.indexOf('/');
      final branch = slash < 0 ? e.pool : e.pool.substring(0, slash);
      return StockDayBook.patientFor(serial, branch: branch, lookUp: widget.moves == null);
    });
  }

  /// Plain words for one change ("Given to Amina (child)").
  String _whatText(StockHistoryEntry e) {
    switch (e.kind) {
      case StockMoveKind.dispense:
        final p = _patientOf(e);
        if (!p.found || p.name.trim().isEmpty) return 'Given to a patient';
        final who = p.isChild == null
            ? 'Given to ${p.name.trim()}'
            : 'Given to ${p.name.trim()} (${p.isChild! ? 'child' : 'adult'})';
        return p.days.isEmpty ? who : '$who, ${p.days}';
      case StockMoveKind.restock:
        final d = widget.moves == null ? StockDelivery.forMovementRef(e.ref) : null;
        return d == null ? 'New stock added to the shelf' : 'New stock added to the shelf. ${d.describe()}';
      case StockMoveKind.returned:
        return 'Returned to the shelf';
      case StockMoveKind.count:
        return e.ref.trim().toLowerCase().startsWith('expired:') ? 'Expired: written off' : 'Shelf counted, figure set';
      case StockMoveKind.adjust:
        final r = e.ref.trim();
        if (r.startsWith(StockRemoval.refPrefix)) return 'Removed from stock: ${StockRemoval.noteForRef(r)}';
        if (StockBaseLog.isBaseChangeRef(r)) return StockBaseLog.describeRef(r);
        return r.startsWith('req_') || r.startsWith('request|') ? 'Corrected (approved request)' : 'Corrected';
    }
  }

  StockMedicineHistory? _history() {
    final moves = _moves;
    final key = _key;
    if (moves == null || key == null) return null;
    final r = _range;
    return StockMedicineHistory.build(
      key: key,
      from: r.start,
      to: r.end,
      batches: widget.batches,
      moves: moves,
      fullFrom: widget.fullFrom ?? StockDayBook.firstFullDay(now: _today),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final medicines = StockMedicineHistory.medicines(widget.batches);
    if (_key != null && !medicines.any((m) => m.key == _key)) _key = null;
    final h = _history();

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _header(c, medicines, h),
          const SizedBox(height: 8),
          if (_key == null)
            const GmwfEmptyState(
              illustration: GEmptyIllustrationKind.search,
              title: 'Choose a medicine',
              message: 'Pick a medicine above to see, day by day, when stock was added, given to patients or '
                  'corrected, and how much was left after each.',
              compact: true,
            )
          else if (h == null)
            GmwfLoading(message: 'Reading this medicine\'s history…')
          else ...[
            _totals(c, h),
            if (!h.complete) ...[
              const SizedBox(height: 8),
              _note(
                c,
                c.warning,
                c.warningBg,
                'This PC keeps every stock change only from ${GmwfDates.dmy(h.fullFrom)}. Before that only '
                'medicine given to patients is kept, so additions before that day are missing here.',
              ),
            ],
            if (h.wentBelowZero) ...[
              const SizedBox(height: 8),
              _note(
                c,
                c.danger,
                c.dangerBg,
                'The stock goes below 0 at some point (red). A figure was changed without a recorded entry, '
                'or medicine was given before its stock was entered. Count it on the shelf.',
              ),
            ],
            const SizedBox(height: 10),
            _daysTable(c, h),
            const SizedBox(height: 8),
            Text(
              'Figures are this PC\'s. The LAN server PC has every desk\'s changes. Stock at the end = the figure '
              'in the app now minus every change made after the period. Batches of this medicine (different '
              'expiry months) are added together; moving stock between them is not shown.',
              style: TextStyle(fontSize: 11, color: c.textMuted),
            ),
          ],
        ],
      ),
    );
  }

  // ── Header ────────────────────────────────────────────────────────────────

  Widget _header(
    GComfortColors c,
    List<({String key, String name, String form, String dose, double qty})> medicines,
    StockMedicineHistory? h,
  ) {
    Widget chip(_Period p, String label) {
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

    String medLabel(({String key, String name, String form, String dose, double qty}) m) =>
        [m.name, m.form, m.dose].where((s) => s.isNotEmpty).join(' · ');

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
              Icon(GIcons.history, size: 18, color: c.brand),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Medicine history  ·  ${_periodLabel(_range)}',
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: c.textPrimary),
                ),
              ),
              const SizedBox(width: 8),
              LedgerDownloadButton(report: () async => h == null ? null : _report(h)),
            ],
          ),
          const SizedBox(height: 8),
          GmwfSelect<String>(
            label: 'Medicine',
            hint: 'Choose a medicine…',
            expand: true,
            value: _key ?? '',
            searchAfter: 8,
            items: [
              for (final m in medicines)
                GmwfSelectItem(m.key, medLabel(m), subtitle: '${_q(m.qty)} in stock now'),
            ],
            onChanged: (k) => setState(() {
              _key = k;
              _open.clear();
            }),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              chip(_Period.thisMonth, 'This month'),
              chip(_Period.lastMonth, 'Last month'),
              chip(_Period.last3, 'Last 3 months'),
              chip(_Period.custom, _period == _Period.custom ? 'Dates: ${_periodLabel(_range)}' : 'Pick dates…'),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            'One line per day with a change. Tap a day to see each entry, who made it and the stock left after it.',
            style: TextStyle(fontSize: 11.5, color: c.textSecondary),
          ),
        ],
      ),
    );
  }

  Widget _totals(GComfortColors c, StockMedicineHistory h) {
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
            Text(label, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: c.textMuted)),
            const SizedBox(height: 2),
            Text(value, style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: fg)),
            Text(hint, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 10.5, color: c.textMuted)),
          ],
        ),
      ),
    );
    const gap = SizedBox(width: 6);
    return Row(
      children: [
        tile('At the start', _q(h.opening), h.opening < 0 ? c.danger : c.textPrimary, GmwfDates.dmy(h.from)),
        gap,
        tile('Added', '+${_q(h.added)}', c.success, 'new stock'),
        gap,
        tile('Given', '−${_q(h.given)}', c.info, '${h.patients} patients'),
        gap,
        tile('Damaged', h.removed == 0 ? '0' : '−${_q(h.removed)}', h.removed == 0 ? c.textSecondary : c.danger, 'expired, lost'),
        gap,
        tile('Corrected', _signed(h.corrected), h.corrected == 0 ? c.textSecondary : c.warning, 'edits, counts'),
        gap,
        tile('At the end', _q(h.closing), c.brandStrong, GmwfDates.dmy(h.to)),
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
        Expanded(child: Text(text, style: TextStyle(fontSize: 12, color: c.textPrimary))),
      ],
    ),
  );

  // ── Days ──────────────────────────────────────────────────────────────────

  Widget _daysTable(GComfortColors c, StockMedicineHistory h) {
    if (h.days.isEmpty) {
      return GmwfEmptyState(
        illustration: GEmptyIllustrationKind.activity,
        title: 'No change in this period',
        message: 'Nothing was added, given or corrected. The stock stayed at ${_q(h.closing)}.',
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
              for (var i = 0; i < h.days.length; i++) ...[
                narrow ? _narrowDay(c, h.days[i], i) : _wideDay(c, h.days[i], i),
                if (_open.contains(h.days[i].day)) _entries(c, h.days[i]),
              ],
            ],
          ),
        );
      },
    );
  }

  static const _numW = 92.0;

  Widget _headRow(GComfortColors c) {
    final st = TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: c.textSecondary);
    Widget n(String t) => SizedBox(width: _numW, child: Text(t, textAlign: TextAlign.right, style: st));
    return Container(
      color: c.surfaceSunken,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      child: Row(
        children: [
          Expanded(child: Text('Day', style: st)),
          n('Start of day'),
          n('Added'),
          n('Given'),
          n('Damaged'),
          n('Corrected'),
          n('End of day'),
          n('Patients'),
          const SizedBox(width: 28),
        ],
      ),
    );
  }

  Widget _cell(GComfortColors c, String text, Color color, {bool bold = false}) => SizedBox(
    width: _numW,
    child: Text(
      text,
      textAlign: TextAlign.right,
      style: TextStyle(fontSize: 13, fontWeight: bold ? FontWeight.w800 : FontWeight.w600, color: color),
    ),
  );

  void _toggle(DateTime d) => setState(() => _open.contains(d) ? _open.remove(d) : _open.add(d));

  Widget _wideDay(GComfortColors c, StockHistoryDay d, int i) {
    final open = _open.contains(d.day);
    return InkWell(
      onTap: () => _toggle(d.day),
      child: Container(
        decoration: BoxDecoration(
          color: open ? c.brandSoft.withValues(alpha: 0.5) : (i.isOdd ? c.surfaceSunken.withValues(alpha: 0.45) : null),
          border: Border(top: BorderSide(color: c.border.withValues(alpha: 0.6))),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        child: Row(
          children: [
            Expanded(
              child: Text(_dayText(d.day),
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: c.textPrimary)),
            ),
            _cell(c, _q(d.opening), d.opening < 0 ? c.danger : c.textPrimary),
            _cell(c, d.added == 0 ? '—' : '+${_q(d.added)}', d.added == 0 ? c.textMuted : c.success),
            _cell(c, d.given == 0 ? '—' : '−${_q(d.given)}', d.given == 0 ? c.textMuted : c.info),
            _cell(c, d.removed == 0 ? '—' : '−${_q(d.removed)}', d.removed == 0 ? c.textMuted : c.danger),
            _cell(c, d.corrected == 0 ? '—' : _signed(d.corrected), d.corrected == 0 ? c.textMuted : c.warning),
            _cell(c, _q(d.closing), d.closing < 0 ? c.danger : c.brandStrong, bold: true),
            _cell(c, d.patients == 0 ? '—' : '${d.patients}', c.textSecondary),
            SizedBox(
              width: 28,
              child: Icon(open ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: 18, color: c.textMuted),
            ),
          ],
        ),
      ),
    );
  }

  Widget _narrowDay(GComfortColors c, StockHistoryDay d, int i) {
    Widget fig(String label, String v, Color color) => Expanded(
      child: Column(
        children: [
          Text(label, style: TextStyle(fontSize: 10, color: c.textMuted)),
          Text(v, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: color)),
        ],
      ),
    );
    final open = _open.contains(d.day);
    return InkWell(
      onTap: () => _toggle(d.day),
      child: Container(
        decoration: BoxDecoration(
          color: open ? c.brandSoft.withValues(alpha: 0.5) : null,
          border: i == 0 ? null : Border(top: BorderSide(color: c.border.withValues(alpha: 0.6))),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(_dayText(d.day),
                      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: c.textPrimary)),
                ),
                if (d.patients > 0)
                  Text('${d.patients} patients', style: TextStyle(fontSize: 11, color: c.textMuted)),
                Icon(open ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: 18, color: c.textMuted),
              ],
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                fig('Start', _q(d.opening), d.opening < 0 ? c.danger : c.textPrimary),
                fig('Added', d.added == 0 ? '—' : '+${_q(d.added)}', d.added == 0 ? c.textMuted : c.success),
                fig('Given', d.given == 0 ? '—' : '−${_q(d.given)}', d.given == 0 ? c.textMuted : c.info),
                fig('Dmg.', d.removed == 0 ? '—' : '−${_q(d.removed)}', d.removed == 0 ? c.textMuted : c.danger),
                fig('Corr.', d.corrected == 0 ? '—' : _signed(d.corrected), d.corrected == 0 ? c.textMuted : c.warning),
                fig('End', _q(d.closing), d.closing < 0 ? c.danger : c.brandStrong),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _entries(GComfortColors c, StockHistoryDay d) {
    return Container(
      color: c.surfaceSunken.withValues(alpha: 0.6),
      padding: const EdgeInsets.fromLTRB(20, 6, 12, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final e in d.entries)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 74,
                    child: Text(_timeText(e.at), style: TextStyle(fontSize: 12, color: c.textSecondary)),
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(_whatText(e), style: TextStyle(fontSize: 12.5, color: c.textPrimary)),
                        if (e.by.isNotEmpty)
                          Text('by ${e.by}', style: TextStyle(fontSize: 11, color: c.textMuted)),
                      ],
                    ),
                  ),
                  SizedBox(
                    width: 70,
                    child: Text(
                      _signed(e.delta),
                      textAlign: TextAlign.right,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                        color: e.delta >= 0 ? c.success : c.info,
                      ),
                    ),
                  ),
                  SizedBox(
                    width: 104,
                    child: Text(
                      'left: ${_q(e.balanceAfter)}',
                      textAlign: TextAlign.right,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: e.balanceAfter < 0 ? c.danger : c.textSecondary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  // ── Download ──────────────────────────────────────────────────────────────

  LedgerReport _report(StockMedicineHistory h) {
    final med = [h.name, h.form, h.dose].where((s) => s.isNotEmpty).join(' · ');
    final r = _range;
    return LedgerReport(
      title: 'Medicine history: $med',
      place: widget.branchLabel,
      period: _periodLabel(r),
      fileBase: 'GMWF_Medicine_history_${h.name}_${widget.branchId}_'
          '${DateFormat('yyyyMMdd').format(r.start)}-${DateFormat('yyyyMMdd').format(r.end)}',
      notes: [
        'What this shows: how much of $med was in stock, day by day, and every time stock was added, '
        'given to a patient, removed (damaged, expired or lost) or corrected.',
        'Stock at the start of the period: ${_q(h.opening)}.   Added: ${_q(h.added)}.   Given to patients: '
        '${_q(h.given)} (${h.patients} patients).   Damaged, expired or lost: ${_q(h.removed)}.   Corrected: ${_signed(h.corrected)}.   '
        'Stock at the end: ${_q(h.closing)}.',
        'How to read a day: Stock at start of day + Added - Given - Damaged, expired or lost + Corrected = Stock at end of day. '
        '"Corrected" is an approved edit or a shelf count (it can be a minus).',
        if (!h.complete)
          'Note: this PC keeps every stock change only from ${GmwfDates.dmy(h.fullFrom)}; additions before '
          'that day are missing.',
        if (h.wentBelowZero)
          'Note: the stock goes below 0 at some point. A figure was changed without a recorded entry, or '
          'medicine was given before its stock was entered. Count it on the shelf.',
      ],
      tables: [
        LedgerTable(
          title: 'Day by day',
          headers: const [
            'Date',
            'Stock at start of day',
            'Added (new stock)',
            'Given to patients',
            'Damaged, expired or lost',
            'Corrected',
            'Stock at end of day',
            'Patients served',
          ],
          widths: const [2.0, 1.3, 1.3, 1.3, 1.3, 1.1, 1.3, 1.1],
          rows: [
            for (final d in h.days)
              [_dayText(d.day), d.opening, d.added, d.given, d.removed, d.corrected, d.closing, d.patients],
          ],
          totals: ['Whole period', h.opening, h.added, h.given, h.removed, h.corrected, h.closing, h.patients],
        ),
        LedgerTable(
          title: 'Every entry',
          headers: const ['Date', 'Time', 'What happened', 'Quantity (+ in / - out)', 'Stock left after', 'Done by'],
          widths: const [1.5, 0.9, 3.2, 1.3, 1.2, 1.8],
          rows: [
            for (final d in h.days)
              for (final e in d.entries)
                [GmwfDates.dmy(e.at.toLocal()), _timeText(e.at), _whatText(e), e.delta, e.balanceAfter, e.by],
          ],
        ),
      ],
    );
  }
}
