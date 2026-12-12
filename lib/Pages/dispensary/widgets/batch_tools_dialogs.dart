// lib/pages/dispensary/widgets/batch_tools_dialogs.dart
//
// Tools for tidying stock batches (user, 2026-12-07), shared by Med Inventory and Update
// Stock. All of them use the shared dialog, dropdown and month picker.
//
//   • showMergeBatchesDialog  – batches of one medicine side by side; pick the one that
//                               stays, see the result, give a reason. Roles that may approve
//                               stock requests merge now; everyone else sends a request.
//   • showNoExpiryDialog      – a batch with no expiry date: Add expiry / Merge into another
//                               batch / Ask to remove (always a request, reason required).
//   • showStockTagsHelp       – what the row tags mean and what the user can do.

import 'package:flutter/material.dart';
import 'package:gmwf/services/master_proforma_service.dart';
import 'package:gmwf/services/stock/batch_merge.dart';
import 'package:gmwf/services/stock/expiry_format.dart';
import 'package:gmwf/services/stock/expiry_service.dart';
import 'package:gmwf/services/stock/stock_actions.dart';
import 'package:gmwf/services/stock/stock_ledger.dart';
import 'package:gmwf/services/stock/stock_movement.dart';
import 'package:gmwf/services/stock/stock_pool.dart';
import 'package:gmwf/services/stock/stock_reader.dart';
import 'package:gmwf/services/stock/medicine_name_gate.dart';
import 'package:gmwf/widgets/app_feedback.dart';
import 'package:gmwf/widgets/gmwf_dialog.dart';
import 'package:gmwf/widgets/gmwf_select.dart';
import 'package:gmwf_ui/gmwf_ui.dart' hide AppToast, GToastKind, AppFeedback;

import 'expiry_month_picker.dart';
import 'stock_fate_picker.dart';
import 'package:gmwf/services/stock/stock_delete_archive.dart';
import 'package:gmwf/utils/dispose_after_close.dart';

/// Reading the batches the dialogs work on, fresh from the stock book.
class BatchTools {
  BatchTools._();

  static Map<String, dynamic> _shown(Map<String, dynamic> it) {
    final m = Map<String, dynamic>.from(it);
    if (m['isCustomized'] != true && m['userEdited'] != true) {
      try {
        MasterProformaService.alignStockItemByCode(m);
      } catch (_) {
        // Shown as stored.
      }
    }
    return m;
  }

  static Map<String, dynamic> _row(StockPool pool, String id, Map<String, dynamic> it) {
    final q = StockReader.qty(it);
    return {..._shown(it), 'id': id, 'medicineId': id, 'pool': pool.key, 'quantity': q < 0 ? 0.0 : q};
  }

  /// The live (not hidden) batches behind [ids] in [pool], earliest expiry first.
  static List<Map<String, dynamic>> liveBatches(StockPool pool, Iterable<String> ids) {
    final out = <Map<String, dynamic>>[];
    final seen = <String>{};
    for (final raw in ids) {
      final id = raw.trim();
      if (id.isEmpty || !seen.add(id)) continue;
      final it = StockLedger.item(pool.key, id);
      if (it == null || it['deleted'] == true) continue;
      out.add(_row(pool, id, it));
    }
    StockReader.sortFefo(out);
    return out;
  }

  /// Every live batch of the same medicine (name + form + strength) as [batchId] in [pool],
  /// [batchId] included, earliest expiry first.
  static List<Map<String, dynamic>> sameMedicine(StockPool pool, String batchId) {
    final me = StockLedger.item(pool.key, batchId.trim());
    if (me == null) return const [];
    final key = StockReader.groupKey(_shown(me));
    final out = <Map<String, dynamic>>[];
    for (final it in StockLedger.items(pool: pool.key)) {
      final id = (it['medicineId'] ?? it['id'] ?? '').toString();
      if (id.isEmpty) continue;
      if (StockReader.groupKey(_shown(it)) != key) continue;
      out.add(_row(pool, id, it));
    }
    StockReader.sortFefo(out);
    return out;
  }

