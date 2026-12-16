// Report › Medicine ledger › "Shelf count" (user, 2026-12-14: "in app where do we write
// today's physical? display yesterday and today's on the app and previous as well").
//
// One row per medicine (batches added together): the earlier counts (app → shelf, difference),
// today's app figure, a box to type what is on the shelf, today's difference and what changed
// since the last count (app went down by, shelf went down by, extra missing). Record only: the
// app figure never changes here (StockShelfCount). Download = Excel / PDF of the chosen day.

import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gmwf/design/design_system.dart';
import 'package:gmwf/services/stock/ledger_export.dart';
import 'package:gmwf/services/stock/stock_pool.dart';
import 'package:gmwf/services/stock/stock_shelf_count.dart';
import 'package:gmwf/widgets/gmwf_empty_state.dart';
import 'package:gmwf/widgets/gmwf_loading.dart';
import 'package:gmwf/widgets/gmwf_notify.dart';
import 'package:gmwf/widgets/gmwf_select.dart';

import 'ledger_download_button.dart';

class LedgerShelfCountView extends StatefulWidget {
  const LedgerShelfCountView({
    super.key,
    required this.branchLabel,
    required this.pools,
    required this.batches,
    this.codeOf,
    this.now,
  });

  final String branchLabel;
  final Set<String> pools;
  final List<Map<String, dynamic>> batches;
  final String Function(Map<String, dynamic> batch)? codeOf;

  /// Tests only.
  final DateTime? now;

  @override
  State<LedgerShelfCountView> createState() => _LedgerShelfCountViewState();
}

class _LedgerShelfCountViewState extends State<LedgerShelfCountView> {
  late String _today;
  late String _day;
  List<String> _days = const [];
  List<ShelfCountRow> _rows = const [];
  Map<String, ShelfMedicine> _meds = const {};
  bool _loading = true;
  bool _onlyDiff = false;
  String _search = '';
  final _controllers = <String, TextEditingController>{};
  final _focus = <String, FocusNode>{};
  final _timers = <String, Timer>{};
  StreamSubscription<void>? _sub;
  Timer? _reload;
  bool? _cloudOk;

  StockPool? get _pool => widget.pools.length == 1 ? StockPool.fromKey(widget.pools.first) : null;
  bool get _editable => _day == _today && _pool != null;

  @override
  void initState() {
    super.initState();
    _today = StockShelfCount.dayOf(widget.now ?? DateTime.now());
    _day = _today;
    _load();
    _sub = StockShelfCount.changes.listen((_) {
      _reload?.cancel();
      _reload = Timer(const Duration(milliseconds: 400), () => _load(quiet: true));
    });
    unawaited(_download());
  }

  @override
  void didUpdateWidget(covariant LedgerShelfCountView old) {
    super.didUpdateWidget(old);
    if (old.pools.join(',') != widget.pools.join(',') || old.batches.length != widget.batches.length) _load();
  }

  @override
  void dispose() {
    _sub?.cancel();
    _reload?.cancel();
    for (final t in _timers.values) {
      t.cancel();
    }
    for (final c in _controllers.values) {
      c.dispose();
    }
    for (final f in _focus.values) {
      f.dispose();
    }
    super.dispose();
  }

  Future<void> _download() async {
    final from = StockShelfCount.dayOf((widget.now ?? DateTime.now()).subtract(const Duration(days: 90)));
    final ok = await StockShelfCount.download(widget.pools, fromDay: from);
    if (mounted) setState(() => _cloudOk = ok);
  }

  Future<void> _load({bool quiet = false}) async {
    if (!quiet) setState(() => _loading = true);
    _meds = StockShelfCount.medicines(widget.pools, widget.batches, codeOf: widget.codeOf);
    final days = await StockShelfCount.days(widget.pools);
    final rows = await StockShelfCount.rows(pools: widget.pools, day: _day, meds: _meds);
    if (!mounted) return;
    setState(() {
      _days = days;
      _rows = rows;
      _loading = false;
      for (final r in rows) {
        final c = _controllers.putIfAbsent(r.med.key, () => TextEditingController());
        final f = _focus.putIfAbsent(r.med.key, () => FocusNode());
        if (!f.hasFocus && !_timers.containsKey(r.med.key)) {
          c.text = r.today == null ? '' : LedgerExport.numText(r.today!.shelf);
        }
      }
    });
  }

