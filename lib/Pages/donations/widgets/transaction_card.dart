// lib/pages/donations/widgets/transaction_card.dart
//
// TransactionCard — updated with:
//   • "EDITED" badge when donation.isEdited == true
//   • Edit button in the details dialog (for canApprove roles)
//   • Edit history panel inside the details dialog
//   • Branch name shown properly in PDF receipt

import 'package:flutter/material.dart';
import 'package:gmwf/design/tokens/soft_palette.dart';
import 'package:gmwf/design/tokens/comfort_colors.dart';
import 'package:gmwf/design/components/app_toast.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../../constants/colors.dart';
import '../../../models/donation_models.dart';
import '../../../theme/app_theme.dart';
import '../../../theme/role_theme_provider.dart';
import '../donations_shared.dart';
import '../donors_registry.dart';
import 'edit_donation_dialog.dart';
import 'package:intl/intl.dart';
import '../../../services/donations_local_storage.dart';

class TransactionCard extends StatefulWidget {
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
  State<TransactionCard> createState() => _TransactionCardState();
}

class _TransactionCardState extends State<TransactionCard> {
  bool _isHovered = false;

  @override
  Widget build(BuildContext context) {
    final t = RoleThemeScope.dataOf(context);
    final donation = widget.donation;
    final cat = donation.category;
    final displayDate = donation.timestamp != null
        ? DateTime.parse(donation.timestamp!)
        : (int.tryParse(donation.localId) != null && int.parse(donation.localId) > 1000000000000
            ? DateTime.fromMillisecondsSinceEpoch(int.parse(donation.localId))
            : DateTime.parse(donation.date));

    final dateStr = DateFormat('dd MMM yyyy, hh:mm a').format(displayDate);
    final displayColor = donation.subtype?.color ?? cat.color;
    final displayIcon  = donation.subtype?.icon  ?? cat.icon;
    final isEdited = donation.isEdited;

    return MouseRegion(
      onEnter: (_) => setState(() => _isHovered = true),
      onExit: (_) => setState(() => _isHovered = false),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeInOut,
        margin: const EdgeInsets.only(bottom: 10),
        decoration: BoxDecoration(
          color: t.bgCard,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: _isHovered
                ? displayColor.withValues(alpha: 0.5)
                : (isEdited ? SoftPalette.amber300 : t.bgRule),
            width: _isHovered || isEdited ? 1.5 : 1.0,
          ),
          boxShadow: [
            BoxShadow(
              color: _isHovered
                  ? displayColor.withValues(alpha: 0.08)
                  : SoftPalette.gray900.withValues(alpha: 0.04),
              blurRadius: _isHovered ? 12 : 6,
              offset: Offset(0, _isHovered ? 4 : 2),
            ),
          ],
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: () => _showDetailsDialog(context, dateStr),
            borderRadius: BorderRadius.circular(14),
            hoverColor: displayColor.withValues(alpha: 0.02),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  // Category Icon
                  Container(
                    width: 44, height: 44,
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: [
                          displayColor.withValues(alpha: 0.15),
                          displayColor.withValues(alpha: 0.05),
                        ],
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                      ),
                      shape: BoxShape.circle,
                    ),
                    child: Center(
                      child: Icon(displayIcon, color: displayColor, size: 20),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // Top row: category chip + edited badge (constrained to not overflow)
                        Row(
                          children: [
                            Flexible(
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                                decoration: BoxDecoration(
                                  color: displayColor.withValues(alpha: 0.09),
                                  borderRadius: BorderRadius.circular(6),
                                  border: Border.all(color: displayColor.withValues(alpha: 0.18)),
                                ),
                                child: Text(
                                  _getCategoryLabel(),
                                  style: TextStyle(fontSize: 9, fontWeight: FontWeight.w800, color: displayColor, letterSpacing: 0.4),
                                  maxLines: 1, overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ),
                            if (isEdited) ...[
                              const SizedBox(width: 6),
                              const EditedBadge(),
                            ],
                          ],
                        ),
                        const SizedBox(height: 6),
                        // Donor name row
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                donation.donorName,
                                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: t.textPrimary, letterSpacing: -0.2),
                                maxLines: 1, overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            if (donation.donorId != 'anonymous' && !donation.donorId.startsWith('guest_') && donation.donorName.trim().isNotEmpty && donation.phone.trim().isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.only(left: 4),
                                child: Icon(Icons.verified_rounded, size: 13, color: t.accent),
                              ),
                          ],
                        ),
                        const SizedBox(height: 3),
                        Text(
                          '${cleanReceiptNumber(donation.receiptNo)} • ${donation.branchName.isNotEmpty ? donation.branchName : donation.branchId}',
                          style: TextStyle(fontSize: 10, color: t.textSecondary),
                          maxLines: 1, overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  // Right: amount + status (fixed width column)
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (donation.isGoods)
                        SizedBox(
                          width: 90,
                          child: Text(
                            donation.goodsItem ?? 'Goods',
                            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: cat.color),
                            maxLines: 1, overflow: TextOverflow.ellipsis, textAlign: TextAlign.end,
                          ),
                        )
                      else
                        Text(
                          'PKR ${NumberFormat('#,##0').format(donation.amount)}',
                          style: GoogleFonts.inter(fontFeatures: const [FontFeature.tabularFigures()], fontSize: 14, fontWeight: FontWeight.w900, color: t.textPrimary),
                        ),
                      const SizedBox(height: 5),
                      _statusPill(donation.isGoods ? DonationStatus.received : donation.status),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  String _getCategoryLabel() {
    final donation = widget.donation;
    String label = donation.category.shortLabel.toUpperCase();
    if (donation.gmwfSubCategory != null) {
      label += ' - ${donation.gmwfSubCategory!.label.toUpperCase()}';
    }
    if (donation.subtype != null) {
      label += ' (${donation.subtype!.label.toUpperCase()})';
    }
    return label;
  }