  static String idOf(Map b) => (b['medicineId'] ?? b['id'] ?? '').toString();

  static String fmt(num v) => v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(1);

  static String expiryLabel(Map b) {
    final raw = b['expiryDate'] ?? b['expiry'];
    return ExpiryFormat.parseMonth(raw) == null ? 'No expiry' : ExpiryFormat.display(raw);
  }

  static String addedLabel(Map b) {
    final t = DateTime.tryParse((b['addedAt'] ?? b['createdAt'] ?? '').toString());
    if (t == null) return '—';
    final l = t.toLocal();
    return '${l.day.toString().padLeft(2, '0')}-${l.month.toString().padLeft(2, '0')}-${l.year}';
  }

  /// Last characters of a batch id: enough to tell two records apart.
  static String idTail(Map b) {
    final id = idOf(b);
    return id.length <= 10 ? id : '…${id.substring(id.length - 10)}';
  }
}

// ── Merge batches ─────────────────────────────────────────────────────────────

/// Opens "Merge batches" for [batches] (two or more live batches of ONE medicine in [pool],
/// e.g. from [BatchTools.liveBatches] / [BatchTools.sameMedicine]). [goesId] fixes the
/// batch that goes (the "no expiry" route). Returns true when a merge was made or a request
/// was sent.
Future<bool> showMergeBatchesDialog(
  BuildContext context, {
  required StockPool pool,
  required List<Map<String, dynamic>> batches,
  String? goesId,
  String? branchId,
}) async {
  if (batches.length < 2) {
    AppFeedback.showError(context, 'This medicine has only one batch here, so there is nothing to merge.');
    return false;
  }
  final done = await showDialog<bool>(
    context: context,
    builder: (_) => _MergeBatchesDialog(pool: pool, batches: batches, goesId: goesId, branchId: branchId),
  );
  return done == true;
}

class _MergeBatchesDialog extends StatefulWidget {
  const _MergeBatchesDialog({required this.pool, required this.batches, this.goesId, this.branchId});

  final StockPool pool;
  final List<Map<String, dynamic>> batches;
  final String? goesId;
  final String? branchId;

  @override
  State<_MergeBatchesDialog> createState() => _MergeBatchesDialogState();
}

class _MergeBatchesDialogState extends State<_MergeBatchesDialog> {
  late String _keepId;
  final Set<String> _goIds = {};
  String? _expiryKey; // "yyyy-MM" the user picked, null = the default
  final _reason = TextEditingController();
  bool _busy = false;
  String? _error;

  static const _quickReasons = ['Entered twice', 'Same delivery', 'One has no expiry', 'Empty batch'];

  bool get _direct => BatchMerge.canMergeDirectly(branchId: widget.branchId ?? widget.pool.branch);

  Map<String, dynamic> _b(String id) => widget.batches.firstWhere((b) => BatchTools.idOf(b) == id);

  num _q(Map b) => (b['quantity'] as num?) ?? 0;

