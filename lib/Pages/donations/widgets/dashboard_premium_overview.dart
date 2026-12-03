// lib/pages/donations/widgets/dashboard_premium_overview.dart
//
// Donations overview: the action buttons and the key figures.
// Rebuilt 2026-12-02 on the Office ERP kit (lib/widgets/erp/office_erp.dart):
// the four big KPI cards became one slim OfficeErpStatStrip plus one muted
// breakdown line; the coloured action pills became compact outlined buttons
// ([actionButtons], placed in the page header by the dashboard).
// Figures are computed exactly as before. Colours come from context.comfort only.

import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart' hide AppToast;
import 'package:intl/intl.dart';
import 'package:gmwf/widgets/erp/office_erp.dart';
import '../../../models/donation_models.dart';
import '../../../services/donations_local_storage.dart';
import '../donations_shared.dart';
import '../donors_registry.dart';
import '../global_audit_trail.dart';

/// The overview figures (same rules as the old KPI cards).
class _OverviewFigures {
  double total = 0, received = 0, pending = 0;
  double gmwfTotal = 0, jamiaTotal = 0, boxTotal = 0;
  double cashTotal = 0, bankTotal = 0;
  int receivedCount = 0, pendingCount = 0, count = 0;
  double topAmount = 0;
  String topDonor = '—';
  bool overall = false;
  double get avgAmount => count > 0 ? (total / count).roundToDouble() : 0.0;
}

/// One overview action (button or menu entry).
class DonationOverviewAction {
  const DonationOverviewAction({required this.icon, required this.label, this.onTap, this.tooltip});
  final IconData icon;
  final String label;
  final String? tooltip;

  /// Null while busy (e.g. syncing).
  final VoidCallback? onTap;
}

class DashboardPremiumOverview extends StatelessWidget {
  final List<DonationRecord> currentDonations;
  final String branchName;
  final String branchId;
  final UserRole role;
  final VoidCallback onAddTap;
  final VoidCallback onExportTap;
  final VoidCallback onSummaryTap;
  final bool isAnalyticsActive;
  final VoidCallback? onImportTap;
  final VoidCallback? onSyncTap;
  final bool isSyncing;

  /// Draw the action buttons above the figures. The dashboard puts them in
  /// its page header instead (via [actionButtons]) and passes false.
  final bool showActions;

  const DashboardPremiumOverview({
    super.key,
    required this.currentDonations,
    required this.branchName,
    required this.branchId,
    required this.role,
    required this.onAddTap,
    required this.onExportTap,
    required this.onSummaryTap,
    required this.isAnalyticsActive,
    this.onImportTap,
    this.onSyncTap,
    this.isSyncing = false,
    this.showActions = true,
  });

  _OverviewFigures _compute() {
    final f = _OverviewFigures();
    // Overall historical records stored permanently in local Hive.
    final allLocal = DonationsLocalStorage.getAllDonations(branchId).where((d) => d.syncStatus != 'deleted').toList();
    // Use the full local archive whenever available so the figures show the overall total.
    final pool = allLocal.length >= currentDonations.length ? allLocal : currentDonations;
    f.overall = allLocal.length > currentDonations.length;
    f.count = pool.length;
    for (final d in pool) {
      final amt = d.amount > 0 ? d.amount : (d.probableAmount ?? 0.0);
      f.total += amt;
      if (amt > f.topAmount) {
        f.topAmount = amt;
        f.topDonor = d.donorName.isNotEmpty ? d.donorName : 'Anonymous';
      }
      final cat = d.categoryId.toLowerCase();
      if (cat.contains('box')) {
        f.boxTotal += amt;
      } else if (cat.contains('jamia')) {
        f.jamiaTotal += amt;
      } else {
        f.gmwfTotal += amt;
      }
      if (d.paymentMethod.toLowerCase().contains('cash')) {
        f.cashTotal += amt;
      } else {
        f.bankTotal += amt;
      }
      if (d.status == DonationStatus.received) {
        f.received += amt;
        f.receivedCount++;
      } else {
        f.pending += amt;
        f.pendingCount++;
      }
    }
    return f;
  }

