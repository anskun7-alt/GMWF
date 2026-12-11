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
import 'package:gmwf/services/stock/stock_day_book.dart';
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
  });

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
    return '${widget.month.year}-${widget.month.month}|${p.join(',')}';
  }

  Future<void> _load() async {
    if (widget.moves != null) return;
    final seq = ++_loadSeq;
    final key = _loadKey;
    final list = await StockDayBook.loadMonth(DateTime(widget.month.year, widget.month.month), widget.pools);
    if (!mounted || seq != _loadSeq) return;
    setState(() {
      _loaded = list;
      _loadedFor = key;
    });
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
                _chip(c, '${days.length} days with dispensing', c.textSecondary, c.surfaceSunken),
                LedgerDownloadButton(report: () async => _report(month, days)),
              ],
            ),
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
              _grid(c, month, days, firstDetailed, maxPatients),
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
        final cellH = roomy ? 74.0 : 52.0;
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
                return _dayCell(c, day, days[day.day], firstDetailed, maxPatients, roomy);
              },
            ),
          ],
        );
      },
    );
  }

  Widget _dayCell(
    GComfortColors c,
    DateTime day,
    StockDaySummary? s,
    DateTime firstDetailed,
    int maxPatients,
    bool roomy,
  ) {
    final future = day.isAfter(_today);
    final old = day.isBefore(firstDetailed);
    final isToday = day == _today;
    final has = s != null && (s.patients > 0 || s.units > 0);
    // Busier days are a little stronger (never the only sign: the figures are written).
    final strength = has && maxPatients > 0 ? (s.patients / maxPatients).clamp(0.15, 1.0) : 0.0;
    final fill = has ? Color.lerp(c.surface, c.brandSoft, 0.35 + 0.65 * strength)! : c.surfaceSunken;
    final faded = future || (old && !has);

    final tooltip = has
        ? '${GmwfDates.dayDmy(day)}: ${_patientsText(s.patients)}, ${_fmtQty(s.units)} units'
        : old
        ? '${GmwfDates.dayDmy(day)}: no day record on this PC (from before day records were kept)'
        : future
        ? GmwfDates.dayDmy(day)
        : '${GmwfDates.dayDmy(day)}: nothing dispensed';

    final cell = Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 4),
      decoration: BoxDecoration(
        color: fill,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: isToday ? c.brand : (has ? c.brand.withValues(alpha: 0.25) : c.border)),
      ),
      child: Opacity(
        opacity: faded ? 0.45 : 1,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${day.day}',
              style: TextStyle(
                fontSize: 12,
                fontWeight: isToday ? FontWeight.w800 : FontWeight.w600,
                color: day.weekday == DateTime.sunday ? c.warning : c.textPrimary,
              ),
            ),
            const Spacer(),
            if (has)
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: AlignmentDirectional.centerStart,
                child: Text(
                  roomy ? _patientsText(s.patients) : '${s.patients} pt',
                  style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: c.brandStrong),
                ),
              )
            else if (old && !future)
              Text('—', style: TextStyle(fontSize: 11, color: c.textMuted)),
            if (has && roomy)
              Text(
                '${_fmtQty(s.units)} units',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 10.5, color: c.textSecondary),
              ),
          ],
        ),
      ),
    );

    return Tooltip(
      message: tooltip,
      child: InkWell(
        key: ValueKey('ledger_day_${day.day}'),
        borderRadius: BorderRadius.circular(8),
        onTap: has ? () => _openDay(day, s) : null,
        child: cell,
      ),
    );
  }

  Future<void> _openDay(DateTime day, StockDaySummary s) {
    final list = StockDayBook.dayDispenses(
      day: day,
      pools: widget.pools,
      onlyMedicineIds: widget.onlyMedicineIds,
      nameOf: widget.nameOf,
      moves: _moves ?? const [],
    );
    return showDialog<void>(
      context: context,
      builder: (_) => LedgerDayDialog(day: day, summary: s, dispenses: list, lookUp: widget.moves == null),
    );
  }

  // ── Download (Excel / PDF, in plain words) ─────────────────────────────────

  LedgerReport? _report(DateTime month, Map<int, StockDaySummary> days) {
    if (days.isEmpty) return null;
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
    return LedgerReport(
      title: widget.onlyMedicineIds == null ? 'Medicine given, day by day' : 'One medicine given, day by day',
      place: widget.branchId.isEmpty ? '' : '${widget.branchId[0].toUpperCase()}${widget.branchId.substring(1)}',
      period: monthText,
      fileBase: 'GMWF_Medicine_given_by_day_${widget.branchId}_${DateFormat('yyyy_MM').format(month)}',
      notes: [
        'What this shows: in $monthText, how many patients got medicine on each day and how much was given, '
        'then every patient with the medicines they got.',
        'Whole month: ${_patientsText(patients)}, ${_fmtQty(units)} units of medicine given on ${sorted.length} days.',
        '"Units" are tablets, bottles, injections and so on, as counted in the stock. Packaging (envelopes, '
        'empty bottles, drip sets) is counted separately.',
        'A patient shown as "Not on this PC" was served on another PC; their name is on that PC.',
      ],
      tables: [
        LedgerTable(
          title: 'Each day',
          headers: const ['Date', 'Patients served', 'Medicine units given', 'Different medicines', 'Packaging items used'],
          widths: const [2.0, 1.3, 1.5, 1.4, 1.5],
          rows: [
            for (final s in sorted) [DateFormat('EEE, dd-MM-yyyy').format(s.day), s.patients, s.units, s.medicines.length, s.packUnits],
          ],
          totals: ['Whole month', patients, units, '', pack],
        ),
        LedgerTable(
          title: 'Each patient',
          headers: const ['Date', 'Time', 'Patient', 'Adult / child', 'CNIC', 'Medicines given', 'Packaging', 'Given by'],
          widths: const [1.5, 0.8, 1.6, 0.8, 1.5, 3.2, 1.6, 1.3],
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
  });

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

  StockDayPatient _patient(StockDayDispense d) => _patients.putIfAbsent('${d.pool}|${d.serial}', () {
    if (widget.patientOf != null) return widget.patientOf!(d);
    final slash = d.pool.indexOf('/');
    final branch = slash < 0 ? d.pool : d.pool.substring(0, slash);
    return StockDayBook.patientFor(d.serial, branch: branch, lookUp: widget.lookUp);
  });

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final s = widget.summary;
    final height = MediaQuery.sizeOf(context).height;
    return GmwfDialog(
      icon: GIcons.pharmacy,
      title: 'Dispensed on ${GmwfDates.dayDmy(widget.day)}',
      subtitle:
          '${_patientsText(s.patients)} · ${s.medicines.length} medicine${s.medicines.length == 1 ? '' : 's'} · ${_fmtQty(s.units)} units',
      maxWidth: 760,
      maxHeight: 820,
      scrollBody: false,
      bodyPadding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
      body: widget.dispenses.isEmpty
          ? const GmwfEmptyState(
              illustration: GEmptyIllustrationKind.inventory,
              title: 'Nothing dispensed',
              message: 'No medicine left the shelf on this day on this PC.',
              compact: true,
            )
          : SizedBox(
              height: (height * 0.7).clamp(240.0, 680.0),
              child: ListView.separated(
                itemCount: widget.dispenses.length,
                separatorBuilder: (_, _) => const SizedBox(height: 8),
                itemBuilder: (context, i) => _card(c, widget.dispenses[i]),
              ),
            ),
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
