// lib/pages/donations/widgets/transaction_card.dart
//
// One donation: the compact list row ([TransactionCard]) and the record panel
// ([DonationDetailPanel]). Restyled 2026-12-02 to the Office ERP kit
// (lib/widgets/erp/office_erp.dart): the details dialog became an
// OfficeErpDetailPanel (right-hand panel in the ledger table, a dialog when a
// TransactionCard is tapped, a bottom sheet on narrow screens).
// Every action is kept with its old rules: Share, PDF, Mark Received,
// Edit Donor, Edit Donation, Delete (with reason), edit history, donor
// lifetime total. Colours come from context.comfort only.

import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart' hide AppToast;
import 'package:gmwf/design/components/app_toast.dart';
import 'package:gmwf/widgets/erp/office_erp.dart';
import 'package:gmwf/widgets/gmwf_dialog.dart' show GmwfIconTile;
import 'package:gmwf/widgets/gmwf_menu_button.dart';
import 'package:intl/intl.dart';
import '../../../models/donation_models.dart';
import '../../../services/donations_local_storage.dart';
import '../donations_shared.dart';
import '../donors_registry.dart';
import 'edit_donation_dialog.dart';

/// "GMWF - DISPENSARY (ZAKAT)" style label of a donation (same text as before).
String donationCategoryLabel(DonationRecord donation) {
  String label = donation.category.shortLabel.toUpperCase();
  if (donation.gmwfSubCategory != null) {
    label += ' - ${donation.gmwfSubCategory!.label.toUpperCase()}';
  }
  if (donation.subtype != null) {
    label += ' (${donation.subtype!.label.toUpperCase()})';
  }
  return label;
}

/// When the donation was recorded: its timestamp, else the millis in the
/// local id, else its date (same order as before).
DateTime donationDisplayDate(DonationRecord donation) {
  final ts = donation.timestamp != null ? DateTime.tryParse(donation.timestamp!) : null;
  if (ts != null) return ts;
  final millis = int.tryParse(donation.localId);
  if (millis != null && millis > 1000000000000) return DateTime.fromMillisecondsSinceEpoch(millis);
  return DateTime.tryParse(donation.date) ?? DateTime.now();
}

/// Received / Pending pill (goods always count as received, as before).
Widget donationStatusChip(BuildContext context, DonationRecord d) {
  final c = context.comfort;
  final received = (d.isGoods ? DonationStatus.received : d.status) == DonationStatus.received;
  return received
      ? OfficeErpChip('Received', color: c.success, icon: Icons.verified_rounded)
      : OfficeErpChip('Pending', color: c.warning, icon: Icons.hourglass_bottom_rounded);
}

bool _isVerifiedDonor(DonationRecord d) =>
    d.donorId != 'anonymous' && !d.donorId.startsWith('guest_') && d.donorName.trim().isNotEmpty && d.phone.trim().isNotEmpty;

class TransactionCard extends StatelessWidget {
  final DonationRecord donation;
  final UserRole currentUserRole;
  final VoidCallback onTap;
  final String currentUsername;

  const TransactionCard({
    super.key,
    required this.donation,
    required this.currentUserRole,
    required this.onTap,
    this.currentUsername = '',
  });

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final d = donation;
    final dateStr = DateFormat('dd-MM-yyyy, hh:mm a').format(donationDisplayDate(d));