  Future<void> _save(ShelfCountRow r, String text) async {
    _timers.remove(r.med.key)?.cancel();
    final pool = _pool;
    if (pool == null || !_editable) return;
    final t = text.trim();
    final shelf = t.isEmpty ? null : double.tryParse(t);
    if (t.isNotEmpty && shelf == null) return;
    if (shelf == r.today?.shelf && shelf != null) return;
    if (shelf == null && r.today == null) return;
    await StockShelfCount.save(
      pool: pool,
      day: _day,
      med: r.med,
      shelf: shelf,
      app: r.med.appNow,
    );
  }

  void _typed(ShelfCountRow r, String text) {
    _timers[r.med.key]?.cancel();
    _timers[r.med.key] = Timer(const Duration(milliseconds: 900), () => _save(r, text));
  }

  void _next(List<ShelfCountRow> shown, int i) {
    for (var j = i + 1; j < shown.length; j++) {
      final f = _focus[shown[j].med.key];
      if (f != null) {
        f.requestFocus();
        final c = _controllers[shown[j].med.key];
        if (c != null) c.selection = TextSelection(baseOffset: 0, extentOffset: c.text.length);
        return;
      }
    }
    FocusScope.of(context).unfocus();
  }

  Future<void> _import() async {
    final pool = _pool;
    if (pool == null) {
      await GmwfNotify.warn(context, 'Choose one camp first', detail: 'The counts are saved for one stock place.');
      return;
    }
    final picked = await FilePicker.platform.pickFiles(
      dialogTitle: 'Choose the stock tracker (Excel)',
      type: FileType.custom,
      allowedExtensions: const ['xlsx'],
      withData: true,
    );
    final bytes = picked?.files.single.bytes;
    if (bytes == null) return;
    try {
      final res = await StockShelfCount.importTracker(bytes, pool: pool, meds: _meds);
      if (!mounted) return;
      await GmwfNotify.done(
        context,
        'Counts imported',
        detail: '${res.lines} lines on ${res.days.length} days '
            '(${res.days.map(StockShelfCount.showDay).join(', ')}).'
            '${res.skippedTyped > 0 ? ' ${res.skippedTyped} lines typed in the app were kept.' : ''}'
            '${res.unknownCodes.isNotEmpty ? ' Not stocked here: ${res.unknownCodes.join(', ')}.' : ''}',
      );
      await _load();
    } catch (e) {
      if (mounted) await GmwfNotify.failed(context, 'Could not read the Excel file', why: '$e');
    }
  }

  List<ShelfCountRow> get _shown {
    final q = _search.trim().toLowerCase();
    return _rows.where((r) {
      if (_day != _today && r.today == null) return false;
      if (_onlyDiff && (r.today?.gap ?? 0) == 0) return false;
      if (q.isEmpty) return true;
      return r.med.name.toLowerCase().contains(q) || r.med.code.toLowerCase().contains(q);
    }).toList();
  }

  String _fmt(double? v, {bool sign = false}) {
    if (v == null) return '—';
    final t = LedgerExport.numText(v);
    return sign && v > 0 ? '+$t' : t;
  }