  Widget _statusPill(String status) {
    final isReceived = status == DonationStatus.received;
    final Color bgColor = isReceived 
        ? SoftPalette.emerald350.withValues(alpha: 0.08)
        : SoftPalette.amber300.withValues(alpha: 0.08);
    final Color borderClr = isReceived
        ? SoftPalette.emerald350.withValues(alpha: 0.2)
        : SoftPalette.amber300.withValues(alpha: 0.2);
    final Color textClr = isReceived
        ? context.adapt(SoftPalette.emerald600)
        : context.adapt(SoftPalette.orange500);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: borderClr),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            isReceived ? Icons.verified_rounded : Icons.hourglass_bottom_rounded, 
            size: 10, 
            color: textClr,
          ),
          const SizedBox(width: 4),
          Text(
            isReceived ? 'RECEIVED' : 'PENDING',
            style: TextStyle(
              fontSize: 9, 
              fontWeight: FontWeight.w900, 
              color: textClr, 
              letterSpacing: 0.5,
            ),
          ),
        ],
      ),
    );
  }

  void _showDetailsDialog(BuildContext context, String dateStr) {
    showDialog(
      context: context,
      builder: (ctx) => _DonationDetailsDialog(
        donation: widget.donation,
        dateStr: dateStr,
        currentUserRole: widget.currentUserRole,
        currentUsername: widget.currentUsername,
        categoryLabel: _getCategoryLabel(),
      ),
    );
  }
}


// ─────────────────────────────────────────────────────────────────────────────
// DETAILS DIALOG — extracted as StatefulWidget to support edit navigation
// ─────────────────────────────────────────────────────────────────────────────

class _DonationDetailsDialog extends StatefulWidget {
  final DonationRecord donation;
  final String dateStr;
  final UserRole currentUserRole;
  final String currentUsername;
  final String categoryLabel;

  const _DonationDetailsDialog({
    required this.donation,
    required this.dateStr,
    required this.currentUserRole,
    required this.currentUsername,
    required this.categoryLabel,
  });

  @override
  State<_DonationDetailsDialog> createState() => _DonationDetailsDialogState();
}

class _DonationDetailsDialogState extends State<_DonationDetailsDialog> {
  bool _showHistory = false;
  late DonationRecord _donation;

  @override
  void initState() {
    super.initState();
    _donation = widget.donation;
  }

