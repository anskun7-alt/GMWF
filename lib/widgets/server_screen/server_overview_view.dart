// lib/widgets/server_screen/server_overview_view.dart
//
// Server screen › Overview (redesign 2026-12-09). One page instead of the old Overview +
// Resource monitoring tabs + health box. Every figure shows once: the upload count is in
// the top bar, the running state in the sidebar; this page has the stat strip, this PC's
// load with its chart, desks right now and the latest activity. Office ERP kit + gmwf_ui
// only; colours from the user's theme.

import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart';
import 'package:intl/intl.dart';

import '../../pages/server_health_card.dart';
import '../erp/office_erp.dart';
import '../gmwf_empty_state.dart';
import 'server_models.dart';
import 'server_views.dart';

/// Processor / memory / disk figures of this PC (from SystemMetricsService).
class ServerPcLoad {
  const ServerPcLoad({
    required this.cpuPercent,
    required this.cpuKnown,
    required this.cpuStatus,
    required this.ramPercent,
    required this.ramKnown,
    required this.usedRamGb,
    required this.totalRamGb,
    required this.appProcessRamMb,
    required this.diskPercent,
    required this.diskKnown,
    required this.usedDiskGb,
    required this.totalDiskGb,
    required this.diskDrive,
  });

  final double cpuPercent;
  final bool cpuKnown;
  final String cpuStatus;
  final double ramPercent;
  final bool ramKnown;
  final double usedRamGb;
  final double totalRamGb;
  final double appProcessRamMb;
  final double diskPercent;
  final bool diskKnown;
  final double usedDiskGb;
  final double totalDiskGb;
  final String diskDrive;
}

class ServerOverviewView extends StatelessWidget {
  const ServerOverviewView({
    super.key,
    required this.isRunning,
    required this.load,
    required this.lanThroughput,
    required this.telemetry,
    required this.devices,
    required this.staffCount,
    required this.rawLogs,
    required this.firewallMissing,
    required this.onFixFirewall,
    required this.onSeeDesks,
    required this.onSeeLog,
    required this.onRepair,
    required this.onSpeedTest,
    required this.onStartServer,
  });

  final bool isRunning;
  final ServerPcLoad load;
  final String lanThroughput;
  final List<ServerTelemetryPoint> telemetry;
  final List<ServerDeskItem> devices;
  final int staffCount;
  final List<String> rawLogs;
  final bool firewallMissing;
  final VoidCallback onFixFirewall;
  final VoidCallback onSeeDesks;
  final VoidCallback onSeeLog;
  final VoidCallback onRepair;
  final VoidCallback onSpeedTest;
  final VoidCallback? onStartServer;

  /// Rows shown in "Desks right now" and "Latest activity"; both cards keep this height.
  static const _rows = 6;
  static const _rowHeight = 52.0;

  /// Rows both lists take: the longer of the two (3 at least, for the empty state), so the
  /// two cards end on one line without empty rows below.
  int get _listRows {
    int shown(int n) => n < _rows ? n : _rows;
    final n = shown(devices.length) > shown(rawLogs.length) ? shown(devices.length) : shown(rawLogs.length);
    return n < 3 ? 3 : n;
  }

  static String _pct(double v) => '${(v * 100).toStringAsFixed(0)}%';

  static Color _loadColor(GComfortColors c, double v) {
    if (v >= 0.9) return c.danger;
    if (v >= 0.75) return c.warning;
    return c.success;
  }

  static String _ago(DateTime t) {
    final d = DateTime.now().difference(t);
    if (d.inSeconds < 60) return 'Just now';
    if (d.inMinutes < 60) return '${d.inMinutes} min ago';
    if (d.inHours < 24) return '${d.inHours} h ago';
    return DateFormat('dd-MM-yyyy').format(t);
  }

