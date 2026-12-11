// lib/pages/dispensary/widgets/ledger_day_view.dart
//
// Report › Medicine ledger › Day-wise (user, 2026-12-10): a calendar of the chosen month;
// each day shows how many patients got medicine and how many units were given. Tapping a
// day lists that day's dispenses: patient, Child / Adult, CNIC (a child shows the guardian's
// CNIC, labelled), time, who gave it and the medicines.
//
// Figures come from StockDayBook: the dispense movements this PC keeps by day (never pruned),
// plus any still only in the movement list. Days from before day records were kept on this PC
// are shown faded with the reason, never with made-up numbers; their month total stays in the
// Month-wise view.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:gmwf/design/design_system.dart';
import 'package:gmwf/services/local_storage_service.dart';
import 'package:gmwf/services/stock/stock_change_story.dart';
import 'package:gmwf/services/stock/stock_move_class.dart';
import 'package:gmwf/services/stock/stock_day_book.dart';
import 'package:gmwf/utils/quiet_log.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:gmwf/services/stock/stock_ledger.dart';
import 'package:gmwf/services/stock/stock_movement.dart';
import 'package:gmwf/widgets/gmwf_dialog.dart';
import 'package:gmwf/widgets/gmwf_empty_state.dart';
import 'package:gmwf/widgets/gmwf_loading.dart';
import 'package:gmwf/widgets/gmwf_pickers.dart';
import 'package:gmwf_ui/gmwf_ui.dart' show GIcons, GEmptyIllustrationKind;
import 'package:intl/intl.dart';
import 'package:gmwf/services/stock/ledger_export.dart';

import 'ledger_download_button.dart';

String _fmtQty(double v) {
  if (v == v.roundToDouble()) return v.toStringAsFixed(0);
  return v.toStringAsFixed(3).replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
}

String _patientsText(int n) => n == 1 ? '1 patient' : '$n patients';

String _signedQty(double v) => v > 0 ? '+${_fmtQty(v)}' : _fmtQty(v);

/// Stock that came in, was removed (damaged / expired / lost / batch deleted) or corrected on one day.
class LedgerDayFlow {
  double added = 0;
  double removed = 0;
  double corrected = 0;
  final List<StockMovement> moves = [];
  bool get any => added != 0 || removed != 0 || corrected != 0;

  static DateTime dayOf(DateTime at) {
    final l = at.toLocal();
    return DateTime(l.year, l.month, l.day);
  }

  /// [changes] = the month's movements that are not dispensing (StockDayBook.monthChanges).
  static Map<DateTime, LedgerDayFlow> of(Iterable<StockMovement> changes) {
    final out = <DateTime, LedgerDayFlow>{};
    for (final m in changes) {
      final f = out.putIfAbsent(dayOf(m.at), LedgerDayFlow.new)..moves.add(m);
      if (m.kind == StockMoveKind.restock || m.kind == StockMoveKind.returned) {
        f.added += m.delta;
      } else if (StockMoveClasses.of(m) == StockMoveClass.removed) {
        f.removed -= m.delta;
      } else {
        f.corrected += m.delta;
      }
    }
    return out;
  }
}

class LedgerDayView extends StatefulWidget {
  const LedgerDayView({
    super.key,
    required this.month,
    required this.branchId,
    required this.pools,
    this.onlyMedicineIds,
    this.nameOf,
    this.moves,
    this.now,
    this.since,
    this.stockNow,
    this.movesSince,
  });

  /// One medicine picked: its stock on the shelf now (batches added together). Then each day
  /// shows the stock left at its end. Null = all medicines (no "left" figure).
  final double? stockNow;

  /// Tests only: every movement from the 1st of the month to now (else StockDayBook.loadSince).
  final Iterable<StockMovement>? movesSince;

  /// Tests only: first day with day detail (else [StockDayBook.firstDetailedDay]).
  final DateTime? since;

  /// Any day of the month to show.
  final DateTime month;
  final String branchId;

  /// Stock pool keys (branch, or branch/camp).
  final Set<String> pools;

  /// Only these batches (one medicine picked in the ledger); null = all medicines.
  final Set<String>? onlyMedicineIds;

  /// Display name of a movement's medicine.
  final String Function(StockMovement m)? nameOf;

  /// Tests only: movement maps instead of the PC's movement box.
  final Iterable<dynamic>? moves;

  /// Tests only: today.
  final DateTime? now;

  @override
  State<LedgerDayView> createState() => _LedgerDayViewState();
}

class _LedgerDayViewState extends State<LedgerDayView> {
  StreamSubscription<Set<String>>? _sub;
  Timer? _debounce;

  /// This month's dispense movements (day book + movement list); null while loading.
  List<Map>? _loaded;
  String _loadedFor = '';
  int _loadSeq = 0;

  String get _loadKey {
    final p = widget.pools.toList()..sort();
    return '${widget.month.year}-${widget.month.month}|${p.join(',')}|${widget.onlyMedicineIds?.join(',') ?? 'all'}|${widget.stockNow}';
  }

  /// One medicine picked: every movement from the 1st of the month to now (stock left per day).
  List<StockMovement>? _since;

