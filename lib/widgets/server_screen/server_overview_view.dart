// lib/widgets/server_screen/server_overview_view.dart
//
// Server screen › Overview (redesign 2026-12-09). One page instead of the old Overview +
// Resource monitoring tabs + health box: status strip, this PC's processor / memory /
// disk with a chart, uploads and health, desks right now, latest activity and the
// maintenance tools. Office ERP kit + gmwf_ui only; colours from the user's theme.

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
    required this.queueSize,
    required this.connectedDesks,
    required this.firewallMissing,
    required this.onFixFirewall,
    required this.onOpenQueue,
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
  final int queueSize;
  final int Function() connectedDesks;
  final bool firewallMissing;
  final VoidCallback onFixFirewall;
  final VoidCallback onOpenQueue;
  final VoidCallback onSeeDesks;
  final VoidCallback onSeeLog;
  final VoidCallback onRepair;
  final VoidCallback onSpeedTest;
  final VoidCallback? onStartServer;

  static String _pct(double v) => '${(v * 100).toStringAsFixed(0)}%';

  static Color _loadColor(GComfortColors c, double v) {
    if (v >= 0.9) return c.danger;
    if (v >= 0.75) return c.warning;
    return c.success;
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final online = devices.where((d) => DateTime.now().difference(d.lastActive).inMinutes < 2).length;
    final wide = MediaQuery.sizeOf(context).width >= 1200;

    Widget pair(Widget a, Widget b, {int flexA = 3, int flexB = 2}) => wide
        // No IntrinsicHeight: the chart is a LayoutBuilder, which cannot report one.
        ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(flex: flexA, child: a),
            const SizedBox(width: Gsp.sp4),
            Expanded(flex: flexB, child: b),
          ])
        : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [a, const SizedBox(height: Gsp.sp4), b]);

    return OfficeErpPage(
      title: 'Overview',
      subtitle: 'How this server is doing right now',
      icon: GIcons.dashboard,
      scroll: true,
      banner: _banner(context),
      stats: OfficeErpStatStrip([
        OfficeErpStat(
          label: 'Server',
          value: isRunning ? 'Running' : 'Stopped',
          color: isRunning ? c.success : c.warning,
          icon: GIcons.server,
        ),
        OfficeErpStat(label: 'Desks online', value: '$online', caption: 'of ${devices.length}', icon: GIcons.desktop, onTap: onSeeDesks),
        OfficeErpStat(label: 'Staff signed in', value: '$staffCount', icon: GIcons.users, onTap: onSeeDesks),
        OfficeErpStat(
          label: 'Waiting to upload',
          value: '$queueSize',
          color: queueSize > 0 ? c.warning : c.success,
          icon: GIcons.upload,
          onTap: onOpenQueue,
        ),
        OfficeErpStat(label: 'LAN traffic', value: lanThroughput.isEmpty ? '—' : lanThroughput, icon: GIcons.network),
      ]),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        pair(_thisPc(context), _health(context)),
        const SizedBox(height: Gsp.sp4),
        pair(_desks(context), _activity(context), flexA: 1, flexB: 1),
        const SizedBox(height: Gsp.sp4),
        _tools(context),
      ]),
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

  Widget _thisPc(BuildContext context) {
    final c = context.comfort;
    final l = load;
    final drive = l.diskDrive.isNotEmpty ? l.diskDrive : 'C:';
    Widget meter(String label, IconData icon, bool known, double v, String detail) {
      final tone = known ? _loadColor(c, v) : c.textMuted;
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: Gsp.sp2),
        child: Row(children: [
          Icon(icon, size: 18, color: c.textSecondary),
          const SizedBox(width: Gsp.sp3),
          SizedBox(width: 90, child: Text(label, style: GText.body2Bold(c.textPrimary))),
          Expanded(
            child: ClipRRect(
              borderRadius: Gr.badge,
              child: LinearProgressIndicator(value: known ? v.clamp(0.0, 1.0) : null, minHeight: 6, color: tone, backgroundColor: c.surfaceSunken),
            ),
          ),
          const SizedBox(width: Gsp.sp3),
          SizedBox(width: 44, child: Text(known ? _pct(v) : '…', textAlign: TextAlign.end, style: GText.body2Bold(tone))),
          const SizedBox(width: Gsp.sp3),
          SizedBox(width: 150, child: Text(detail, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.caption(c.textMuted))),
        ]),
      );
    }

    // At most 24 points on the chart; a time label on every 6th.
    final pts = telemetry.length <= 24
        ? telemetry
        : [for (var i = 0; i < 24; i++) telemetry[(i * (telemetry.length - 1) / 23).round()]];
    final fmt = DateFormat('HH:mm');

    return OfficeErpCard(
      title: 'This PC',
      subtitle: 'Green is fine, amber is busy (75 %+), red is nearly full (90 %+)',
      expand: false,
      padding: const EdgeInsets.fromLTRB(Gsp.sp4, Gsp.sp2, Gsp.sp4, Gsp.sp4),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        meter('Processor', GIcons.cpu, l.cpuKnown, l.cpuPercent, l.cpuKnown ? '${l.cpuStatus} load' : 'Measuring…'),
        meter('Memory', GIcons.ram, l.ramKnown, l.ramPercent,
            l.ramKnown ? '${l.usedRamGb.toStringAsFixed(1)} of ${l.totalRamGb.toStringAsFixed(1)} GB' : 'GMWF uses ${l.appProcessRamMb.toStringAsFixed(0)} MB'),
        meter('Disk $drive', GIcons.disk, l.diskKnown, l.diskPercent,
            l.diskKnown ? '${l.usedDiskGb.toStringAsFixed(0)} of ${l.totalDiskGb.toStringAsFixed(0)} GB' : 'Measuring…'),
        const SizedBox(height: Gsp.sp3),
        if (pts.length < 2)
          SizedBox(height: 160, child: Center(child: Text('The chart fills in over the next minutes.', style: GText.caption(c.textMuted))))
        else
          GLineChart(
            height: 160,
            format: (v) => '${v.round()}%',
            series: [
              GSeries('Processor', [for (final p in pts) p.cpuPercent * 100], color: c.chart1),
              GSeries('Memory', [for (final p in pts) p.ramPercent * 100], color: c.chart2),
            ],
            xLabels: [for (final (i, p) in pts.indexed) i % 6 == 0 || i == pts.length - 1 ? fmt.format(p.timestamp) : ''],
          ),
      ]),
    );
  }

  Widget _health(BuildContext context) => OfficeErpCard(
        title: 'Uploads',
        subtitle: 'What still has to reach the cloud',
        expand: false,
        actions: [
          OutlinedButton.icon(onPressed: onOpenQueue, icon: const Icon(GIcons.upload, size: 16), label: const Text('Open upload queue')),
        ],
        padding: const EdgeInsets.fromLTRB(Gsp.sp4, 0, Gsp.sp4, Gsp.sp4),
        child: ServerHealthCard(connectedDesks: connectedDesks),
      );

  Widget _desks(BuildContext context) {
    final c = context.comfort;
    final list = [...devices]..sort((a, b) => b.lastActive.compareTo(a.lastActive));
    final top = list.take(6).toList();
    return OfficeErpCard(
      title: 'Desks right now',
      subtitle: '${devices.length} linked to this server',
      expand: false,
      actions: [TextButton(onPressed: onSeeDesks, child: const Text('See all desks'))],
      child: top.isEmpty
          ? const Padding(
              padding: EdgeInsets.all(Gsp.sp4),
              child: GmwfEmptyState(
                illustration: GEmptyIllustrationKind.people,
                title: 'No desk is connected yet',
                message: 'Desks connect here by themselves when GMWF starts on them.',
                compact: true,
              ),
            )
          : Column(children: [
              for (final (i, d) in top.indexed)
                Container(
                  decoration: BoxDecoration(border: i == 0 ? null : Border(top: BorderSide(color: c.border))),
                  padding: const EdgeInsets.symmetric(horizontal: Gsp.sp4, vertical: Gsp.sp2),
                  child: Row(children: [
                    serverAvatar(context, d.name),
                    const SizedBox(width: Gsp.sp3),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(d.name, style: GText.body2Bold(c.textPrimary), maxLines: 1, overflow: TextOverflow.ellipsis),
                        Text('${d.role.toUpperCase()} · ${d.ipAddress}', style: GText.caption(c.textMuted), maxLines: 1, overflow: TextOverflow.ellipsis),
                      ]),
                    ),
                    Text(serverAgo(d.lastActive), style: GText.caption(c.textMuted)),
                    const SizedBox(width: Gsp.sp3),
                    serverPresenceChip(context, d.lastActive),
                  ]),
                ),
            ]),
    );
  }

  Widget _activity(BuildContext context) {
    final c = context.comfort;
    final lines = [for (final r in rawLogs.reversed.take(6)) ServerLogLine.parse(r)];
    return OfficeErpCard(
      title: 'Latest activity',
      subtitle: 'Newest first',
      expand: false,
      actions: [TextButton(onPressed: onSeeLog, child: const Text('See the full log'))],
      child: lines.isEmpty
          ? const Padding(
              padding: EdgeInsets.all(Gsp.sp4),
              child: GmwfEmptyState(illustration: GEmptyIllustrationKind.activity, title: 'Nothing logged yet', compact: true),
            )
          : Column(children: [
              for (final (i, l) in lines.indexed)
                Container(
                  decoration: BoxDecoration(border: i == 0 ? null : Border(top: BorderSide(color: c.border))),
                  padding: const EdgeInsets.symmetric(horizontal: Gsp.sp4, vertical: Gsp.sp2),
                  child: Row(children: [
                    SizedBox(width: 64, child: Text(l.timestamp, style: GFonts.mono(size: 12, color: c.textSecondary))),
                    OfficeErpChip(serverLogTypeLabel(l.type), color: serverLogTypeColor(context, l.type)),
                    const SizedBox(width: Gsp.sp3),
                    Expanded(child: Text(l.detail, style: GText.body2(c.textPrimary), maxLines: 1, overflow: TextOverflow.ellipsis)),
                  ]),
                ),
            ]),
    );
  }

  Widget _tools(BuildContext context) {
    final c = context.comfort;
    Widget tool(IconData icon, String title, String text, String button, VoidCallback onPressed) => Expanded(
          child: Padding(
            padding: const EdgeInsets.all(Gsp.sp4),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              GModuleTile(icon: icon, size: 32),
              const SizedBox(width: Gsp.sp3),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(title, style: GText.body2Bold(c.textPrimary)),
                  const SizedBox(height: 2),
                  Text(text, style: GText.caption(c.textMuted)),
                  const SizedBox(height: Gsp.sp2),
                  OutlinedButton(onPressed: onPressed, child: Text(button)),
                ]),
              ),
            ]),
          ),
        );
    return OfficeErpCard(
      title: 'Maintenance',
      subtitle: 'Safe to run while desks are working',
      expand: false,
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        tool(GIcons.maintenance, 'Repair data', 'Removes repeated upload items, fixes old prescriptions and CNICs, and compacts storage.',
            'Repair data…', onRepair),
        tool(GIcons.chart, 'Speed test', 'Sends test messages to the desks to see how fast this server answers.', 'Run speed test…', onSpeedTest),
      ]),
    );
  }
}