  @override
  Widget build(BuildContext context) {
    final online = devices.where((d) => DateTime.now().difference(d.lastActive).inMinutes < 2).length;
    final wide = MediaQuery.sizeOf(context).width >= 1200;

    return ServerHealthCard(
      builder: (context, health) {
        final c = context.comfort;
        final paused = health.pausedUntil;
        return OfficeErpPage(
          title: 'Overview',
          subtitle: 'How this server is doing right now',
          icon: GIcons.dashboard,
          scroll: true,
          banner: _banner(context),
          stats: OfficeErpStatStrip([
            OfficeErpStat(label: 'Desks online', value: '$online', caption: 'of ${devices.length}', icon: GIcons.desktop, onTap: onSeeDesks),
            OfficeErpStat(label: 'Staff signed in', value: '$staffCount', icon: GIcons.users, onTap: onSeeDesks),
            OfficeErpStat(
              label: 'Last upload',
              value: health.lastUpload == null ? 'None yet' : _ago(health.lastUpload!),
              caption: health.lastUpload == null ? 'since start' : DateFormat('HH:mm').format(health.lastUpload!),
              icon: GIcons.upload,
            ),
            OfficeErpStat(
              label: 'Cloud daily limit',
              value: paused == null ? 'OK' : 'Paused',
              caption: paused == null ? null : 'until ${DateFormat('HH:mm').format(paused)}',
              color: paused == null ? c.success : c.warning,
              icon: GIcons.cloudOff,
            ),
            OfficeErpStat(label: 'LAN traffic', value: lanThroughput.isEmpty ? '—' : lanThroughput, icon: GIcons.network),
          ]),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            _thisPc(context, wide, health.lastStall),
            const SizedBox(height: Gsp.sp4),
            if (wide)
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(child: _desks(context)),
                const SizedBox(width: Gsp.sp4),
                Expanded(child: _activity(context)),
              ])
            else ...[
              _desks(context),
              const SizedBox(height: Gsp.sp4),
              _activity(context),
            ],
          ]),
        );
      },
    );
  }

  Widget? _banner(BuildContext context) {
    final c = context.comfort;
    Widget note(Color tone, Color bg, IconData icon, String text, Widget action) => Container(
          padding: const EdgeInsets.symmetric(horizontal: Gsp.sp4, vertical: Gsp.sp3),
          decoration: BoxDecoration(color: bg, borderRadius: OfficeErp.radius, border: Border.all(color: tone.withValues(alpha: 0.4))),
          child: Row(children: [
            Icon(icon, color: tone, size: 20),
            const SizedBox(width: Gsp.sp3),
            Expanded(child: Text(text, style: GText.body2Bold(c.textPrimary))),
            const SizedBox(width: Gsp.sp3),
            action,
          ]),
        );
    if (!isRunning) {
      return note(c.warning, c.warningBg, GIcons.warning, 'The server is stopped. Desks on this network cannot send tokens until it runs.',
          FilledButton.icon(onPressed: onStartServer, icon: const Icon(GIcons.play, size: 16), label: const Text('Start server')));
    }
    if (firewallMissing) {
      return note(c.danger, c.dangerBg, GIcons.shield, 'Windows Firewall blocks the desk port, so other PCs cannot connect.',
          FilledButton.icon(onPressed: onFixFirewall, icon: const Icon(GIcons.shield, size: 16), label: const Text('Fix firewall')));
    }
    return null;
  }

  /// This PC: meters (with the last screen freeze) beside the load chart on wide windows,
  /// above it on narrow ones. Repair and speed test sit in the card's header.
  Widget _thisPc(BuildContext context, bool wide, String? lastStall) {
    final c = context.comfort;
    final l = load;
    final drive = l.diskDrive.isNotEmpty ? l.diskDrive : 'C:';

    Widget meter(String label, IconData icon, bool known, double v, String detail) {
      final tone = known ? _loadColor(c, v) : c.textMuted;
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: Gsp.sp2),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Icon(icon, size: 18, color: c.textSecondary),
            const SizedBox(width: Gsp.sp2),
            Expanded(child: Text(label, style: GText.body2Bold(c.textPrimary))),
            Text(known ? _pct(v) : '…', style: GText.body1Bold(tone)),
          ]),
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: Gr.badge,
            child: LinearProgressIndicator(value: known ? v.clamp(0.0, 1.0) : null, minHeight: 6, color: tone, backgroundColor: c.surfaceSunken),
          ),
          const SizedBox(height: 4),
          Text(detail, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.caption(c.textMuted)),
        ]),
      );
    }

    final meters = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      meter('Processor', GIcons.cpu, l.cpuKnown, l.cpuPercent, l.cpuKnown ? '${l.cpuStatus} load' : 'Measuring…'),
      meter('Memory', GIcons.ram, l.ramKnown, l.ramPercent,
          l.ramKnown ? '${l.usedRamGb.toStringAsFixed(1)} of ${l.totalRamGb.toStringAsFixed(1)} GB · GMWF ${l.appProcessRamMb.toStringAsFixed(0)} MB' : 'GMWF uses ${l.appProcessRamMb.toStringAsFixed(0)} MB'),
      meter('Disk $drive', GIcons.disk, l.diskKnown, l.diskPercent,
          l.diskKnown ? '${l.usedDiskGb.toStringAsFixed(0)} of ${l.totalDiskGb.toStringAsFixed(0)} GB used' : 'Measuring…'),
      const SizedBox(height: Gsp.sp2),
      Row(children: [
        Icon(GIcons.time, size: 14, color: c.textMuted),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            'Last screen freeze: ${lastStall ?? 'none logged'}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: GText.caption(c.textMuted),
          ),
        ),
      ]),
    ]);
    // The app's own line chart (user, 2026-12-09: the first design was better than the
    // old-style chart). At most 24 points; a time label on every 6th.
    final pts = telemetry.length <= 24
        ? List.of(telemetry)
        : [for (var i = 0; i < 24; i++) telemetry[(i * (telemetry.length - 1) / 23).round()]];
    final fmt = DateFormat('HH:mm');
    final chart = pts.length < 2
        ? SizedBox(height: 190, child: Center(child: Text('The chart fills in over the next minutes.', style: GText.caption(c.textMuted))))
        : GLineChart(
            height: 190,
            format: (v) => '${v.round()}%',
            series: [
              GSeries('Processor', [for (final p in pts) p.cpuPercent * 100], color: c.chart1),
              GSeries('Memory', [for (final p in pts) p.ramPercent * 100], color: c.chart2),
            ],
            xLabels: [for (final (i, p) in pts.indexed) i % 6 == 0 || i == pts.length - 1 ? fmt.format(p.timestamp) : ''],
          );

    return OfficeErpCard(
      title: 'This PC',
      subtitle: 'Green is fine, amber is busy (75 %+), red is nearly full (90 %+)',
      expand: false,
      actions: [
        OutlinedButton.icon(onPressed: onRepair, icon: const Icon(GIcons.maintenance, size: 16), label: const Text('Repair data…')),
        OutlinedButton.icon(onPressed: onSpeedTest, icon: const Icon(GIcons.chart, size: 16), label: const Text('Speed test…')),
      ],
      padding: const EdgeInsets.all(Gsp.sp4),
      child: wide
          ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SizedBox(width: 300, child: meters),
              const SizedBox(width: Gsp.sp5),
              Expanded(child: chart),
            ])
          : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [meters, const SizedBox(height: Gsp.sp4), chart]),
    );
  }

  /// Fixed list height, so Desks and Latest activity line up and never leave a gap.
  Widget _listBody(BuildContext context, List<Widget> rows, Widget empty) {
    final c = context.comfort;
    return SizedBox(
      height: _listRows * _rowHeight,
      child: rows.isEmpty
          ? Center(child: empty)
          : Column(children: [
              for (final (i, r) in rows.indexed)
                Container(
                  height: _rowHeight,
                  decoration: BoxDecoration(border: i == 0 ? null : Border(top: BorderSide(color: c.border))),
                  padding: const EdgeInsets.symmetric(horizontal: Gsp.sp4),
                  alignment: Alignment.center,
                  child: r,
                ),
            ]),
    );
  }

  Widget _desks(BuildContext context) {
    final c = context.comfort;
    final list = [...devices]..sort((a, b) => b.lastActive.compareTo(a.lastActive));
    return OfficeErpCard(
      title: 'Desks right now',
      subtitle: '${devices.length} linked to this server',
      expand: false,
      actions: [TextButton(onPressed: onSeeDesks, child: const Text('See all desks'))],
      child: _listBody(
        context,
        [
          for (final d in list.take(_rows))
            Row(children: [
              serverAvatar(context, d.name),
              const SizedBox(width: Gsp.sp3),
              Expanded(
                child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(d.name, style: GText.body2Bold(c.textPrimary), maxLines: 1, overflow: TextOverflow.ellipsis),
                  Text('${d.role.toUpperCase()} · ${d.ipAddress}', style: GText.caption(c.textMuted), maxLines: 1, overflow: TextOverflow.ellipsis),
                ]),
              ),
              Text(serverAgo(d.lastActive), style: GText.caption(c.textMuted)),
              const SizedBox(width: Gsp.sp3),
              serverPresenceChip(context, d.lastActive),
            ]),
        ],
        const GmwfEmptyState(
          illustration: GEmptyIllustrationKind.people,
          title: 'No desk is connected yet',
          message: 'Desks connect here by themselves when GMWF starts on them.',
          compact: true,
        ),
      ),
    );
  }

  Widget _activity(BuildContext context) {
    final c = context.comfort;
    // The server keeps its log newest first (_addLog inserts at 0).
    final lines = [for (final r in rawLogs.take(_rows)) ServerLogLine.parse(r)];
    return OfficeErpCard(
      title: 'Latest activity',
      subtitle: 'Newest first',
      expand: false,
      actions: [TextButton(onPressed: onSeeLog, child: const Text('See the full log'))],
      child: _listBody(
        context,
        [
          for (final l in lines)
            Row(children: [
              SizedBox(width: 64, child: Text(l.timestamp, style: GFonts.mono(size: 12, color: c.textSecondary))),
              OfficeErpChip(serverLogTypeLabel(l.type), color: serverLogTypeColor(context, l.type)),
              const SizedBox(width: Gsp.sp3),
              Expanded(child: Text(l.detail, style: GText.body2(c.textPrimary), maxLines: 1, overflow: TextOverflow.ellipsis)),
            ]),
        ],
        const GmwfEmptyState(illustration: GEmptyIllustrationKind.activity, title: 'Nothing logged yet', compact: true),
      ),
    );
  }
}