  /// Day → tokens this PC shows as dispensed (to spot days whose dispense records are not all here).
  Map<int, int>? _dispensedTok;

  Future<void> _load() async {
    if (widget.moves != null) return;
    final seq = ++_loadSeq;
    final key = _loadKey;
    final start = DateTime(widget.month.year, widget.month.month);
    final list = await StockDayBook.loadMonth(start, widget.pools);
    final since = widget.stockNow == null || widget.onlyMedicineIds == null
        ? null
        : await StockDayBook.loadSince(start, widget.pools);
    Map<int, int>? tok;
    try {
      if (Hive.isBoxOpen(LocalStorageService.entriesBox)) {
        tok = StockDayCoverage.dispensedTokens(
            month: start, branchId: widget.branchId, entries: Hive.box(LocalStorageService.entriesBox).values);
      }
    } catch (e, st) {
      logQuiet(e, st, 'ledger_day_view#coverage');
    }
    if (!mounted || seq != _loadSeq) return;
    setState(() {
      _dispensedTok = tok;
      _loaded = list;
      _since = since;
      _loadedFor = key;
    });
  }

  /// Stock of the picked medicine at the end of [day] (now minus every change after it);
  /// null when all medicines are shown or it cannot be worked out.
  double? _leftAfter(DateTime day) {
    final now = widget.stockNow;
    final ids = widget.onlyMedicineIds;
    final since = widget.movesSince ?? _since;
    if (now == null || ids == null || since == null) return null;
    final end = DateTime(day.year, day.month, day.day + 1);
    var after = 0.0;
    for (final m in since) {
      if (ids.contains(m.medicineId) && !m.at.toLocal().isBefore(end)) after += m.delta;
    }
    return now - after;
  }

  Iterable<dynamic>? get _moves => widget.moves ?? _loaded;

  @override
  void initState() {
    super.initState();
    if (widget.moves == null) {
      _load();
      // New dispenses arrive as movements: reload once per burst.
      _sub = StockLedger.changes.listen((_) {
        _debounce?.cancel();
        _debounce = Timer(const Duration(milliseconds: 800), _load);
      });
    }
  }

