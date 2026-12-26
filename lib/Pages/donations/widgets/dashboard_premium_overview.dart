// lib/pages/donations/widgets/dashboard_premium_overview.dart
//
// Donations overview: the action buttons and the key figures.
// Rebuilt 2026-12-02 on the Office ERP kit (lib/widgets/erp/office_erp.dart):
// the four big KPI cards became one slim OfficeErpStatStrip plus one muted
// breakdown line; the coloured action pills became compact outlined buttons
// ([actionButtons], placed in the page header by the dashboard).
// 2026-12-22: the figures answer the daily questions (today, this month against
// last month, how it came in, where it goes, what waits) and are kept until the
// donations box changes (DonationOverviewCache). Colours come from context.comfort only.

import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart' hide AppToast;
import 'package:intl/intl.dart';
import 'package:gmwf/widgets/erp/office_erp.dart';
import '../../../models/donation_models.dart';
import '../../../services/donations/donation_overview_figures.dart';
import 'package:gmwf/widgets/charts/gmwf_bar_charts.dart';
import '../donations_shared.dart';
import '../donors_registry.dart';
import '../global_audit_trail.dart';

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
    final f = DonationOverviewCache.forBranch(branchId);
    final fmt = NumberFormat('#,##0');
    String pkr(double v) => 'PKR ${fmt.format(v)}';
    final change = f.monthChangePercent;

    final strip = OfficeErpStatStrip([
      OfficeErpStat(
        label: 'Today',
        value: pkr(f.today),
        caption: f.todayCount == 0 ? 'No receipts yet' : '${f.todayCount} receipt${f.todayCount == 1 ? '' : 's'}',
        icon: Icons.today_rounded,
      ),
      OfficeErpStat(
        label: 'This month',
        value: pkr(f.month),
        caption: '${f.monthCount} receipts · all time ${pkr(f.allTime)}',
        icon: Icons.calendar_month_rounded,
        color: c.success,
      ),
      OfficeErpStat(
        label: 'To verify',
        value: pkr(f.toVerify),
        caption: f.toVerifyCount == 0 ? 'Nothing waiting' : '${f.toVerifyCount} not marked received',
        icon: Icons.hourglass_top_rounded,
        color: f.toVerifyCount == 0 ? c.textSecondary : c.warning,
      ),
      OfficeErpStat(
        label: 'Not uploaded yet',
        value: '${f.waitingUpload}',
        caption: f.waitingUpload == 0 ? 'Everything is uploaded' : 'Saved on this PC, waiting',
        icon: f.waitingUpload == 0 ? Icons.cloud_done_rounded : Icons.cloud_upload_rounded,
        color: f.waitingUpload == 0 ? c.textSecondary : c.info,
      ),
    ]);

    final trend = _OverviewPanel(
      title: 'Last 14 days',
      trailing: change == null
          ? Text('No figures last month', style: GText.caption(c.textMuted))
          : GmwfChangeBadge(
              change: change,
              format: (v) => '${v.toStringAsFixed(v >= 10 ? 0 : 1)}%',
              suffix: 'vs last month',
            ),
      child: _DayBars(days: f.lastDays, format: pkr),
    );
    final how = _OverviewPanel(
      title: 'How it came in · this month',
      child: _ShareBar(parts: [
        _Share('Cash', f.monthCash, c.success),
        _Share('Bank / online', f.monthBank, c.info),
        _Share('Goods', f.monthGoods, c.warning),
      ], format: pkr),
    );
    final where = _OverviewPanel(
      title: 'Where it goes · this month',
      child: _ShareBar(parts: [
        _Share('GMWF', f.monthGmwf, c.brand),
        _Share('Jamia', f.monthJamia, c.warning),
        _Share('Boxes', f.monthBoxes, c.info),
      ], format: pkr),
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
        const SizedBox(height: Gsp.sp2),
        LayoutBuilder(builder: (context, box) {
          // Three panels side by side on a desktop; narrower screens keep
          // fewer, so the list keeps the screen.
          if (box.maxWidth >= 900) {
            return IntrinsicHeight(
              child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Expanded(flex: 5, child: trend),
                const SizedBox(width: Gsp.sp2),
                Expanded(flex: 4, child: how),
                const SizedBox(width: Gsp.sp2),
                Expanded(flex: 4, child: where),
              ]),
            );
          }
          if (box.maxWidth >= 560) {
            return IntrinsicHeight(
              child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Expanded(child: how),
                const SizedBox(width: Gsp.sp2),
                Expanded(child: where),
              ]),
            );
          }
          return how;
        }),
      ],
    );
  }
}

