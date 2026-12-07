import 'package:gmwf/utils/debounced_box_listenable.dart';
import 'package:flutter/material.dart';
import 'package:gmwf/design/tokens/comfort_colors.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:intl/intl.dart';
import '../services/cloud/cloud_db.dart';
import '../services/local_storage_service.dart';
import '../services/quota_service.dart';
import '../services/sync_activity.dart';
import '../services/sync_service.dart';

import '../constants/navigator_key.dart';
import 'queue_doctor_dialog.dart';

class SyncStatusIndicator extends StatelessWidget {
  /// Kept for callers; colours now come from the theme (`context.comfort`).
  final bool? isDark;
  const SyncStatusIndicator({super.key, this.isDark});

  @override
  Widget build(BuildContext context) {
    // Guard: box may not be open yet during app initialization
    if (!Hive.isBoxOpen(LocalStorageService.syncBox)) {
      return const SizedBox.shrink();
    }

    return AnimatedBuilder(
      animation: Listenable.merge([
        QuotaService.isQuotaExhaustedNotifier,
        SyncActivity.uploading,
        SyncActivity.downloads,
      ]),
      builder: (context, _) => ValueListenableBuilder(
        valueListenable: DebouncedBoxListenable.shared(Hive.box(LocalStorageService.syncBox)),
        builder: (context, box, widget) {
          final pendingCount = box.length;
          final isSynced = pendingCount == 0;
          final uploadingNow = SyncActivity.uploading.value && pendingCount > 0;
          final downloadLabel = SyncActivity.downloadLabel;
          // Firestore refused writes for the daily quota: data waits safely on this device.
          final pausedUntil = QuotaService.dailyResetPauseUntil;
          final isPaused = pausedUntil != null;

          // Theme tokens (GMWF / Nexus / Twilight, light + dark): a tinted
          // status chip reads on both the light page and a dark title bar.
          final c = context.comfort;
          final Color tone = isPaused ? c.danger : (!isSynced ? c.warning : c.success);
          final Color bgColor = isPaused ? c.dangerBg : (!isSynced ? c.warningBg : c.successBg);
          final Color borderColor = tone.withValues(alpha: 0.45);
          final Color iconColor = tone;
          final Color textColor = tone;

          // Not a Tooltip: this icon sits in the title bar above the Navigator, where there is
          // no Overlay, and a Tooltip threw "No Overlay widget found" on every rebuild.
          return Semantics(
            label: _tooltip(pendingCount, pausedUntil, uploadingNow, downloadLabel),
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                onTap: () {
                  final navContext = navigatorKey.currentContext;
                  if (navContext != null) {
                    QueueDoctorDialog.show(navContext);
                  } else {
                    SyncService().broadcastUniversalForceUpload();
                  }
                },
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: bgColor,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: borderColor,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // Upload side: ↑ and how many changes wait (or a done tick).
                      Icon(
                        isPaused
                            ? Icons.cloud_off
                            : (isSynced ? Icons.cloud_done : Icons.cloud_upload_outlined),
                        size: 14,
                        color: iconColor,
                      ),
                      if (!isSynced) ...[
                        const SizedBox(width: 4),
                        Text(
                          // Says it is the internet / cloud side, so it is not read as a server-PC problem.
                          isPaused
                              ? '$pendingCount waiting (cloud daily limit)'
                              : (uploadingNow ? 'Uploading $pendingCount (internet)' : '$pendingCount waiting to upload (internet)'),
                          style: TextStyle(color: textColor, fontSize: 11, fontWeight: FontWeight.bold),
                        ),
                      ],
                      // Download side: shown only while data is arriving, so an empty
                      // screen reads as "still downloading", not "nothing there".
                      if (downloadLabel != null) ...[
                        const SizedBox(width: 8),
                        Icon(Icons.cloud_download_outlined, size: 14, color: iconColor),
                        const SizedBox(width: 4),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 150),
                          child: Text(
                            'Downloading $downloadLabel',
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: textColor, fontSize: 11, fontWeight: FontWeight.w600),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  static String _tooltip(int pending, DateTime? pausedUntil, bool uploadingNow, String? downloading) {
    final time = DateFormat('h:mm a');
    final lines = <String>[
      if (pausedUntil != null)
        'Daily cloud limit reached — uploads resume at ${time.format(pausedUntil.toLocal())}. All data is safe on this device.',
      pending == 0
          ? 'Everything is uploaded'
          : (uploadingNow ? 'Uploading to the cloud: $pending item(s) left' : '$pending item(s) waiting to upload to the cloud (needs internet; not a server PC problem)'),
      if (downloading != null) 'Downloading $downloading — some screens fill in when it finishes',
      if (CloudDb.lastSuccessAt.value != null)
        'Last upload: ${time.format(CloudDb.lastSuccessAt.value!)}',
      'Cloud writes from this device today: ${QuotaService.dailyWriteCount}',
    ];
    return lines.join('\n');
  }
}