  @override
  void didUpdateWidget(covariant LedgerDayView old) {
    super.didUpdateWidget(old);
    if (widget.moves == null && _loadKey != _loadedFor) {
      _loaded = null;
      _load();
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _sub?.cancel();
    super.dispose();
  }

  DateTime get _today {
    final n = widget.now ?? DateTime.now();
    return DateTime(n.year, n.month, n.day);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final month = DateTime(widget.month.year, widget.month.month);
    final moves = _moves;
    if (moves == null) {
      return GmwfLoading(message: 'Loading ${DateFormat('MMMM yyyy').format(month)} day by day…');
    }
    final days = StockDayBook.monthDays(
      month: month,
      pools: widget.pools,
      onlyMedicineIds: widget.onlyMedicineIds,
      nameOf: widget.nameOf,
      moves: moves,
    );
    final changes = StockDayBook.monthChanges(
      month: month,
      pools: widget.pools,
      onlyMedicineIds: widget.onlyMedicineIds,
      moves: moves,
    );
    final added = changes
        .where((m) => m.kind == StockMoveKind.restock || m.kind == StockMoveKind.returned)
        .fold<double>(0, (s, m) => s + m.delta);
    final firstDetailed = widget.since ?? StockDayBook.firstDetailedDay(now: _today);
    final daysInMonth = DateUtils.getDaysInMonth(month.year, month.month);
    final monthHasOldDays = DateTime(month.year, month.month, 1).isBefore(firstDetailed);
    final monthAllOld = days.isEmpty && DateTime(month.year, month.month, daysInMonth).isBefore(firstDetailed);

    var patients = 0;
    var units = 0.0;
    for (final s in days.values) {
      patients += s.patients;
      units += s.units;
    }
    final maxPatients = days.values.fold<int>(0, (m, s) => s.patients > m ? s.patients : m);
    final flows = LedgerDayFlow.of(changes);
    // Days whose dispense records are not all on this PC (a desk that did not dispense them).
    final recorded = StockDayCoverage.recordedTokens(month: month, pools: widget.pools, moves: moves);
    final short = <int, (int, int)>{
      for (final e in (_dispensedTok ?? const <int, int>{}).entries)
        if ((recorded[e.key] ?? 0) < e.value) e.key: (recorded[e.key] ?? 0, e.value),
    };
    final removed = flows.values.fold<double>(0, (s, f) => s + f.removed);
    final corrected = flows.values.fold<double>(0, (s, f) => s + f.corrected);
    // One medicine: stock at the start of the month and now (user, 2026-12-11).
    final atStart = _leftAfter(DateTime(month.year, month.month, 0));
    final monthEnd = DateTime(month.year, month.month, daysInMonth);
    final isPast = monthEnd.isBefore(_today);
    final atEnd = isPast ? _leftAfter(monthEnd) : widget.stockNow;
    final single = widget.stockNow != null && widget.onlyMedicineIds != null;

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 20),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: c.border),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Icon(GIcons.calendar, size: 18, color: c.brand),
                Text(
                  DateFormat('MMMM yyyy').format(month),
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: c.textPrimary),
                ),
                _chip(c, _patientsText(patients), c.brandStrong, c.brandSoft),
                _chip(c, '${_fmtQty(units)} units given', c.info, c.infoBg),
                if (single && atStart != null) _chip(c, 'At start of month: ${_fmtQty(atStart)}', c.textPrimary, c.surfaceSunken),
                if (added > 0) _chip(c, '+${_fmtQty(added)} added', c.success, c.successBg),
                if (removed != 0) _chip(c, '-${_fmtQty(removed)} damaged, expired or lost', c.danger, c.dangerBg),
                if (corrected != 0) _chip(c, '${_signedQty(corrected)} corrected', c.warning, c.warningBg),
                _chip(c, '${days.length} days with dispensing', c.textSecondary, c.surfaceSunken),
                if (single && atEnd != null)
                  _stockNowChip(c, isPast ? 'At end of month' : 'In stock now', atEnd),
                LedgerDownloadButton(report: () async => _report(month, days, changes)),
              ],
            ),
            if (short.isNotEmpty) ...[
              const SizedBox(height: 8),
              Container(
                key: const ValueKey('ledger-day-short'),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: c.warningBg,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: c.warning.withValues(alpha: 0.4)),
                ),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Icon(GIcons.warning, size: 16, color: c.warning),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Not complete on this PC: on ${short.length} ${short.length == 1 ? 'day' : 'days'} (marked amber) this PC '
                      'holds the dispense record of only some of the patients it shows as dispensed '
                      '(${(short.entries.toList()..sort((a, b) => a.key.compareTo(b.key))).map((e) => '${e.key}: ${e.value.$1} of ${e.value.$2}').join(', ')}). '
                      'Those patients were served on another PC and the record did not reach this one. '
                      'The LAN server PC keeps every dispense: open this report there for the full figures.',
                      style: TextStyle(fontSize: 12, color: c.textPrimary),
                    ),
                  ),
                ]),
              ),
            ],
            if (monthHasOldDays) ...[
              const SizedBox(height: 8),
              Row(
                children: [
                  Icon(GIcons.info, size: 15, color: c.warning),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'Day details on this PC start on ${GmwfDates.dmy(firstDetailed)} (when day '
                      'records began to be kept). Earlier days show no figures here; their month '
                      'total is in the Month-wise view.',
                      style: TextStyle(fontSize: 11.5, color: c.textSecondary),
                    ),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 10),
            if (monthAllOld)
              const GmwfEmptyState(
                illustration: GEmptyIllustrationKind.activity,
                title: 'No day details for this month',
                message:
                    'This month is from before day records were kept on this PC. '
                    'See the Month-wise view for this month\'s totals.',
                compact: true,
              )
            else
              _grid(c, month, days, flows, short, firstDetailed, maxPatients),
          ],
        ),
      ),
    );
  }

  Widget _chip(GComfortColors c, String text, Color fg, Color bg) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
    decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(6)),
    child: Text(
      text,
      style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: fg),
    ),
  );

  Widget _grid(
    GComfortColors c,
    DateTime month,
    Map<int, StockDaySummary> days,
    Map<DateTime, LedgerDayFlow> flows,
    Map<int, (int, int)> short,
    DateTime firstDetailed,
    int maxPatients,
  ) {
    const labels = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    final count = DateUtils.getDaysInMonth(month.year, month.month);
    final lead = DateTime(month.year, month.month, 1).weekday - 1; // Monday first
    return LayoutBuilder(
      builder: (context, box) {
        const gap = 4.0;
        final cellW = ((box.maxWidth - gap * 6) / 7).clamp(30.0, 400.0);
        final roomy = cellW >= 92;
        final cellH = roomy ? 120.0 : 60.0;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                for (var i = 0; i < 7; i++) ...[
                  if (i > 0) const SizedBox(width: gap),
                  Expanded(
                    child: Center(
                      child: Text(
                        labels[i],
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: i == 6 ? c.warning : c.textMuted,
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 6),
            GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 7,
                mainAxisSpacing: gap,
                crossAxisSpacing: gap,
                mainAxisExtent: cellH,
              ),
              itemCount: lead + count,
              itemBuilder: (context, i) {
                if (i < lead) return const SizedBox.shrink();
                final day = DateTime(month.year, month.month, i - lead + 1);
                return _dayCell(c, day, days[day.day], flows[day], short[day.day], firstDetailed, maxPatients, roomy);
              },
            ),
          ],
        );
      },
    );
  }

  /// Stock now / at the end of the month, larger than the other chips (user, 2026-12-11:
  /// "why not the current stock as well").
  Widget _stockNowChip(GComfortColors c, String label, double v) => Container(
    key: const ValueKey('ledger-day-stock-now'),
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
    decoration: BoxDecoration(
      color: c.brandSoft,
      borderRadius: BorderRadius.circular(8),
      border: Border.all(color: c.brand),
    ),
    child: Text.rich(TextSpan(children: [
      TextSpan(text: '$label: ', style: TextStyle(fontSize: 12, color: c.brandStrong)),
      TextSpan(
        text: _fmtQty(v),
        style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: v < 0 ? c.danger : c.brandStrong),
      ),
    ])),
  );

  Widget _dayCell(
    GComfortColors c,
    DateTime day,
    StockDaySummary? s,
    LedgerDayFlow? flow,
    (int, int)? short,
    DateTime firstDetailed,
    int maxPatients,
    bool roomy,
  ) {
    final future = day.isAfter(_today);
    final old = day.isBefore(firstDetailed);
    final isToday = day == _today;
    final gave = s != null && (s.patients > 0 || s.units > 0);
    final moved = flow != null && flow.any;
    final has = gave || moved;
    final left = future ? null : _leftAfter(day);
    // Busier days are a little stronger (never the only sign: the figures are written).
    final strength = gave && maxPatients > 0 ? (s.patients / maxPatients).clamp(0.15, 1.0) : 0.0;
    final fill = gave
        ? Color.lerp(c.surface, c.brandSoft, 0.35 + 0.65 * strength)!
        : (moved ? c.surface : c.surfaceSunken);
    final faded = future || (old && !has);

    final parts = <String>[
      if (gave) '${_patientsText(s.patients)}, ${_fmtQty(s.units)} units given',
      if (moved && flow.added != 0) '${_fmtQty(flow.added)} added',
      if (moved && flow.removed != 0) '${_fmtQty(flow.removed)} damaged, expired or lost',
      if (moved && flow.corrected != 0) '${_signedQty(flow.corrected)} corrected',
      if (left != null) '${_fmtQty(left)} left at the end of the day',
    ];
    final shortNote = short == null
        ? ''
        : ' · only ${short.$1} of ${short.$2} dispensed patients have their record on this PC';
    final tooltip = has
        ? '${GmwfDates.dayDmy(day)}: ${parts.join(' · ')}$shortNote'
        : old
        ? '${GmwfDates.dayDmy(day)}: no day record on this PC (from before day records were kept)'
        : future
        ? GmwfDates.dayDmy(day)
        : '${GmwfDates.dayDmy(day)}: nothing given or changed${left == null ? '' : ' · ${_fmtQty(left)} left'}';

    Widget line(String text, Color color, {bool bold = false}) => Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(fontSize: bold ? 11.5 : 10.5, fontWeight: bold ? FontWeight.w700 : FontWeight.w600, color: color),
    );

    final cell = Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      decoration: BoxDecoration(
        color: fill,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: short != null ? c.warning : (isToday ? c.brand : (has ? c.brand.withValues(alpha: 0.25) : c.border)),
          width: isToday || short != null ? 1.6 : 1,
        ),
      ),
      child: Opacity(
        opacity: faded ? 0.45 : 1,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              Text(
                '${day.day}',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: isToday ? FontWeight.w800 : FontWeight.w600,
                  color: day.weekday == DateTime.sunday ? c.warning : c.textPrimary,
                ),
              ),
              const Spacer(),
              if (roomy && left != null)
                Flexible(
                  child: Text(
                    '${_fmtQty(left)} left',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: left < 0 ? c.danger : c.textSecondary),
                  ),
                ),
            ]),
            const Spacer(),
            if (roomy) ...[
              if (gave) line(_patientsText(s.patients), c.brandStrong, bold: true),
              if (gave) line('${_fmtQty(s.units)} given', c.textSecondary),
              if (moved && flow.added != 0) line('+${_fmtQty(flow.added)} added', c.success),
              if (moved && flow.removed != 0) line('-${_fmtQty(flow.removed)} removed', c.danger),
              if (moved && flow.corrected != 0) line('${_signedQty(flow.corrected)} corrected', c.warning),
              if (!has && old && !future) line('—', c.textMuted),
              if (short != null) line('${short.$1} of ${short.$2} recorded here', c.warning, bold: true),
            ] else ...[
              // Narrow: patients, then small coloured marks for stock in / out.
              if (gave) line('${s.patients} pt', c.brandStrong, bold: true),
              if (moved)
                Row(children: [
                  if (flow.added != 0) _dot(c.success),
                  if (flow.removed != 0) _dot(c.danger),
                  if (flow.corrected != 0) _dot(c.warning),
                ]),
              if (!has && old && !future) line('—', c.textMuted),
              if (short != null) line('${short.$1}/${short.$2}', c.warning, bold: true),
            ],
          ],
        ),
      ),
    );

    return Tooltip(
      message: tooltip,
      child: InkWell(
        key: ValueKey('ledger_day_${day.day}'),
        borderRadius: BorderRadius.circular(8),
        onTap: has ? () => _openDay(day, s ?? StockDaySummary(day), flow) : null,
        child: cell,
      ),
    );
  }

  Widget _dot(Color color) => Container(
    width: 7,
    height: 7,
    margin: const EdgeInsetsDirectional.only(end: 3, top: 2),
    decoration: BoxDecoration(color: color, shape: BoxShape.circle),
  );

  Future<void> _openDay(DateTime day, StockDaySummary s, LedgerDayFlow? flow) {
    final list = StockDayBook.dayDispenses(
      day: day,
      pools: widget.pools,
      onlyMedicineIds: widget.onlyMedicineIds,
      nameOf: widget.nameOf,
      moves: _moves ?? const [],
    );
    return showDialog<void>(
      context: context,
      builder: (_) => LedgerDayDialog(
        day: day,
        summary: s,
        dispenses: list,
        lookUp: widget.moves == null,
        changes: flow?.moves ?? const [],
        nameOf: widget.nameOf,
        left: _leftAfter(day),
      ),
    );
  }

  /// Plain words for the download when some days are not complete on this PC.
  String _shortText(DateTime month) {
    final tok = _dispensedTok;
    if (tok == null) return '';
    final rec = StockDayCoverage.recordedTokens(month: month, pools: widget.pools, moves: _moves ?? const []);
    final days = [
      for (final e in (tok.entries.toList()..sort((a, b) => a.key.compareTo(b.key))))
        if ((rec[e.key] ?? 0) < e.value) '${e.key}: ${rec[e.key] ?? 0} of ${e.value}',
    ];
    if (days.isEmpty) return '';
    return 'NOT COMPLETE ON THIS PC: on these days only some of the patients shown as dispensed have their '
        'dispense record on this PC (${days.join(', ')}). They were served on another PC. Make this report '
        'on the LAN server PC for the full figures.';
  }

  // ── Download (Excel / PDF, in plain words) ─────────────────────────────────

  LedgerReport? _report(DateTime month, Map<int, StockDaySummary> days, List<StockMovement> changes) {
    if (days.isEmpty && changes.isEmpty) return null;
    final sorted = days.values.toList()..sort((a, b) => a.day.compareTo(b.day));
    final patientsRows = <List<Object?>>[];
    final cache = <String, StockDayPatient>{};
    for (final s in sorted) {
      final list = StockDayBook.dayDispenses(
        day: s.day,
        pools: widget.pools,
        onlyMedicineIds: widget.onlyMedicineIds,
        nameOf: widget.nameOf,
        moves: _moves ?? const [],
      )..sort((a, b) => a.at.compareTo(b.at));
      for (final d in list) {
        final p = cache.putIfAbsent('${d.pool}|${d.serial}', () {
          if (d.serial.isEmpty) return StockDayPatient.unknown;
          final slash = d.pool.indexOf('/');
          final branch = slash < 0 ? d.pool : d.pool.substring(0, slash);
          return StockDayBook.patientFor(d.serial, branch: branch, lookUp: widget.moves == null);
        });
        final meds = d.medicines.map((l) => '${l.name} × ${_fmtQty(l.units)}').join(', ');
        final pack = d.lines.where((l) => l.packaging).map((l) => '${l.name} × ${_fmtQty(l.units)}').join(', ');
        patientsRows.add([
          DateFormat('EEE, dd-MM-yyyy').format(d.at.toLocal()),
          DateFormat('hh:mm a').format(d.at.toLocal()),
          p.found && p.name.trim().isNotEmpty ? p.name.trim() : 'Not on this PC',
          p.kindLabel,
          p.cnic.isEmpty ? '' : (p.isChild == true ? '${p.cnic} (guardian)' : p.cnic),
          p.days.isEmpty ? 'Not known' : p.days,
          meds.isEmpty ? '—' : meds,
          pack,
          d.by,
        ]);
      }
    }
    final patients = sorted.fold<int>(0, (n, s) => n + s.patients);
    final units = sorted.fold<double>(0, (n, s) => n + s.units);
    final pack = sorted.fold<double>(0, (n, s) => n + s.packUnits);
    final monthText = DateFormat('MMMM yyyy').format(month);

    // Stock that came in (or was corrected) this month: per day, and every entry with who.
    bool isIn(StockMovement m) => m.kind == StockMoveKind.restock || m.kind == StockMoveKind.returned;
    final addedByDay = <DateTime, double>{};
    final correctedByDay = <DateTime, double>{};
    final removedByDay = <DateTime, double>{};
    DateTime dayOf(DateTime at) {
      final l = at.toLocal();
      return DateTime(l.year, l.month, l.day);
    }

    for (final m in changes) {
      final d = dayOf(m.at);
      if (isIn(m)) {
        addedByDay[d] = (addedByDay[d] ?? 0) + m.delta;
      } else if (StockMoveClasses.of(m) == StockMoveClass.removed) {
        removedByDay[d] = (removedByDay[d] ?? 0) - m.delta;
      } else {
        correctedByDay[d] = (correctedByDay[d] ?? 0) + m.delta;
      }
    }
    final added = addedByDay.values.fold<double>(0, (s, v) => s + v);
    final corrected = correctedByDay.values.fold<double>(0, (s, v) => s + v);
    final removed = removedByDay.values.fold<double>(0, (s, v) => s + v);
    final givenByDay = {for (final s in sorted) s.day: s};
    final allDays = {...givenByDay.keys, ...addedByDay.keys, ...removedByDay.keys, ...correctedByDay.keys}.toList()..sort();
    String signed(double v) => v > 0 ? '+${_fmtQty(v)}' : _fmtQty(v);
    // One medicine: stock at the start, now, and left at the end of each day (user, 2026-12-11).
    final single = widget.stockNow != null && widget.onlyMedicineIds != null;
    final startLeft = single ? _leftAfter(DateTime(month.year, month.month, 0)) : null;
    final monthEndDay = DateTime(month.year, month.month + 1, 0);
    final endLeft = single ? (monthEndDay.isBefore(_today) ? _leftAfter(monthEndDay) : widget.stockNow) : null;

    final requests = <Map>[];
    if (widget.moves == null) {
      for (final boxName in ['local_edit_requests', LocalStorageService.restockRequestsBox]) {
        try {
          if (Hive.isBoxOpen(boxName)) requests.addAll(Hive.box(boxName).values.whereType<Map>());
        } catch (e, st) {
          logQuiet(e, st, 'ledger_day_view#requests');
        }
      }
    }
    final changeRows = <List<Object?>>[];
    for (final m in changes) {
      final story = StockChangeStory.of(m, requests);
      final name = (widget.nameOf?.call(m) ?? m.name).trim();
      final expiry = RegExp(r'(\d{4})-(\d{2})-\d{2}$').firstMatch(m.medicineId) ??
          RegExp(r'\d{2}-(\d{2})-(\d{4})$').firstMatch(m.medicineId);
      var expiryText = '';
      if (expiry != null) {
        expiryText = expiry.group(1)!.length == 4 ? '${expiry.group(2)}-${expiry.group(1)}' : '${expiry.group(1)}-${expiry.group(2)}';
      }
      changeRows.add([
        DateFormat('EEE, dd-MM-yyyy').format(m.at.toLocal()),
        DateFormat('hh:mm a').format(m.at.toLocal()),
        name.isEmpty ? 'Unknown medicine' : name,
        expiryText,
        story.what,
        signed(m.delta),
        story.whoLines().join(' · '),
        story.delivery.isNotEmpty
            ? story.delivery
            : (m.kind == StockMoveKind.restock ? 'Not recorded (entered before delivery details were asked)' : ''),
        story.reason,
      ]);
    }

    return LedgerReport(
      title: widget.onlyMedicineIds == null
          ? 'Medicine given and added, day by day'
          : 'One medicine given and added, day by day',
      place: widget.branchId.isEmpty ? '' : '${widget.branchId[0].toUpperCase()}${widget.branchId.substring(1)}',
      period: monthText,
      fileBase: 'GMWF_Medicine_given_by_day_${widget.branchId}_${DateFormat('yyyy_MM').format(month)}',
      notes: [
        'What this shows: in $monthText, on each day how much medicine was given to patients and how much '
        'stock was added; then every stock entry (when, how much, who), then every patient with the medicines they got.',
        'Whole month: ${_patientsText(patients)}, ${_fmtQty(units)} units of medicine given on ${sorted.length} days; '
        '${_fmtQty(added)} units added on ${addedByDay.length} ${addedByDay.length == 1 ? 'day' : 'days'}'
        '${removed != 0 ? '; ${_fmtQty(removed)} units removed as damaged, expired or lost' : ''}'
        '${corrected != 0 ? '; corrections ${signed(corrected)}' : ''}.',
        '"Units" are tablets, bottles, injections and so on, as counted in the stock. Packaging (envelopes, '
        'empty bottles, drip sets) is counted separately.',
        'A patient shown as "Not on this PC" was served on another PC; their name is on that PC.',
        if (_shortText(month).isNotEmpty) _shortText(month),
        if (startLeft != null) 'Stock at the start of $monthText: ${_fmtQty(startLeft)}.',
        if (endLeft != null)
          '${monthEndDay.isBefore(_today) ? 'Stock at the end of $monthText' : 'In stock now'}: ${_fmtQty(endLeft)}.',
      ],
      tables: [
        LedgerTable(
          title: 'Each day',
          headers: [
            'Date',
            'Stock added',
            'Damaged, expired or lost',
            'Corrected (+ / -)',
            'Patients served',
            'Medicine units given',
            'Different medicines',
            'Packaging items used',
            if (single) 'Stock left at end of day',
          ],
          widths: [2.0, 1.1, 1.3, 1.2, 1.1, 1.3, 1.2, 1.3, if (single) 1.3],
          rows: [
            for (final d in allDays)
              [
                DateFormat('EEE, dd-MM-yyyy').format(d),
                addedByDay[d] ?? 0,
                removedByDay[d] ?? 0,
                correctedByDay[d] == null ? '' : signed(correctedByDay[d]!),
                givenByDay[d]?.patients ?? 0,
                givenByDay[d]?.units ?? 0,
                givenByDay[d]?.medicines.length ?? 0,
                givenByDay[d]?.packUnits ?? 0,
                if (single) _leftAfter(d) ?? '',
              ],
          ],
          totals: ['Whole month', added, removed, corrected == 0 ? '' : signed(corrected), patients, units, '', pack, if (single) endLeft ?? ''],
        ),
        LedgerTable(
          title: 'Stock added, removed or corrected',
          headers: const ['Date', 'Time', 'Medicine', 'Expiry month', 'What happened', 'Quantity', 'Who', 'Delivery (supplier, invoice, received by)', 'Note'],
          widths: const [1.4, 0.7, 1.8, 0.8, 2.0, 0.8, 1.8, 2.2, 1.4],
          rows: changeRows.isEmpty
              ? [
                  ['No stock was added or corrected this month on this PC.', '', '', '', '', '', '', '', ''],
                ]
              : changeRows,
        ),
        LedgerTable(
          title: 'Each patient',
          headers: const ['Date', 'Time', 'Patient', 'Adult / child', 'CNIC', 'Days of medicine given', 'Medicines given', 'Packaging', 'Given by'],
          widths: const [1.4, 0.7, 1.5, 0.8, 1.4, 1.4, 3.0, 1.4, 1.2],
          rows: patientsRows,
        ),
      ],
    );
  }
}

