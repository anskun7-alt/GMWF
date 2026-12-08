// lib/services/branch_scope.dart
//
// User rule (2026-12-04): a PC downloads, uploads and shows ONLY its own branch's data (and that
// branch's camps, e.g. Karachi → saddar / haji_camp). Only HQ Manager, Chairman and CEO (plus
// the global "super admin" / "global admin" accounts) may see, download or edit other branches.
// Even for them, other-branch data VIEWED on a PC is never queued by a background sweep: only
// the direct save of a record they created / edited here is uploaded.
//
// Why: the Gujrat LAN server queue held 2,357 save_entry items (jalalpurjattan 540, karachi 292)
// because the periodic sweep queued every local token of any branch that had no upload proof.

import 'package:gmwf/utils/quiet_log.dart';
import 'package:gmwf/services/branch_records.dart';
import 'dart:async';

import 'package:hive_flutter/hive_flutter.dart';

import 'cloud/sync_log.dart';
import 'local_storage_service.dart';
import 'request_cloud_feed.dart';

class BranchScope {
  BranchScope._();

  /// Tests only: the PC's branch / the signed-in role.
  static String? debugHomeBranch;
  static String? debugRole;

  /// Roles that may see / download / edit other branches (normalised: lower case, no spaces,
  /// underscores or dashes). Plain "admin" is NOT included: in this app a branch can have its own
  /// admin; only the explicitly global admin accounts count as HQ.
  static const Set<String> otherBranchRoles = {
    'hqmanager',
    'chairman',
    'ceo',
    'superadmin',
    'globaladmin',
  };

  static String normaliseRole(String? role) =>
      (role ?? '').toLowerCase().replaceAll(RegExp(r'[\s_\-]+'), '').trim();

  /// HQ Manager, Chairman, CEO (and global / super admin).
  static bool canAccessOtherBranches([String? role]) {
    final r = normaliseRole(role ?? debugRole ?? LocalStorageService.getActiveUserRole());
    return otherBranchRoles.contains(r);
  }

  static bool _isWildcard(String b) =>
      b.isEmpty || b == 'all' || b == 'global' || b == 'hq' || b == 'default' || b == 'null';

  /// This PC's own branch (canonical), or null when unknown (no login yet, or an HQ account
  /// with no physical branch).
  static String? homeBranch() {
    String? pick(String? raw) {
      final b = (raw ?? '').toLowerCase().trim();
      if (_isWildcard(b) || !LocalStorageService.isValidBranchId(b)) return null;
      return RequestCloudFeed.canonicalBranch(b);
    }

    if (debugHomeBranch != null) return pick(debugHomeBranch);
    try {
      final fromUser = pick(LocalStorageService.getActiveUserBranchId());
      if (fromUser != null) return fromUser;
      if (Hive.isBoxOpen('app_settings')) {
        final s = Hive.box('app_settings');
        for (final k in const ['branchId', 'current_branch_id']) {
          final v = pick(s.get(k)?.toString());
          if (v != null) return v;
        }
      }
    } catch (e, st) { logQuiet(e, st, 'branch_scope#1'); }
    return null;
  }

  /// This PC's branch id plus its camp ids / known aliases (all lower case).
  static Set<String> homeBranches({String? home}) {
    home = home != null ? RequestCloudFeed.canonicalBranch(home) : homeBranch();
    if (home == null || _isWildcard(home)) return const {};
    final out = <String>{home};
    if (home == 'karachi') out.addAll(const ['saddar', 'haji_camp', 'hajicamp', 'haji', 'kapaya', 'kapayya']);
    if (home == 'jalalpurjattan') out.addAll(const ['jalalpur_jattan', 'jlj']);
    if (home == 'gujrat') out.addAll(const ['grt', 'gjt']);
    try {
      if (Hive.isBoxOpen('local_branches')) {
        for (final rec in BranchRecords.allById().entries) {
          final val = rec.value;
          final id = (val['id'] ?? rec.key)
              .toString()
              .toLowerCase()
              .trim();
          if (RequestCloudFeed.canonicalBranch(id) != home) continue;
          final camps = val['camps'];
          if (camps is! List) continue;
          for (final c in camps) {
            final cId = (c is Map ? c['id'] : c)?.toString().toLowerCase().trim() ?? '';
            if (cId.isNotEmpty) {
              out.add(cId);
              out.add('${home}_$cId');
            }
          }
        }
      }
    } catch (e, st) { logQuiet(e, st, 'branch_scope#2'); }
    return out;
  }

