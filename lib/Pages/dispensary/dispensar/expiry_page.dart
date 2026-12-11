// lib/pages/dispensary/dispensar/expiry_page.dart
//
// Med Inventory › Batch check (was "Expiry", 2026-11-21; renamed 2026-12-07): one place to
// see what has expired or is about to, and the batches with 0 stock, and clear them in a
// few taps.
//
//   • Tiles: Expired · Within 1 month · Within 3 months · Empty (0 stock) · All — tap to filter.
//   • Empty batches can be hidden (one or ticked); the medicine's other batches stay.
//   • Table: one row per batch with stock (expired first), with Remove and Fix expiry.
//   • Bulk: tick rows, or "Remove all expired".
//   • A dispenser's taps become requests; a Supervisor / allowed Doctor / Branch Manager /
//     HQ Manager / Chairman approves them in the "Waiting for approval" box on this screen
//     (or on the Requests page). Everyone else changes stock directly. All of it is logged.

import 'package:gmwf/design/components/app_toast.dart' as toast; // the app's notifications
import 'dart:async';
import 'package:gmwf/utils/dispose_after_close.dart';
import 'package:gmwf/widgets/gmwf_pickers.dart';

import 'package:flutter/material.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:intl/intl.dart';

import 'package:gmwf/design/design_system.dart';
import 'package:gmwf/services/master_proforma_service.dart';
import 'package:gmwf/services/stock/expiry_service.dart';
import 'package:gmwf/services/stock/medicine_name_gate.dart';
import 'package:gmwf/services/branch_desk_settings.dart';
import 'package:gmwf/services/stock/stock_ledger.dart';
import 'package:gmwf/services/stock/stock_pool.dart';
import 'package:gmwf_ui/gmwf_ui.dart' show GEmptyIllustration, GEmptyIllustrationKind, GIcons;

class ExpiryPage extends StatefulWidget {
  /// Pools of the branch / camp picked in the top bar.
  final List<StockPool> Function() pools;
  final String branchId;

  /// Dispenser: actions become requests for approval.
  final bool needsApproval;

  /// Group shown first: 'expired' (default), 'month', 'three_months', 'empty' or 'all'.
  final String initialGroup;

  const ExpiryPage({
    super.key,
    required this.pools,
    required this.branchId,
    required this.needsApproval,
    this.initialGroup = 'expired',
  });

  @override
  State<ExpiryPage> createState() => _ExpiryPageState();
}

enum _Filter { expired, oneMonth, threeMonths, empty, all }

class _ExpiryPageState extends State<ExpiryPage> {
  _Filter _filter = _Filter.expired;
  String _query = '';
  final Set<String> _selected = {};
  bool _busy = false;
  List<ExpiryRow> _rows = const [];