  @override
  void initState() {
    super.initState();
    final all = widget.batches;
    final fixed = widget.goesId;
    if (fixed != null && all.any((b) => BatchTools.idOf(b) == fixed)) {
      _goIds.add(fixed);
      final others = all.where((b) => BatchTools.idOf(b) != fixed).toList();
      // Keep a dated batch if there is one; the one with most stock first.
      others.sort((a, b) {
        final da = ExpiryFormat.parseMonth(a['expiryDate']) == null ? 1 : 0;
        final db = ExpiryFormat.parseMonth(b['expiryDate']) == null ? 1 : 0;
        if (da != db) return da.compareTo(db);
        return _q(b).compareTo(_q(a));
      });
      _keepId = BatchTools.idOf(others.first);
    } else {
      final sorted = [...all]..sort((a, b) => _q(b).compareTo(_q(a)));
      _keepId = BatchTools.idOf(sorted.first);
      if (all.length == 2) {
        _goIds.add(BatchTools.idOf(all.firstWhere((b) => BatchTools.idOf(b) != _keepId)));
      } else {
        // More than two: start with the ones that look like the same batch (same expiry
        // month, or none). The user ticks any other.
        final keep = _b(_keepId);
        for (final b in all) {
          final id = BatchTools.idOf(b);
          if (id == _keepId) continue;
          if (ExpiryFormat.parseMonth(b['expiryDate']) == null ||
              ExpiryFormat.sameMonth(b['expiryDate'], keep['expiryDate'])) {
            _goIds.add(id);
          }
        }
      }
    }
  }

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  void _keep(String id) => setState(() {
        final old = _keepId;
        _keepId = id;
        final wasGoing = _goIds.remove(id);
        if (widget.batches.length == 2 || wasGoing) _goIds.add(old);
        if (widget.goesId != null && widget.goesId != id) _goIds.add(widget.goesId!);
        _expiryKey = null;
        _error = null;
      });

  void _toggleGo(String id, bool on) => setState(() {
        on ? _goIds.add(id) : _goIds.remove(id);
        _expiryKey = null;
        _error = null;
      });

  /// Distinct expiry months ("yyyy-MM") of the kept batch and the ones that go, earliest first.
  List<String> get _months {
    final keys = <String>{};
    for (final id in [_keepId, ..._goIds]) {
      final k = ExpiryFormat.monthKey(_b(id)['expiryDate']);
      if (k.isNotEmpty) keys.add(k);
    }
    return keys.toList()..sort();
  }

  String get _chosenKey {
    final m = _months;
    if (m.isEmpty) return '';
    if (_expiryKey != null && m.contains(_expiryKey)) return _expiryKey!;
    return m.first; // the EARLIER month: safer
  }

  String get _chosenStored => _chosenKey.isEmpty ? '' : ExpiryFormat.toStored(_chosenKey);

  num get _total => _q(_b(_keepId)) + _goIds.fold<num>(0, (s, id) => s + _q(_b(id)));