/// The dispenses of one day (one card per patient / token).
class LedgerDayDialog extends StatefulWidget {
  const LedgerDayDialog({
    super.key,
    required this.day,
    required this.summary,
    required this.dispenses,
    this.lookUp = true,
    this.patientOf,
    this.changes = const [],
    this.nameOf,
    this.left,
  });

  /// Stock added, removed or corrected on this day.
  final List<StockMovement> changes;
  final String Function(StockMovement m)? nameOf;

  /// One medicine picked: stock left at the end of the day.
  final double? left;

  final DateTime day;
  final StockDaySummary summary;
  final List<StockDayDispense> dispenses;

  /// False in tests: no token / patient lookups on this PC.
  final bool lookUp;

  /// Tests: who a dispense was for.
  final StockDayPatient Function(StockDayDispense d)? patientOf;

  @override
  State<LedgerDayDialog> createState() => _LedgerDayDialogState();
}

class _LedgerDayDialogState extends State<LedgerDayDialog> {
  final Map<String, StockDayPatient> _patients = {};
  final _search = TextEditingController();
  List<Map>? _requests;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  StockDayPatient _patient(StockDayDispense d) => _patients.putIfAbsent('${d.pool}|${d.serial}', () {
    if (widget.patientOf != null) return widget.patientOf!(d);
    final slash = d.pool.indexOf('/');
    final branch = slash < 0 ? d.pool : d.pool.substring(0, slash);
    return StockDayBook.patientFor(d.serial, branch: branch, lookUp: widget.lookUp);
  });