  /// Whether [branchId] is this PC's branch or one of its camps. Wildcards / empty count as home
  /// (the record falls back to this PC's branch). When this PC's branch is unknown and the user
  /// is not HQ, everything counts as home (nothing is filtered before a login).
  /// [home] overrides this PC's branch (e.g. the LAN server's own branch id).
  static bool isHomeBranch(String? branchId, {String? home}) {
    final b = (branchId ?? '').toLowerCase().trim();
    if (_isWildcard(b)) return true;
    final homes = homeBranches(home: home);
    if (homes.isEmpty) return !canAccessOtherBranches();
    if (homes.contains(b)) return true;
    home = homes.first; // canonical id is added first
    if (RequestCloudFeed.canonicalBranch(b) == home) return true;
    if (b.startsWith('${home}_') || b.startsWith('$home-')) return true;
    return false;
  }

  /// The branch a record (or queue item) belongs to.
  static String recordBranch(Map rec) {
    for (final f in const ['branchId', 'branch', 'branch_id']) {
      final v = (rec[f] ?? '').toString().trim();
      if (v.isNotEmpty) return v;
    }
    final d = rec['data'];
    if (d is Map) {
      for (final f in const ['branchId', 'branch', 'branch_id']) {
        final v = (d[f] ?? '').toString().trim();
        if (v.isNotEmpty) return v;
      }
    }
    return '';
  }

  static bool isHomeRecord(Map rec, {String? home}) => isHomeBranch(recordBranch(rec), home: home);

  /// Whether this PC may read [branchId] from the cloud.
  static bool mayDownload(String? branchId) {
    final b = (branchId ?? '').toLowerCase().trim();
    if (canAccessOtherBranches()) return true;
    if (b == 'all' || b == 'global' || b == 'hq') return homeBranch() == null;
    return isHomeBranch(b);
  }

  // ── Sweeps ────────────────────────────────────────────────────────────────

  static const Symbol _sweepKey = #gmwfBranchScopeSweep;

  /// Runs a background sweep / backfill. Anything it queues for another branch is dropped by
  /// [LocalStorageService.enqueueSync] (zone value, so a direct save made by the user while the
  /// sweep runs is not affected).
  static Future<T> runSweep<T>(Future<T> Function() body) =>
      runZoned(body, zoneValues: {_sweepKey: true});

  static bool get inSweep => Zone.current[_sweepKey] == true;

  /// Runs [body] as normal (non-sweep) code, e.g. the upload pass started at a sweep's end.
  static Future<T> runOutsideSweep<T>(Future<T> Function() body) =>
      runZoned(body, zoneValues: {_sweepKey: false});

  static final Map<String, int> droppedBySweep = {};

  /// Called by enqueueSync: false = do not queue (a sweep found another branch's record).
  static bool allowEnqueue(Map action) {
    if (!inSweep) return true;
    final b = recordBranch(action);
    if (isHomeBranch(b)) return true;
    final k = '${b.toLowerCase()}/${action['type']}';
    droppedBySweep[k] = (droppedBySweep[k] ?? 0) + 1;
    return false;
  }

  /// Record saves a non-HQ user may only make for this PC's branch. (Employee / user saves are
  /// left out: a branch transfer legitimately names the other branch.)
  static const Set<String> branchRecordTypes = {
    'save_entry',
    'save_prescription',
    'save_patient',
    'save_donation',
    'save_dasterkhwan_tokens',
    'save_dasterkhwan_food_log',
    'save_attendance_record',
  };

  /// Direct saves: false when a non-HQ user's save names another branch (refused).
  static bool allowDirectSave(Map action) {
    if (inSweep) return true;
    final type = (action['type'] ?? '').toString();
    if (!branchRecordTypes.contains(type)) return true;
    if (canAccessOtherBranches()) return true;
    if (homeBranch() == null) return true;
    final b = recordBranch(action);
    if (isHomeBranch(b)) return true;
    SyncLog.write('[BranchScope] refused $type for branch "$b" (home ${homeBranch()}, '
        'role ${debugRole ?? LocalStorageService.getActiveUserRole()})');
    return false;
  }