  Future<void> _submit() async {
    final reason = _reason.text.trim();
    if (_goIds.isEmpty) {
      setState(() => _error = 'Tick the batch that should be merged in.');
      return;
    }
    if (reason.isEmpty) {
      setState(() => _error = 'Write the reason first.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final direct = _direct;
    final keep = _b(_keepId);
    final expiry = _chosenStored;
    final mergeId = StockMovement.newId('mrg');
    var moved = 0.0;
    try {
      for (final id in _goIds.toList()) {
        if (direct) {
          final res = await StockActions.mergeBatches(widget.pool, id, _keepId,
              mergeId: mergeId, reason: reason, expiry: expiry.isEmpty ? null : expiry);
          if (!res.ok) throw res.error ?? 'The batches could not be merged.';
          moved += res.moved;
        } else {
          await BatchMerge.sendRequest(
            pool: widget.pool,
            from: _b(id),
            into: keep,
            reason: reason,
            expiry: expiry.isEmpty ? null : expiry,
            branchId: widget.branchId,
          );
        }
      }
      if (!mounted) return;
      Navigator.pop(context, true);
      AppFeedback.showSuccess(
        context,
        direct ? 'Batches merged' : 'Merge request sent',
        subtitle: direct
            ? '${BatchTools.fmt(moved)} moved into the kept batch. The other batch is hidden; its history is kept.'
            : 'A supervisor must approve it. Nothing has changed yet.',
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = e.toString();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final direct = _direct;
    final months = _months;
    final keep = _b(_keepId);
    final name = [
      // Barcode instead of the name while this place hides names from the dispenser.
      MedicineNameGate.labelOf(keep,
          hide: MedicineNameGate.hidesNames(widget.pool.branch, camp: widget.pool.camp),
          name: (keep['name'] ?? '').toString()),
      (keep['type'] ?? '').toString(),
      (keep['dose'] ?? '').toString(),
    ].where((s) => s.trim().isNotEmpty).join(' · ');
    final many = widget.batches.length > 2;
    final expiryLine = _chosenStored.isEmpty ? 'no expiry' : 'expiry ${ExpiryFormat.display(_chosenStored)}';

    return GmwfDialog(
      icon: GIcons.layers,
      title: 'Merge batches',
      subtitle: name,
      maxWidth: 660,
      onClose: _busy ? () {} : null,
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context, false), child: const Text('Cancel')),
        GmwfPrimaryButton(
          label: direct ? 'Merge batches' : 'Send for approval',
          icon: direct ? GIcons.layers : GIcons.send,
          busy: _busy,
          busyLabel: direct ? 'Merging…' : 'Sending…',
          onPressed: _submit,
        ),
      ],
      body: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        Text(
          'Pick the batch that stays. Everything in the other batch moves into it.',
          style: GText.body2(c.textSecondary),
        ),
        const SizedBox(height: 12),
        LayoutBuilder(builder: (context, box) {
          final twoUp = box.maxWidth >= 480;
          final w = twoUp ? (box.maxWidth - 10) / 2 : box.maxWidth;
          return Wrap(spacing: 10, runSpacing: 10, children: [
            for (final b in widget.batches) SizedBox(width: w, child: _card(c, b, many)),
          ]);
        }),
        const SizedBox(height: 14),
        // What the merged batch will be.
        Container(
          key: const ValueKey('merge-result'),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: c.brandSoft.withValues(alpha: 0.5),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: c.brand.withValues(alpha: 0.25)),
          ),
          child: Row(children: [
            Icon(GIcons.inventory, size: 18, color: c.brand),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                _goIds.isEmpty
                    ? 'Tick a batch to merge in.'
                    : 'After merging: ${BatchTools.fmt(_total)} in one batch, $expiryLine.',
                style: GText.body2Bold(c.textPrimary),
              ),
            ),
          ]),
        ),
        if (months.length > 1) ...[
          const SizedBox(height: 12),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: GmwfSelect<String>(
              label: 'Expiry of the merged batch',
              icon: GIcons.calendar,
              value: _chosenKey,
              menuWidth: 300,
              items: [
                for (final (i, k) in months.indexed)
                  GmwfSelectItem(k, ExpiryFormat.display(k), subtitle: i == 0 ? 'Earlier (safer)' : 'Later'),
              ],
              onChanged: (v) => setState(() => _expiryKey = v),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'The two batches have different expiry months. The earlier one is chosen for you: '
            'it is safer, nothing is given out after its real expiry.',
            style: GText.caption(c.textMuted),
          ),
        ],
        const SizedBox(height: 14),
        TextField(
          key: const ValueKey('merge-reason'),
          controller: _reason,
          enabled: !_busy,
          maxLines: 2,
          minLines: 1,
          onChanged: (_) {
            if (_error != null) setState(() => _error = null);
          },
          decoration: const InputDecoration(
            isDense: true,
            labelText: 'Reason (required)',
            hintText: 'Why are these one batch?',
          ),
        ),
        const SizedBox(height: 8),
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (final r in _quickReasons)
            ActionChip(
              label: Text(r),
              visualDensity: VisualDensity.compact,
              side: BorderSide(color: c.border),
              backgroundColor: c.surfaceSunken,
              labelStyle: GText.caption(c.textPrimary),
              onPressed: _busy ? null : () => setState(() => _reason.text = r),
            ),
        ]),
        const SizedBox(height: 12),
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(GIcons.info, size: 16, color: c.textMuted),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              direct
                  ? 'The stock moves now. The other batch is hidden, never erased: its history is kept.'
                  : 'A supervisor must approve. Nothing changes until then.',
              style: GText.caption(c.textSecondary),
            ),
          ),
        ]),
        if (_error != null) ...[
          const SizedBox(height: 10),
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(GIcons.warning, size: 16, color: c.danger),
            const SizedBox(width: 8),
            Expanded(child: Text(_error!, style: GText.caption(c.danger))),
          ]),
        ],
      ]),
    );
  }

  Widget _card(GComfortColors c, Map<String, dynamic> b, bool many) {
    final id = BatchTools.idOf(b);
    final stays = id == _keepId;
    final goes = _goIds.contains(id);
    final fixedGo = widget.goesId == id;
    final tone = stays ? c.brand : (goes ? c.warning : c.textMuted);
    final state = stays ? 'Stays' : (goes ? 'Goes into the other' : 'Not included');

    Widget fact(String label, String value) => Padding(
          padding: const EdgeInsets.only(top: 3),
          child: Row(children: [
            SizedBox(width: 74, child: Text(label, style: GText.caption(c.textMuted))),
            Expanded(
              child: Text(value, style: GText.caption(c.textPrimary), maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
          ]),
        );

    return Container(
      key: ValueKey('merge-card-$id'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: stays ? c.brandSoft.withValues(alpha: 0.35) : c.surfaceSunken,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: stays ? c.brand : c.border, width: stays ? 1.6 : 1),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        Row(children: [
          Icon(stays ? GIcons.checkCircle : (goes ? GIcons.forward : GIcons.pause), size: 16, color: tone),
          const SizedBox(width: 6),
          Expanded(child: Text(state, style: GText.caption(tone).copyWith(fontWeight: FontWeight.w700))),
        ]),
        const SizedBox(height: 6),
        Text('${BatchTools.fmt(_q(b))} in stock', style: GText.body1Bold(c.textPrimary)),
        fact('Expiry', BatchTools.expiryLabel(b)),
        fact('Added on', BatchTools.addedLabel(b)),
        fact('Record', BatchTools.idTail(b)),
        const SizedBox(height: 8),
        if (stays)
          Text('This batch keeps its name and codes.', style: GText.caption(c.textSecondary))
        else
          Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
            if (!fixedGo)
              OutlinedButton.icon(
                key: ValueKey('merge-keep-$id'),
                onPressed: _busy ? null : () => _keep(id),
                style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact),
                icon: const Icon(GIcons.check, size: 16),
                label: const Text('Keep this one'),
              ),
            if (many && !fixedGo)
              InkWell(
                onTap: _busy ? null : () => _toggleGo(id, !goes),
                borderRadius: BorderRadius.circular(8),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Checkbox(
                    value: goes,
                    visualDensity: VisualDensity.compact,
                    onChanged: _busy ? null : (v) => _toggleGo(id, v == true),
                  ),
                  Text('Merge this one in', style: GText.caption(c.textPrimary)),
                  const SizedBox(width: 6),
                ]),
              ),
          ]),
      ]),
    );
  }
}

