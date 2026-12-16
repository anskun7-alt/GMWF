// Change stock (user, 2026-12-11: "the actual numbers get the edit … add or subtract and all
// the details shown with visuals as easy as possible"). One window for a medicine in one place:
//   • Stock came in    → + units into an expiry month (a new month too)  → add_stock request
//   • Take off         → − units: damaged / expired / lost / returned     → remove_stock request
//   • Shelf count      → the number counted on the shelf; the DIFFERENCE  → edit request
// The window only collects the choice and shows before → after; the caller sends it. Nothing
// is ever overwritten: every path adds or takes off a difference.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gmwf/services/stock/expiry_format.dart';
import 'package:gmwf/services/stock/stock_open_requests.dart';
import 'package:gmwf/services/stock/stock_removal.dart';
import 'package:gmwf/utils/dispose_after_close.dart';
import 'package:gmwf/widgets/gmwf_dialog.dart';
import 'package:gmwf/widgets/gmwf_pickers.dart';
import 'package:gmwf/widgets/gmwf_select.dart';
import 'package:gmwf_ui/gmwf_ui.dart';
import 'package:intl/intl.dart';

import 'medicine_icon_badge.dart';
import 'stock_open_requests_view.dart';

enum StockChangeMode { add, remove, count }

/// One expiry month of the medicine in this place.
class StockChangeBatch {
  final String id;
  final Object? expiry;
  final double qty;
  /// The stock record itself (sent back to the caller).
  final Map<String, dynamic> record;
  const StockChangeBatch({required this.id, required this.expiry, required this.qty, this.record = const {}});

  String get monthLabel => StockChangeDialog.monthText(expiry);
}

class StockChangeResult {
  final StockChangeMode mode;
  /// null = a new expiry month ([newExpiry]); only when adding.
  final StockChangeBatch? batch;
  final DateTime? newExpiry;
  /// Units added (add) or taken off (remove); for count the counted figure.
  final double amount;
  final String reason;
  final String note;
  /// Ledger month "yyyy-MM" the addition is booked under; null = this month.
  final String? month;
  const StockChangeResult({
    required this.mode,
    required this.batch,
    required this.amount,
    this.newExpiry,
    this.reason = '',
    this.note = '',
    this.month,
  });

  /// The change to the shelf figure once approved (signed).
  double get delta => switch (mode) {
        StockChangeMode.add => amount,
        StockChangeMode.remove => -amount,
        StockChangeMode.count => amount - (batch?.qty ?? 0),
      };
}

/// Reasons for a shelf count that differs from the app.
class StockCountReason {
  StockCountReason._();
  static const List<String> all = [
    'Counted the shelf again',
    'Entered wrongly before',
    'Entered twice',
    'Other',
  ];
}

Future<StockChangeResult?> showStockChangeDialog(
  BuildContext context, {
  required String name,
  required String type,
  String dose = '',
  String code = '',
  String placeLabel = '',
  required List<StockChangeBatch> batches,
  StockChangeMode initialMode = StockChangeMode.add,
  String? initialBatchId,
  bool needsApproval = true,
  bool removeNeedsApproval = true,
  bool countNeedsApproval = true,
  List<StockOpenRequest> alreadyRequested = const [],
  DateTime? now,
}) {
  return showDialog<StockChangeResult>(
    context: context,
    builder: (_) => StockChangeDialog(
      name: name,
      type: type,
      dose: dose,
      code: code,
      placeLabel: placeLabel,
      batches: batches,
      initialMode: initialMode,
      initialBatchId: initialBatchId,
      needsApproval: needsApproval,
      removeNeedsApproval: removeNeedsApproval,
      alreadyRequested: alreadyRequested,
      countNeedsApproval: countNeedsApproval,
      now: now,
    ),
  );
}

