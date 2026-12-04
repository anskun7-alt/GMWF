// lib/services/token_sync_repair.dart
//
// One-time token upload repair (`token_sync_repair_v1`), run once on every PC after the
// 2026-11-30 fixes for "the cloud has fewer tokens than the PCs".
//
// Before those fixes, tokens and prescriptions were marked `synced` without any upload:
//  - the legacy heal marked every old (> 48 h) or completed token of an earlier month synced;
//  - a LAN desk marked every token older than 48 h synced and stopped pushing it;
//  - the prescriptions heal marked every prescription older than 48 h synced.
// The sweeps trust that flag, so such a token was never queued again and never reached the
// cloud. The fixes stop new damage; this clears the false flag on what is already stored, so
// the normal paths upload it again:
//  - LAN server / standalone PC: the backfill sweep queues a save_entry (backlog share);
//  - LAN desk: the push loop sends it to the LAN server, which uploads it.
//
// Only records of the last [lookbackDays] days are touched, and only when they have no proof
// of a real upload (cloudSyncedAt / syncedAt). Re-uploading a token that is in fact already in the cloud is harmless: every
// write merges into the same document. Nothing is deleted. A summary is kept in `app_flags`.

import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'branch_scope.dart';
import 'local_storage_service.dart';

class TokenSyncRepair {
  TokenSyncRepair._();

  static const String flagKey = 'token_sync_repair_v1';
  static const String reportKey = 'token_sync_repair_v1_report';
  static const int lookbackDays = 30;
  static bool _running = false;

  /// Runs once per PC. Safe to call on every start. Never throws.
  static Future<Map<String, int>> runIfNeeded({bool force = false, DateTime? now}) async {
    final stats = <String, int>{};
    if (_running) return stats;
    _running = true;
    try {
      final flags = await LocalStorageService.ensureBoxOpen('app_flags');
      if (!force && flags.get(flagKey) != null) return stats;
      stats.addAll(await run(now: now));
      await flags.put(flagKey, DateTime.now().toIso8601String());
      await flags.put(reportKey, {'at': DateTime.now().toIso8601String(), 'stats': stats});
      debugPrint('[TokenSyncRepair] done: $stats');
    } catch (e, st) {
      debugPrint('[TokenSyncRepair] failed (will retry next start): $e\n$st');
    } finally {
      _running = false;
    }
    return stats;
  }

  /// True when [rec] says "synced" but nothing proves Firestore ever accepted it.
  @visibleForTesting
  static bool isFalselySynced(Map rec) {
    final saysSynced = rec['synced'] == true || rec['syncStatus'] == 'synced';
    if (!saysSynced || rec['pendingSync'] == true) return false;
    // lanPushSig is deliberately not trusted: on the LAN server PC it can sit on tokens that
    // came from desks and still need uploading. On a desk, a reopened token that came from the
    // server is still never pushed back (the push loop skips lanPushSig records).
    return !LocalStorageService.hasCloudUploadProof(rec);
  }

  static DateTime? _recordTime(Map rec) {
    for (final f in ['createdAt', 'time', 'timestamp', 'date']) {
      final v = rec[f];
      if (v == null) continue;
      final dt = v is DateTime ? v : DateTime.tryParse(v.toString());
      if (dt != null) return dt;
      if (v is int) return DateTime.fromMillisecondsSinceEpoch(v);
    }
    return null;
  }

  static Future<Map<String, int>> run({DateTime? now}) async {
    final at = now ?? DateTime.now();
    final cutoff = at.subtract(const Duration(days: lookbackDays));
    final stats = <String, int>{'tokensChecked': 0, 'tokensReopened': 0, 'prescriptionsReopened': 0};

    Future<void> reopen(String boxName, String statKey, {bool countChecked = false}) async {
      if (!Hive.isBoxOpen(boxName) && !LocalStorageService.roleUsesBox(boxName)) return;
      final box = await LocalStorageService.ensureBoxOpen(boxName);
      var n = 0;
      for (final k in box.keys.toList()) {
        if (++n % 200 == 0) await Future<void>.delayed(const Duration(milliseconds: 2));
        final v = box.get(k);
        if (v is! Map) continue;
        if (countChecked) stats['tokensChecked'] = stats['tokensChecked']! + 1;
        final when = _recordTime(v);
        if (when == null || when.isBefore(cutoff)) continue;
        if (!isFalselySynced(v)) continue;
        // Branch scope (2026-12-04): another branch's record, or one that came down from the
        // cloud, is never reopened (that queued 2,357 other-branch tokens on the Gujrat server).
        if (v['downloadedFromCloud'] == true || !BranchScope.isHomeRecord(v)) continue;
        final rec = Map<String, dynamic>.from(v);
        rec['synced'] = false;
        rec['syncStatus'] = 'pending';
        rec.remove('lanPushedAt');
        rec['syncRepairedBy'] = flagKey;
        await box.put(k, rec);
        stats[statKey] = stats[statKey]! + 1;
      }
    }

    await reopen(LocalStorageService.entriesBox, 'tokensReopened', countChecked: true);
    await reopen(LocalStorageService.prescriptionsBox, 'prescriptionsReopened');
    return stats;
  }
}
