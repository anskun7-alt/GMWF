import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'nexus_colors.dart';
import 'nexus_metric_card.dart';
import 'nexus_performance_chart.dart';
import 'nexus_devices_table.dart';
import 'nexus_activity_stream.dart';

// ─────────────────────────────────────────────────────────────────────────────
// 1. Overview Dashboard View
// ─────────────────────────────────────────────────────────────────────────────
class NexusOverviewView extends StatelessWidget {
  final int totalDevices;
  final int onlineDevices;
  final int activeUsers;
  final String branchDisplay;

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

  final String lanThroughput;
  final List<NexusTelemetryPoint> telemetryHistory;
  final List<NexusDeviceItem> devices;
  final List<String> rawLogs;

  final VoidCallback? onRefresh;
  final VoidCallback? onViewAllDevices;
  final VoidCallback? onViewAllLogs;

  final bool firewallMissing;
  final VoidCallback? onFixFirewall;
  final VoidCallback? onTriggerCatchUp;
  final VoidCallback? onRepairDatabase;
  final VoidCallback? onStressTest;
  final VoidCallback? onOpenQueueDialog;
  final int queuedSyncCount;

  const NexusOverviewView({
    super.key,
    required this.totalDevices,
    required this.onlineDevices,
    required this.activeUsers,
    required this.branchDisplay,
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
    required this.lanThroughput,
    required this.telemetryHistory,
    required this.devices,
    required this.rawLogs,
    this.onRefresh,
    this.onViewAllDevices,
    this.onViewAllLogs,
    this.firewallMissing = false,
    this.onFixFirewall,
    this.onTriggerCatchUp,
    this.onRepairDatabase,
    this.onStressTest,
    this.onOpenQueueDialog,
    this.queuedSyncCount = 0,
  });

  (String, String) _splitLanMetric(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return ('Active', 'Local LAN gateway • Port 53281');
    for (final sep in ['·', '•', ' - ']) {
      if (trimmed.contains(sep)) {
        final parts = trimmed.split(sep).map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
        if (parts.length >= 2) {
          return (parts.first, '${parts.sublist(1).join(' · ')} • Port 53281');
        }
      }
    }
    return (trimmed, 'Local LAN gateway • Port 53281');
  }

