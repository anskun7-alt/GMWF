import 'package:gmwf/utils/debounced_box_listenable.dart';
import 'dart:async';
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
            backgroundColor: context.comfort.success,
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
          SnackBar(content: Text('Healing error: $e'), backgroundColor: context.comfort.danger),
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
          SnackBar(
            content: const Text('📡 Universal Force Upload broadcasted to all connected stations and Cloud!'),
            backgroundColor: context.comfort.success,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        AppToast.showSnackBar(context,
          SnackBar(content: Text('Broadcast notice: $e'), backgroundColor: context.comfort.warning),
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
        title: Text('Purge ${type.replaceAll('_', ' ')}?'),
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
          backgroundColor: context.comfort.success,
        ),
      );
      setState(() {});
    }
  }

  /// Readable name for an internal queue action type:
  /// `save_madrassa_student` → "Save madrassa student".
  String _typeLabel(String type) {
    final words = type.replaceAll('_', ' ').trim();
    if (words.isEmpty) return 'Unknown';
    return words[0].toUpperCase() + words.substring(1);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 580, maxHeight: 680),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Header
            Container(
              padding: const EdgeInsets.fromLTRB(20, 16, 12, 14),
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: c.border)),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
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
                          style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700, color: c.textPrimary),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Diagnose, auto-repair corrupted records, and flush backlogs to Cloud Firestore',
                          style: TextStyle(fontSize: 12, color: c.textSecondary),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    icon: Icon(Icons.close_rounded, color: c.textSecondary),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),

            // Body: live queue counts
            Flexible(
              child: ValueListenableBuilder(
                valueListenable: DebouncedBoxListenable.shared(Hive.box(LocalStorageService.syncBox)),
                builder: (context, Box box, _) {
                  final c = context.comfort;
                  final totalPending = box.length;
                  final typeCounts = _getTypeCounts();
                  final deadLetters = Hive.isBoxOpen(LocalStorageService.deadLetterQueueBox)
                      ? Hive.box(LocalStorageService.deadLetterQueueBox).length
                      : 0;
                  final entries = typeCounts.entries.toList();

                  return SingleChildScrollView(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // Summary strip (two cells)
                        Container(
                          decoration: BoxDecoration(
                            color: c.surfaceSunken,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: c.border),
                          ),
                          child: IntrinsicHeight(
                            child: Row(
                              children: [
                                Expanded(
                                  child: _summaryCell(
                                    context,
                                    title: 'Pending upload',
                                    count: totalPending,
                                    color: totalPending > 0 ? c.warning : c.success,
                                    icon: Icons.cloud_upload_outlined,
                                  ),
                                ),
                                VerticalDivider(width: 1, thickness: 1, color: c.border),
                                Expanded(
                                  child: _summaryCell(
                                    context,
                                    title: 'Dead letter / stalled',
                                    count: deadLetters,
                                    color: deadLetters > 0 ? c.danger : c.textMuted,
                                    icon: Icons.warning_amber_rounded,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(height: 16),

                        // Healing report if just run
                        if (_lastReport != null) ...[
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: c.successBg,
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: c.success.withValues(alpha: 0.35)),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Icon(Icons.check_circle_rounded, color: c.success, size: 16),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        'Self-Healing Sweep Completed',
                                        style: TextStyle(color: c.textPrimary, fontWeight: FontWeight.w700, fontSize: 13),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  '• ${_lastReport!.healedCount} malformed actions repaired (camps/branches resolved)\n'
                                  '• ${_lastReport!.deadLettersRevived} dead-letter items revived back into active queue\n'
                                  '• ${_lastReport!.duplicatesPurged} obsolete duplicates cleaned',
                                  style: TextStyle(fontSize: 12, height: 1.45, color: c.textSecondary),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 16),
                        ],

                        // Breakdown by entity type
                        Text(
                          'Queued backlog breakdown',
                          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: c.textPrimary),
                        ),
                        const SizedBox(height: 8),
                        if (entries.isEmpty)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 20),
                            child: Center(
                              child: Column(
                                children: [
                                  Icon(Icons.cloud_done_rounded, color: c.success, size: 28),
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
                          Container(
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: c.border),
                            ),
                            child: Column(
                              children: [
                                for (var i = 0; i < entries.length; i++) ...[
                                  if (i > 0) Divider(height: 1, thickness: 1, color: c.border),
                                  SizedBox(
                                    height: 42,
                                    child: Padding(
                                      padding: const EdgeInsets.only(left: 12, right: 6),
                                      child: Row(
                                        children: [
                                          Expanded(
                                            child: Text(
                                              _typeLabel(entries[i].key),
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(fontSize: 13, color: c.textPrimary),
                                            ),
                                          ),
                                          const SizedBox(width: 12),
                                          Text(
                                            '${entries[i].value}',
                                            style: TextStyle(
                                              fontSize: 13,
                                              fontWeight: FontWeight.w600,
                                              color: c.textSecondary,
                                              fontFeatures: const [FontFeature.tabularFigures()],
                                            ),
                                          ),
                                          const SizedBox(width: 6),
                                          IconButton(
                                            icon: Icon(Icons.delete_outline_rounded, size: 18, color: c.textMuted),
                                            tooltip: 'Purge all ${entries[i].value} ${entries[i].key.replaceAll('_', ' ')} records from queue',
                                            constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                                            padding: EdgeInsets.zero,
                                            onPressed: () => _purgeCategory(entries[i].key),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                      ],
                    ),
                  );
                },
              ),
            ),

            // Footer: progress + actions
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: c.border)),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_isHealing && _healingProgressMessage.isNotEmpty) ...[
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Row(
                        children: [
                          SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: c.brand)),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              _healingProgressMessage,
                              style: TextStyle(fontSize: 12, color: c.textSecondary),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  // Two equal halves across the whole footer; stacked full width when narrow.
                  LayoutBuilder(
                    builder: (context, box) {
                      const minHeight = Size.fromHeight(44);
                      final broadcast = OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(minimumSize: minHeight),
                        onPressed: _isHealing ? null : _runBroadcast,
                        icon: const Icon(Icons.broadcast_on_personal_rounded, size: 18),
                        label: const Text('Universal Force Broadcast', overflow: TextOverflow.ellipsis),
                      );
                      final heal = FilledButton.icon(
                        style: FilledButton.styleFrom(minimumSize: minHeight),
                        onPressed: _isHealing ? null : _runHealing,
                        icon: _isHealing
                            ? SizedBox(width: 14, height: 14, child: CircularProgressIndicator(color: c.onBrand, strokeWidth: 2))
                            : const Icon(Icons.auto_fix_high_rounded, size: 18),
                        label: Text(_isHealing ? 'Healing & Syncing...' : 'Auto-Heal & Flush Now', overflow: TextOverflow.ellipsis),
                      );
                      if (box.maxWidth < 440) {
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [heal, const SizedBox(height: 8), broadcast],
                        );
                      }
                      return Row(
                        children: [
                          Expanded(child: broadcast),
                          const SizedBox(width: 12),
                          Expanded(child: heal),
                        ],
                      );
                    },
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// One cell of the slim summary strip: icon, label, and a small plain number.
  Widget _summaryCell(
    BuildContext context, {
    required String title,
    required int count,
    required Color color,
    required IconData icon,
  }) {
    final c = context.comfort;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Row(
        children: [
          Icon(icon, color: color, size: 16),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: c.textSecondary),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            '$count',
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: count > 0 ? color : c.textPrimary),
          ),
        ],
      ),
    );
  }
}
