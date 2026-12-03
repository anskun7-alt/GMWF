// lib/widgets/firestore_quota_monitor_widget.dart

import 'package:flutter/material.dart';
import 'package:gmwf/utils/debounced_box_listenable.dart';
import 'package:gmwf/design/tokens/comfort_colors.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:intl/intl.dart';
import '../services/local_storage_service.dart';
import '../services/donations_local_storage.dart';
import '../services/quota_service.dart';
import '../realtime/realtime_manager.dart';

class FirestoreQuotaMonitorWidget extends StatelessWidget {
  final String branchId;
  const FirestoreQuotaMonitorWidget({super.key, this.branchId = 'all'});

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final c = context.comfort;

    if (!Hive.isBoxOpen(LocalStorageService.entriesBox)) {
      return const SizedBox.shrink();
    }

    return ValueListenableBuilder<bool>(
      valueListenable: QuotaService.isQuotaExhaustedNotifier,
      builder: (context, isQuotaExhausted, _) {
        return ValueListenableBuilder<Box>(
          valueListenable: DebouncedBoxListenable.shared(Hive.box(LocalStorageService.entriesBox)),
          builder: (context, Box entriesBox, _) {
            final totalTokensToday = _countTodayTokens(entriesBox);
            final pendingSync = Hive.isBoxOpen(LocalStorageService.syncBox)
                ? Hive.box(LocalStorageService.syncBox).length
                : 0;
            final onLan = RealtimeManager().isConnected;

            // Estimated daily Firestore writes & reads
            final estimatedWrites = onLan ? pendingSync : totalTokensToday;
            final estimatedReads = isQuotaExhausted
                ? 50000
                : (onLan ? 50 : (totalTokensToday * 2) + 120);
            final lanSavedOps = onLan ? (totalTokensToday * 4) : 0;

            // Cloud Storage estimation (Firestore Spark Free Tier = 1,024 MB / 1 GiB)
            final totalDocs = entriesBox.length +
                (Hive.isBoxOpen(LocalStorageService.patientsBox) ? Hive.box(LocalStorageService.patientsBox).length : 0) +
                (Hive.isBoxOpen(LocalStorageService.stockBox) ? Hive.box(LocalStorageService.stockBox).length : 0) +
                (Hive.isBoxOpen(LocalStorageService.usersBox) ? Hive.box(LocalStorageService.usersBox).length : 0) +
                (Hive.isBoxOpen(DonationsLocalStorage.donationsBox) ? Hive.box(DonationsLocalStorage.donationsBox).length : 0);

            // Average Firestore doc with metadata & indices is ~1.8 KB
            final estimatedStorageMb = (totalDocs * 1.8 / 1024).clamp(0.1, 1024.0);
            const maxFreeStorageMb = 1024.0; // 1 GiB

            const maxFreeReads = 50000;
            const maxFreeWrites = 20000;

            final readPercent = isQuotaExhausted ? 1.0 : (estimatedReads / maxFreeReads).clamp(0.0, 1.0);
            final writePercent = (estimatedWrites / maxFreeWrites).clamp(0.0, 1.0);
            final storagePercent = (estimatedStorageMb / maxFreeStorageMb).clamp(0.0, 1.0);
            final modeTone = isQuotaExhausted ? c.danger : (onLan ? c.success : c.warning);

            return Container(
              margin: const EdgeInsets.symmetric(vertical: 8),
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: c.surface,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: isQuotaExhausted
                      ? c.danger.withValues(alpha: 0.6)
                      : c.border,
                  width: isQuotaExhausted ? 1.5 : 1.0,
                ),
                boxShadow: [
                  BoxShadow(
                    color: (isQuotaExhausted ? c.danger : Theme.of(context).colorScheme.shadow).withValues(alpha: isDark ? 0.2 : 0.04),
                    blurRadius: 12,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Quota Limit Warning Banner if exhausted
                  if (isQuotaExhausted) ...[
                    Container(
                      margin: const EdgeInsets.only(bottom: 16),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: c.dangerBg,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: c.danger.withValues(alpha: 0.35)),
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.warning_amber_rounded, color: c.danger, size: 22),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  "Firebase Cloud Quota Limit Reached (50,000 Reads Exceeded)",
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.bold,
                                    color: c.danger,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  "Daily free quota was consumed by global queries/devices. App is operating in 100% Offline Local Hive & LAN Zero-Quota Mode until midnight UTC reset.",
                                  style: TextStyle(fontSize: 11.5, color: c.textSecondary),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],

                  // Header
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(
                              color: (isQuotaExhausted ? c.danger : c.brand).withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Icon(
                              isQuotaExhausted ? Icons.cloud_off_rounded : Icons.speed_rounded,
                              color: isQuotaExhausted ? c.danger : c.brand,
                              size: 22,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Firestore Quota & Cloud Storage Monitor',
                                style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w800,
                                  color: c.textPrimary,
                                ),
                              ),
                              Text(
                                'Firebase Free Tier Limits (50k Reads • 20k Writes • 1 GB Storage)',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: c.textSecondary,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                        decoration: BoxDecoration(
                          color: modeTone.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: modeTone,
                            width: 1,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              isQuotaExhausted
                                  ? Icons.error_outline_rounded
                                  : (onLan ? Icons.wifi_tethering_rounded : Icons.cloud_queue_rounded),
                              size: 14,
                              color: modeTone,
                            ),
                            const SizedBox(width: 6),
                            Text(
                              isQuotaExhausted
                                  ? 'Quota Exceeded (Local Active)'
                                  : (onLan ? 'LAN Zero-Quota Mode' : 'Cloud Fallback Mode'),
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: modeTone,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 20),

              // Responsive Metric Cards Layout (2x2 on mobile, 4 columns on desktop)
              LayoutBuilder(
                builder: (context, constraints) {
                  final isNarrow = constraints.maxWidth < 650;

                  final cardReads = _buildQuotaCard(
                    title: 'Reads Today',
                    countStr: NumberFormat('#,###').format(estimatedReads),
                    maxStr: '/ 50,000',
                    percent: readPercent,
                    color: c.info,
                    icon: Icons.download_rounded,
                    c: c,
                  );

                  final cardWrites = _buildQuotaCard(
                    title: 'Writes Today',
                    countStr: NumberFormat('#,###').format(estimatedWrites),
                    maxStr: '/ 20,000',
                    percent: writePercent,
                    color: c.brand,
                    icon: Icons.upload_rounded,
                    c: c,
                  );

                  final cardStorage = _buildQuotaCard(
                    title: 'Total Cloud Storage',
                    countStr: '${estimatedStorageMb.toStringAsFixed(1)} MB',
                    maxStr: '/ 1,024 MB (1 GB)',
                    percent: storagePercent,
                    color: c.info,
                    icon: Icons.cloud_done_rounded,
                    c: c,
                    subtitle: '${NumberFormat('#,###').format(totalDocs)} total cloud documents',
                  );

                  final cardLan = Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: c.surfaceSunken,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: c.success.withValues(alpha: 0.3),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(Icons.shield_outlined, color: c.success, size: 16),
                            const SizedBox(width: 6),
                            Text(
                              'LAN Ops Saved',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.bold,
                                color: c.success,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Text(
                          '+$lanSavedOps',
                          style: TextStyle(
                            fontSize: 22,
                            fontWeight: FontWeight.w900,
                            color: c.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Served via WebSocket',
                          style: TextStyle(fontSize: 11, color: c.textSecondary),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  );

                  if (isNarrow) {
                    return Column(
                      children: [
                        Row(children: [
                          Expanded(child: cardReads),
                          const SizedBox(width: 10),
                          Expanded(child: cardWrites),
                        ]),
                        const SizedBox(height: 10),
                        Row(children: [
                          Expanded(child: cardStorage),
                          const SizedBox(width: 10),
                          Expanded(child: cardLan),
                        ]),
                      ],
                    );
                  }

                  return Row(
                    children: [
                      Expanded(child: cardReads),
                      const SizedBox(width: 12),
                      Expanded(child: cardWrites),
                      const SizedBox(width: 12),
                      Expanded(child: cardStorage),
                      const SizedBox(width: 12),
                      Expanded(child: cardLan),
                    ],
                  );
                },
              ),
            ],
          ),
        );
      },
    );
  },
);
  }