// ── A batch with no expiry date ───────────────────────────────────────────────

/// "This batch has no expiry date": Add expiry / Merge into another batch / Ask to remove.
/// [needsApproval] true = this user's expiry changes go as a request (dispenser), as on the
/// Expiry page. Returns true when something was done or sent.
Future<bool> showNoExpiryDialog(
  BuildContext context, {
  required StockPool pool,
  required Map<String, dynamic> batch,
  required bool needsApproval,
  String? branchId,
}) async {
  final id = BatchTools.idOf(batch);
  if (id.isEmpty) return false;
  final others = BatchTools.sameMedicine(pool, id).where((b) => BatchTools.idOf(b) != id).toList();
  // Barcode instead of the name while this place hides names from the dispenser.
  final shownName = MedicineNameGate.labelOf(batch,
      hide: MedicineNameGate.hidesNames(pool.branch, camp: pool.camp), name: (batch['name'] ?? '').toString());
  final choice = await showDialog<String>(
    context: context,
    builder: (ctx) {
      final c = ctx.comfort;
      final what = [
        shownName,
        (batch['type'] ?? '').toString(),
        (batch['dose'] ?? '').toString(),
      ].where((s) => s.trim().isNotEmpty).join(' · ');
      Widget action({
        required String keyName,
        required IconData icon,
        required Color tone,
        required String title,
        required String line,
        required String button,
        required String value,
        bool enabled = true,
      }) =>
          Container(
            margin: const EdgeInsets.only(top: 10),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: c.surfaceSunken,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: c.border),
            ),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              GmwfIconTile(icon: icon, tone: enabled ? tone : c.textMuted),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(title, style: GText.body2Bold(enabled ? c.textPrimary : c.textMuted)),
                  const SizedBox(height: 2),
                  Text(line, style: GText.caption(c.textSecondary)),
                  const SizedBox(height: 8),
                  OutlinedButton(
                    key: ValueKey(keyName),
                    onPressed: enabled ? () => Navigator.pop(ctx, value) : null,
                    style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact),
                    child: Text(button),
                  ),
                ]),
              ),
            ]),
          );

      return GmwfDialog(
        icon: GIcons.warning,
        tone: c.warning,
        title: 'This batch has no expiry date',
        subtitle: '$what · ${BatchTools.fmt((batch['quantity'] as num?) ?? 0)} in stock',
        maxWidth: 520,
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close'))],
        body: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
          Text('Every batch needs an expiry month. Choose what to do with this one.',
              style: GText.body2(c.textSecondary)),
          action(
            keyName: 'noexp-add',
            icon: GIcons.calendar,
            tone: c.brand,
            title: 'Add expiry',
            line: needsApproval
                ? 'Pick the month printed on the pack. A supervisor approves it.'
                : 'Pick the month printed on the pack. It is saved now.',
            button: 'Add expiry',
            value: 'add',
          ),
          action(
            keyName: 'noexp-merge',
            icon: GIcons.layers,
            tone: c.info,
            title: 'Merge into another batch',
            line: others.isEmpty
                ? 'There is no other batch of this medicine here to merge into.'
                : 'Its stock moves into a batch of the same medicine that has an expiry.',
            button: 'Merge into another batch',
            value: 'merge',
            enabled: others.isNotEmpty,
          ),
          action(
            keyName: 'noexp-remove',
            icon: GIcons.delete,
            tone: c.danger,
            title: 'Ask to remove',
            line: 'Sends a request with your reason. The batch stays until a supervisor approves.',
            button: 'Ask to remove',
            value: 'remove',
          ),
        ]),
      );
    },
  );
  if (choice == null || !context.mounted) return false;

  final name = (batch['name'] ?? '').toString(); // stored on the request: the real name
  switch (choice) {
    case 'add':
      final stored = await pickExpiryMonth(context, futureOnly: false, title: 'Expiry month of $shownName');
      if (stored == null || !context.mounted) return false;
      final action = ExpiryAction(
        pool: pool,
        medicineId: id,
        action: 'fix_expiry',
        newExpiry: ExpiryFormat.parseMonth(stored),
        name: name,
        type: (batch['type'] ?? '').toString(),
        dose: (batch['dose'] ?? '').toString(),
        oldExpiry: (batch['expiryDate'] ?? '').toString(),
        quantity: ((batch['quantity'] as num?) ?? 0).toDouble(),
      );
      try {
        if (needsApproval) {
          await ExpiryService.sendRequest(
              branchId: branchId ?? pool.branch, actions: [action], reason: 'This batch had no expiry date');
        } else {
          await ExpiryService.applyDirect([action], reason: 'This batch had no expiry date');
        }
      } catch (e) {
        if (context.mounted) AppFeedback.showError(context, 'Could not save: $e');
        return false;
      }
      if (context.mounted) {
        AppFeedback.showSuccess(
          context,
          needsApproval ? 'Expiry sent for approval' : 'Expiry saved',
          subtitle: '$shownName · ${ExpiryFormat.display(stored)}',
        );
      }
      return true;
    case 'merge':
      return showMergeBatchesDialog(
        context,
        pool: pool,
        batches: BatchTools.sameMedicine(pool, id),
        goesId: id,
        branchId: branchId,
      );
    case 'remove':
      final q = batch['quantity'];
      final left = StockLedger.quantityOf(pool.key, id) > 0
          ? StockLedger.quantityOf(pool.key, id)
          : (q is num ? q.toDouble() : double.tryParse('${q ?? ''}') ?? 0);
      final answer = await askDeleteReason(
        context,
        units: left < 0 ? 0 : left,
        quick: const ['Entered by mistake', 'Not in stock', 'Duplicate record'],
      );
      if (answer == null || !context.mounted) return false;
      try {
        await BatchMerge.sendRemoveRequest(pool: pool, batch: batch, reason: answer.reason, branchId: branchId,
            fate: answer.fate == null ? null : {'fate': answer.fate, 'note': answer.note});
      } catch (e) {
        if (context.mounted) AppFeedback.showError(context, 'Could not send: $e');
        return false;
      }
      if (context.mounted) {
        AppFeedback.showSuccess(context, 'Delete request sent',
            subtitle: 'Nothing changes until another person approves it.');
      }
      return true;
  }
  return false;
}

