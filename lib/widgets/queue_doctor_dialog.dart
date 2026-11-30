import 'package:gmwf/utils/debounced_box_listenable.dart';
import 'dart:async';
import 'package:gmwf/design/tokens/soft_palette.dart';
import 'package:gmwf/design/tokens/comfort_colors.dart';
import 'package:flutter/material.dart';
import 'package:gmwf/design/components/app_toast.dart';
import 'package:hive_flutter/hive_flutter.dart';
import '../services/local_storage_service.dart';
import '../services/queue_self_healing_service.dart';
import '../services/sync_service.dart';
import '../services/hidden_force_uploader.dart';

class QueueDoctorDialog extends StatefulWidget {
  const QueueDoctorDialog({super.key});

  static Future<void> show(BuildContext context) {
    return showDialog(
      context: context,
      barrierDismissible: true,
      builder: (_) => const QueueDoctorDialog(),
    );
  }

  @override
  State<QueueDoctorDialog> createState() => _QueueDoctorDialogState();
}

class _QueueDoctorDialogState extends State<QueueDoctorDialog> {
  bool _isHealing = false;
  QueueHealingReport? _lastReport;

  Map<String, int> _getTypeCounts() {
    final counts = <String, int>{};
    if (Hive.isBoxOpen(LocalStorageService.syncBox)) {
      final box = Hive.box(LocalStorageService.syncBox);
      for (final key in box.keys) {
        final val = box.get(key);
        if (val is Map) {
          final type = (val['type'] ?? 'unknown').toString();
          counts[type] = (counts[type] ?? 0) + 1;
        }
      }
    }
    return counts;
  }

  String _healingProgressMessage = '';

  Future<void> _runHealing() async {
    setState(() {
      _isHealing = true;
      _healingProgressMessage = 'Diagnosing & auto-repairing queued records...';
    });
    try {
      final initialCount = Hive.isBoxOpen(LocalStorageService.syncBox)
          ? Hive.box(LocalStorageService.syncBox).length
          : 0;

      await LocalStorageService.healLegacyHistoricalData(force: true);
      final report = await QueueSelfHealingService().healEntireQueue();

      if (mounted) {
        setState(() => _healingProgressMessage = 'Uploading backlog to Cloud Firestore...');
      }

      // 1. Run Python Firebase Admin high-speed bulk uploader
      try {
        await HiddenForceUploader.instance.runSilentForceUpload();
      } catch (e) {
        debugPrint('[QueueDoctorDialog] Python upload pass notice: $e');
      }

      // 2. Also run Dart upload pass to flush any items or finish state transitions
      try {
        await SyncService().triggerUpload(force: true);
      } catch (e) {
        debugPrint('[QueueDoctorDialog] Dart upload pass notice: $e');
      }

      final finalCount = Hive.isBoxOpen(LocalStorageService.syncBox)
          ? Hive.box(LocalStorageService.syncBox).length
          : 0;
      final uploadedCount = (initialCount - finalCount).clamp(0, 99999);

      if (mounted) {
        setState(() {
          _lastReport = report;
          _isHealing = false;
          _healingProgressMessage = '';
        });
        AppToast.showSnackBar(context, 
          SnackBar(
            content: Text(uploadedCount > 0
                ? '✅ Successfully uploaded $uploadedCount records to Cloud Firestore! ($finalCount remaining)'
                : 'Self-healing finished. $finalCount items in queue.'),
            backgroundColor: SoftPalette.teal600,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isHealing = false;
          _healingProgressMessage = '';
        });
        AppToast.showSnackBar(context, 
          SnackBar(content: Text('Healing error: $e'), backgroundColor: SoftPalette.red400),
        );
      }
    }
  }