  Widget _buildQuotaCard({
    required String title,
    required String countStr,
    required String maxStr,
    required double percent,
    required Color color,
    required IconData icon,
    required GComfortColors c,
    String? subtitle,
  }) {
    final pctLabel = (percent * 100).toStringAsFixed(1);
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: c.surfaceSunken,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: c.border,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                children: [
                  Icon(icon, size: 16, color: color),
                  const SizedBox(width: 6),
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: c.textSecondary,
                    ),
                  ),
                ],
              ),
              Text(
                '$pctLabel%',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                  color: color,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(
                countStr,
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w900,
                  color: c.textPrimary,
                ),
              ),
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                  maxStr,
                  style: TextStyle(fontSize: 11, color: c.textMuted),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: percent,
              backgroundColor: c.border,
              valueColor: AlwaysStoppedAnimation<Color>(color),
              minHeight: 6,
            ),
          ),
          if (subtitle != null) ...[
            const SizedBox(height: 4),
            Text(
              subtitle,
              style: TextStyle(fontSize: 10, color: c.textSecondary),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ],
      ),
    );
  }

  int _countTodayTokens(Box? box) {
    if (box == null || box.isEmpty) return 0;
    final todayKey = DateFormat('ddMMyy').format(DateTime.now());
    final todayYmd = DateFormat('yyyy-MM-dd').format(DateTime.now());
    int count = 0;
    final values = box.values.toList();
    for (int i = values.length - 1; i >= 0; i--) {
      final item = values[i];
      if (item is Map) {
        final dKey = item['dateKey']?.toString() ?? item['date']?.toString();
        if (dKey == todayKey || dKey == todayYmd) {
          count++;
        } else if (count > 0 && dKey != null && dKey.isNotEmpty) {
          // Reached before today's cluster in the sequential log
          break;
        }
      }
    }
    return count;
  }
}
