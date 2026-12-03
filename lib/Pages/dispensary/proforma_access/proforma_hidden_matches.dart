// lib/pages/dispensary/proforma_access/proforma_hidden_matches.dart
//
// Shown when a search finds nothing in the branch's proforma but the medicine exists and
// HQ hid it for this branch: "Not in your branch list" + Request from HQ (user, 2026-12-02).
// A branch manager, supervisor, HQ manager or chairman approves it on the Proforma per
// branch screen; every request and decision is kept.

import 'package:gmwf/design/components/app_toast.dart' as toast; // the app's notification host
import 'package:gmwf/services/master_proforma_service.dart';
import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart';

import '../../../services/local_storage_service.dart';
import '../../../services/stock/proforma_branch_access.dart';

class ProformaHiddenMatches extends StatefulWidget {
  const ProformaHiddenMatches({super.key, required this.branchId, required this.query, required this.hiddenItems});

  final String branchId;
  final String query;

  /// The proforma rows hidden for [branchId] (ProformaBranchAccess.hiddenItems).
  final List<Map<String, dynamic>> hiddenItems;

  /// Rows of [hidden] that match [query] (name, formula or barcode).
  static List<Map<String, dynamic>> matches(List<Map<String, dynamic>> hidden, String query) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return const [];
    return hidden.where((m) {
      final name = (m['name'] ?? '').toString().toLowerCase();
      final formula = (m['formula'] ?? '').toString().toLowerCase();
      final bar = (m['barcode'] ?? m['rollNo'] ?? '').toString().toLowerCase();
      return name.contains(q) || formula.contains(q) || bar == q || bar == q.padLeft(3, '0') || MasterProformaService.barcodeMatchesQuery(bar, q);
    }).take(5).toList();
  }

  @override
  State<ProformaHiddenMatches> createState() => _ProformaHiddenMatchesState();
}

class _ProformaHiddenMatchesState extends State<ProformaHiddenMatches> {
  bool _busy = false;

  bool _pending(Map item) {
    final code = ProformaBranchAccess.barcodeOf(item);
    return ProformaBranchAccess.requests(branch: widget.branchId, status: 'pending').any((r) => r['barcode'] == code);
  }

  Future<void> _request(Map<String, dynamic> item) async {
    final note = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        final c = ctx.comfort;
        return AlertDialog(
          backgroundColor: c.surface,
          title: Text('Request from HQ', style: GText.h3(c.textPrimary)),
          content: SizedBox(
            width: 420,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(
                '${(item['formula'] ?? item['name']).toString()} ${(item['dose'] ?? '').toString()} · ${(item['type'] ?? '').toString()}',
                style: GText.body1Bold(c.textPrimary),
              ),
              const SizedBox(height: Gsp.sp2),
              Text('Your branch manager, supervisor, HQ manager or chairman can approve it.', style: GText.caption(c.textMuted)),
              const SizedBox(height: Gsp.sp3),
              TextField(
                controller: note,
                maxLines: 2,
                decoration: const InputDecoration(labelText: 'Why is it needed? (optional)'),
              ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton.icon(
              onPressed: () => Navigator.pop(ctx, true),
              icon: const Icon(GIcons.send, size: 18),
              label: const Text('Send request'),
            ),
          ],
        );
      },
    );
    final text = note.text.trim();
    note.dispose();
    if (ok != true || !mounted) return;
    setState(() => _busy = true);
    try {
      await ProformaBranchAccess.requestMedicine(
        branch: widget.branchId,
        item: item,
        by: LocalStorageService.getActiveUsername(),
        note: text,
      );
      if (!mounted) return;
      toast.AppToast.show(message: 'Request sent. You will see the medicine here once it is approved.', kind: toast.GToastKind.success);
    } catch (e) {
      if (!mounted) return;
      toast.AppToast.show(message: 'Could not send the request: $e', kind: toast.GToastKind.error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final found = ProformaHiddenMatches.matches(widget.hiddenItems, widget.query);
    if (found.isEmpty) return const SizedBox.shrink();
    final c = context.comfort;
    return Container(
      margin: const EdgeInsets.only(top: Gsp.sp4),
      padding: const EdgeInsets.all(Gsp.sp3),
      decoration: BoxDecoration(
        color: c.info.withValues(alpha: 0.08),
        borderRadius: Gr.chip,
        border: Border.all(color: c.info.withValues(alpha: 0.35)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        Row(children: [
          Icon(GIcons.info, size: 18, color: c.info),
          const SizedBox(width: Gsp.sp2),
          Expanded(child: Text('In the proforma, but not in your branch list', style: GText.body1Bold(c.textPrimary))),
        ]),
        const SizedBox(height: Gsp.sp2),
        for (final m in found)
          Padding(
            padding: const EdgeInsets.only(top: Gsp.sp1),
            child: Row(children: [
              Expanded(
                child: Text(
                  '${MasterProformaService.displayBarcode((m['barcode'] ?? '').toString(), m['type']?.toString())}  ·  ${(m['formula'] ?? m['name']).toString()} ${(m['dose'] ?? '').toString()}  ·  ${(m['type'] ?? '').toString()}',
                  style: GText.body2(c.textSecondary),
                ),
              ),
              const SizedBox(width: Gsp.sp2),
              if (_pending(m))
                Text('Requested', style: GText.caption(c.warning).copyWith(fontWeight: FontWeight.w700))
              else
                OutlinedButton(
                  onPressed: _busy ? null : () => _request(m),
                  child: const Text('Request from HQ'),
                ),
            ]),
          ),
      ]),
    );
  }
}
