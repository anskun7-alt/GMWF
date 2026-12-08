// lib/widgets/sync_state_chip.dart
//
// One small tag that tells the user where a record is: uploaded, still on this
// PC waiting to upload, or waiting for the cloud's daily limit to reset.
// Read only: it looks at fields the record already has (`pendingSync`,
// `syncStatus`, `synced`, `cloudSyncedAt`, `syncedAt`) and at the daily-limit
// pause. It never writes anything and never asks the cloud.
//
//   SyncStateChip.forRecord(record)            // a Hive record
//   SyncStateChip(state: SyncState.waiting)    // when the screen already knows

import 'package:flutter/material.dart';
import 'package:gmwf/design/tokens/comfort_colors.dart';
import 'package:gmwf/services/quota_service.dart';
import 'package:intl/intl.dart';

enum SyncState {
  /// The cloud has it (upload proof, or marked synced and nothing pending).
  uploaded,

  /// Saved here, not uploaded yet; it uploads by itself.
  waiting,

  /// Saved here; the cloud's daily limit is reached, uploads resume later.
  waitingForLimit,

  /// The record says nothing about uploading (old record, or a kind that is
  /// never uploaded). Nothing is shown.
  unknown,
}

class SyncStateChip extends StatelessWidget {
  const SyncStateChip({super.key, required this.state, this.limitUntil, this.dense = false});

  /// Reads the state from a stored record.
  factory SyncStateChip.forRecord(Map? record, {Key? key, bool dense = false, bool proofOnly = false}) {
    final until = QuotaService.dailyResetPauseUntil;
    return SyncStateChip(
      key: key,
      state: stateOf(record, limitUntil: until, proofOnly: proofOnly),
      limitUntil: until,
      dense: dense,
    );
  }

  final SyncState state;
  final DateTime? limitUntil;

  /// Icon only with a tooltip-free short label ("Uploaded" / "Waiting").
  final bool dense;

  /// The one rule. `limitUntil` = the end of the daily-limit pause, when on.
  /// [proofOnly] is for tokens and prescriptions: their plain "synced" mark was
  /// set by age alone in older builds, so only an upload time counts as uploaded.
  static SyncState stateOf(Map? record, {DateTime? limitUntil, bool proofOnly = false}) {
    if (record == null) return SyncState.unknown;
    bool has(String f) => (record[f] ?? '').toString().trim().isNotEmpty;
    final status = (record['syncStatus'] ?? '').toString().trim().toLowerCase();
    final pending = record['pendingSync'] == true ||
        status == 'pending' ||
        status == 'queued' ||
        status == 'failed' ||
        record['synced'] == false;
    if (pending) return limitUntil != null ? SyncState.waitingForLimit : SyncState.waiting;
    if (has('cloudSyncedAt') || has('syncedAt')) return SyncState.uploaded;
    if (!proofOnly && (record['synced'] == true || status == 'synced' || status == 'uploaded')) {
      return SyncState.uploaded;
    }
    return SyncState.unknown;
  }

  /// The words shown, also used by tests and by table cells that want text.
  static String labelOf(SyncState state, {DateTime? limitUntil, bool dense = false}) {
    switch (state) {
      case SyncState.uploaded:
        return 'Uploaded';
      case SyncState.waiting:
        return dense ? 'Waiting to upload' : 'On this PC · waiting to upload';
      case SyncState.waitingForLimit:
        final at = limitUntil == null ? '13:00' : DateFormat('HH:mm').format(limitUntil.toLocal());
        return dense ? 'Waiting (after $at)' : 'Waiting for the daily limit (after $at)';
      case SyncState.unknown:
        return '';
    }
  }

  @override
  Widget build(BuildContext context) {
    if (state == SyncState.unknown) return const SizedBox.shrink();
    final c = context.comfort;
    final (Color fg, Color bg, IconData icon) = switch (state) {
      SyncState.uploaded => (c.success, c.successBg, Icons.cloud_done_rounded),
      SyncState.waiting => (c.info, c.infoBg, Icons.cloud_upload_rounded),
      _ => (c.warning, c.warningBg, Icons.schedule_rounded),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(999)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 14, color: fg),
        const SizedBox(width: 5),
        Flexible(
          child: Text(
            labelOf(state, limitUntil: limitUntil, dense: dense),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: fg),
          ),
        ),
      ]),
    );
  }
}
