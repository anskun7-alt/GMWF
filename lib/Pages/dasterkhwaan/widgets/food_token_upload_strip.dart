// lib/pages/dasterkhwaan/widgets/food_token_upload_strip.dart
//
// Upload progress for food tokens on the Office boy screens.
//
// Before, the screen showed nothing about uploads ("pending" there means "not served"), so
// nobody could tell whether tokens had reached the cloud. This strip says how many of the
// tokens issued on THIS PC are still waiting, why (no internet / daily cloud limit), and
// lets the user send them now. It is hidden when everything is uploaded.

import 'package:flutter/material.dart';
import 'package:gmwf/design/tokens/comfort_colors.dart';
import 'package:gmwf/utils/debounced_box_listenable.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:intl/intl.dart';

import '../../../services/local_storage_service.dart';
import '../../../services/quota_service.dart';
import '../../../services/sync_service.dart';

/// Stable key for showing one token once: its number plus the tag of the PC that issued it.
/// Two PCs of one branch can both issue number 5 (each numbers from what it has seen); those
/// are two tokens, and counting by number alone hid one of them on every other device.
/// Old tokens without a PC tag in their id keep the number-only behaviour.
String foodTokenShowKey(Map t, [String? fallbackId]) {
  final n = (t['number'] as num?)?.toInt() ?? 0;
  final id = (t['id'] ?? t['localId'] ?? fallbackId ?? '').toString();
  final m = RegExp(r'_(\d+)_([^_]+)$').firstMatch(id);
  final tag = (m != null && m.group(1) == '$n') ? m.group(2)! : '';
  return '$n|$tag';
}

class FoodTokenUploadStrip extends StatefulWidget {
  final String branchId;
  const FoodTokenUploadStrip({super.key, required this.branchId});

  /// Tokens of [branchId] in [box] that were issued on this PC and are not in the cloud yet.
  static int pendingCount(Box box, String branchId) {
    final b = LocalStorageService.sanitizeBranchId(branchId);
    var n = 0;
    for (final raw in box.values) {
      if (raw is! Map) continue;
      if (raw['syncStatus'] != 'pending' || raw['synced'] == true) continue;
      if (raw['lanReceived'] == true) continue; // another PC uploads its own tokens
      if (LocalStorageService.sanitizeBranchId(raw['branchId']?.toString()) != b) continue;
      n++;
    }
    return n;
  }

  @override
  State<FoodTokenUploadStrip> createState() => _FoodTokenUploadStripState();
}

class _FoodTokenUploadStripState extends State<FoodTokenUploadStrip> {
  bool _sending = false;

  Future<void> _sendNow() async {
    if (_sending) return;
    setState(() => _sending = true);
    try {
      await SyncService().triggerUpload(force: true).timeout(const Duration(seconds: 40));
    } catch (_) {
      // The reason shows in the strip itself (still pending) and in the sync log.
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!Hive.isBoxOpen('dasterkhwaan_tokens')) return const SizedBox.shrink();
    final box = Hive.box('dasterkhwaan_tokens');
    return ValueListenableBuilder<Box>(
      valueListenable: DebouncedBoxListenable.shared(box),
      builder: (context, box, _) {
        final pending = FoodTokenUploadStrip.pendingCount(box, widget.branchId);
        if (pending == 0) return const SizedBox.shrink();
        final c = context.comfort;
        final quotaPaused = QuotaService.isPausedForDailyReset;
        final why = quotaPaused
            ? 'The daily cloud limit is used up. They upload by themselves after '
                '${DateFormat('hh:mm a').format(QuotaService.nextDailyReset().toLocal())}.'
            : 'They are saved on this PC and upload when the internet is available.';
        return Container(
          margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: c.warningBg,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: c.warning.withValues(alpha: 0.35)),
          ),
          child: Row(
            children: [
              Icon(Icons.cloud_upload_outlined, size: 18, color: c.warning),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '$pending ${pending == 1 ? 'token' : 'tokens'} not uploaded yet',
                      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: c.textPrimary),
                    ),
                    Text(why, style: TextStyle(fontSize: 11.5, color: c.textSecondary)),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton(
                onPressed: _sending || quotaPaused ? null : _sendNow,
                child: Text(_sending ? 'Uploading…' : 'Upload now'),
              ),
            ],
          ),
        );
      },
    );
  }
}