/// Asks for a REQUIRED reason in the shared dialog. Null when cancelled.
Future<String?> askBatchReason(
  BuildContext context, {
  required String title,
  required String message,
  String confirmLabel = 'Send',
  List<String> quick = const [],
  bool danger = false,
}) {
  final ctrl = TextEditingController();
  return showDialog<String>(
    context: context,
    builder: (ctx) => StatefulBuilder(builder: (ctx, setS) {
      final c = ctx.comfort;
      final ok = ctrl.text.trim().isNotEmpty;
      return GmwfDialog(
        icon: danger ? GIcons.warning : GIcons.edit,
        tone: danger ? c.danger : c.brand,
        title: title,
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          GmwfPrimaryButton(
            label: confirmLabel,
            danger: danger,
            onPressed: ok ? () => Navigator.pop(ctx, ctrl.text.trim()) : null,
          ),
        ],
        body: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
          Text(message, style: GText.body2(c.textSecondary)),
          const SizedBox(height: 12),
          TextField(
            key: const ValueKey('batch-reason'),
            controller: ctrl,
            autofocus: true,
            maxLines: 2,
            minLines: 1,
            onChanged: (_) => setS(() {}),
            decoration: const InputDecoration(isDense: true, labelText: 'Reason (required)'),
          ),
          if (quick.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(spacing: 6, runSpacing: 6, children: [
              for (final r in quick)
                ActionChip(
                  label: Text(r),
                  visualDensity: VisualDensity.compact,
                  side: BorderSide(color: c.border),
                  backgroundColor: c.surfaceSunken,
                  labelStyle: GText.caption(c.textPrimary),
                  onPressed: () => setS(() => ctrl.text = r),
                ),
            ]),
          ],
        ]),
      );
    }),
  );
}