  @override
  Widget build(BuildContext context) {
    final (lanPrimary, lanSecondary) = _splitLanMetric(lanThroughput);

    return SingleChildScrollView(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // ── Page Header + Compact Maintenance Actions ──────────────────
          Wrap(
            spacing: 16,
            runSpacing: 12,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'Server Overview',
                        style: GoogleFonts.inter(
                          fontSize: 20,
                          fontWeight: FontWeight.w700,
                          color: NexusColors.textMain,
                          letterSpacing: -0.4,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: NexusColors.successMuted,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 6,
                              height: 6,
                              decoration: BoxDecoration(
                                color: NexusColors.success,
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 5),
                            Text(
                              'Live',
                              style: GoogleFonts.inter(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w600,
                                color: NexusColors.success,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'Monitor infrastructure health, connected desks, and cloud sync in real time.',
                    style: GoogleFonts.inter(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w400,
                      color: NexusColors.textSecondary,
                    ),
                  ),
                ],
              ),

              // Compact Maintenance Tools (non-duplicated with top bar)
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (onRepairDatabase != null)
                    _CompactToolButton(
                      icon: Icons.healing_rounded,
                      label: 'Repair & Deduplicate',
                      iconColor: NexusColors.success,
                      onTap: onRepairDatabase,
                    ),
                  if (onStressTest != null)
                    _CompactToolButton(
                      icon: Icons.bolt_rounded,
                      label: 'Benchmark',
                      iconColor: NexusColors.warning,
                      onTap: onStressTest,
                    ),
                  // The outbox opens from the top bar and from the "Sync Outbox" card
                  // below; a third button here was a repeat.
                ],
              ),
            ],
          ),
          const SizedBox(height: 18),

          // ── Critical Operational Alert: Firewall Missing Rule ─────────
          if (firewallMissing) ...[
            Container(
              margin: const EdgeInsets.only(bottom: 16),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              decoration: BoxDecoration(
                color: NexusColors.warningMuted,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: NexusColors.warningBorder),
              ),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(9),
                    decoration: BoxDecoration(
                      color: NexusColors.warning.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(Icons.shield_outlined, color: NexusColors.warning, size: 20),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Windows Firewall is blocking port 53281',
                          style: GoogleFonts.inter(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: NexusColors.textMain,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Other PCs on this network cannot connect until the port is allowed. '
                          'Click the button and choose "Yes" on the Windows permission prompt.',
                          style: GoogleFonts.inter(
                            fontSize: 12,
                            color: NexusColors.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  ElevatedButton.icon(
                    onPressed: onFixFirewall,
                    icon: const Icon(Icons.auto_fix_high_rounded, size: 14),
                    label: Text(
                      'Fix Firewall',
                      style: GoogleFonts.inter(fontSize: 12, fontWeight: FontWeight.w700),
                    ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: NexusColors.warning,
                      foregroundColor: NexusColors.onWarning,
                      elevation: 0,
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                    ),
                  ),
                ],
              ),
            ),
          ],

          // ── 4 Overview Metric Cards (Zero duplication with telemetry below) ──
          LayoutBuilder(
            builder: (context, constraints) {
              final isDesktop = constraints.maxWidth >= 900;
              final isTablet = constraints.maxWidth >= 550 && !isDesktop;

              final cards = [
                NexusMetricCard(
                  label: 'Connected Devices',
                  value: totalDevices.toString(),
                  subtext: '$onlineDevices online on local LAN',
                  icon: Icons.devices_rounded,
                  iconColor: NexusColors.primary,
                  iconBgColor: NexusColors.primaryMuted,
                  trendText: onlineDevices > 0 ? '$onlineDevices active' : null,
                  isTrendPositive: onlineDevices > 0,
                  onTap: onViewAllDevices,
                ),
                NexusMetricCard(
                  label: 'Active Users',
                  value: activeUsers.toString(),
                  subtext: 'Staff logged in across $branchDisplay',
                  icon: Icons.people_outline_rounded,
                  iconColor: NexusColors.success,
                  iconBgColor: NexusColors.successMuted,
                ),
                NexusMetricCard(
                  label: 'Sync Outbox',
                  value: queuedSyncCount.toString(),
                  subtext: queuedSyncCount > 0
                      ? 'Pending records waiting for cloud sync'
                      : 'All records synced to cloud',
                  icon: queuedSyncCount > 0 ? Icons.pending_actions_rounded : Icons.cloud_done_rounded,
                  iconColor: queuedSyncCount > 0 ? NexusColors.warning : NexusColors.success,
                  iconBgColor: queuedSyncCount > 0 ? NexusColors.warningMuted : NexusColors.successMuted,
                  trendText: queuedSyncCount > 0 ? 'Inspect' : 'Up to date',
                  isTrendPositive: queuedSyncCount == 0,
                  highlightAccent: queuedSyncCount > 0,
                  onTap: onOpenQueueDialog,
                ),
                NexusMetricCard(
                  label: 'LAN Throughput',
                  value: lanPrimary,
                  subtext: lanSecondary,
                  icon: Icons.wifi_tethering_rounded,
                  iconColor: NexusColors.networkAccent,
                  iconBgColor: NexusColors.networkAccent.withValues(alpha: 0.12),
                ),
              ];

              if (isDesktop) {
                return Row(
                  children: [
                    for (var i = 0; i < cards.length; i++) ...[
                      if (i > 0) const SizedBox(width: 14),
                      Expanded(child: cards[i]),
                    ],
                  ],
                );
              } else if (isTablet) {
                return Column(
                  children: [
                    Row(
                      children: [
                        Expanded(child: cards[0]),
                        const SizedBox(width: 12),
                        Expanded(child: cards[1]),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(child: cards[2]),
                        const SizedBox(width: 12),
                        Expanded(child: cards[3]),
                      ],
                    ),
                  ],
                );
              } else {
                return Column(
                  children: [
                    for (var i = 0; i < cards.length; i++) ...[
                      if (i > 0) const SizedBox(height: 10),
                      cards[i],
                    ],
                  ],
                );
              }
            },
          ),
          const SizedBox(height: 16),

          // ── Server performance (live CPU / RAM history). The CPU / RAM / disk /
          // network cards that sat beside it repeated Observability › Resource
          // monitoring (and the LAN card above), so they were removed.
          NexusPerformanceChart(
            telemetryHistory: telemetryHistory,
            currentCpu: cpuPercent,
            currentRam: ramPercent,
          ),
          const SizedBox(height: 16),

          // ── Connected Devices Section ──────────────────────────────────
          NexusDevicesTable(
            devices: devices,
            onViewAll: onViewAllDevices,
          ),
          const SizedBox(height: 16),

          // ── System Activity and Logs Preview ───────────────────────────
          NexusActivityStream(
            rawLogs: rawLogs,
            onViewAllLogs: onViewAllLogs,
            maxItems: 6,
          ),
          const SizedBox(height: 24),
        ],
      ),
    );
  }
}

class _CompactToolButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color iconColor;
  final VoidCallback? onTap;

  const _CompactToolButton({
    required this.icon,
    required this.label,
    required this.iconColor,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        height: 32,
        padding: const EdgeInsets.symmetric(horizontal: 11),
        decoration: BoxDecoration(
          color: NexusColors.cardBg,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: NexusColors.cardBorder,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 14, color: iconColor),
            const SizedBox(width: 6),
            Text(
              label,
              style: GoogleFonts.inter(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: NexusColors.textMain,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