class StockChangeDialog extends StatefulWidget {
  final String name, type, dose, code, placeLabel;
  final List<StockChangeBatch> batches;
  final StockChangeMode initialMode;
  final String? initialBatchId;
  /// Stock coming in waits for approval (the branch's switch; Gujrat by default).
  final bool needsApproval;
  final bool removeNeedsApproval;
  /// Requests about this medicine still waiting for approval, shown on top.
  final List<StockOpenRequest> alreadyRequested;
  /// A shelf count is a direct correction for managers (no approval).
  final bool countNeedsApproval;
  final DateTime? now;
  /// Called instead of closing the window (tests).
  final ValueChanged<StockChangeResult>? onDone;

  const StockChangeDialog({
    super.key,
    required this.name,
    required this.type,
    this.dose = '',
    this.code = '',
    this.placeLabel = '',
    required this.batches,
    this.initialMode = StockChangeMode.add,
    this.initialBatchId,
    this.needsApproval = true,
    this.removeNeedsApproval = true,
    this.alreadyRequested = const [],
    this.countNeedsApproval = true,
    this.now,
    this.onDone,
  });

  static String fmt(num v) => v == v.roundToDouble() ? NumberFormat('#,##0').format(v) : v.toStringAsFixed(1);

  /// "Jan 2027", or "No expiry".
  static String monthText(Object? raw) {
    final m = ExpiryFormat.parseMonth(raw);
    return m == null ? 'No expiry' : DateFormat('MMM yyyy').format(m);
  }

  @override
  State<StockChangeDialog> createState() => _StockChangeDialogState();
}

class _StockChangeDialogState extends State<StockChangeDialog> {
  late StockChangeMode _mode = widget.initialMode;
  StockChangeBatch? _batch;
  bool _newMonth = false;
  DateTime? _newExpiry;
  final _amount = TextEditingController();
  final _note = TextEditingController();
  String _removeReason = StockRemovalReason.damaged;
  String _countReason = '';
  String? _month;

  DateTime get _now => widget.now ?? DateTime.now();
  bool get _approval => switch (_mode) {
        StockChangeMode.add => widget.needsApproval,
        StockChangeMode.remove => widget.removeNeedsApproval,
        StockChangeMode.count => widget.countNeedsApproval,
      };

  @override
  void initState() {
    super.initState();
    if (widget.batches.isNotEmpty) {
      _batch = widget.batches.firstWhere((b) => b.id == widget.initialBatchId, orElse: () => widget.batches.first);
    } else {
      _newMonth = true;
    }
    _amount.addListener(() => setState(() {}));
    _note.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    disposeAfterClose([_amount, _note]);
    super.dispose();
  }

  double get _total => widget.batches.fold(0.0, (s, b) => s + b.qty);
  double get _before => _newMonth ? 0 : (_batch?.qty ?? 0);
  double? get _typed => double.tryParse(_amount.text.trim());

  void _setMode(StockChangeMode m) {
    setState(() {
      _mode = m;
      _amount.text = m == StockChangeMode.count && _batch != null ? StockChangeDialog.fmt(_batch!.qty).replaceAll(',', '') : '';
      if (m != StockChangeMode.add && _newMonth) {
        _newMonth = false;
        _batch = widget.batches.isEmpty ? null : widget.batches.first;
      }
    });
  }

  void _pickBatch(StockChangeBatch b) => setState(() {
        _batch = b;
        _newMonth = false;
        if (_mode == StockChangeMode.count) _amount.text = StockChangeDialog.fmt(b.qty).replaceAll(',', '');
      });

  Future<void> _pickNewMonth() async {
    final picked = await showGmwfMonthPicker(
      context,
      initial: _newExpiry ?? DateTime(_now.year + 1, _now.month),
      first: DateTime(_now.year, _now.month),
      title: 'Expiry month of the new stock',
      today: _now,
    );
    if (picked == null || !mounted) return;
    // The same month as one already here joins that month.
    final same = widget.batches.where((b) {
      final m = ExpiryFormat.parseMonth(b.expiry);
      return m != null && m.year == picked.year && m.month == picked.month;
    });
    setState(() {
      if (same.isNotEmpty) {
        _batch = same.first;
        _newMonth = false;
      } else {
        _newExpiry = picked;
        _newMonth = true;
      }
    });
  }

