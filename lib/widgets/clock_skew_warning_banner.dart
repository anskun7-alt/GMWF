// lib/widgets/clock_skew_warning_banner.dart

import 'package:flutter/material.dart';
import 'package:gmwf/design/tokens/soft_palette.dart';
import 'package:gmwf/design/tokens/comfort_colors.dart';
import 'package:gmwf/design/components/app_toast.dart';
import 'package:intl/intl.dart';
import 'package:gmwf/services/camp_session_service.dart';

class ClockSkewWarningBanner extends StatefulWidget {
  final String? branchId;
  const ClockSkewWarningBanner({super.key, this.branchId});

  @override
  State<ClockSkewWarningBanner> createState() => _ClockSkewWarningBannerState();
}

class _ClockSkewWarningBannerState extends State<ClockSkewWarningBanner> {
  bool _dismissed = false;
  static bool _isDialogActive = false;

  void _showDetailsDialog(BuildContext context, ClockSkewInfo info) {
    if (_isDialogActive) return;
    _isDialogActive = true;

    final localTimeStr = DateFormat('hh:mm:ss a (dd MMM yyyy)').format(info.localTime);
    final serverTimeStr = DateFormat('hh:mm:ss a (dd MMM yyyy)').format(info.authoritativeTime);

    showDialog(
      context: context,
      barrierDismissible: true,
      builder: (ctx) {
        final c = ctx.comfort;
        return AlertDialog(
          title: Row(
            children: [
              Container(
                width: 32,
                height: 32,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: c.danger.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(Icons.warning_amber_rounded, color: c.danger, size: 18),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Incorrect Clock / Shift Detected'),
                    const SizedBox(height: 2),
                    Text(
                      'Please verify your Windows date and time',
                      style: TextStyle(fontSize: 12, color: c.textSecondary, fontWeight: FontWeight.w500),
                    ),
                  ],
                ),
              ),
            ],
          ),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Your computer\'s system clock does not match the real internet/server time. '
                    'This causes tokens to be assigned to the wrong shift (e.g. morning instead of evening). '
                    'The app has automatically calibrated internal timestamps, but you can also re-align existing tokens below.',
                    style: TextStyle(fontSize: 13.5, height: 1.45, color: c.textSecondary),
                  ),
                  const SizedBox(height: 16),
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: c.surfaceSunken,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: c.border),
                    ),
                    child: Column(
                      children: [
                        _infoRow(ctx, Icons.computer_rounded, 'Computer local clock:', localTimeStr, c.danger, isBold: true),
                        const Divider(height: 18),
                        _infoRow(ctx, Icons.public_rounded, 'Internet time:', serverTimeStr, c.success, isBold: true),
                        const Divider(height: 18),
                        _infoRow(ctx, Icons.timer_outlined, 'Clock drift:', info.formattedOffset, c.warning),
                        const Divider(height: 18),
                        _infoRow(ctx, Icons.schedule_rounded, 'Active shift:', '${info.authoritativeSession.toUpperCase()} SHIFT', c.brand, isBold: true),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: c.info.withValues(alpha: 0.10),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: c.info.withValues(alpha: 0.35)),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.lightbulb_outline_rounded, color: c.info, size: 18),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Tip: Set your Windows Time to "Set time automatically" in Windows Settings so your PC clock stays accurate.',
                            style: TextStyle(fontSize: 11.5, color: c.textSecondary),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          actionsOverflowButtonSpacing: 8,
          actions: [
            TextButton(
              onPressed: () {
                Navigator.pop(ctx);
                setState(() => _dismissed = true);
              },
              child: const Text('Dismiss'),
            ),
            if (widget.branchId != null && widget.branchId!.isNotEmpty) ...[
              TextButton.icon(
                onPressed: () async {
                  final count = await CampSessionService.restoreRealignedTokens(
                    branchId: widget.branchId!,
                  );
                  if (ctx.mounted) {
                    Navigator.pop(ctx);
                    AppToast.showSnackBar(context,
                      SnackBar(
                        content: Text('🔄 Successfully restored $count token(s) back to original dates!'),
                        backgroundColor: SoftPalette.sky500,
                        duration: const Duration(seconds: 4),
                      ),
                    );
                  }
                },
                icon: const Icon(Icons.history_rounded, size: 16),
                label: const Text('Undo / Restore Original Dates'),
                style: TextButton.styleFrom(foregroundColor: c.danger),
              ),
            ],
            OutlinedButton.icon(
              onPressed: () async {
                final syncTime = await CampSessionService.syncInternetTime();
                if (ctx.mounted) {
                  Navigator.pop(ctx);
                  if (syncTime != null) {
                    AppToast.showSnackBar(context,
                      SnackBar(
                        content: Text('🌐 Internet Date & Time synced: ${DateFormat('hh:mm:ss a (dd MMM yyyy)').format(syncTime)}'),
                        backgroundColor: SoftPalette.teal600,
                      ),
                    );
                  } else {
                    CampSessionService.checkClockSkew();
                  }
                }
              },
              icon: const Icon(Icons.sync_rounded, size: 16),
              label: const Text('Sync Internet Time'),
            ),
            if (widget.branchId != null && widget.branchId!.isNotEmpty)
              FilledButton.icon(
                onPressed: () async {
                  final count = await CampSessionService.realignOrphanedTokens(
                    branchId: widget.branchId!,
                    includeCompleted: true,
                  );
                  if (ctx.mounted) {
                    Navigator.pop(ctx);
                    AppToast.showSnackBar(context,
                      SnackBar(
                        content: Text('✅ Successfully aligned $count token(s) into current active shift!'),
                        backgroundColor: SoftPalette.emerald500,
                        duration: const Duration(seconds: 3),
                      ),
                    );
                  }
                },
                icon: const Icon(Icons.auto_fix_high_rounded, size: 16),
                label: const Text('Realign Tokens to Active Shift'),
              ),
          ],
        );
      },
    ).whenComplete(() => _isDialogActive = false);
  }

  Widget _infoRow(BuildContext ctx, IconData icon, String label, String value, Color valueColor, {bool isBold = false}) {
    final c = ctx.comfort;
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Icon(icon, size: 16, color: c.textMuted),
        const SizedBox(width: 6),
        Text(label, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: c.textSecondary)),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            value,
            textAlign: TextAlign.end,
            style: TextStyle(
              fontSize: 13,
              fontWeight: isBold ? FontWeight.w800 : FontWeight.w700,
              color: valueColor,
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_dismissed) return const SizedBox.shrink();

    return ValueListenableBuilder<ClockSkewInfo?>(
      valueListenable: CampSessionService.clockSkewNotifier,
      builder: (context, info, _) {
        if (info == null || !info.isSignificantDrift) {
          return const SizedBox.shrink();
        }

        final localFmt = DateFormat('hh:mm a').format(info.localTime);
        final serverFmt = DateFormat('hh:mm a').format(info.authoritativeTime);
        final shiftName = info.authoritativeSession.toUpperCase();

        return Container(
          width: double.infinity,
          margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          decoration: BoxDecoration(
            color: context.adapt(SoftPalette.yellow50m),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: context.adapt(SoftPalette.amber300), width: 1.2),
            boxShadow: const [
              BoxShadow(color: SoftPalette.orange400A8, blurRadius: 8, offset: Offset(0, 2)),
            ],
          ),
          child: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: context.adapt(SoftPalette.amber300).withValues(alpha: 0.15),
                  shape: BoxShape.circle,
                ),
                child: Icon(Icons.access_time_filled_rounded, color: context.adapt(SoftPalette.orange400), size: 20),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Text(
                          'System Clock Drift Detected (Auto-Corrected)',
                          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: context.adapt(SoftPalette.orange600)),
                        ),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: SoftPalette.teal600,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            '$shiftName SHIFT ACTIVE',
                            style: const TextStyle(color: SoftPalette.gray50, fontSize: 10, fontWeight: FontWeight.bold),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'PC time is $localFmt (${info.formattedOffset}). App is automatically calibrated to true server time: $serverFmt.',
                      style: TextStyle(fontSize: 12, color: context.adapt(SoftPalette.orange350)),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              TextButton(
                onPressed: () => _showDetailsDialog(context, info),
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  foregroundColor: context.adapt(SoftPalette.orange600),
                ),
                child: const Text('Details', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
              ),
              IconButton(
                icon: Icon(Icons.close, size: 16, color: context.adapt(SoftPalette.orange500)),
                onPressed: () => setState(() => _dismissed = true),
                tooltip: 'Dismiss',
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
              ),
            ],
          ),
        );
      },
    );
  }
}