    return Container(
      margin: const EdgeInsets.only(bottom: Gsp.sp2),
      child: Material(
        color: c.surface,
        shape: RoundedRectangleBorder(
          borderRadius: OfficeErp.radius,
          side: BorderSide(color: d.isEdited ? c.warning.withValues(alpha: 0.5) : c.border),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          hoverColor: c.textPrimary.withValues(alpha: 0.04),
          onTap: () => showDialog(
            context: context,
            builder: (ctx) => Dialog(
              insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
              clipBehavior: Clip.antiAlias,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 480, maxHeight: 760),
                child: DonationDetailPanel(
                  donation: d,
                  currentUserRole: currentUserRole,
                  currentUsername: currentUsername,
                  dateStr: dateStr,
                  onClose: () => Navigator.pop(ctx),
                ),
              ),
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2 + 2),
            child: Row(
              children: [
                Icon(d.subtype?.icon ?? d.category.icon, color: c.textSecondary, size: 18),
                const SizedBox(width: Gsp.sp3),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(children: [
                        Flexible(
                          child: Text(d.donorName, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.body2Bold(c.textPrimary)),
                        ),
                        if (_isVerifiedDonor(d))
                          Padding(
                            padding: const EdgeInsetsDirectional.only(start: 4),
                            child: Icon(Icons.verified_rounded, size: 13, color: c.brand),
                          ),
                        if (d.isEdited) ...[const SizedBox(width: Gsp.sp2), const EditedBadge()],
                      ]),
                      Text(
                        '${cleanReceiptNumber(d.receiptNo)} • ${d.branchName.isNotEmpty ? d.branchName : d.branchId} • ${donationCategoryLabel(d)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GText.caption(c.textMuted),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: Gsp.sp3),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (d.isGoods)
                      SizedBox(
                        width: 90,
                        child: Text(d.goodsItem ?? 'Goods',
                            maxLines: 1, overflow: TextOverflow.ellipsis, textAlign: TextAlign.end, style: GText.label(c.textPrimary)),
                      )
                    else
                      Text('PKR ${NumberFormat('#,##0').format(d.amount)}',
                          style: GText.body2Bold(c.textPrimary).copyWith(fontFeatures: const [FontFeature.tabularFigures()])),
                    const SizedBox(height: 4),
                    donationStatusChip(context, d),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// RECORD PANEL
// ─────────────────────────────────────────────────────────────────────────────

/// The donation record panel with every action of the old details dialog.
/// [onClose] closes the host (dialog, sheet, or clears the table selection);
/// it is also called where the old dialog closed itself before an action.
class DonationDetailPanel extends StatefulWidget {
  final DonationRecord donation;
  final UserRole currentUserRole;
  final String currentUsername;
  final VoidCallback? onClose;

  /// Optional pre-formatted date (defaults to the recorded time).
  final String? dateStr;

  const DonationDetailPanel({
    super.key,
    required this.donation,
    required this.currentUserRole,
    this.currentUsername = '',
    this.onClose,
    this.dateStr,
  });

  @override
  State<DonationDetailPanel> createState() => _DonationDetailPanelState();
}

class _DonationDetailPanelState extends State<DonationDetailPanel> {
  bool _showHistory = false;
  late Future<Map<String, dynamic>> _lifetime;

  @override
  void initState() {
    super.initState();
    _lifetime = DonationsLocalStorage.getDonorLifetimeStats(widget.donation.donorId);
  }

  @override
  void didUpdateWidget(covariant DonationDetailPanel old) {
    super.didUpdateWidget(old);
    if (old.donation.donorId != widget.donation.donorId) {
      _lifetime = DonationsLocalStorage.getDonorLifetimeStats(widget.donation.donorId);
      _showHistory = false;
    }
  }

  void _close() => widget.onClose?.call();

  Future<void> _markReceived() async {
    final d = widget.donation;
    final nav = Navigator.of(context);
    final marked = await DonationsLocalStorage.updateDonationStatus(
      branchId: d.branchId, localId: d.localId, date: d.date, newStatus: DonationStatus.received,
      firestoreId: d.firestoreId, hiveKey: d.hiveKey,
    );
    if (!nav.mounted) return;
    _close();
    AppToast.showSnackBar(nav.context, SnackBar(
      content: Text(marked ? 'Marked as Received' : 'Could not find this donation on this PC — sync and try again'),
    ));
  }

  void _editDonor() {
    final d = widget.donation;
    final nav = Navigator.of(context);
    _close();
    final donors = DonationsLocalStorage.getAllDonors('all');
    final matches = donors.where((donor) => donor.id == d.donorId).toList();
    if (!nav.mounted) return;
    if (matches.isNotEmpty) {
      showEditDonorDialog(nav.context, matches.first);
    } else {
      AppToast.showSnackBar(nav.context, const SnackBar(content: Text('Donor details not available locally')));
    }
  }

  Future<void> _editDonation() async {
    final nav = Navigator.of(context);
    _close();
    if (!nav.mounted) return;
    await showDialog<bool>(
      context: nav.context,
      barrierDismissible: false,
      builder: (_) => EditDonationDialog(
        donation: widget.donation,
        currentUsername: widget.currentUsername,
        currentUserRole: widget.currentUserRole,
      ),
    );
  }

  Future<void> _confirmDelete() async {
    final d = widget.donation;
    final nav = Navigator.of(context);
    final reason = await showDialog<String>(
      context: context,
      builder: (_) => const _DeleteDonationDialog(),
    );
    if (reason == null || !nav.mounted) return;
    _close();
    var done = false;
    Object? error;
    try {
      done = await DonationsLocalStorage.deleteDonation(
        d.hiveKey,
        d.branchId,
        reason: reason,
        userId: widget.currentUsername, // Use username as ID if ID is missing
        username: widget.currentUsername,
        cloudCopy: d.toMap(),
      );
    } catch (e) {
      error = e;
    }
    if (nav.mounted) {
      final c = nav.context.comfort;
      AppToast.showSnackBar(nav.context,
        SnackBar(
          content: Text(done
              ? 'Donation deleted'
              : 'Not deleted: ${error ?? 'this donation was not found on this PC. Refresh and try again.'}'),
          backgroundColor: done ? c.success : c.danger,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final d = widget.donation;
    final role = widget.currentUserRole;
    final fmt = NumberFormat('#,##0');
    final dateStr = widget.dateStr ?? DateFormat('dd-MM-yyyy, hh:mm a').format(donationDisplayDate(d));

    final title = d.isGoods
        ? ((d.probableAmount ?? 0) > 0 ? '${d.goodsItem ?? 'Goods'} (Est. PKR ${fmt.format(d.probableAmount)})' : d.goodsItem ?? 'Goods')
        : 'PKR ${fmt.format(d.amount)}';

    final canEditDonor = d.donorId != 'anonymous' && !d.donorId.startsWith('guest_') && role.canApprove;

    return OfficeErpDetailPanel(
      title: title,
      subtitle: 'Receipt: ${cleanReceiptNumber(d.receiptNo)}',
      onClose: widget.onClose,
      // Shared look (user, 2026-12-07): icon tile, buttons of one height and shape, and a
      // labelled "More ▾" menu instead of a bare ⋮. Same actions and rules as before.
      leading: GmwfIconTile(icon: d.subtype?.icon ?? d.category.icon, tone: c.brand, size: 36),
      chips: [
        OfficeErpChip(d.isGoods ? 'Goods' : 'Cash', color: d.isGoods ? c.info : c.brand),
        donationStatusChip(context, d),
        if (d.isEdited) const EditedBadge(),
      ],
      actions: [
        FilledButton.icon(
          onPressed: () => showReceiptShareSheet(context, d.toMap()),
          style: _btnStyle(FilledButton.styleFrom(backgroundColor: c.brand, foregroundColor: c.onBrand)),
          icon: const Icon(Icons.share_rounded, size: 16),
          label: const Text('Share'),
        ),
        OutlinedButton.icon(
          onPressed: () => downloadReceiptPdf(d, context),
          style: _btnStyle(OutlinedButton.styleFrom(foregroundColor: c.textPrimary, side: BorderSide(color: c.borderStrong))),
          icon: const Icon(Icons.picture_as_pdf_rounded, size: 16),
          label: const Text('PDF'),
        ),
        if (d.status == DonationStatus.pending && role.canMarkReceived)
          OutlinedButton.icon(
            onPressed: _markReceived,
            style: _btnStyle(OutlinedButton.styleFrom(
                foregroundColor: c.success, side: BorderSide(color: c.success.withValues(alpha: 0.5)))),
            icon: const Icon(Icons.check_circle_rounded, size: 16),
            label: const Text('Mark received'),
          ),
        if (canEditDonor || role.canApprove || role.isChairman || role.isHqManager)
          GmwfMenuButton<String>(
            onSelected: (value) {
              switch (value) {
                case 'edit_donor':
                  _editDonor();
                  break;
                case 'edit':
                  _editDonation();
                  break;
                case 'delete':
                  _confirmDelete();
                  break;
              }
            },
            items: [
              if (canEditDonor) const GmwfMenuItem('edit_donor', 'Edit donor', icon: Icons.person_rounded),
              if (role.canApprove) const GmwfMenuItem('edit', 'Edit donation', icon: Icons.edit_rounded),
              if (role.isChairman || role.isHqManager)
                GmwfMenuItem('delete', 'Delete', icon: Icons.delete_forever_rounded, tone: c.danger),
            ],
          ),
      ],
      children: [
        if (d.isEdited) ...[
          const SizedBox(height: Gsp.sp3),
          Material(
            color: c.warning.withValues(alpha: 0.10),
            shape: RoundedRectangleBorder(borderRadius: OfficeErp.radius, side: BorderSide(color: c.warning.withValues(alpha: 0.35))),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () => setState(() => _showHistory = !_showHistory),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2),
                child: Row(children: [
                  Icon(Icons.edit_rounded, size: 14, color: c.warning),
                  const SizedBox(width: Gsp.sp2),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text('This donation was edited', style: GText.label(c.textPrimary)),
                      if (d.editReason?.isNotEmpty == true)
                        Text('Reason: ${d.editReason}', style: GText.caption(c.textSecondary)),
                      if (d.editedBy?.isNotEmpty == true)
                        Text('By ${d.editedBy} ${d.editedAt != null ? "on ${DateFormat('dd-MM-yyyy').format(DateTime.tryParse(d.editedAt!) ?? DateTime.now())}" : ""}',
                            style: GText.caption(c.textSecondary)),
                    ]),
                  ),
                  Icon(_showHistory ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: 18, color: c.textSecondary),
                ]),
              ),
            ),
          ),
          if (_showHistory) EditHistoryViewer(donation: d),
        ],
        OfficeErpFacts(title: 'Donation', facts: [
          ('Donor Name', d.donorName),
          ('Phone', d.phone.isEmpty ? '—' : d.phone),
          ('Category', donationCategoryLabel(d)),
          ('Date', dateStr),
          if (!d.isGoods) ('Method', d.paymentMethod),
          if (d.bookReceiptNo != null && d.bookReceiptNo!.isNotEmpty) ('Book Receipt #', d.bookReceiptNo!),
          if (d.notes.isNotEmpty) ('Notes', d.notes),
        ]),
        OfficeErpFacts(title: 'Record', facts: [
          ('Branch', d.branchName.isNotEmpty ? d.branchName : (d.branchId.isNotEmpty ? d.branchId : 'N/A')),
          ('Collected By', d.recordedBy.isEmpty ? 'Unknown' : d.recordedBy),
        ]),
        FutureBuilder<Map<String, dynamic>>(
          future: _lifetime,
          builder: (context, snap) {
            final stats = snap.data;
            final lifetimeTotal = (stats?['total'] as num?)?.toDouble() ?? d.amount;
            final lifetimeCount = (stats?['count'] as int?) ?? 1;
            return OfficeErpFacts(title: 'Donor', facts: [
              ('Donor Lifetime Total', 'PKR ${fmt.format(lifetimeTotal)} ($lifetimeCount total ${lifetimeCount == 1 ? "gift" : "gifts"})'),
            ]);
          },
        ),
      ],
    );
  }

  /// One height (36) and shape (radius 8) for the panel's buttons, like [GmwfMenuButton].
  ButtonStyle _btnStyle(ButtonStyle base) => base.copyWith(
        minimumSize: const WidgetStatePropertyAll(Size(0, 36)),
        padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 14)),
        shape: WidgetStatePropertyAll(RoundedRectangleBorder(borderRadius: BorderRadius.circular(8))),
        visualDensity: VisualDensity.compact,
        textStyle: const WidgetStatePropertyAll(TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
      );
}

/// "Delete Donation?" — asks for the reason (required). Returns the reason, or
/// null when cancelled. Shell of office/offboard_dialog.dart.
class _DeleteDonationDialog extends StatefulWidget {
  const _DeleteDonationDialog();

  @override
  State<_DeleteDonationDialog> createState() => _DeleteDonationDialogState();
}

class _DeleteDonationDialogState extends State<_DeleteDonationDialog> {
  final _reason = TextEditingController();

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  void _submit() {
    final reason = _reason.text.trim();
    if (reason.isEmpty) {
      AppToast.showSnackBar(context,
        SnackBar(content: const Text('Please provide a reason for deletion'), backgroundColor: context.comfort.warning),
      );
      return;
    }
    Navigator.pop(context, reason);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Container(
            padding: const EdgeInsets.fromLTRB(20, 16, 12, 14),
            decoration: BoxDecoration(border: Border(bottom: BorderSide(color: c.border))),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Container(
                width: 32,
                height: 32,
                alignment: Alignment.center,
                decoration: BoxDecoration(color: c.dangerBg, borderRadius: BorderRadius.circular(8)),
                child: Icon(Icons.delete_forever_rounded, color: c.danger, size: 18),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('Delete Donation?', style: GText.h3(c.textPrimary)),
                  const SizedBox(height: 2),
                  Text('This will permanently remove the donation record. This action cannot be undone.',
                      style: GText.caption(c.textSecondary)),
                ]),
              ),
              IconButton(
                tooltip: 'Close',
                onPressed: () => Navigator.pop(context),
                icon: Icon(Icons.close_rounded, color: c.textSecondary),
              ),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.all(20),
            child: TextField(
              controller: _reason,
              autofocus: true,
              maxLines: 2,
              style: GText.body2(c.textPrimary),
              decoration: const InputDecoration(labelText: 'Reason for Deletion', hintText: 'Enter reason here...'),
            ),
          ),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
            decoration: BoxDecoration(border: Border(top: BorderSide(color: c.border))),
            child: Wrap(alignment: WrapAlignment.end, spacing: 12, runSpacing: 8, children: [
              TextButton(onPressed: () => Navigator.pop(context), child: const Text('CANCEL')),
              FilledButton(
                style: FilledButton.styleFrom(backgroundColor: c.danger, foregroundColor: GColor.onAccent(c.danger)),
                onPressed: _submit,
                child: const Text('DELETE'),
              ),
            ]),
          ),
        ]),
      ),
    );
  }
}