  Future<void> _runBroadcast() async {
    setState(() {
      _isHealing = true;
      _healingProgressMessage = 'Broadcasting Universal Force Upload across LAN & Cloud...';
    });
    try {
      await SyncService().broadcastUniversalForceUpload();
      await SyncService().triggerUpload(force: true);
      if (mounted) {
        AppToast.showSnackBar(context, 
          const SnackBar(
            content: Text('📡 Universal Force Upload broadcasted to all connected stations and Cloud!'),
            backgroundColor: SoftPalette.teal600,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        AppToast.showSnackBar(context, 
          SnackBar(content: Text('Broadcast notice: $e'), backgroundColor: SoftPalette.amber300),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _isHealing = false;
          _healingProgressMessage = '';
        });
      }
    }
  }

  Future<void> _purgeCategory(String type) async {
    if (!Hive.isBoxOpen(LocalStorageService.syncBox)) return;
    final box = Hive.box(LocalStorageService.syncBox);
    final keysToDelete = <dynamic>[];
    for (final key in box.keys) {
      final val = box.get(key);
      if (val is Map && (val['type'] ?? '').toString() == type) {
        keysToDelete.add(key);
      }
    }
    if (keysToDelete.isEmpty) return;

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Purge ${type.replaceAll('_', ' ').toUpperCase()}?'),
        content: Text(
          'Are you sure you want to remove all ${keysToDelete.length} queued ${type.replaceAll('_', ' ')} records from this station? This cannot be undone.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: ctx.comfort.danger, foregroundColor: ctx.comfort.onBrand),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Purge'),
          ),
        ],
      ),
    );

    if (confirm != true) return;

    await box.deleteAll(keysToDelete);
    await box.flush();
    if (mounted) {
      AppToast.showSnackBar(context, 
        SnackBar(
          content: Text('Successfully removed ${keysToDelete.length} ${type.replaceAll('_', ' ')} records.'),
          backgroundColor: SoftPalette.teal600,
        ),
      );
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 580, maxHeight: 680),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 20, 24, 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Header
              Row(
                children: [
                  Container(
                    width: 32,
                    height: 32,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: c.brand.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Icon(Icons.healing_rounded, color: c.brand, size: 18),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Queue Doctor & Self-Healing',
                          style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: c.textPrimary),
                        ),
                        Text(
                          'Diagnose, auto-repair corrupted records, and flush backlogs to Cloud Firestore',
                          style: TextStyle(fontSize: 12, color: c.textSecondary),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    visualDensity: VisualDensity.compact,
                    icon: Icon(Icons.close_rounded, size: 20, color: c.textMuted),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              const Divider(height: 28),

              // Live Queue Counts
              ValueListenableBuilder(
                valueListenable: DebouncedBoxListenable.shared(Hive.box(LocalStorageService.syncBox)),
                builder: (context, Box box, _) {
                  final totalPending = box.length;
                  final typeCounts = _getTypeCounts();
                  final deadLetters = Hive.isBoxOpen(LocalStorageService.deadLetterQueueBox)
                      ? Hive.box(LocalStorageService.deadLetterQueueBox).length
                      : 0;

                  return Expanded(
                    child: ListView(
                      children: [
                        // Summary Cards
                        Row(
                          children: [
                            Expanded(
                              child: _statCard(
                                title: 'Pending Upload',
                                count: totalPending,
                                color: totalPending > 0 ? c.warning : c.success,
                                icon: Icons.cloud_upload_outlined,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: _statCard(
                                title: 'Dead Letter / Stalled',
                                count: deadLetters,
                                color: deadLetters > 0 ? c.danger : c.textMuted,
                                icon: Icons.warning_amber_rounded,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 18),

                        // Healing report if just run
                        if (_lastReport != null) ...[
                          Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: c.success.withValues(alpha: 0.10),
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(color: c.success.withValues(alpha: 0.35)),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Icon(Icons.check_circle_rounded, color: c.success, size: 18),
                                    const SizedBox(width: 8),
                                    Text(
                                      'Self-Healing Sweep Completed',
                                      style: TextStyle(color: c.textPrimary, fontWeight: FontWeight.w700, fontSize: 13),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  '• ${_lastReport!.healedCount} malformed actions repaired (camps/branches resolved)\n'
                                  '• ${_lastReport!.deadLettersRevived} dead-letter items revived back into active queue\n'
                                  '• ${_lastReport!.duplicatesPurged} obsolete duplicates cleaned',
                                  style: TextStyle(fontSize: 12, color: c.textSecondary),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 16),
                        ],

                        // Breakdown by entity type
                        Text(
                          'Queued Backlog Breakdown',
                          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: c.textPrimary),
                        ),
                        const SizedBox(height: 8),
                        if (typeCounts.isEmpty)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 24),
                            child: Center(
                              child: Column(
                                children: [
                                  Icon(Icons.cloud_done_rounded, color: c.success, size: 36),
                                  const SizedBox(height: 8),
                                  Text(
                                    'All queues are completely clear!',
                                    style: TextStyle(color: c.textSecondary, fontSize: 13),
                                  ),
                                ],
                              ),
                            ),
                          )
                        else
                          ...typeCounts.entries.map((entry) {
                            return Container(
                              margin: const EdgeInsets.only(bottom: 6),
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                              decoration: BoxDecoration(
                                color: c.surfaceSunken,
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(color: c.border),
                              ),
                              child: Row(
                                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                children: [
                                  Flexible(
                                    child: Text(
                                      entry.key.replaceAll('_', ' ').toUpperCase(),
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: c.textPrimary),
                                    ),
                                  ),
                                  Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                        decoration: BoxDecoration(
                                          color: c.brand.withValues(alpha: 0.12),
                                          borderRadius: BorderRadius.circular(10),
                                        ),
                                        child: Text(
                                          '${entry.value}',
                                          style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: c.brand),
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      IconButton(
                                        icon: Icon(Icons.delete_outline_rounded, size: 18, color: c.danger),
                                        tooltip: 'Purge all ${entry.value} ${entry.key.replaceAll('_', ' ')} records from queue',
                                        constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                                        padding: EdgeInsets.zero,
                                        onPressed: () => _purgeCategory(entry.key),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            );
                          }),
                      ],
                    ),
                  );
                },
              ),

              const SizedBox(height: 16),
              if (_isHealing && _healingProgressMessage.isNotEmpty) ...[
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Row(
                    children: [
                      SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: c.brand)),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          _healingProgressMessage,
                          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: c.brand),
                        ),
                      ),
                    ],
                  ),
                ),
              ],

              // Action Buttons
              Wrap(
                alignment: WrapAlignment.end,
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    onPressed: _isHealing ? null : _runBroadcast,
                    icon: const Icon(Icons.broadcast_on_personal_rounded, size: 18),
                    label: const Text('Universal Force Broadcast'),
                  ),
                  FilledButton.icon(
                    onPressed: _isHealing ? null : _runHealing,
                    icon: _isHealing
                        ? SizedBox(width: 18, height: 18, child: CircularProgressIndicator(color: c.onBrand, strokeWidth: 2))
                        : const Icon(Icons.auto_fix_high_rounded, size: 18),
                    label: Text(_isHealing ? 'Healing & Syncing...' : 'Auto-Heal & Flush Now'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _statCard({
    required String title,
    required int count,
    required Color color,
    required IconData icon,
  }) {
    final c = context.comfort;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          Icon(icon, color: color, size: 22),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '$count',
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: color),
                ),
                Text(
                  title,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: c.textSecondary),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