/// A small titled box under the figures.
class _OverviewPanel extends StatelessWidget {
  const _OverviewPanel({required this.title, required this.child, this.trailing});
  final String title;
  final Widget child;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return Container(
      padding: const EdgeInsets.fromLTRB(Gsp.sp3, Gsp.sp2, Gsp.sp3, Gsp.sp2),
      decoration: BoxDecoration(color: c.surface, borderRadius: OfficeErp.radius, border: Border.all(color: c.border)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        Row(children: [
          Expanded(
            child: Text(title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: GText.caption(c.textSecondary).copyWith(fontWeight: FontWeight.w600)),
          ),
          if (trailing != null) trailing!,
        ]),
        const SizedBox(height: Gsp.sp2),
        child,
      ]),
    );
  }
}

class _Share {
  const _Share(this.label, this.amount, this.color);
  final String label;
  final double amount;
  final Color color;
}

/// One bar split by share, with the names and amounts under it.
class _ShareBar extends StatelessWidget {
  const _ShareBar({required this.parts, required this.format});
  final List<_Share> parts;
  final String Function(double) format;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final total = parts.fold<double>(0, (a, p) => a + p.amount);
    final shown = parts.where((p) => p.amount > 0).toList();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
      ClipRRect(
        borderRadius: BorderRadius.circular(999),
        child: SizedBox(
          height: 10,
          child: total <= 0
              ? ColoredBox(color: c.surfaceSunken)
              : Row(children: [
                  for (final (i, p) in shown.indexed) ...[
                    if (i > 0) const SizedBox(width: 2),
                    Expanded(flex: (p.amount / total * 1000).round().clamp(1, 1000), child: ColoredBox(color: p.color)),
                  ],
                ]),
        ),
      ),
      const SizedBox(height: Gsp.sp2),
      if (total <= 0)
        Text('Nothing recorded this month yet', style: GText.caption(c.textMuted))
      else
        Wrap(spacing: Gsp.sp3, runSpacing: 2, children: [
          for (final p in parts)
            Row(mainAxisSize: MainAxisSize.min, children: [
              Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(color: p.amount > 0 ? p.color : c.border, shape: BoxShape.circle)),
              const SizedBox(width: 5),
              Text(p.label, style: GText.caption(c.textSecondary)),
              const SizedBox(width: 4),
              Text(
                p.amount > 0 ? '${(p.amount / total * 100).round()}% · ${format(p.amount)}' : '0',
                style: GText.caption(c.textPrimary).copyWith(fontWeight: FontWeight.w600),
              ),
            ]),
        ]),
    ]);
  }
}

/// One slim bar per day, today last and at full strength.
class _DayBars extends StatelessWidget {
  const _DayBars({required this.days, required this.format});
  final List<DonationDayTotal> days;
  final String Function(double) format;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final top = days.fold<double>(0, (a, d) => d.amount > a ? d.amount : a);
    if (days.isEmpty || top <= 0) {
      return SizedBox(
        height: 44,
        child: Align(
          alignment: AlignmentDirectional.centerStart,
          child: Text('Nothing recorded in the last 14 days', style: GText.caption(c.textMuted)),
        ),
      );
    }
    final dm = DateFormat('d MMM');
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
      SizedBox(
        height: 34,
        child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          for (final (i, d) in days.indexed) ...[
            if (i > 0) const SizedBox(width: 3),
            Expanded(
              child: Tooltip(
                message: '${dm.format(d.day)}: ${format(d.amount)} · ${d.count} receipt${d.count == 1 ? '' : 's'}',
                child: Align(
                  alignment: Alignment.bottomCenter,
                  child: FractionallySizedBox(
                    heightFactor: d.amount <= 0 ? 0.06 : (d.amount / top).clamp(0.08, 1.0),
                    child: Container(
                      decoration: BoxDecoration(
                        color: d.amount <= 0
                            ? c.border
                            : (i == days.length - 1 ? c.brand : c.brand.withValues(alpha: 0.45)),
                        borderRadius: const BorderRadius.vertical(top: Radius.circular(3)),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ]),
      ),
      const SizedBox(height: 3),
      Row(children: [
        Text(dm.format(days.first.day), style: GText.caption(c.textMuted)),
        const Spacer(),
        Text('Today', style: GText.caption(c.textMuted)),
      ]),
    ]);
  }
}