  Color _gapColor(BuildContext context, double? v) {
    final c = context.comfort;
    if (v == null || v == 0) return c.success;
    return v < 0 ? c.danger : c.info;
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    if (_loading) return GmwfLoading(message: 'Loading the shelf counts…');
    final shown = _shown;
    final counted = _rows.where((r) => r.today != null).toList();
    final differ = counted.where((r) => (r.today!.gap ?? 0) != 0).length;
    final net = counted.fold<double>(0, (s, r) => s + (r.today!.gap ?? 0));
    final lastDays = <String>{for (final r in _rows) ...r.previous.map((p) => p.date)}.toList()
      ..sort((a, b) => b.compareTo(a));
    final prevCols = lastDays.take(1).toList();
    final wide = MediaQuery.sizeOf(context).width >= 1000;
    final pending = StockShelfCount.pendingCount();

    final dayItems = <GmwfSelectItem<String>>[
      GmwfSelectItem(_today, 'Today · ${StockShelfCount.showDay(_today)}'),
      for (final d in _days.where((d) => d != _today)) GmwfSelectItem(d, StockShelfCount.showDay(d)),
    ];

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Container(
        margin: const EdgeInsets.fromLTRB(12, 4, 12, 6),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: c.border),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Wrap(spacing: 10, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
            Icon(Icons.inventory_rounded, color: c.brand, size: 20),
            Text('Shelf count · ${widget.branchLabel}',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: c.textPrimary)),
            GmwfSelect<String>(
              label: 'Day',
              value: _day,
              items: dayItems,
              onChanged: (d) {
                setState(() {
                  _day = d;
                  _onlyDiff = d != _today;
                });
                _load();
              },
            ),
            SizedBox(
              width: 220,
              height: 36,
              child: TextField(
                decoration: InputDecoration(
                  isDense: true,
                  prefixIcon: const Icon(Icons.search_rounded, size: 18),
                  hintText: 'Search name or code',
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                ),
                onChanged: (v) => setState(() => _search = v),
              ),
            ),
            FilterChip(
              label: const Text('Only differences'),
              selected: _onlyDiff,
              onSelected: (v) => setState(() => _onlyDiff = v),
            ),
            OutlinedButton.icon(
              onPressed: _import,
              icon: const Icon(Icons.upload_file_rounded, size: 16),
              label: const Text('Import from Excel'),
            ),
            LedgerDownloadButton(
              report: () async => StockShelfCount.report(place: widget.branchLabel, day: _day, rows: _rows),
            ),
          ]),
          const SizedBox(height: 8),
          Text(
            _editable
                ? 'Type what is on the shelf for each medicine (Enter goes to the next one). It saves by itself. '
                    'This is a record only: the app figure does not change.'
                : _pool == null
                    ? 'Choose one camp at the top to type counts. Counts of every camp are added together here.'
                    : 'Counts of ${StockShelfCount.showDay(_day)} (read only).',
            style: TextStyle(fontSize: 12, color: c.textSecondary),
          ),
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 6, children: [
            _pill(context, 'Counted ${counted.length} of ${_rows.length}', c.brand),
            _pill(context, 'Match ${counted.length - differ}', c.success),
            _pill(context, 'Differ $differ', differ > 0 ? c.danger : c.success),
            _pill(context, 'Net difference ${_fmt(net, sign: true)}', _gapColor(context, net)),
            if (pending > 0) _pill(context, 'Waiting to upload: $pending day(s)', c.warning),
            if (_cloudOk == false) _pill(context, 'Other PCs\' counts could not be read (offline)', c.warning),
          ]),
        ]),
      ),
      if (shown.isEmpty)
        Expanded(
          child: GmwfEmptyState(
            illustration: GEmptyIllustrationKind.search,
            title: _rows.isEmpty ? 'No medicines here' : 'Nothing to show',
            message: _rows.isEmpty ? 'This place holds no stock.' : 'Change the search or the day.',
          ),
        )
      else ...[
        if (wide) _headerRow(context, prevCols),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
            itemCount: shown.length,
            itemBuilder: (ctx, i) =>
                wide ? _wideRow(ctx, shown, i, prevCols) : _card(ctx, shown, i),
          ),
        ),
      ],
    ]);
  }

  Widget _pill(BuildContext context, String text, Color color) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: color.withValues(alpha: 0.35)),
        ),
        child: Text(text, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: color)),
      );

  static const double _wCode = 78, _wPrev = 150, _wNum = 78, _wField = 96, _wSince = 230;

  Widget _headerRow(BuildContext context, List<String> prevCols) {
    final c = context.comfort;
    TextStyle s = TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: c.textSecondary);
    Widget cell(double w, String t, {TextAlign a = TextAlign.right}) =>
        SizedBox(width: w, child: Text(t, style: s, textAlign: a));
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 12),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(color: c.surfaceSunken, borderRadius: BorderRadius.circular(8)),
      child: Row(children: [
        cell(_wCode, 'Code', a: TextAlign.left),
        Expanded(child: Text('Medicine', style: s)),
        for (final d in prevCols.reversed) cell(_wPrev, '${StockShelfCount.showDay(d)}\napp → shelf'),
        cell(_wNum, _day == _today ? 'App now' : 'App'),
        cell(_wField, 'Shelf'),
        cell(_wNum, 'Difference'),
        cell(_wSince, ''),
      ]),
    );
  }

  Widget _prevCell(BuildContext context, ShelfCountRow r, String day) {
    final c = context.comfort;
    final p = r.previous.where((x) => x.date == day).firstOrNull;
    if (p == null) return SizedBox(width: _wPrev, child: Text('—', textAlign: TextAlign.right, style: TextStyle(color: c.textMuted)));
    final g = p.line.gap;
    return SizedBox(
      width: _wPrev,
      child: Text.rich(
        TextSpan(children: [
          TextSpan(text: '${_fmt(p.line.app)} → ${_fmt(p.line.shelf)} ', style: TextStyle(color: c.textSecondary)),
          TextSpan(
            text: '(${_fmt(g, sign: true)})',
            style: TextStyle(color: _gapColor(context, g), fontWeight: FontWeight.w600),
          ),
        ]),
        textAlign: TextAlign.right,
        style: const TextStyle(fontSize: 12),
      ),
    );
  }

  Widget _field(BuildContext context, List<ShelfCountRow> shown, int i) {
    final r = shown[i];
    if (!_editable) {
      return Text(_fmt(r.today?.shelf),
          textAlign: TextAlign.right, style: const TextStyle(fontWeight: FontWeight.w700));
    }
    return SizedBox(
      height: 34,
      child: TextField(
        controller: _controllers[r.med.key],
        focusNode: _focus[r.med.key],
        textAlign: TextAlign.right,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))],
        textInputAction: TextInputAction.next,
        style: const TextStyle(fontWeight: FontWeight.w700),
        decoration: InputDecoration(
          isDense: true,
          hintText: 'count',
          contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(6)),
        ),
        onChanged: (t) => _typed(r, t),
        onSubmitted: (t) {
          _save(r, t);
          _next(shown, i);
        },
        onTapOutside: (_) {
          if (_timers.containsKey(r.med.key)) _save(r, _controllers[r.med.key]!.text);
        },
      ),
    );
  }

  /// One short line, the same words as the report: only when today's figure differs.
  Widget _since(BuildContext context, ShelfCountRow r, {bool alignEnd = true}) {
    final c = context.comfort;
    final x = r.extra;
    final g = r.today?.gap ?? 0;
    String text = '';
    Color color = c.textMuted;
    if (r.today != null && g != 0 && x != null && r.last != null) {
      final d = StockShelfCount.showDay(r.last!.date).substring(0, 5);
      if (x == 0) {
        text = 'Same as $d';
      } else if (x < 0) {
        text = '${_fmt(-x)} more gone since $d';
        color = c.danger;
      } else {
        text = '${_fmt(x)} more on shelf since $d';
        color = c.info;
      }
    }
    return Text(text,
        style: TextStyle(fontSize: 12, color: color, fontWeight: FontWeight.w600),
        textAlign: alignEnd ? TextAlign.right : TextAlign.left);
  }

  Widget _wideRow(BuildContext context, List<ShelfCountRow> shown, int i, List<String> prevCols) {
    final c = context.comfort;
    final r = shown[i];
    final g = r.today?.gap;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: i.isOdd ? c.surfaceSunken.withValues(alpha: 0.5) : c.surface,
        border: Border(bottom: BorderSide(color: c.border.withValues(alpha: 0.6))),
      ),
      child: Row(children: [
        SizedBox(width: _wCode, child: Text(r.med.code, style: TextStyle(fontSize: 12, color: c.textSecondary))),
        Expanded(
          child: Text(
            [r.med.name, r.med.form, r.med.dose].where((s) => s.isNotEmpty).join(' · '),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 13, color: c.textPrimary, fontWeight: FontWeight.w600),
          ),
        ),
        for (final d in prevCols.reversed) _prevCell(context, r, d),
        SizedBox(width: _wNum, child: Text(_fmt(r.appToday), textAlign: TextAlign.right)),
        const SizedBox(width: 8),
        SizedBox(width: _wField - 8, child: _field(context, shown, i)),
        SizedBox(
          width: _wNum,
          child: Text(r.today == null ? '' : _fmt(g, sign: true),
              textAlign: TextAlign.right,
              style: TextStyle(fontWeight: FontWeight.w700, color: _gapColor(context, g))),
        ),
        SizedBox(width: _wSince, child: _since(context, r)),
      ]),
    );
  }

  Widget _card(BuildContext context, List<ShelfCountRow> shown, int i) {
    final c = context.comfort;
    final r = shown[i];
    final g = r.today?.gap;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: c.border),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('${r.med.code.isEmpty ? '' : '${r.med.code}  '}${r.med.name}',
            style: TextStyle(fontWeight: FontWeight.w700, color: c.textPrimary)),
        if ('${r.med.form} ${r.med.dose}'.trim().isNotEmpty)
          Text('${r.med.form} ${r.med.dose}'.trim(), style: TextStyle(fontSize: 12, color: c.textSecondary)),
        for (final p in r.previous.take(1))
          Text('${StockShelfCount.showDay(p.date)}: app ${_fmt(p.line.app)} → shelf ${_fmt(p.line.shelf)} (${_fmt(p.line.gap, sign: true)})',
              style: TextStyle(fontSize: 12, color: c.textSecondary)),
        const SizedBox(height: 6),
        Row(children: [
          Text('App ${_fmt(r.appToday)}', style: const TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(width: 10),
          SizedBox(width: 96, child: _field(context, shown, i)),
          const SizedBox(width: 10),
          if (r.today != null)
            Text(_fmt(g, sign: true), style: TextStyle(fontWeight: FontWeight.w700, color: _gapColor(context, g))),
        ]),
        const SizedBox(height: 4),
        _since(context, r, alignEnd: false),
      ]),
    );
  }
}
