// lib/widgets/server_screen/server_overview_view.dart
//
// Server screen › Overview (redesign 2026-12-09, round 4). One page:
//   stat strip (desks, staff, waiting to upload, last upload, cloud limit, LAN traffic) ·
//   Server card (running / stopped, address, branch, a labelled Start / Stop button and the
//   upload / desk / maintenance actions) · This PC card (three meters + the load chart) ·
//   desks right now · latest activity.
// Everything the old server screen showed (before the DashboardFrame move) is here again;
// the upload queue count came back as a stat (the top bar does not show it). Office ERP kit
// + gmwf_ui only; colours from the user's theme.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gmwf/design/components/app_toast.dart' as toast; // the app's notifications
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

/// Points, time labels and hover labels of the This PC chart (pure, tested).
class ServerLoadSeries {
  const ServerLoadSeries(this.points, this.labels, this.hoverLabels);

  final List<ServerTelemetryPoint> points;

  /// One per point; '' = no label. Never the same text twice.
  final List<String> labels;
  final List<String> hoverLabels;

  /// The last [window] of readings, at most [maxPoints] of them (evenly picked, newest kept),
  /// with about [ticks] time labels. Seconds are shown while the span is under 10 minutes.
  static ServerLoadSeries of(
    List<ServerTelemetryPoint> all, {
    Duration window = const Duration(minutes: 15),
    int maxPoints = 90,
    int ticks = 5,
  }) {
    if (all.isEmpty) return const ServerLoadSeries([], [], []);
    final from = all.last.timestamp.subtract(window);
    final recent = [for (final p in all) if (!p.timestamp.isBefore(from)) p];
    final pts = recent.length <= maxPoints
        ? recent
        : [for (var i = 0; i < maxPoints; i++) recent[(i * (recent.length - 1) / (maxPoints - 1)).round()]];
    final span = pts.last.timestamp.difference(pts.first.timestamp);
    final tickFmt = DateFormat(span < const Duration(minutes: 10) ? 'HH:mm:ss' : 'HH:mm');
    final hoverFmt = DateFormat('HH:mm:ss');
    final labels = List.filled(pts.length, '');
    final n = pts.length;
    final t = n < ticks ? n : ticks;
    var last = '';
    for (var k = 0; k < t; k++) {
      final i = t == 1 ? n - 1 : (k * (n - 1) / (t - 1)).round();
      final s = tickFmt.format(pts[i].timestamp);
      if (s == last) continue;
      labels[i] = s;
      last = s;
    }
    return ServerLoadSeries(pts, labels, [for (final p in pts) hoverFmt.format(p.timestamp)]);
  }
}

class ServerOverviewView extends StatelessWidget {
  const ServerOverviewView({
    super.key,
    required this.isRunning,
    required this.address,
    required this.branchLabel,
    required this.load,
    required this.lanThroughput,
    required this.telemetry,
    required this.devices,
    required this.staffCount,
    required this.queueSize,
    required this.rawLogs,
    required this.firewallMissing,
    required this.onFixFirewall,
    required this.onSeeDesks,
    required this.onSeeLog,
    required this.onRepair,
    required this.onSpeedTest,
    required this.onStartServer,
    required this.onStopServer,
    required this.onOpenQueue,
    required this.onSendNow,
    required this.onCheckDesks,
    this.isSyncing = false,
    this.isCatchingUp = false,
  });

  final bool isRunning;

  /// "ip:port" desks connect to.
  final String address;
  final String branchLabel;
  final ServerPcLoad load;
  final String lanThroughput;
  final List<ServerTelemetryPoint> telemetry;
  final List<ServerDeskItem> devices;
  final int staffCount;
  final int queueSize;
  final List<String> rawLogs;
  final bool firewallMissing;
  final VoidCallback onFixFirewall;
  final VoidCallback onSeeDesks;
  final VoidCallback onSeeLog;
  final VoidCallback onRepair;
  final VoidCallback onSpeedTest;

  /// Null while running.
  final VoidCallback? onStartServer;

  /// Null while stopped.
  final VoidCallback? onStopServer;
  final VoidCallback onOpenQueue;

  /// Null = offline.
  final VoidCallback? onSendNow;

  /// Null = server stopped.
  final VoidCallback? onCheckDesks;
  final bool isSyncing;
  final bool isCatchingUp;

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