  Widget _statusPill(String status) {
    final isReceived = status == DonationStatus.received;
    final c = context.comfort;
    final Color tone = isReceived ? c.success : c.warning;
    final Color bgColor = tone.withValues(alpha: 0.10);
    final Color borderClr = tone.withValues(alpha: 0.35);
    final Color textClr = tone;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: borderClr, width: 1),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            isReceived ? Icons.verified_rounded : Icons.hourglass_bottom_rounded, 
            size: 11, 
            color: textClr,
          ),
          const SizedBox(width: 4),
          Text(
            isReceived ? 'RECEIVED' : 'PENDING',
            style: GoogleFonts.inter(
              fontSize: 9, 
              fontWeight: FontWeight.w800, 
              color: textClr, 
              letterSpacing: 0.8,
            ),
          ),
        ],
      ),
    );
  }

  Widget _detailBlock(String label, String value, RoleThemeData t) {
    final c = context.comfort;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label.toUpperCase(),
          style: GoogleFonts.inter(
            fontSize: 9.5,
            fontWeight: FontWeight.w800,
            color: c.textMuted,
            letterSpacing: 0.8,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          value,
          style: GoogleFonts.inter(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: c.textPrimary,
            letterSpacing: -0.1,
          ),
        ),
      ],
    );
  }

  Widget _actionBtn(IconData icon, String label, Color color, VoidCallback onTap) {
    return ScaleButton(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: color.withValues(alpha: 0.35),
            width: 1,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: color, size: 15),
            const SizedBox(width: 6),
            Text(
              label,
              style: GoogleFonts.inter(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: color,
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = RoleThemeScope.dataOf(context);
    final c = context.comfort;
    final d = _donation;
    final isEdited = d.isEdited;

    final screenWidth = MediaQuery.of(context).size.width;
    final isCompact = screenWidth < 460;
    final kindTone = d.isGoods ? c.info : c.brand;

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460, maxHeight: 720),
        child: SingleChildScrollView(
          padding: EdgeInsets.symmetric(horizontal: isCompact ? 18 : 28, vertical: 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Header row
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: kindTone.withValues(alpha: 0.10),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: kindTone.withValues(alpha: 0.35),
                        width: 1,
                      ),
                    ),
                    child: Text(
                      d.isGoods ? 'GOODS' : 'CASH',
                      style: GoogleFonts.inter(
                        fontSize: 9,
                        fontWeight: FontWeight.w800,
                        color: kindTone,
                        letterSpacing: 1.0,
                      ),
                    ),
                  ),
                  Row(children: [
                    if (isEdited)
                      const Padding(padding: EdgeInsets.only(right: 8), child: EditedBadge()),
                    _statusPill(d.isGoods ? DonationStatus.received : d.status),
                  ]),
                ],
              ),

              const SizedBox(height: 24),

              // Amount Header
              if (d.isGoods)
                Text(
                  (d.probableAmount ?? 0) > 0 
                      ? '${d.goodsItem ?? 'Goods'} (Est. PKR ${NumberFormat('#,##0').format(d.probableAmount)})' 
                      : d.goodsItem ?? 'Goods', 
                  style: GoogleFonts.inter(
                    fontSize: 22,
                    fontWeight: FontWeight.w800,
                    color: c.textPrimary,
                    letterSpacing: -0.5,
                  ),
                  textAlign: TextAlign.center,
                )
              else
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.baseline,
                    textBaseline: TextBaseline.alphabetic,
                    children: [
                      Text(
                        'PKR ',
                        style: GoogleFonts.inter(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: c.textSecondary,
                          letterSpacing: 0.5,
                        ),
                      ),
                      Text(
                        NumberFormat('#,##0').format(d.amount),
                        style: GoogleFonts.inter(
                          fontSize: 34,
                          fontWeight: FontWeight.w800,
                          color: c.textPrimary,
                          letterSpacing: -1.0,
                        ),
                      ),
                    ],
                  ),
                ),
              const SizedBox(height: 8),
              Text(
                'RECEIPT: ${cleanReceiptNumber(d.receiptNo)}',
                style: GoogleFonts.inter(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: c.textMuted,
                  letterSpacing: 0.8,
                ),
              ),

              // Edited notice banner
              if (isEdited) ...[
                const SizedBox(height: 12),
                GestureDetector(
                  onTap: () => setState(() => _showHistory = !_showHistory),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                      color: c.warning.withValues(alpha: 0.10),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: c.warning.withValues(alpha: 0.35)),
                    ),
                    child: Row(children: [
                      Icon(Icons.edit_rounded, size: 13, color: c.warning),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text('This donation was edited', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: c.textPrimary)),
                          if (d.editReason?.isNotEmpty == true)
                            Text('Reason: ${d.editReason}', style: TextStyle(fontSize: 10, color: c.textSecondary)),
                          if (d.editedBy?.isNotEmpty == true)
                            Text('By ${d.editedBy} ${d.editedAt != null ? "on ${DateFormat('dd MMM yyyy').format(DateTime.tryParse(d.editedAt!) ?? DateTime.now())}" : ""}',
                                style: TextStyle(fontSize: 10, color: c.textSecondary)),
                        ]),
                      ),
                      Icon(_showHistory ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: 16, color: c.warning),
                    ]),
                  ),
                ),

                // Edit history collapsible
                if (_showHistory)
                  EditHistoryViewer(donation: d),
              ],

              Padding(padding: const EdgeInsets.symmetric(vertical: 18), child: Divider(height: 1, color: c.border)),

              // Details Grid
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(child: _detailBlock('Donor Name', d.donorName, t)),
                Expanded(child: _detailBlock('Phone', d.phone.isEmpty ? 'N/A' : d.phone, t)),
              ]),
              const SizedBox(height: 18),
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(child: _detailBlock('Category', widget.categoryLabel, t)),
                Expanded(child: _detailBlock('Date', widget.dateStr, t)),
              ]),
              const SizedBox(height: 18),
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(child: _detailBlock('Branch', d.branchName.isNotEmpty ? d.branchName : (d.branchId.isNotEmpty ? d.branchId : 'N/A'), t)),
                Expanded(child: _detailBlock('Collected By', d.recordedBy.isEmpty ? 'Unknown' : d.recordedBy, t)),
              ]),
              if (d.bookReceiptNo != null && d.bookReceiptNo!.isNotEmpty) ...[
                const SizedBox(height: 18),
                Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Expanded(child: _detailBlock('Book Receipt #', d.bookReceiptNo!, t)),
                  const Spacer(),
                ]),
              ],
              if (d.notes.isNotEmpty) ...[
                const SizedBox(height: 18),
                Row(children: [
                  Expanded(child: _detailBlock('Notes', d.notes, t)),
                  const Spacer(),
                ]),
              ],

              const SizedBox(height: 16),
              // Overall donor contributions
              FutureBuilder<Map<String, dynamic>>(
                future: DonationsLocalStorage.getDonorLifetimeStats(d.donorId),
                builder: (context, snap) {
                  final stats = snap.data;
                  final lifetimeTotal = (stats?['total'] as num?)?.toDouble() ?? d.amount;
                  final lifetimeCount = (stats?['count'] as int?) ?? 1;
                  return Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    decoration: BoxDecoration(
                      color: c.brand.withValues(alpha: 0.10),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: c.brand.withValues(alpha: 0.35)),
                    ),
                    child: Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      runAlignment: WrapAlignment.center,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 8,
                      runSpacing: 4,
                      children: [
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.volunteer_activism_rounded, size: 16, color: c.brand),
                            const SizedBox(width: 8),
                            Text(
                              'Donor Lifetime Total:',
                              style: GoogleFonts.inter(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: c.textSecondary,
                              ),
                            ),
                          ],
                        ),
                        Text(
                          'PKR ${NumberFormat('#,##0').format(lifetimeTotal)} ($lifetimeCount total ${lifetimeCount == 1 ? "gift" : "gifts"})',
                          style: GoogleFonts.inter(
                            fontSize: 12,
                            fontWeight: FontWeight.w800,
                            color: c.brand,
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),

              Padding(padding: const EdgeInsets.symmetric(vertical: 18), child: Divider(height: 1, color: c.border)),

              // Actions row: primary buttons + overflow menu
              Row(
                children: [
                  _actionBtn(Icons.share_rounded, 'Share', c.brand, () => showReceiptShareSheet(context, d.toMap())),
                  const SizedBox(width: 8),
                  _actionBtn(Icons.picture_as_pdf_rounded, 'PDF', c.danger, () => downloadReceiptPdf(d, context)),
                  const Spacer(),
                  // 3-dot overflow menu for remaining actions
                  PopupMenuButton<String>(
                    icon: Icon(Icons.more_vert_rounded, color: c.textSecondary, size: 22),
                    tooltip: 'More actions',
                    offset: const Offset(0, 40),
                    onSelected: (value) async {
                      switch (value) {
                        case 'received':
                          final marked = await DonationsLocalStorage.updateDonationStatus(
                            branchId: d.branchId, localId: d.localId, date: d.date, newStatus: DonationStatus.received,
                            firestoreId: d.firestoreId, hiveKey: d.hiveKey,
                          );
                          if (context.mounted) {
                            Navigator.pop(context);
                            AppToast.showSnackBar(context, SnackBar(
                              content: Text(marked ? 'Marked as Received' : 'Could not find this donation on this PC — sync and try again'),
                            ));
                          }
                          break;
                        case 'edit_donor':
                          Navigator.pop(context);
                          final donors = DonationsLocalStorage.getAllDonors('all');
                          final matches = donors.where((donor) => donor.id == d.donorId).toList();
                          if (matches.isNotEmpty && context.mounted) {
                            showEditDonorDialog(context, matches.first);
                          } else if (context.mounted) {
                            AppToast.showSnackBar(context, const SnackBar(content: Text('Donor details not available locally')));
                          }
                          break;
                        case 'edit':
                          Navigator.pop(context);
                          await showDialog<bool>(
                            context: context,
                            barrierDismissible: false,
                            builder: (_) => EditDonationDialog(
                              donation: d,
                              currentUsername: widget.currentUsername,
                              currentUserRole: widget.currentUserRole,
                            ),
                          );
                          break;
                        case 'delete':
                          _confirmDelete(context);
                          break;
                        case 'close':
                          Navigator.pop(context);
                          break;
                      }
                    },
                    itemBuilder: (ctx) => [
                      if (d.status == DonationStatus.pending && widget.currentUserRole.canMarkReceived)
                        PopupMenuItem(
                          value: 'received',
                          child: Row(children: [
                            Icon(Icons.check_circle_rounded, size: 16, color: c.success),
                            const SizedBox(width: 10),
                            Text('Mark Received', style: GoogleFonts.inter(fontSize: 12, fontWeight: FontWeight.w600)),
                          ]),
                        ),
                      if (d.donorId != 'anonymous' && !d.donorId.startsWith('guest_') && widget.currentUserRole.canApprove)
                        PopupMenuItem(
                          value: 'edit_donor',
                          child: Row(children: [
                            Icon(Icons.person_rounded, size: 16, color: c.info),
                            const SizedBox(width: 10),
                            Text('Edit Donor', style: GoogleFonts.inter(fontSize: 12, fontWeight: FontWeight.w600)),
                          ]),
                        ),
                      if (widget.currentUserRole.canApprove)
                        PopupMenuItem(
                          value: 'edit',
                          child: Row(children: [
                            Icon(Icons.edit_rounded, size: 16, color: c.warning),
                            const SizedBox(width: 10),
                            Text('Edit Donation', style: GoogleFonts.inter(fontSize: 12, fontWeight: FontWeight.w600)),
                          ]),
                        ),
                      if (widget.currentUserRole.isChairman || widget.currentUserRole.isHqManager)
                        PopupMenuItem(
                          value: 'delete',
                          child: Row(children: [
                            Icon(Icons.delete_forever_rounded, size: 16, color: c.danger),
                            const SizedBox(width: 10),
                            Text('Delete', style: GoogleFonts.inter(fontSize: 12, fontWeight: FontWeight.w600, color: c.danger)),
                          ]),
                        ),
                      const PopupMenuDivider(),
                      PopupMenuItem(
                        value: 'close',
                        child: Row(children: [
                          Icon(Icons.close_rounded, size: 16, color: c.textMuted),
                          const SizedBox(width: 10),
                          Text('Close', style: GoogleFonts.inter(fontSize: 12, fontWeight: FontWeight.w600, color: c.textSecondary)),
                        ]),
                      ),
                    ],
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _confirmDelete(BuildContext context) {
    final reasonController = TextEditingController();
    
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete Donation?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('This will permanently remove the donation record. This action cannot be undone.'),
            const SizedBox(height: 16),
            const Text('Reason for Deletion:', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            TextField(
              controller: reasonController,
              decoration: InputDecoration(
                hintText: 'Enter reason here...',
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              ),
              maxLines: 2,
              style: const TextStyle(fontSize: 13),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('CANCEL')),
          TextButton(
            onPressed: () async {
              final reason = reasonController.text.trim();
              if (reason.isEmpty) {
                AppToast.showSnackBar(context, 
                  const SnackBar(content: Text('Please provide a reason for deletion'), backgroundColor: SoftPalette.amber300),
                );
                return;
              }

              Navigator.pop(ctx); // Close confirmation
              Navigator.pop(context); // Close details dialog
              
              await DonationsLocalStorage.deleteDonation(
                _donation.hiveKey,
                _donation.branchId,
                reason: reason,
                userId: widget.currentUsername, // Use username as ID if ID is missing
                username: widget.currentUsername,
              );
              
              if (context.mounted) {
                AppToast.showSnackBar(context, 
                  const SnackBar(content: Text('Donation deleted successfully'), backgroundColor: SoftPalette.red400),
                );
              }
            },
            style: TextButton.styleFrom(foregroundColor: SoftPalette.red400),
            child: const Text('DELETE'),
          ),
        ],
      ),
    );
  }
}