  List<Map> get _reqs {
    final cached = _requests;
    if (cached != null) return cached;
    final out = <Map>[];
    if (widget.lookUp) {
      for (final boxName in ['local_edit_requests', LocalStorageService.restockRequestsBox]) {
        try {
          if (Hive.isBoxOpen(boxName)) out.addAll(Hive.box(boxName).values.whereType<Map>());
        } catch (e, st) {
          logQuiet(e, st, 'ledger_day_view#dialogRequests');
        }
      }
    }
    return _requests = out;
  }

  /// Patient name, CNIC, medicine, who gave it, token.
  bool _matches(StockDayDispense d, String q) {
    if (q.isEmpty) return true;
    final p = _patient(d);
    final text = [p.name, p.cnic, d.by, d.serial, for (final l in d.lines) l.name].join(' ').toLowerCase();
    return q.split(RegExp(r'\s+')).every(text.contains);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final s = widget.summary;
    final height = MediaQuery.sizeOf(context).height;
    final q = _search.text.trim().toLowerCase();
    final shown = [for (final d in widget.dispenses) if (_matches(d, q)) d];
    final changes = [
      for (final m in widget.changes)
        if (q.isEmpty || (widget.nameOf?.call(m) ?? m.name).toLowerCase().contains(q)) m,
    ]..sort((a, b) => a.at.compareTo(b.at));
    final facts = [
      if (s.patients > 0) _patientsText(s.patients),
      if (s.medicines.isNotEmpty) '${s.medicines.length} medicine${s.medicines.length == 1 ? '' : 's'}',
      if (s.units > 0) '${_fmtQty(s.units)} units given',
      if (widget.changes.isNotEmpty) '${widget.changes.length} stock change${widget.changes.length == 1 ? '' : 's'}',
      if (widget.left != null) '${_fmtQty(widget.left!)} left at the end of the day',
    ];
    final empty = widget.dispenses.isEmpty && widget.changes.isEmpty;
    return GmwfDialog(
      icon: GIcons.pharmacy,
      title: GmwfDates.dayDmy(widget.day),
      subtitle: facts.join(' · '),
      maxWidth: 760,
      maxHeight: 820,
      scrollBody: false,
      bodyPadding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
      body: empty
          ? const GmwfEmptyState(
              illustration: GEmptyIllustrationKind.inventory,
              title: 'Nothing on this day',
              message: 'No medicine was given, added or changed on this day on this PC.',
              compact: true,
            )
          : SizedBox(
              height: (height * 0.7).clamp(240.0, 680.0),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                TextField(
                  key: const ValueKey('ledger-day-search'),
                  controller: _search,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    isDense: true,
                    prefixIcon: Icon(GIcons.search, size: 18, color: c.brand),
                    suffixIcon: _search.text.isEmpty
                        ? null
                        : IconButton(
                            tooltip: 'Clear search',
                            icon: Icon(GIcons.close, size: 16, color: c.textSecondary),
                            onPressed: () => setState(_search.clear),
                          ),
                    hintText: 'Search patient, CNIC, medicine or who gave it',
                    filled: true,
                    fillColor: c.surfaceSunken,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: c.border)),
                    enabledBorder:
                        OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: c.border)),
                  ),
                ),
                const SizedBox(height: 10),
                Expanded(
                  child: ListView(children: [
                    if (changes.isNotEmpty) ...[
                      _heading(c, GIcons.layers, 'Stock added, removed or corrected'),
                      for (final m in changes) _changeRow(c, m),
                      const SizedBox(height: 12),
                    ],
                    if (widget.dispenses.isNotEmpty) ...[
                      _heading(c, GIcons.patient, 'Given to patients (${shown.length})'),
                      if (shown.isEmpty)
                        const GmwfEmptyState.search()
                      else
                        for (final d in shown) ...[_card(c, d), const SizedBox(height: 8)],
                    ],
                    if (q.isNotEmpty && shown.isEmpty && changes.isEmpty && widget.dispenses.isEmpty)
                      const GmwfEmptyState.search(),
                  ]),
                ),
              ]),
            ),
    );
  }

  Widget _heading(GComfortColors c, IconData icon, String text) => Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Row(children: [
      Icon(icon, size: 16, color: c.brand),
      const SizedBox(width: 6),
      Text(text, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: c.textPrimary)),
    ]),
  );

  Widget _changeRow(GComfortColors c, StockMovement m) {
    final story = StockChangeStory.of(m, _reqs);
    final cls = StockMoveClasses.of(m);
    final isIn = m.kind == StockMoveKind.restock || m.kind == StockMoveKind.returned;
    final tone = isIn ? c.success : (cls == StockMoveClass.removed ? c.danger : c.warning);
    final name = (widget.nameOf?.call(m) ?? m.name).trim();
    final who = story.whoLines().join(' · ');
    final extra = [
      if (story.delivery.isNotEmpty) story.delivery,
      if (story.reason.isNotEmpty) story.reason,
    ].join(' · ');
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: tone.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(10),
        border: BorderDirectional(start: BorderSide(color: tone, width: 3)),
      ),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(
              '${story.what}${name.isEmpty ? '' : ' · $name'}',
              style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: c.textPrimary),
            ),
            Text(
              [DateFormat('hh:mm a').format(m.at.toLocal()), if (who.isNotEmpty) who].join(' · '),
              style: TextStyle(fontSize: 11.5, color: c.textSecondary),
            ),
            if (extra.isNotEmpty) Text(extra, style: TextStyle(fontSize: 11.5, color: c.textMuted)),
          ]),
        ),
        const SizedBox(width: 8),
        Text(_signedQty(m.delta), style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: tone)),
      ]),
    );
  }

  Widget _card(GComfortColors c, StockDayDispense d) {
    final p = _patient(d);
    final meds = d.medicines;
    final pack = d.lines.where((l) => l.packaging).toList();
    final child = p.isChild == true;

    Widget tag(String text, Color fg, Color bg) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(6)),
      child: Text(
        text,
        style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: fg),
      ),
    );

    final name = p.name.isNotEmpty
        ? p.name
        : (p.found ? 'Name not saved' : (d.serial.isEmpty ? 'No token' : 'Patient not on this PC'));

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Icon(child ? GIcons.guardian : GIcons.patient, size: 16, color: c.brand),
              Text(
                name,
                style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: c.textPrimary),
              ),
              if (p.isChild != null) tag(p.kindLabel, child ? c.warning : c.success, child ? c.warningBg : c.successBg),
              if (p.days.isNotEmpty)
                tag(p.days, p.days.contains('doctor wrote') ? c.warning : c.textSecondary,
                    p.days.contains('doctor wrote') ? c.warningBg : c.surfaceSunken),
              Text(
                DateFormat('hh:mm a').format(d.at.toLocal()),
                style: TextStyle(fontSize: 11.5, color: c.textSecondary),
              ),
              if (d.by.trim().isNotEmpty)
                Text('by ${d.by.trim()}', style: TextStyle(fontSize: 11.5, color: c.textSecondary)),
            ],
          ),
          const SizedBox(height: 4),
          if (p.cnic.isNotEmpty)
            Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: '${p.cnicLabel}: ',
                    style: TextStyle(fontSize: 12, color: c.textSecondary),
                  ),
                  TextSpan(
                    text: p.cnic,
                    style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: c.textPrimary),
                  ),
                ],
              ),
            )
          else
            Text(
              p.found
                  ? 'CNIC not saved'
                  : 'This token is not on this PC, so its patient is not known'
                        '${d.serial.isEmpty ? '' : ' (token ${d.serial})'}.',
              style: TextStyle(fontSize: 12, color: c.textMuted),
            ),
          const SizedBox(height: 8),
          for (final l in meds)
            Padding(
              padding: const EdgeInsets.only(bottom: 3),
              child: Row(
                children: [
                  Icon(GIcons.medicine, size: 14, color: c.info),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      l.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12.5, color: c.textPrimary),
                    ),
                  ),
                  Text(
                    '× ${_fmtQty(l.units)}',
                    style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: c.info),
                  ),
                ],
              ),
            ),
          if (pack.isNotEmpty)
            Text(
              'Also given: ${pack.map((l) => '${l.name} ${_fmtQty(l.units)}').join(', ')}',
              style: TextStyle(fontSize: 11.5, color: c.textMuted),
            ),
        ],
      ),
    );
  }
}