  void _bump(double by) {
    final v = (_typed ?? 0) + by;
    _amount.text = StockChangeDialog.fmt(v < 0 ? 0 : v).replaceAll(',', '');
    _amount.selection = TextSelection.collapsed(offset: _amount.text.length);
  }

  /// What is still missing, in plain words; null = ready to send.
  String? get _problem {
    final n = _typed;
    switch (_mode) {
      case StockChangeMode.add:
        if (_newMonth && _newExpiry == null) return 'Pick the expiry month of the new stock.';
        if (!_newMonth && _batch == null) return 'Pick an expiry month.';
        if (n == null || n <= 0) return 'Enter how many came in.';
        return null;
      case StockChangeMode.remove:
        if (_batch == null) return 'Nothing on the shelf to take off.';
        return StockRemoval.check(qty: n ?? 0, onShelf: _batch!.qty, reason: _removeReason, note: _note.text);
      case StockChangeMode.count:
        if (_batch == null) return 'Nothing here to count yet. Use "Stock came in".';
        if (n == null || n < 0) return 'Enter the number counted on the shelf.';
        if ((n - _batch!.qty).abs() < 1e-9) return 'Same as the app. Nothing to change.';
        if (_countReason.isEmpty) return 'Pick why the count is different.';
        if (_countReason == 'Other' && _note.text.trim().isEmpty) return 'Write what happened.';
        return null;
    }
  }

  double get _after => switch (_mode) {
        StockChangeMode.add => _before + (_typed ?? 0),
        StockChangeMode.remove => _before - (_typed ?? 0),
        StockChangeMode.count => _typed ?? _before,
      };

  void _send() {
    if (_problem != null) return;
    final r = StockChangeResult(
      mode: _mode,
      batch: _newMonth ? null : _batch,
      newExpiry: _newMonth ? _newExpiry : null,
      amount: _typed ?? 0,
      reason: switch (_mode) {
        StockChangeMode.add => '',
        StockChangeMode.remove => _removeReason,
        StockChangeMode.count => _countReason,
      },
      note: _note.text.trim(),
      month: _mode == StockChangeMode.add ? _month : null,
    );
    if (widget.onDone != null) {
      widget.onDone!(r);
    } else {
      Navigator.of(context).pop(r);
    }
  }