  static String _loadWord(double v) {
    if (v >= 0.9) return 'Nearly full';
    if (v >= 0.75) return 'Busy';
    return 'Fine';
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
              label: 'Waiting to upload',
              value: '$queueSize',
              caption: queueSize == 0 ? 'all sent' : 'open the queue',
              color: queueSize == 0 ? c.success : (queueSize > 500 ? c.warning : null),
              icon: GIcons.queue,
              onTap: onOpenQueue,
            ),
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
            // One full-width strip, then This PC: side by side the two cards never had the
            // same height and left an empty block (user, 2026-12-09).
            _server(context),
            const SizedBox(height: Gsp.sp4),
            _thisPc(context, health.lastStall),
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

  /// Small icon tile used in the card headings of this page.
  static Widget _iconTile(GComfortColors c, IconData icon, Color tone) => Container(
        width: 36,
        height: 36,
        decoration: BoxDecoration(color: tone.withValues(alpha: 0.12), borderRadius: Gr.button),
        alignment: Alignment.center,
        child: Icon(icon, size: 18, color: tone),
      );

  /// Server card: state, address, branch, Start / Stop (user, 2026-12-09: "where is the
  /// stop server button now?" — it was only inside the top-bar pill's menu), then the
  /// upload / desk actions and the maintenance tools.
  Widget _server(BuildContext context) {
    final c = context.comfort;
    final tone = isRunning ? c.success : c.warning;

    Widget fact(IconData icon, String label, Widget value) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(children: [
            Icon(icon, size: 16, color: c.textMuted),
            const SizedBox(width: Gsp.sp2),
            SizedBox(width: 76, child: Text(label, style: GText.caption(c.textMuted))),
            Expanded(child: value),
          ]),
        );

    // Full width = one button per line (the narrow card beside This PC); otherwise the
    // buttons keep their own size and sit in one row.
    Widget action(IconData icon, String label, VoidCallback? onTap, {String? hint, required bool full}) => Tooltip(
          message: hint ?? '',
          child: OutlinedButton.icon(
            onPressed: onTap,
            style: OutlinedButton.styleFrom(
              alignment: full ? AlignmentDirectional.centerStart : null,
              minimumSize: full ? const Size.fromHeight(38) : const Size(0, 38),
            ),
            icon: Icon(icon, size: 16),
            label: Text(label),
          ),
        );

    Widget power(bool full) => isRunning
        ? FilledButton.icon(
            onPressed: onStopServer,
            style: FilledButton.styleFrom(
              backgroundColor: c.danger,
              foregroundColor: c.onBrand,
              minimumSize: full ? const Size.fromHeight(42) : const Size(0, 42),
            ),
            icon: const Icon(GIcons.pause, size: 18),
            label: const Text('Stop server'),
          )
        : FilledButton.icon(
            onPressed: onStartServer,
            style: FilledButton.styleFrom(minimumSize: full ? const Size.fromHeight(42) : const Size(0, 42)),
            icon: const Icon(GIcons.play, size: 18),
            label: const Text('Start server'),
          );

    List<Widget> actions(bool full) => [
          action(GIcons.upload, isSyncing ? 'Sending uploads…' : 'Send uploads now', isSyncing ? null : onSendNow,
              hint: onSendNow == null ? 'No internet on this PC' : null, full: full),
          action(GIcons.sync, isCatchingUp ? 'Checking desks…' : 'Check desks', isCatchingUp ? null : onCheckDesks,
              hint: onCheckDesks == null ? 'Start the server first' : null, full: full),
          action(GIcons.queue, queueSize > 0 ? 'Upload queue ($queueSize)' : 'Upload queue', onOpenQueue, full: full),
        ];

    final tools = [
      TextButton.icon(onPressed: onRepair, icon: const Icon(GIcons.maintenance, size: 16), label: const Text('Repair data…')),
      TextButton.icon(onPressed: onSpeedTest, icon: const Icon(GIcons.chart, size: 16), label: const Text('Speed test…')),
    ];

