// The "already requested" marks of Update Stock / Add Medicine (user, 2026-12-16): a small
// amber tag on the medicine, and one window that lists every request still waiting.

import 'package:flutter/material.dart';
import 'package:gmwf/services/stock/stock_open_requests.dart';
import 'package:gmwf/widgets/gmwf_dialog.dart';
import 'package:gmwf/widgets/gmwf_empty_state.dart';
import 'package:gmwf_ui/gmwf_ui.dart';
import 'package:intl/intl.dart';

/// "Requested +50" / "2 requests waiting". Tap = what is waiting, who asked and when.
class StockRequestedTag extends StatelessWidget {
  final List<StockOpenRequest> requests;
  final VoidCallback? onTap;
  const StockRequestedTag({super.key, required this.requests, this.onTap});

  static String textOf(List<StockOpenRequest> r) => r.length == 1
      ? 'Requested ${r.first.short}'
      : 'Requested ${r.take(3).map((e) => e.short).join(', ')}${r.length > 3 ? ' …' : ''}';

  @override
  Widget build(BuildContext context) {
    if (requests.isEmpty) return const SizedBox.shrink();
    final c = context.comfort;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(6),
      child: Container(
        constraints: const BoxConstraints(minHeight: 21, maxWidth: 240),
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
        decoration: BoxDecoration(
          color: c.warningBg,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: c.warning.withValues(alpha: 0.4)),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.hourglass_top_rounded, size: 11.5, color: c.warning),
          const SizedBox(width: 4),
          Flexible(
            child: Text(textOf(requests),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: c.warning)),
          ),
        ]),
      ),
    );
  }
}

/// One line per request: what, who, when.
class StockRequestedLines extends StatelessWidget {
  final List<StockOpenRequest> requests;

  /// The medicine's name as this user may see it; null = the lines name no medicine.
  final String Function(StockOpenRequest r)? nameOf;
  const StockRequestedLines({super.key, required this.requests, this.nameOf});

  static String whoWhen(StockOpenRequest r) => [
        if (r.mine) 'You' else if (r.by.isNotEmpty) r.by,
        if (r.at != null) DateFormat('dd-MM-yyyy, hh:mm a').format(r.at!.toLocal()),
      ].join(' · ');

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (i, r) in requests.indexed)
          Container(
            padding: const EdgeInsets.symmetric(vertical: Gsp.sp2),
            decoration: BoxDecoration(border: i == 0 ? null : Border(top: BorderSide(color: c.border))),
            child: Row(children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(nameOf == null ? r.what : nameOf!(r), style: GText.body2Bold(c.textPrimary)),
                  Text([if (nameOf != null) r.what, whoWhen(r)].where((s) => s.isNotEmpty).join(' · '),
                      style: GText.caption(c.textSecondary)),
                ]),
              ),
              const SizedBox(width: Gsp.sp2),
              Text(r.short,
                  style: GText.body2Bold(switch (r.qty) { null => c.textSecondary, > 0 => c.success, _ => c.danger })),
            ]),
          ),
      ],
    );
  }
}

Future<void> showStockRequestsWaiting(
  BuildContext context, {
  required List<StockOpenRequest> requests,
  required String title,
  String Function(StockOpenRequest r)? nameOf,
}) =>
    GmwfDialog.show<void>(
      context,
      icon: Icons.hourglass_top_rounded,
      title: title,
      subtitle: 'Waiting for approval. The stock has not changed yet.',
      body: requests.isEmpty
          ? const GmwfEmptyState(
              illustration: GEmptyIllustrationKind.requests,
              title: 'Nothing is waiting',
              message: 'Every stock request has been decided.',
            )
          : StockRequestedLines(requests: requests, nameOf: nameOf),
    );