// ── What do these tags mean? ──────────────────────────────────────────────────

/// One tag of the stock list: its words, colours, what it is and what the user can do.
class StockTagHelp {
  const StockTagHelp(this.tag, this.what, this.action);
  final String tag, what, action;

  static const List<StockTagHelp> all = [
    StockTagHelp(
      'Entered 2×',
      'The same medicine with the same expiry month was added as a new batch more than once.',
      'Open it and use "Merge batches" to make them one.',
    ),
    StockTagHelp(
      'Empty batch',
      'This batch holds 0 while another batch of the same medicine has stock.',
      'Merge it into the other batch, or ask to remove it.',
    ),
    StockTagHelp(
      'n batches',
      'This medicine has several batches with different expiry months. That is normal.',
      'Nothing to do. The batch that expires first is given out first.',
    ),
    StockTagHelp(
      'No expiry',
      'This batch has no expiry month saved.',
      'Add the expiry, merge it into a batch that has one, or ask to remove it.',
    ),
  ];
}

Future<void> showStockTagsHelp(BuildContext context) {
  return showDialog<void>(
    context: context,
    builder: (ctx) {
      final c = ctx.comfort;
      (Color, Color) tones(String tag) => switch (tag) {
            'Entered 2×' => (c.warning, c.warningBg),
            'Empty batch' => (c.danger, c.dangerBg),
            'No expiry' => (c.info, c.infoBg),
            _ => (c.textSecondary, c.surfaceSunken),
          };
      return GmwfDialog(
        icon: GIcons.info,
        title: 'What do these tags mean?',
        subtitle: 'Small labels after a medicine\'s name. Click a tag to open it.',
        maxWidth: 520,
        actions: [FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('Got it'))],
        body: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
          for (final (i, t) in StockTagHelp.all.indexed) ...[
            if (i > 0) Divider(height: 20, color: c.border),
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SizedBox(
                width: 96,
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: tones(t.tag).$2,
                      borderRadius: BorderRadius.circular(5),
                      border: Border.all(color: tones(t.tag).$1.withValues(alpha: 0.35), width: 0.8),
                    ),
                    child: Text(t.tag,
                        style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: tones(t.tag).$1)),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(t.what, style: GText.body2(c.textPrimary)),
                  const SizedBox(height: 2),
                  Text('What to do: ${t.action}', style: GText.caption(c.textSecondary)),
                ]),
              ),
            ]),
          ],
          const SizedBox(height: 14),
          Text('"To check" shows only the rows that need a look: Entered 2×, Empty batch and No expiry.',
              style: GText.caption(c.textMuted)),
        ]),
      );
    },
  );
}

