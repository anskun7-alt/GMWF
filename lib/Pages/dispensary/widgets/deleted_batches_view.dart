// Med Inventory › Deleted (user, 2026-12-12): every deleted batch of the places on screen,
// newest first, in plain words: what it was, when it was deleted, why, how many units were
// still in it and what happened to them, who asked, who approved, and whether the old units
// were brought back later. Read only; nothing here changes stock.

import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart';

import '../../../services/stock/stock_delete_archive.dart';
import '../../../services/stock/stock_ledger.dart';
import '../../../services/stock/stock_pool.dart';
import '../../../services/stock/stock_removal.dart';
import '../../../widgets/gmwf_empty_state.dart';

class DeletedBatchesView extends StatefulWidget {
  final List<StockPool> Function() pools;
  final String Function(StockPool pool)? placeLabel;

  const DeletedBatchesView({super.key, required this.pools, this.placeLabel});

  @override
  State<DeletedBatchesView> createState() => _DeletedBatchesViewState();
}

class _DeletedBatchesViewState extends State<DeletedBatchesView> {
  final _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  static String _fmt(double v) => v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(1);

  static String _day(DateTime? t) => t == null
      ? 'date not recorded'
      : '${t.day.toString().padLeft(2, '0')}-${t.month.toString().padLeft(2, '0')}-${t.year}';

  @override
  Widget build(BuildContext context) {
    if (!StockLedger.isOpen) return const SizedBox.shrink();
    return StreamBuilder<Set<String>>(
      stream: StockLedger.changes,
      builder: (context, _) {
        final c = context.comfort;
        final all = StockDeletedList.of(widget.pools());
        final shown = all.where((d) => StockDeletedList.matches(d, _search.text)).toList();
        final units = all.fold<double>(0, (n, d) => n + d.units);
        return Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 6),
            child: Row(children: [
              Expanded(
                child: TextField(
                  controller: _search,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    hintText: 'Search medicine, reason or person',
                    prefixIcon: const Icon(GIcons.search, size: 18),
                    isDense: true,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Text('${all.length} deleted · ${_fmt(units)} units taken off',
                  style: GText.caption(c.textSecondary)),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Text(
              'Deleted batches are kept here with their history. Nothing here changes stock. '
              'When one of these medicines is added again, you are asked whether to bring the old units back.',
              style: GText.caption(c.textMuted),
            ),
          ),
          Expanded(
            child: shown.isEmpty
                ? (all.isEmpty
                    ? const GmwfEmptyState(
                        illustration: GEmptyIllustrationKind.inventory,
                        title: 'No deleted batches',
                        message: 'Batches deleted here (after approval) are listed with who and why.',
                      )
                    : const GmwfEmptyState.search())
                : ListView.separated(
                    padding: const EdgeInsets.all(14),
                    itemCount: shown.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 10),
                    itemBuilder: (ctx, i) => _card(ctx, shown[i]),
                  ),
          ),
        ]);
      },
    );
  }

  Widget _fact(BuildContext context, IconData icon, String text, {Color? color}) {
    final c = context.comfort;
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(icon, size: 14, color: color ?? c.textMuted),
        const SizedBox(width: 6),
        Expanded(child: Text(text, style: GText.caption(color ?? c.textPrimary))),
      ]),
    );
  }

  Widget _card(BuildContext context, DeletedStock d) {
    final c = context.comfort;
    final what = [d.type, d.dose].where((s) => s.trim().isNotEmpty).join(' · ');
    final place = widget.placeLabel?.call(d.pool) ?? d.pool.key;
    final kept = d.fate == StockRemovalReason.keptForNext;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.border),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Container(
            padding: const EdgeInsets.all(7),
            decoration: BoxDecoration(color: c.dangerBg, borderRadius: BorderRadius.circular(8)),
            child: Icon(GIcons.delete, size: 16, color: c.danger),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(d.name, style: GText.body2Bold(c.textPrimary)),
              Text(
                [if (what.isNotEmpty) what, if (d.expiry.isNotEmpty) 'expiry ${d.expiry}', place].join(' · '),
                style: GText.caption(c.textSecondary),
              ),
            ]),
          ),
          Text('Deleted ${_day(d.at)}', style: GText.caption(c.textSecondary)),
        ]),
        const SizedBox(height: 6),
        if (!d.hasDetails)
          _fact(context, GIcons.info,
              'Deleted before reasons were kept. Its history is still in the batch window and the reports.',
              color: c.textMuted)
        else ...[
          if (d.reason.isNotEmpty) _fact(context, GIcons.info, 'Reason: ${d.reason}'),
          _fact(
            context,
            GIcons.inventory,
            d.units > 0
                ? '${_fmt(d.units)} units were still in it: ${d.fateLabel}'
                : 'It held no stock (simple delete)',
          ),
          if (d.askedBy.isNotEmpty) _fact(context, GIcons.profile, 'Asked by ${d.askedBy}'),
          if (d.approvedBy.isNotEmpty) _fact(context, GIcons.check, 'Approved by ${d.approvedBy}'),
          if (d.broughtBackAt != null)
            _fact(context, GIcons.check, 'Old units brought back into a new batch on ${_day(d.broughtBackAt)}',
                color: c.success)
          else if (kept && d.units > 0)
            _fact(context, GIcons.waiting,
                'Kept for the next batch: not brought back yet (you are asked when this medicine is added again)',
                color: c.warning),
        ],
      ]),
    );
  }
}