  /// Batches with 0 on the shelf (Empty tile).
  List<ExpiryRow> _emptyRows = const [];
  List<Map<String, dynamic>> _pending = const [];
  StreamSubscription? _stockSub;
  StreamSubscription? _reqSub;
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    BranchDeskSettings.revision.addListener(_onDeskSettingsChanged);
    _filter = switch (widget.initialGroup) {
      'month' => _Filter.oneMonth,
      'three_months' => _Filter.threeMonths,
      'empty' => _Filter.empty,
      'all' => _Filter.all,
      _ => _Filter.expired,
    };
    _reload();
    _stockSub = StockLedger.changes.listen((_) => _scheduleReload());
    unawaited(() async {
      const name = ExpiryService.requestsBox;
      final box = Hive.isBoxOpen(name) ? Hive.box(name) : await Hive.openBox(name);
      if (!mounted) return;
      _reqSub = box.watch().listen((_) => _scheduleReload());
      _reload();
    }());
  }

  @override
  void didUpdateWidget(covariant ExpiryPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.branchId != widget.branchId) {
      _selected.clear();
      _reload();
    }
  }

  @override
  void dispose() {
    BranchDeskSettings.revision.removeListener(_onDeskSettingsChanged);
    _stockSub?.cancel();
    _reqSub?.cancel();
    _debounce?.cancel();
    super.dispose();
  }

  void _scheduleReload() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 300), _reload);
  }

  void _reload() {
    if (!mounted) return;
    final pools = widget.pools();
    setState(() {
      _rows = ExpiryService.rows(pools);
      _emptyRows = ExpiryService.emptyRows(pools);
      _pending = ExpiryService.pendingRequests(branchId: widget.branchId);
      final keys = {for (final r in _listed) r.key};
      _selected.removeWhere((k) => !keys.contains(k));
    });
  }

  /// Rows of the tile in use: the empty batches, or the batches with stock.
  List<ExpiryRow> get _listed => _filter == _Filter.empty ? _emptyRows : _rows;

  /// A row that can be ticked: expired (Remove) or empty (Hide), and not already requested.
  bool _canTick(ExpiryRow r, Set<String> pendingKeys) =>
      !pendingKeys.contains(r.key) && (r.isEmpty || r.status == ExpiryStatus.expired);

  /// The batch's name, or its barcode (TAB-001) while its branch / camp hides names from
  /// the dispenser (user, 2026-12-09).
  void _onDeskSettingsChanged() {
    if (mounted) setState(() {});
  }

  bool _hideFor(ExpiryRow r) => MedicineNameGate.hidesNames(r.pool.branch, camp: r.pool.camp);

  String _shown(ExpiryRow r) =>
      MedicineNameGate.label(hide: _hideFor(r), name: r.name, barcode: r.barcode, type: r.type);

  bool _matches(ExpiryRow r) {
    switch (_filter) {
      case _Filter.empty:
        break;
      case _Filter.expired:
        if (r.status != ExpiryStatus.expired) return false;
      case _Filter.oneMonth:
        if (r.status != ExpiryStatus.withinOneMonth) return false;
      case _Filter.threeMonths:
        if (r.status != ExpiryStatus.withinOneMonth && r.status != ExpiryStatus.withinThreeMonths) return false;
      case _Filter.all:
        break;
    }
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return true;
    // While names are hidden a typed NAME finds nothing (barcodes still do).
    final searchable = MedicineNameGate.barcodeLabel(r.barcode).isNotEmpty && _hideFor(r) ? _shown(r) : r.name;
    return '$searchable ${r.barcode} ${r.type} ${r.dose}'.toLowerCase().contains(q) || MasterProformaService.barcodeMatchesQuery(r.barcode, q);
  }

  /// Batches that already have a pending request (so nobody asks twice).
  Set<String> get _pendingKeys => {
        for (final req in _pending)
          for (final it in (req['items'] is List ? req['items'] as List : const []))
            if (it is Map) '${it['pool']}|${it['medicineId']}',
      };

  // ── Actions ──────────────────────────────────────────────────────────────────

  Future<void> _remove(List<ExpiryRow> rows) async {
    if (rows.isEmpty || _busy) return;
    final units = rows.fold<double>(0, (a, r) => a + r.quantity);
    final reason = await _askReason(
      title: 'Remove ${rows.length} expired batch${rows.length == 1 ? '' : 'es'}?',
      body: '${_fmt(units)} units will be written down to 0 and hidden on every PC. '
          'Their history stays in the log.',
      options: const ['Expired', 'Damaged', 'Recalled'],
      confirm: widget.needsApproval ? 'Send for approval' : 'Remove',
      danger: true,
    );
    if (reason == null) return;
    await _run([for (final r in rows) ExpiryAction.fromRow(r, 'writeoff')], reason);
  }

  /// Hides batches with 0 stock. Same action as Remove (nothing to write down), so every
  /// PC and the approval flow handle it as before.
  Future<void> _hideEmpty(List<ExpiryRow> rows) async {
    if (rows.isEmpty || _busy) return;
    final only = rows.where((r) => !r.otherBatchHasStock).length;
    final n = rows.length;
    final reason = await _askReason(
      title: 'Hide $n empty batch${n == 1 ? '' : 'es'}?',
      body: 'These batches have 0 in stock. They will be hidden on every PC; their history '
          'stays in the log.'
          '${only > 0 ? '\n\n$only of them ${only == 1 ? 'is' : 'are'} the only batch of '
              'that medicine here: the medicine will not show in Med Inventory until new stock is added.' : ''}',
      options: const ['Used up', 'Entered by mistake', 'Duplicate batch'],
      confirm: widget.needsApproval ? 'Send for approval' : 'Hide',
    );
    if (reason == null) return;
    await _run([for (final r in rows) ExpiryAction.fromRow(r, 'writeoff')], reason);
  }

  Future<void> _fixExpiry(ExpiryRow r) async {
    if (_busy) return;
    final now = DateTime.now();
    final initial = r.month ?? DateTime(now.year + 1, now.month, 1);
    // Month and year only (user, 2026-12-07). Any month from 2020: this corrects a wrongly
    // typed expiry, which may really be in the past.
    final picked = await showGmwfMonthPicker(
      context,
      initial: initial.isBefore(DateTime(2020)) ? DateTime(2020) : initial,
      first: DateTime(2020, 1),
      last: DateTime(now.year + 15, 12),
      title: 'Correct expiry month',
    );
    if (picked == null || !mounted) return;
    final month = DateTime(picked.year, picked.month, 1);
    final reason = await _askReason(
      title: 'Change expiry of ${_shown(r)}?',
      body: '${r.expiryLabel}  →  ${DateFormat('MMM yyyy').format(month)}',
      options: const ['Typed wrong', 'Checked the box again'],
      confirm: widget.needsApproval ? 'Send for approval' : 'Save',
    );
    if (reason == null) return;
    await _run([ExpiryAction.fromRow(r, 'fix_expiry', newExpiry: month)], reason);
  }

  Future<void> _run(List<ExpiryAction> actions, String reason) async {
    setState(() => _busy = true);
    try {
      if (widget.needsApproval) {
        final branch = actions.first.pool.branch;
        await ExpiryService.sendRequest(branchId: branch, actions: actions, reason: reason);
        _toast('Sent for approval. A supervisor will approve it.');
      } else {
        final n = await ExpiryService.applyDirect(actions, reason: reason);
        _toast('Done: $n batch${n == 1 ? '' : 'es'} updated and logged.');
      }
      _selected.clear();
    } catch (e) {
      _toast('Could not save: $e', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
      _reload();
    }
  }

  Future<void> _decide(Map<String, dynamic> req, bool approve) async {
    String? note;
    if (!approve) {
      note = await _askReason(
        title: 'Reject this request?',
        body: (req['summary'] ?? '').toString(),
        options: const ['Not expired', 'Wrong batch', 'Count again first'],
        confirm: 'Reject',
        danger: true,
      );
      if (note == null) return;
    }
    setState(() => _busy = true);
    final err = await ExpiryService.decide(req, approve: approve, note: note);
    if (!mounted) return;
    setState(() => _busy = false);
    _toast(err ?? (approve ? 'Approved and applied.' : 'Rejected.'), error: err != null);
    _reload();
  }

  Future<String?> _askReason({
    required String title,
    required String body,
    required List<String> options,
    required String confirm,
    bool danger = false,
  }) async {
    String? picked = options.first;
    final note = TextEditingController();
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) {
          final c = ctx.comfort;
          return AlertDialog(
            title: Text(title),
            content: SizedBox(
              width: 440,
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(body, style: TextStyle(fontSize: 13, color: c.textSecondary)),
                const SizedBox(height: 14),
                Text('Reason', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: c.textSecondary)),
                const SizedBox(height: 6),
                Wrap(spacing: 6, runSpacing: 6, children: [
                  for (final o in options)
                    ChoiceChip(label: Text(o), selected: picked == o, onSelected: (_) => setDlg(() => picked = o)),
                ]),
                const SizedBox(height: 10),
                TextField(
                  controller: note,
                  decoration: const InputDecoration(labelText: 'Note (optional)', isDense: true, border: OutlineInputBorder()),
                ),
              ]),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
              FilledButton(
                style: danger ? FilledButton.styleFrom(backgroundColor: c.danger, foregroundColor: c.onBrand) : null,
                onPressed: picked == null
                    ? null
                    : () {
                        final n = note.text.trim();
                        Navigator.pop(ctx, n.isEmpty ? picked : '$picked: $n');
                      },
                child: Text(confirm),
              ),
            ],
          );
        },
      ),
    );
    disposeAfterClose([note]);
    return result;
  }

  void _toast(String msg, {bool error = false}) {
    if (!mounted) return;
    final c = context.comfort;
    toast.AppToast.fromSnackBar(SnackBar(
      content: Text(msg),
      backgroundColor: error ? c.danger : null,
      behavior: SnackBarBehavior.floating,
    ));
  }

  static String _fmt(double v) => v == v.roundToDouble() ? NumberFormat('#,###').format(v) : v.toStringAsFixed(1);

  // ── UI ───────────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final expired = _rows.where((r) => r.status == ExpiryStatus.expired).toList();
    final one = _rows.where((r) => r.status == ExpiryStatus.withinOneMonth).toList();
    final three = _rows.where((r) => r.status == ExpiryStatus.withinThreeMonths).toList();
    final visible = _listed.where(_matches).toList();
    final emptyMode = _filter == _Filter.empty;
    final canApprove = ExpiryService.canApprove(branchId: widget.branchId);
    final pendingKeys = _pendingKeys;

    return Container(
      color: c.background,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('Batch check', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: c.textPrimary)),
                  const SizedBox(height: 2),
                  Text(
                    'Remove expired medicines, fix wrongly typed dates and hide batches with 0 stock. '
                    'A medicine expires on the 1st of the month shown.',
                    style: TextStyle(fontSize: 12.5, color: c.textSecondary),
                  ),
                ]),
              ),
              if (widget.needsApproval)
                _pill(c, 'Changes need approval', c.info, c.infoBg, GIcons.lock),
            ]),
            const SizedBox(height: 12),
            LayoutBuilder(builder: (context, box) {
              final tiles = [
                _tile(c, _Filter.expired, 'Expired', expired, c.danger, c.dangerBg, GIcons.delete),
                _tile(c, _Filter.oneMonth, 'Within 1 month', one, c.warning, c.warningBg, GIcons.calendar),
                _tile(c, _Filter.threeMonths, 'Within 3 months', [...one, ...three], c.info, c.infoBg, GIcons.event),
                _tile(c, _Filter.empty, 'Empty (0 stock)', _emptyRows, c.warning, c.warningBg, GIcons.visibilityOff),
                _tile(c, _Filter.all, 'All with stock', _rows, c.brand, c.brandSoft, GIcons.inventory),
              ];
              // Wide: the five tiles share the whole width. Narrow: they wrap, two or three a row.
              if (box.maxWidth >= 900) {
                return Row(children: [
                  for (var i = 0; i < tiles.length; i++) ...[
                    if (i > 0) const SizedBox(width: 10),
                    Expanded(child: tiles[i]),
                  ],
                ]);
              }
              final w = box.maxWidth >= 560 ? (box.maxWidth - 20) / 3 : (box.maxWidth - 10) / 2;
              return Wrap(spacing: 10, runSpacing: 10, children: [for (final t in tiles) SizedBox(width: w, child: t)]);
            }),
            const SizedBox(height: 10),
            _hint(c),
          ]),
        ),
        if (_pending.isNotEmpty) _pendingBox(c, canApprove),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Row(children: [
            Expanded(
              child: SizedBox(
                height: 40,
                child: TextField(
                  onChanged: (v) => setState(() => _query = v),
                  decoration: InputDecoration(
                    hintText: 'Search medicine or barcode',
                    prefixIcon: Icon(GIcons.search, size: 18, color: c.textMuted),
                    isDense: true,
                    filled: true,
                    fillColor: c.surface,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: c.border)),
                    enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: c.border)),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
            if (_selected.isNotEmpty)
              FilledButton.icon(
                style: FilledButton.styleFrom(backgroundColor: c.danger, foregroundColor: c.onBrand),
                onPressed: _busy
                    ? null
                    : () {
                        final picked = _listed.where((r) => _selected.contains(r.key)).toList();
                        emptyMode ? _hideEmpty(picked) : _remove(picked);
                      },
                icon: Icon(emptyMode ? GIcons.visibilityOff : GIcons.delete, size: 17),
                label: Text('${emptyMode ? 'Hide' : 'Remove'} selected (${_selected.length})'),
              )
            else if (emptyMode && visible.any((r) => !pendingKeys.contains(r.key)))
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(foregroundColor: c.danger, side: BorderSide(color: c.danger)),
                onPressed: _busy ? null : () => _hideEmpty(visible.where((r) => !pendingKeys.contains(r.key)).toList()),
                icon: const Icon(GIcons.visibilityOff, size: 17),
                label: Text('Hide all shown (${visible.where((r) => !pendingKeys.contains(r.key)).length})'),
              )
            else if (!emptyMode && expired.isNotEmpty)
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(foregroundColor: c.danger, side: BorderSide(color: c.danger)),
                onPressed: _busy
                    ? null
                    : () => _remove(expired.where((r) => !pendingKeys.contains(r.key)).toList()),
                icon: const Icon(GIcons.delete, size: 17),
                label: Text('Remove all expired (${expired.length})'),
              ),
          ]),
        ),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: visible.isEmpty ? _empty(c) : _table(c, visible, pendingKeys),
          ),
        ),
      ]),
    );
  }

  /// One plain line under the tiles: what the group in use means and what to do with it.
  Widget _hint(GComfortColors c) {
    final text = switch (_filter) {
      _Filter.expired => 'Expired batches: take them off the shelf, then Remove. Their stock is written down to 0.',
      _Filter.oneMonth => 'These expire next month: give them out first. If a date was typed wrong, use Fix expiry.',
      _Filter.threeMonths => 'These expire within 3 months: give them out first.',
      _Filter.empty => 'Batches with 0 on the shelf. Hide the ones no longer needed. '
          '"Only batch" means the medicine has no other stock here; it shows again when new stock is added.',
      _Filter.all => 'Every batch with stock, the soonest expiry first.',
    };
    return Row(children: [
      Icon(GIcons.info, size: 15, color: c.textMuted),
      const SizedBox(width: 6),
      Expanded(child: Text(text, style: TextStyle(fontSize: 12.5, color: c.textSecondary))),
    ]);
  }

  Widget _pill(GComfortColors c, String text, Color fg, Color bg, IconData icon) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(20), border: Border.all(color: fg.withValues(alpha: 0.3))),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 14, color: fg),
          const SizedBox(width: 6),
          Text(text, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: fg)),
        ]),
      );

  Widget _tile(GComfortColors c, _Filter f, String label, List<ExpiryRow> rows, Color fg, Color bg, IconData icon) {
    final selected = _filter == f;
    final units = rows.fold<double>(0, (a, r) => a + r.quantity);
    return InkWell(
      onTap: () => setState(() {
        _filter = f;
        _selected.clear();
      }),
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: selected ? bg : c.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: selected ? fg : c.border, width: selected ? 1.6 : 1),
        ),
        child: Row(children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(10)),
            child: Icon(icon, size: 18, color: fg),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: c.textSecondary)),
              const SizedBox(height: 2),
              Text('${rows.length}', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: fg)),
              Text(
                  f == _Filter.empty
                      ? '${rows.where((r) => !r.otherBatchHasStock).length} only batch'
                      : '${rows.length == 1 ? 'batch' : 'batches'} · ${_fmt(units)} units',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: c.textMuted)),
            ]),
          ),
        ]),
      ),
    );
  }

  Widget _pendingBox(GComfortColors c, bool canApprove) {
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: c.infoBg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.info.withValues(alpha: 0.3)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(GIcons.waiting, size: 16, color: c.info),
          const SizedBox(width: 6),
          Text('Waiting for approval (${_pending.length})',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: c.info)),
        ]),
        const SizedBox(height: 8),
        for (final req in _pending.take(5))
          Container(
            margin: const EdgeInsets.only(bottom: 6),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(color: c.surface, borderRadius: BorderRadius.circular(10), border: Border.all(color: c.border)),
            child: Row(children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text((req['summary'] ?? 'Expiry request').toString(),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: c.textPrimary)),
                  const SizedBox(height: 2),
                  Text(
                    'By ${req['requestedByName'] ?? 'dispenser'} · ${_ago(req['requestedAt'])}'
                    '${(req['reason'] ?? '').toString().isNotEmpty ? ' · ${req['reason']}' : ''}',
                    style: TextStyle(fontSize: 11.5, color: c.textMuted),
                  ),
                ]),
              ),
              if (canApprove) ...[
                TextButton(onPressed: _busy ? null : () => _decide(req, false), child: const Text('Reject')),
                const SizedBox(width: 4),
                FilledButton(onPressed: _busy ? null : () => _decide(req, true), child: const Text('Approve')),
              ] else
                Text('Waiting', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: c.info)),
            ]),
          ),
        if (_pending.length > 5)
          Text('+${_pending.length - 5} more on the Requests page', style: TextStyle(fontSize: 11.5, color: c.textMuted)),
      ]),
    );
  }

  static String _ago(Object? iso) {
    final t = DateTime.tryParse(iso?.toString() ?? '');
    if (t == null) return '';
    final d = DateTime.now().difference(t.toLocal());
    if (d.inMinutes < 1) return 'just now';
    if (d.inHours < 1) return '${d.inMinutes} min ago';
    if (d.inDays < 1) return '${d.inHours} h ago';
    return DateFormat('d MMM').format(t.toLocal());
  }

  Widget _empty(GComfortColors c) {
    final text = switch (_filter) {
      _Filter.expired => 'Nothing has expired.',
      _Filter.oneMonth => 'Nothing expires next month.',
      _Filter.threeMonths => 'Nothing expires in the next 3 months.',
      _Filter.empty => 'No empty batches here.',
      _Filter.all => 'No batches with stock here.',
    };
    return Center(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        GEmptyIllustration(
          _query.isNotEmpty ? GEmptyIllustrationKind.search : GEmptyIllustrationKind.inventory,
          size: 140,
        ),
        const SizedBox(height: 12),
        Text(_query.isNotEmpty ? 'No medicine matches your search.' : text,
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: c.textPrimary)),
      ]),
    );
  }

  Widget _table(GComfortColors c, List<ExpiryRow> rows, Set<String> pendingKeys) {
    return LayoutBuilder(builder: (context, box) {
      final wide = box.maxWidth >= 820;
      const chkW = 40.0, idxW = 40.0, barW = 96.0, expW = 100.0, leftW = 150.0, qtyW = 76.0;
      final actW = wide ? 250.0 : 96.0;
      final selectable = rows.where((r) => _canTick(r, pendingKeys)).toList();
      final allSelected = selectable.isNotEmpty && selectable.every((r) => _selected.contains(r.key));

      TextStyle head() => TextStyle(fontSize: 11, fontWeight: FontWeight.w800, letterSpacing: 0.4, color: c.textMuted);

      final header = Container(
        height: 38,
        padding: const EdgeInsets.symmetric(horizontal: 6),
        decoration: BoxDecoration(color: c.surfaceSunken, border: Border(bottom: BorderSide(color: c.border))),
        child: Row(children: [
          SizedBox(
            width: chkW,
            child: selectable.isEmpty
                ? null
                : Checkbox(
                    value: allSelected,
                    onChanged: (v) => setState(() {
                      if (v == true) {
                        _selected.addAll(selectable.map((r) => r.key));
                      } else {
                        _selected.removeAll(selectable.map((r) => r.key));
                      }
                    }),
                  ),
          ),
          SizedBox(width: idxW, child: Text('#', style: head(), textAlign: TextAlign.center)),
          if (wide) SizedBox(width: barW, child: Text('BARCODE', style: head())),
          if (wide) const SizedBox(width: 12),
          Expanded(child: Text('MEDICINE', style: head())),
          SizedBox(width: expW, child: Text('EXPIRY', style: head())),
          SizedBox(width: leftW, child: Text('STATUS', style: head())),
          SizedBox(width: qtyW, child: Text('QTY', style: head(), textAlign: TextAlign.end)),
          SizedBox(width: actW),
        ]),
      );

      Widget row(int i) {
        final r = rows[i];
        final isPending = pendingKeys.contains(r.key);
        final canSelect = _canTick(r, pendingKeys);
        final sel = _selected.contains(r.key);
        final (Color fg, Color bg, String label) = r.isEmpty
            ? (r.otherBatchHasStock
                ? (c.textSecondary, c.surfaceSunken, 'Empty · other batch')
                : (c.warning, c.warningBg, 'Empty · only batch'))
            : switch (r.status) {
                ExpiryStatus.expired => (c.danger, c.dangerBg, 'Expired'),
                ExpiryStatus.withinOneMonth => (c.warning, c.warningBg, 'Next month'),
                ExpiryStatus.withinThreeMonths => (c.info, c.infoBg, 'In ${r.monthsLeft} months'),
                ExpiryStatus.later => (c.success, c.successBg, 'In ${r.monthsLeft} months'),
                ExpiryStatus.noExpiry => (c.textMuted, c.surfaceSunken, 'No expiry'),
              };
        return Container(
          constraints: const BoxConstraints(minHeight: 50),
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
          decoration: BoxDecoration(
            color: sel ? c.dangerBg : (i.isEven ? c.surface : c.surfaceSunken.withValues(alpha: 0.45)),
            border: Border(bottom: BorderSide(color: c.border.withValues(alpha: 0.6))),
          ),
          child: Row(children: [
            SizedBox(
              width: chkW,
              child: canSelect
                  ? Checkbox(
                      value: sel,
                      onChanged: (v) => setState(() => v == true ? _selected.add(r.key) : _selected.remove(r.key)),
                    )
                  : null,
            ),
            SizedBox(
              width: idxW,
              child: Text('${i + 1}',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 12, color: c.textMuted, fontFeatures: const [FontFeature.tabularFigures()])),
            ),
            if (wide)
              SizedBox(
                width: barW,
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: c.brandSoft,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: c.brand.withValues(alpha: 0.3)),
                    ),
                    child: Text(r.barcode.isEmpty ? '—' : MasterProformaService.displayBarcodeFor(r.barcode, type: r.type),
                        maxLines: 1,
                        softWrap: false,
                        overflow: TextOverflow.fade,
                        style: TextStyle(fontFamily: 'monospace', fontSize: 12, fontWeight: FontWeight.w800, color: c.brandStrong)),
                  ),
                ),
              ),
            if (wide) const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                Text(_shown(r),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: c.textPrimary)),
                Text(
                  [if (r.dose.isNotEmpty) r.dose, if (r.type.isNotEmpty) r.type, if (!wide && r.barcode.isNotEmpty) MasterProformaService.displayBarcodeFor(r.barcode, type: r.type)].join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11.5, color: c.textSecondary),
                ),
              ]),
            ),
            SizedBox(
              width: expW,
              child: Text(r.expiryLabel,
                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: fg == c.textMuted ? c.textMuted : c.textPrimary)),
            ),
            SizedBox(
              width: leftW,
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(20), border: Border.all(color: fg.withValues(alpha: 0.35))),
                  child: Text(isPending ? 'Request sent' : label,
                      style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: isPending ? c.info : fg)),
                ),
              ),
            ),
            SizedBox(
              width: qtyW,
              child: Text(_fmt(r.quantity),
                  textAlign: TextAlign.end,
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: c.textPrimary, fontFeatures: const [FontFeature.tabularFigures()])),
            ),
            SizedBox(
              width: actW,
              child: Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                if (r.isEmpty)
                  wide
                      ? TextButton.icon(
                          style: TextButton.styleFrom(foregroundColor: c.danger),
                          onPressed: _busy || isPending ? null : () => _hideEmpty([r]),
                          icon: const Icon(GIcons.visibilityOff, size: 16),
                          label: const Text('Hide'),
                        )
                      : IconButton(
                          tooltip: 'Hide',
                          onPressed: _busy || isPending ? null : () => _hideEmpty([r]),
                          icon: Icon(GIcons.visibilityOff, size: 18, color: c.danger),
                        )
                else if (wide) ...[
                  TextButton.icon(
                    onPressed: _busy || isPending ? null : () => _fixExpiry(r),
                    icon: const Icon(GIcons.calendar, size: 16),
                    label: const Text('Fix expiry'),
                  ),
                  if (r.status == ExpiryStatus.expired)
                    TextButton.icon(
                      style: TextButton.styleFrom(foregroundColor: c.danger),
                      onPressed: _busy || isPending ? null : () => _remove([r]),
                      icon: const Icon(GIcons.delete, size: 16),
                      label: const Text('Remove'),
                    ),
                ] else ...[
                  IconButton(
                    tooltip: 'Fix expiry',
                    onPressed: _busy || isPending ? null : () => _fixExpiry(r),
                    icon: Icon(GIcons.calendar, size: 18, color: c.brand),
                  ),
                  if (r.status == ExpiryStatus.expired)
                    IconButton(
                      tooltip: 'Remove',
                      onPressed: _busy || isPending ? null : () => _remove([r]),
                      icon: Icon(GIcons.delete, size: 18, color: c.danger),
                    ),
                ],
              ]),
            ),
          ]),
        );
      }

      return Container(
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: c.border),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(children: [
          header,
          Expanded(child: ListView.builder(itemCount: rows.length, itemBuilder: (_, i) => row(i))),
        ]),
      );
    });
  }
}