  /// The overview actions (none for Office Boy, as before). Order and
  /// conditions are unchanged. The dashboard shows them in its toolbar.
  List<DonationOverviewAction> actions(BuildContext context) {
    if (role.isOfficeBoy) return const [];
    return [
      if (onSyncTap != null)
        DonationOverviewAction(
          icon: Icons.sync_rounded,
          label: isSyncing ? 'Syncing...' : (role.canSeeAllBranches ? 'Sync All' : 'Sync My Collections'),
          tooltip: role.canSeeAllBranches ? 'Sync All (Permanent Local Save)' : 'Sync My Collections (Local Save)',
          onTap: isSyncing ? null : onSyncTap,
        ),
      DonationOverviewAction(
        icon: Icons.people_alt_rounded,
        label: 'Donors Registry',
        onTap: () => showDialog(
          context: context,
          builder: (_) => DonorRegistryDialog(branchId: branchId, branchName: branchName),
        ),
      ),
      DonationOverviewAction(icon: Icons.file_download_rounded, label: 'Export Excel', onTap: onExportTap),
      DonationOverviewAction(icon: Icons.analytics_rounded, label: 'Analytics Summary', onTap: onSummaryTap),
      if (role.canSeeAllBranches)
        DonationOverviewAction(
          icon: Icons.history_rounded,
          label: 'Global Audit Trail',
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => GlobalAuditTrailScreen(role: role)),
          ),
        ),
      if (onImportTap != null)
        DonationOverviewAction(icon: Icons.file_upload_rounded, label: 'Import Excel', onTap: onImportTap),
    ];
  }

  /// [actions] as compact outlined buttons.
  List<Widget> actionButtons(BuildContext context) {
    final c = context.comfort;
    return [
      for (final a in actions(context))
        Tooltip(
          message: a.tooltip ?? a.label,
          child: OutlinedButton.icon(
            onPressed: a.onTap,
            icon: a.label == 'Syncing...'
                ? SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: c.brand))
                : Icon(a.icon, size: 16),
            label: Text(a.label),
          ),
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final f = _compute();
    final fmt = NumberFormat('#,##0');
    final topDonor = f.topDonor.isNotEmpty && f.topDonor != '—' ? f.topDonor : 'Highest single';

    final strip = OfficeErpStatStrip([
      OfficeErpStat(
        label: f.overall ? 'Total Volume · overall' : 'Total Volume',
        value: 'PKR ${fmt.format(f.total)}',
        caption: '${f.count} recs',
        icon: Icons.account_balance_wallet_rounded,
      ),
      OfficeErpStat(
        label: 'Received',
        value: 'PKR ${fmt.format(f.received)}',
        caption: '${f.receivedCount} verified',
        icon: Icons.check_circle_rounded,
        color: c.success,
      ),
      OfficeErpStat(
        label: 'Pending',
        value: 'PKR ${fmt.format(f.pending)}',
        caption: '${f.pendingCount} pending',
        icon: Icons.hourglass_top_rounded,
        color: f.pendingCount == 0 ? c.textSecondary : c.warning,
      ),
      OfficeErpStat(
        label: 'Peak Record',
        value: 'PKR ${fmt.format(f.topAmount)}',
        caption: f.count > 0 ? topDonor : 'No records',
        icon: Icons.emoji_events_rounded,
        color: c.textSecondary,
      ),
    ]);

    final breakdown = Padding(
      padding: const EdgeInsetsDirectional.only(start: Gsp.sp1, top: Gsp.sp2),
      child: Text(
        'GMWF PKR ${fmt.format(f.gmwfTotal)}  ·  Jamia PKR ${fmt.format(f.jamiaTotal)}  ·  Boxes PKR ${fmt.format(f.boxTotal)}'
        '  ·  Cash PKR ${fmt.format(f.cashTotal)}  ·  Bank/Online PKR ${fmt.format(f.bankTotal)}'
        '  ·  Avg / Receipt PKR ${fmt.format(f.avgAmount)}',
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: GText.caption(c.textMuted),
      ),
    );

    final actions = showActions ? actionButtons(context) : const <Widget>[];
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (actions.isNotEmpty) ...[
          Wrap(spacing: Gsp.sp2, runSpacing: Gsp.sp2, children: actions),
          const SizedBox(height: Gsp.sp3),
        ],
        strip,
        breakdown,
      ],
    );
  }
}