  Color _tone(GComfortColors c) => switch (_mode) {
        StockChangeMode.add => c.success,
        StockChangeMode.remove => c.danger,
        StockChangeMode.count => c.warning,
      };

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final narrow = MediaQuery.sizeOf(context).width < 600;
    final problem = _problem;
    final verb = switch (_mode) {
      StockChangeMode.add => 'Add',
      StockChangeMode.remove => 'Take off',
      StockChangeMode.count => 'Correct',
    };
    return GmwfDialog(
      icon: Icons.inventory_2_rounded,
      tone: c.brand,
      title: 'Change stock',
      subtitle: widget.placeLabel.isEmpty ? 'Add or take off. Every change is kept with who and why.' : 'At ${widget.placeLabel}',
      maxWidth: 560,
      maxHeight: MediaQuery.sizeOf(context).height * 0.94,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          _header(c),
          if (widget.alreadyRequested.isNotEmpty) ...[
            const SizedBox(height: 10),
            Container(
              key: const ValueKey('stock-change-requested'),
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
              decoration: BoxDecoration(
                color: c.warningBg,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: c.warning.withValues(alpha: 0.4)),
              ),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
                Row(children: [
                  Icon(Icons.hourglass_top_rounded, size: 15, color: c.warning),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text('Already requested, waiting for approval',
                        style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: c.warning)),
                  ),
                ]),
                StockRequestedLines(requests: widget.alreadyRequested),
              ]),
            ),
          ],
          const SizedBox(height: 14),
          _modes(c, narrow),
          const SizedBox(height: 14),
          _section(c, _mode == StockChangeMode.add ? 'Which expiry month' : 'Which expiry month on the shelf'),
          const SizedBox(height: 6),
          _batchChips(c),
          const SizedBox(height: 14),
          _section(c, switch (_mode) {
            StockChangeMode.add => 'How many came in',
            StockChangeMode.remove => 'How many to take off',
            StockChangeMode.count => 'How many are on the shelf (counted)',
          }),
          const SizedBox(height: 6),
          _amountRow(c),
          const SizedBox(height: 8),
          _quickChips(c),
          // Live result right under the number (changes on every key).
          const SizedBox(height: 12),
          _picture(c),
          if (_mode != StockChangeMode.add) ...[
            const SizedBox(height: 14),
            _section(c, _mode == StockChangeMode.remove ? 'Why' : 'Why is the count different'),
            const SizedBox(height: 6),
            _reasonChips(c),
            const SizedBox(height: 8),
            TextField(
              key: const ValueKey('stock-change-note'),
              controller: _note,
              decoration: InputDecoration(
                isDense: true,
                border: const OutlineInputBorder(),
                labelText: (_mode == StockChangeMode.remove && _removeReason == StockRemovalReason.other) ||
                        (_mode == StockChangeMode.count && _countReason == 'Other')
                    ? 'What happened *'
                    : 'What happened (optional)',
              ),
            ),
          ],
          if (_mode == StockChangeMode.add) ...[
            const SizedBox(height: 10),
            _monthChoice(c),
          ],
        ],
      ),
      footerLeading: problem == null
          ? null
          : Text(problem,
              key: const ValueKey('stock-change-problem'),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: c.textSecondary)),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).maybePop(), child: const Text('Cancel')),
        GmwfPrimaryButton(
          key: const ValueKey('stock-change-send'),
          onPressed: problem == null ? _send : null,
          danger: _mode == StockChangeMode.remove,
          icon: _approval ? Icons.send_rounded : Icons.check_rounded,
          label: _approval ? 'Send for approval' : verb,
        ),
      ],
    );
  }

  Widget _section(GComfortColors c, String t) =>
      Text(t, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: c.textSecondary));

  Widget _header(GComfortColors c) {
    final facts = [widget.type, widget.dose, widget.code].where((s) => s.trim().isNotEmpty).join(' · ');
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: c.surfaceSunken,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: c.border),
      ),
      child: Row(children: [
        MedicineIconBadge(name: widget.name, type: widget.type, size: 40, iconSize: 20, borderRadius: 10),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(widget.name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: c.textPrimary)),
            if (facts.isNotEmpty)
              Text(facts, style: TextStyle(fontSize: 12, color: c.textSecondary)),
          ]),
        ),
        const SizedBox(width: 10),
        Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Text('On the shelf', style: TextStyle(fontSize: 11, color: c.textMuted)),
          Text(StockChangeDialog.fmt(_total),
              key: const ValueKey('stock-change-total'),
              style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: c.textPrimary)),
          if (widget.batches.length > 1)
            Text('in ${widget.batches.length} expiry months', style: TextStyle(fontSize: 10.5, color: c.textMuted)),
        ]),
      ]),
    );
  }

  Widget _modes(GComfortColors c, bool narrow) {
    Widget tile(StockChangeMode m, IconData icon, String title, String hint, Color tone) {
      final on = _mode == m;
      return Expanded(
        child: InkWell(
          key: ValueKey('stock-change-mode-${m.name}'),
          borderRadius: BorderRadius.circular(12),
          onTap: () => _setMode(m),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 150),
            padding: EdgeInsets.symmetric(horizontal: 8, vertical: narrow ? 8 : 10),
            decoration: BoxDecoration(
              color: on ? tone.withValues(alpha: 0.12) : c.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: on ? tone : c.border, width: on ? 1.6 : 1),
            ),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Icon(icon, size: 22, color: on ? tone : c.textSecondary),
              const SizedBox(height: 4),
              Text(title,
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: on ? tone : c.textPrimary)),
              if (!narrow)
                Text(hint,
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 10.5, color: c.textMuted)),
            ]),
          ),
        ),
      );
    }

    final hasStock = widget.batches.any((b) => b.qty > 0);
    return Row(children: [
      tile(StockChangeMode.add, Icons.add_circle_rounded, 'Stock came in', 'New delivery', c.success),
      const SizedBox(width: 8),
      if (hasStock) ...[
        tile(StockChangeMode.remove, Icons.remove_circle_rounded, 'Take off', 'Damaged, expired, lost', c.danger),
        const SizedBox(width: 8),
      ],
      if (widget.batches.isNotEmpty)
        tile(StockChangeMode.count, Icons.fact_check_rounded, 'Shelf count', 'Counted a different number', c.warning),
    ]);
  }

  Widget _batchChips(GComfortColors c) {
    final tone = _tone(c);
    final list = _mode == StockChangeMode.remove ? widget.batches.where((b) => b.qty > 0).toList() : widget.batches;
    final today = DateTime(_now.year, _now.month);
    Widget chip({required Key key, required bool on, required String top, required String bottom, Color? warn, VoidCallback? onTap, IconData? icon}) {
      return InkWell(
        key: key,
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: on ? tone.withValues(alpha: 0.12) : c.surface,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: on ? tone : c.border, width: on ? 1.6 : 1),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            if (icon != null) ...[Icon(icon, size: 16, color: on ? tone : c.textSecondary), const SizedBox(width: 6)],
            Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Text(top, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: warn ?? c.textPrimary)),
              Text(bottom, style: TextStyle(fontSize: 11, color: c.textSecondary)),
            ]),
          ]),
        ),
      );
    }

    return Wrap(spacing: 8, runSpacing: 8, children: [
      for (final b in list)
        () {
          final m = ExpiryFormat.parseMonth(b.expiry);
          final months = m == null ? null : (m.year - today.year) * 12 + m.month - today.month;
          final warn = months == null ? c.warning : (months < 0 ? c.danger : (months <= 3 ? c.warning : null));
          final soon = months == null
              ? ''
              : months < 0
                  ? ' · expired'
                  : months <= 3
                      ? ' · expires soon'
                      : '';
          return chip(
            key: ValueKey('stock-change-batch-${b.id}'),
            on: !_newMonth && _batch?.id == b.id,
            top: b.monthLabel,
            bottom: '${StockChangeDialog.fmt(b.qty)} on shelf$soon',
            warn: warn,
            onTap: () => _pickBatch(b),
          );
        }(),
      if (_mode == StockChangeMode.add)
        chip(
          key: const ValueKey('stock-change-new-month'),
          on: _newMonth,
          icon: Icons.add_rounded,
          top: _newMonth && _newExpiry != null ? DateFormat('MMM yyyy').format(_newExpiry!) : 'New expiry month',
          bottom: _newMonth && _newExpiry != null ? 'new · tap to change' : 'pick the month',
          onTap: _pickNewMonth,
        ),
    ]);
  }

  Widget _amountRow(GComfortColors c) {
    final tone = _tone(c);
    Widget btn(IconData i, double by, String k) => SizedBox(
          width: 48,
          height: 48,
          child: OutlinedButton(
            key: ValueKey(k),
            style: OutlinedButton.styleFrom(
              padding: EdgeInsets.zero,
              side: BorderSide(color: c.border),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            ),
            onPressed: () => _bump(by),
            child: Icon(i, color: c.textPrimary),
          ),
        );
    return Row(children: [
      btn(Icons.remove_rounded, -1, 'stock-change-minus'),
      const SizedBox(width: 8),
      Expanded(
        child: TextField(
          key: const ValueKey('stock-change-amount'),
          controller: _amount,
          autofocus: true,
          textAlign: TextAlign.center,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))],
          style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800, color: tone),
          decoration: InputDecoration(
            hintText: '0',
            isDense: true,
            prefixText: switch (_mode) {
              StockChangeMode.add => '+ ',
              StockChangeMode.remove => '− ',
              StockChangeMode.count => '',
            },
            prefixStyle: TextStyle(fontSize: 24, fontWeight: FontWeight.w800, color: tone),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
            focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: tone, width: 1.6)),
          ),
          onSubmitted: (_) => _send(),
        ),
      ),
      const SizedBox(width: 8),
      btn(Icons.add_rounded, 1, 'stock-change-plus'),
    ]);
  }

  Widget _quickChips(GComfortColors c) {
    final items = <(String, VoidCallback)>[];
    switch (_mode) {
      case StockChangeMode.add:
        for (final n in [10, 50, 100, 500]) {
          items.add(('+$n', () => _bump(n.toDouble())));
        }
      case StockChangeMode.remove:
        for (final n in [1, 5, 10]) {
          items.add(('$n', () => _amount.text = '$n'));
        }
        if (_batch != null && _batch!.qty > 0) {
          final all = StockChangeDialog.fmt(_batch!.qty).replaceAll(',', '');
          items.add(('All $all', () => _amount.text = all));
        }
      case StockChangeMode.count:
        if (_batch != null) {
          items.add(('Same as app (${StockChangeDialog.fmt(_batch!.qty)})',
              () => _amount.text = StockChangeDialog.fmt(_batch!.qty).replaceAll(',', '')));
        }
    }
    return Wrap(spacing: 6, runSpacing: 6, children: [
      for (final (label, tap) in items)
        ActionChip(
          label: Text(label, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: c.textPrimary)),
          onPressed: tap,
          backgroundColor: c.surfaceSunken,
          side: BorderSide(color: c.border),
          visualDensity: VisualDensity.compact,
        ),
    ]);
  }

  Widget _reasonChips(GComfortColors c) {
    final tone = _tone(c);
    final list = _mode == StockChangeMode.remove ? StockRemovalReason.all : StockCountReason.all;
    String label(String r) => _mode == StockChangeMode.remove ? StockRemovalReason.label(r) : r;
    final current = _mode == StockChangeMode.remove ? _removeReason : _countReason;
    return Wrap(spacing: 6, runSpacing: 6, children: [
      for (final r in list)
        ChoiceChip(
          key: ValueKey('stock-change-reason-$r'),
          label: Text(label(r)),
          selected: current == r,
          onSelected: (_) => setState(() {
            if (_mode == StockChangeMode.remove) {
              _removeReason = r;
            } else {
              _countReason = r;
            }
          }),
          selectedColor: tone.withValues(alpha: 0.15),
          side: BorderSide(color: current == r ? tone : c.border),
          labelStyle: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: current == r ? tone : c.textPrimary),
          showCheckmark: false,
          visualDensity: VisualDensity.compact,
        ),
    ]);
  }

  Widget _monthChoice(GComfortColors c) {
    final options = <String?>[
      null,
      for (var i = 1; i <= 11; i++) DateFormat('yyyy-MM').format(DateTime(_now.year, _now.month - i)),
    ];
    String label(String? m) {
      if (m == null) return 'This month (${DateFormat('MMMM yyyy').format(_now)})';
      final p = m.split('-');
      return DateFormat('MMMM yyyy').format(DateTime(int.parse(p[0]), int.parse(p[1])));
    }

    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: GmwfSelect<String?>(
        label: 'Count it in',
        icon: GIcons.calendar,
        height: 36,
        value: _month,
        items: [for (final m in options) GmwfSelectItem<String?>(m, label(m))],
        onChanged: (v) => setState(() => _month = v),
      ),
    );
  }

  /// Before → after, as numbers and as a bar.
  Widget _picture(GComfortColors c) {
    final tone = _tone(c);
    final before = _before;
    final after = _after;
    final change = after - before;
    final top = [before, after, 1.0].reduce((a, b) => a > b ? a : b);
    final where = _newMonth
        ? (_newExpiry == null ? 'a new expiry month' : 'the new month ${DateFormat('MMM yyyy').format(_newExpiry!)}')
        : (_batch == null ? '' : _batch!.monthLabel);
    final shown = _problem == null || (_typed ?? 0) > 0;
    final sentence = !shown
        ? 'Choose above to see the change.'
        : switch (_mode) {
            StockChangeMode.add => '${StockChangeDialog.fmt(change)} units come into $where.',
            StockChangeMode.remove => '${StockChangeDialog.fmt(-change)} units leave $where (${StockRemovalReason.label(_removeReason).toLowerCase()}).',
            StockChangeMode.count => change == 0
                ? 'The shelf matches the app.'
                : 'The app is corrected by ${change > 0 ? '+' : '−'}${StockChangeDialog.fmt(change.abs())} to match the shelf.',
          };
    // Big live figures (user, 2026-12-12: "really prominently display what the stock will
    // look like if they minus or plus this value in real time"): updates on every key.
    Widget figure(String label, double v, {Color? col, Key? key, bool filled = false}) => Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: filled
              ? BoxDecoration(color: (col ?? tone).withValues(alpha: 0.14), borderRadius: BorderRadius.circular(12))
              : null,
          child: Column(children: [
            Text(label, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: c.textMuted)),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(StockChangeDialog.fmt(v < 0 ? 0 : v),
                  key: key,
                  style: TextStyle(
                      fontSize: 38,
                      height: 1.1,
                      fontWeight: FontWeight.w900,
                      color: col ?? c.textPrimary,
                      fontFeatures: const [FontFeature.tabularFigures()])),
            ),
          ]),
        );
    final totalAfter = _total + change;
    return Container(
      key: const ValueKey('stock-change-picture'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: tone.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: tone.withValues(alpha: 0.35)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
          Flexible(child: figure('Now', before, key: const ValueKey('stock-change-before'))),
          Column(children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(color: tone, borderRadius: BorderRadius.circular(20)),
              child: Text(change == 0 ? '±0' : '${change > 0 ? '+' : '−'}${StockChangeDialog.fmt(change.abs())}',
                  key: const ValueKey('stock-change-delta'),
                  style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w900, color: Colors.white)),
            ),
            const SizedBox(height: 2),
            Icon(Icons.arrow_forward_rounded, color: tone, size: 26, textDirection: Directionality.of(context)),
          ]),
          Flexible(
            child: figure(_approval ? 'After approval' : 'After', after,
                col: tone, filled: true, key: const ValueKey('stock-change-after')),
          ),
        ]),
        if (widget.batches.length > 1 || _newMonth) ...[
          const SizedBox(height: 6),
          Text(
            'Whole medicine here (all expiry months): ${StockChangeDialog.fmt(_total)} → '
            '${StockChangeDialog.fmt(totalAfter < 0 ? 0 : totalAfter)}',
            key: const ValueKey('stock-change-total-after'),
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: c.textSecondary),
          ),
        ],
        const SizedBox(height: 10),
        LayoutBuilder(builder: (context, box) {
          final w = box.maxWidth;
          final keep = (change >= 0 ? before : after).clamp(0, top) / top * w;
          final diff = change.abs().clamp(0, top) / top * w;
          return ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: Container(
              height: 12,
              color: c.border.withValues(alpha: 0.5),
              child: Row(children: [
                Container(width: keep.toDouble(), color: c.textSecondary.withValues(alpha: 0.55)),
                Container(
                  width: diff.toDouble(),
                  color: change >= 0 ? tone : tone.withValues(alpha: 0.35),
                ),
              ]),
            ),
          );
        }),
        const SizedBox(height: 10),
        Text(sentence, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: c.textPrimary)),
        if (_approval)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Row(children: [
              Icon(Icons.verified_user_outlined, size: 14, color: c.textMuted),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  _mode == StockChangeMode.add
                      ? 'Someone else approves before it is counted. You will be asked for the delivery details next.'
                      : 'Someone else approves before the stock changes.',
                  style: TextStyle(fontSize: 11.5, color: c.textSecondary),
                ),
              ),
            ]),
          ),
      ]),
    );
  }
}