    final heading = Row(mainAxisSize: MainAxisSize.min, children: [
      _iconTile(c, GIcons.server, tone),
      const SizedBox(width: Gsp.sp3),
      Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        Text('This server', style: GText.body1Bold(c.textPrimary)),
        Row(mainAxisSize: MainAxisSize.min, children: [
          Container(width: 8, height: 8, decoration: BoxDecoration(color: tone, shape: BoxShape.circle)),
          const SizedBox(width: 6),
          Text(isRunning ? 'Running' : 'Stopped', style: GText.label(tone)),
        ]),
      ]),
    ]);

    final copy = IconButton(
      tooltip: 'Copy address',
      visualDensity: VisualDensity.compact,
      iconSize: 16,
      onPressed: () {
        Clipboard.setData(ClipboardData(text: address));
        toast.AppToast.fromSnackBar(SnackBar(content: Text('Server address $address copied'), duration: const Duration(seconds: 2)));
      },
      icon: Icon(GIcons.copy, color: c.textSecondary),
    );
    final addressText = Text(address, style: GFonts.mono(size: 13, color: c.textPrimary), overflow: TextOverflow.ellipsis);

    // Inline fact for the wide strip: small label above the value.
    Widget inline(IconData icon, String label, Widget value) => Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 16, color: c.textMuted),
          const SizedBox(width: Gsp.sp2),
          Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text(label, style: GText.caption(c.textMuted)),
            value,
          ]),
        ]);

    return OfficeErpCard(
      expand: false,
      padding: const EdgeInsets.all(Gsp.sp4),
      child: LayoutBuilder(
        builder: (context, box) {
          if (box.maxWidth < 560) {
            // Phones / very narrow windows: one item per line.
            return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              heading,
              const SizedBox(height: Gsp.sp3),
              fact(GIcons.network, 'Address', Row(children: [Flexible(child: addressText), copy])),
              fact(GIcons.location, 'Location',
                  Text(branchLabel, style: GText.body2(c.textPrimary), maxLines: 1, overflow: TextOverflow.ellipsis)),
              fact(GIcons.desktop, 'Desks linked', Text('${devices.length}', style: GText.body2(c.textPrimary))),
              const SizedBox(height: Gsp.sp3),
              power(true),
              for (final a in actions(true)) ...[const SizedBox(height: Gsp.sp2), a],
              const SizedBox(height: Gsp.sp3),
              Row(children: [for (final t in tools) Expanded(child: t)]),
            ]);
          }
          // Wide: a strip. Line 1 = state + facts, line 2 = the buttons. No empty blocks.
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Wrap(spacing: Gsp.sp6, runSpacing: Gsp.sp3, crossAxisAlignment: WrapCrossAlignment.center, children: [
              heading,
              inline(GIcons.network, 'Address', Row(mainAxisSize: MainAxisSize.min, children: [addressText, copy])),
              inline(GIcons.location, 'Location', Text(branchLabel, style: GText.body2Bold(c.textPrimary))),
              inline(GIcons.desktop, 'Desks linked', Text('${devices.length}', style: GText.body2Bold(c.textPrimary))),
            ]),
            const SizedBox(height: Gsp.sp3),
            Divider(height: 1, color: c.border),
            const SizedBox(height: Gsp.sp3),
            Wrap(spacing: Gsp.sp2, runSpacing: Gsp.sp2, crossAxisAlignment: WrapCrossAlignment.center, children: [
              power(false),
              ...actions(false),
              ...tools,
            ]),
          ]);
        },
      ),
    );
  }

  /// This PC: three meter tiles side by side (stacked when narrow), the load chart under
  /// them, and a foot line with what the colours mean, GMWF's own memory and the last freeze.
  Widget _thisPc(BuildContext context, String? lastStall) {
    final c = context.comfort;
    final l = load;
    final drive = l.diskDrive.isNotEmpty ? l.diskDrive : 'C:';

    Widget tile(String label, IconData icon, bool known, double v, String detail) {
      final tone = known ? _loadColor(c, v) : c.textMuted;
      return Container(
        padding: const EdgeInsets.all(Gsp.sp3),
        decoration: BoxDecoration(
          color: c.surfaceSunken.withValues(alpha: 0.5),
          borderRadius: Gr.button,
          border: Border.all(color: c.border),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            _iconTile(c, icon, tone),
            const SizedBox(width: Gsp.sp3),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(label, style: GText.caption(c.textSecondary), maxLines: 1, overflow: TextOverflow.ellipsis),
                Text(known ? _pct(v) : '…', style: GText.h3(c.textPrimary)),
              ]),
            ),
            if (known) OfficeErpChip(_loadWord(v), color: tone),
          ]),
          const SizedBox(height: Gsp.sp3),
          ClipRRect(
            borderRadius: Gr.badge,
            child: LinearProgressIndicator(value: known ? v.clamp(0.0, 1.0) : null, minHeight: 6, color: tone, backgroundColor: c.surfaceSunken),
          ),
          const SizedBox(height: 6),
          Text(detail, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.caption(c.textMuted)),
        ]),
      );
    }

    final tiles = [
      tile('Processor', GIcons.cpu, l.cpuKnown, l.cpuPercent, l.cpuKnown ? 'Measured live · ${l.cpuStatus.toLowerCase()} load' : 'Measuring…'),
      tile('Memory', GIcons.ram, l.ramKnown, l.ramPercent,
          l.ramKnown ? '${l.usedRamGb.toStringAsFixed(1)} of ${l.totalRamGb.toStringAsFixed(1)} GB used' : 'Measuring…'),
      tile('Disk $drive', GIcons.disk, l.diskKnown, l.diskPercent,
          l.diskKnown ? '${l.usedDiskGb.toStringAsFixed(0)} of ${l.totalDiskGb.toStringAsFixed(0)} GB used' : 'Measuring…'),
    ];

    Widget dot(Color color, String text) => Row(mainAxisSize: MainAxisSize.min, children: [
          Container(width: 8, height: 8, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
          const SizedBox(width: 6),
          Text(text, style: GText.caption(c.textMuted)),
        ]);

    return OfficeErpCard(
      title: 'This PC',
      subtitle: 'Processor, memory and disk of the server PC',
      expand: false,
      padding: const EdgeInsets.all(Gsp.sp4),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        LayoutBuilder(
          builder: (context, box) => box.maxWidth >= 640
              ? IntrinsicHeight(
                  child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    for (final (i, t) in tiles.indexed) ...[
                      if (i > 0) const SizedBox(width: Gsp.sp3),
                      Expanded(child: t),
                    ],
                  ]),
                )
              : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  for (final (i, t) in tiles.indexed) ...[if (i > 0) const SizedBox(height: Gsp.sp3), t],
                ]),
        ),
        const SizedBox(height: Gsp.sp4),
        Row(children: [
          Expanded(child: Text('Processor and memory', style: GText.body2Bold(c.textPrimary))),
          Text('Last 15 minutes · a reading every 10 seconds', style: GText.caption(c.textMuted)),
        ]),
        const SizedBox(height: Gsp.sp2),
        ServerLoadChart(telemetry: telemetry, cpuNow: l.cpuKnown ? l.cpuPercent : null, ramNow: l.ramKnown ? l.ramPercent : null),
        const SizedBox(height: Gsp.sp3),
        Divider(height: 1, color: c.border),
        const SizedBox(height: Gsp.sp3),
        Wrap(spacing: Gsp.sp4, runSpacing: Gsp.sp2, crossAxisAlignment: WrapCrossAlignment.center, children: [
          dot(c.success, 'Fine'),
          dot(c.warning, 'Busy (75 %+)'),
          dot(c.danger, 'Nearly full (90 %+)'),
          Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(GIcons.ram, size: 14, color: c.textMuted),
            const SizedBox(width: 6),
            Text('GMWF uses ${l.appProcessRamMb.toStringAsFixed(0)} MB', style: GText.caption(c.textMuted)),
          ]),
          Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(GIcons.time, size: 14, color: c.textMuted),
            const SizedBox(width: 6),
            Text('Last screen freeze: ${lastStall ?? 'none logged'}', style: GText.caption(c.textMuted)),
          ]),
        ]),
      ]),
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
                  Text(
                    [
                      d.role.toUpperCase(),
                      d.ipAddress,
                      if (d.osName.isNotEmpty) d.osName,
                      if (d.appVersion.isNotEmpty) 'v${d.appVersion.replaceFirst(RegExp('^v'), '')}',
                      if (d.messagesCount > 0) '${d.messagesCount} messages',
                    ].join(' · '),
                    style: GText.caption(c.textMuted),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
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

/// The processor / memory chart of the server screen: the app's own [GLineChart] with
/// many readings, small dots, a fixed 0–100 % scale and distinct time labels (user,
/// 2026-12-09: the 5-point chart with "13:57 … 13:57" looked bad). Use this wherever the
/// server screen shows load over time.
class ServerLoadChart extends StatelessWidget {
  const ServerLoadChart({super.key, required this.telemetry, this.cpuNow, this.ramNow, this.height = 210});

  final List<ServerTelemetryPoint> telemetry;
  final double? cpuNow;
  final double? ramNow;
  final double height;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final s = ServerLoadSeries.of(telemetry);
    if (s.points.length < 2) {
      return SizedBox(
        height: height,
        child: Center(child: Text('The chart fills in over the next minute.', style: GText.caption(c.textMuted))),
      );
    }
    String pct(double? v) => v == null ? '' : '${(v * 100).round()}%';
    return GLineChart(
      height: height,
      maxY: 100,
      markerRadius: 2.4,
      verticalGrid: false,
      format: (v) => '${v.round()}%',
      series: [
        GSeries('Processor', [for (final p in s.points) p.cpuPercent * 100], color: c.chart1),
        GSeries('Memory', [for (final p in s.points) p.ramPercent * 100], color: c.chart2),
      ],
      xLabels: s.labels,
      hoverLabels: s.hoverLabels,
      legendValues: [pct(cpuNow ?? s.points.last.cpuPercent), pct(ramNow ?? s.points.last.ramPercent)],
    );
  }
}