  // ── Downloads ─────────────────────────────────────────────────────────────

  /// Stamps a record that came down from the cloud as uploaded, so no sweep / repair ever
  /// queues it again. A local copy with an unsent edit keeps its pending flags.
  static Map<String, dynamic> stampDownloaded(Map<String, dynamic> rec, {Map? existing, DateTime? now}) {
    if (existing != null) {
      final localPending = existing['pendingSync'] == true ||
          existing['syncStatus'] == 'pending' ||
          (existing['synced'] == false && !LocalStorageService.hasCloudUploadProof(existing));
      if (localPending) {
        for (final f in const ['synced', 'syncStatus', 'pendingSync', 'cloudSyncedAt', 'syncedAt']) {
          if (existing.containsKey(f)) {
            rec[f] = existing[f];
          } else {
            rec.remove(f);
          }
        }
        return rec;
      }
    }
    rec['synced'] = true;
    rec['syncStatus'] = 'synced';
    rec.remove('pendingSync');
    if (!LocalStorageService.hasCloudUploadProof(rec)) {
      rec['cloudSyncedAt'] = (now ?? DateTime.now()).toIso8601String();
    }
    rec['downloadedFromCloud'] = true;
    return rec;
  }

  // ── One-time queue cleanup ────────────────────────────────────────────────

  static const String cleanupFlag = 'branch_scope_queue_cleanup_v1';

  /// Item types the sweeps create (dropped for other branches when the author is unknown).
  static const Set<String> sweepTypes = {
    'save_entry',
    'save_prescription',
    'save_patient',
    'save_donation',
    'save_donation_box',
    'save_box_opening',
    'save_dasterkhwan_tokens',
    'save_dasterkhwaan_tokens',
    'save_dasterkhwan_food_log',
    'save_employee',
    'save_attendance_record',
    'save_madrassa_student',
    'save_madrassa_daily_log',
    'save_school_student',
    'save_school_teacher',
    'save_school_grade',
    'save_school_fee',
    'save_dispensary',
    'save_dispensary_record',
  };

  /// Whether the cleanup drops this queue item.
  static bool cleanupDrops(Map item) {
    final b = recordBranch(item);
    if (isHomeBranch(b)) return false;
    if (canAccessOtherBranches(item['byRole']?.toString())) return false; // HQ edit made here
    final type = (item['type'] ?? '').toString();
    return sweepTypes.contains(type) || item['backlog'] == true;
  }

  /// Once per PC: removes other-branch sweep items from sync_queue / server_sync_queue.
  /// Never touches local records. Returns counts per "branch/type".
  static Future<Map<String, int>> cleanupQueuesIfNeeded({bool force = false}) async {
    final counts = <String, int>{};
    try {
      final flags = await LocalStorageService.ensureBoxOpen('app_flags');
      if (!force && flags.get(cleanupFlag) != null) return counts;
      if (homeBranch() == null) return counts; // try again once this PC knows its branch
      for (final boxName in [LocalStorageService.syncBox, 'server_sync_queue']) {
        final box = await LocalStorageService.ensureBoxOpen(boxName);
        final drop = <dynamic>[];
        for (final k in box.keys.toList()) {
          final v = box.get(k);
          if (v is! Map || !cleanupDrops(v)) continue;
          drop.add(k);
          final key = '$boxName:${recordBranch(v).toLowerCase()}/${v['type']}';
          counts[key] = (counts[key] ?? 0) + 1;
        }
        if (drop.isNotEmpty) await box.deleteAll(drop);
      }
      await flags.put(cleanupFlag, {'at': DateTime.now().toIso8601String(), 'home': homeBranch(), 'removed': counts});
      final total = counts.values.fold<int>(0, (a, b) => a + b);
      SyncLog.write('[BranchScope] $cleanupFlag: removed $total other-branch queue items '
          '(home ${homeBranch()}): $counts');
    } catch (e) {
      SyncLog.write('[BranchScope] $cleanupFlag failed (retry next start): $e');
    }
    return counts;
  }
}
