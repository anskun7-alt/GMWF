// Tokens kept on this PC under a branch their number does not belong to (serial_branch.dart)
// leave the token box on every start. They are copies: the real token is under its own branch.
// Nothing is deleted: each one moves to `local_entries_merged` (mergedRule 'other_branch').

import '../utils/quiet_log.dart';
import 'cloud/sync_log.dart';
import 'local_storage_service.dart';
import 'serial_branch.dart';
import 'token_duplicate_merge.dart';

class MisfiledTokenCleanup {
  MisfiledTokenCleanup._();

  static Future<int> run() async {
    var moved = 0;
    try {
      final box = await LocalStorageService.ensureBoxOpen(LocalStorageService.entriesBox);
      final wrong = <dynamic, Map>{};
      var n = 0;
      for (final k in box.keys.toList()) {
        if (++n % 300 == 0) await Future<void>.delayed(const Duration(milliseconds: 2));
        final v = box.get(k);
        if (v is Map && !SerialBranch.recordFits(v)) wrong[k] = v;
      }
      if (wrong.isEmpty) return 0;
      final kept = await LocalStorageService.ensureBoxOpen(TokenDuplicateMerge.mergedBox);
      final now = DateTime.now().toIso8601String();
      final keys = wrong.keys.toList();
      for (var i = 0; i < keys.length; i += 50) {
        final part = keys.sublist(i, i + 50 > keys.length ? keys.length : i + 50);
        // The copy is safe on disk before the token box lets it go.
        await kept.putAll({
          for (final k in part)
            k: {
              ...Map<String, dynamic>.from(wrong[k]!),
              'mergedAt': now,
              'mergedBy': 'misfiled_token_cleanup',
              'mergedRule': 'other_branch',
            },
        });
        await kept.flush();
        await box.deleteAll(part);
        moved += part.length;
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      SyncLog.write('[SerialBranch] $moved token copies filed under the wrong branch moved to '
          '${TokenDuplicateMerge.mergedBox} (nothing deleted)');
    } catch (e, st) {
      logQuiet(e, st, 'misfiled_token_cleanup#1');
    }
    return moved;
  }
}