/// Reason + what happened to the units left (user, 2026-12-12), for a delete request.
/// 0 units = reason only. Null when cancelled.
Future<({String reason, String? fate, String note})?> askDeleteReason(
  BuildContext context, {
  required double units,
  List<String> quick = const [],
}) async {
  final ctrl = TextEditingController();
  final noteCtrl = TextEditingController();
  String? fate;
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(builder: (ctx, setS) {
      final c = ctx.comfort;
      final ready = ctrl.text.trim().isNotEmpty && StockDeleteArchive.checkFate(units, fate, noteCtrl.text) == null;
      return GmwfDialog(
        icon: GIcons.delete,
        tone: c.danger,
        title: 'Send a request to remove this batch?',
        maxWidth: 500,
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          GmwfPrimaryButton(
            label: 'Send delete request',
            danger: true,
            onPressed: ready ? () => Navigator.pop(ctx, true) : null,
          ),
        ],
        body: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
          Text(
            'This goes as a request. Nothing changes yet: the batch stays with its stock until another person '
            'approves it. On approval it is removed from this place only; its record and history are kept, '
            'with who asked, who approved and why.',
            style: GText.body2(c.textSecondary),
          ),
          const SizedBox(height: 12),
          TextField(
            key: const ValueKey('delete-reason'),
            controller: ctrl,
            autofocus: true,
            maxLines: 2,
            minLines: 1,
            onChanged: (_) => setS(() {}),
            decoration: const InputDecoration(isDense: true, labelText: 'Reason for removing (required)'),
          ),
          if (quick.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(spacing: 6, runSpacing: 6, children: [
              for (final r in quick)
                ActionChip(
                  label: Text(r),
                  visualDensity: VisualDensity.compact,
                  side: BorderSide(color: c.border),
                  backgroundColor: c.surfaceSunken,
                  labelStyle: GText.caption(c.textPrimary),
                  onPressed: () => setS(() => ctrl.text = r),
                ),
            ]),
          ],
          if (units > 0) ...[
            const SizedBox(height: 12),
            StockFatePicker(
              units: units,
              fate: fate,
              noteCtrl: noteCtrl,
              onFate: (f) => setS(() => fate = f),
              onNoteChanged: () => setS(() {}),
            ),
          ],
        ]),
      );
    }),
  );
  final reason = ctrl.text.trim();
  final note = noteCtrl.text.trim();
  disposeAfterClose([ctrl, noteCtrl]);
  if (ok != true) return null;
  return (reason: reason, fate: units > 0 ? fate : null, note: note);
}
