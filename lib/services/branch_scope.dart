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

  // ── Sync branch (user, 2026-12-09) ─────────────────────────────────────────

  static final Set<String> _scopedLogged = {};

  static bool _isGuardianRole(String r) => r.contains('guardian') || r.contains('parent');

  /// The branch SyncService runs for, and its extra "authorised" branches. HQ accounts (and a
  /// PC with no branch yet) keep what the screen asked for. Every other account gets its own
  /// branch and no others. Guardians keep the child's branch (their account has no branch
  /// data of its own; the guardian portal reads only that child).
  static ({String branch, List<String>? authorized}) scopedSyncBranches(
      String asked, List<String>? authorized, {String? role, String? home}) {
    final r = normaliseRole(role ?? debugRole ?? LocalStorageService.getActiveUserRole());
    if (otherBranchRoles.contains(r) || _isGuardianRole(r)) return (branch: asked, authorized: authorized);
    final h = home != null ? RequestCloudFeed.canonicalBranch(home) : homeBranch();
    if (h == null) return (branch: asked, authorized: authorized);
    final a = asked.toLowerCase().trim();
    final branch = (!_isWildcard(a) && isHomeBranch(a, home: h)) ? asked : h;
    if (branch != asked && _scopedLogged.add(asked)) {
      SyncLog.write('[BranchScope] sync asked for "$asked" on a $h account: syncing $h only');
    }
    final auth = authorized?.where((b) => !_isWildcard(b.toLowerCase().trim()) && isHomeBranch(b, home: h)).toList();
    return (branch: branch, authorized: auth == null ? null : (auth.isEmpty ? <String>[h] : auth));
  }

  /// A guardian / parent login (reads only the linked child's branch).
  static bool isGuardianAccount() =>
      _isGuardianRole(normaliseRole(debugRole ?? LocalStorageService.getActiveUserRole()));

  /// Like [mayDownload], but a guardian may read their child's branch (madrassa portal).
  static bool mayDownloadModule(String? branchId) {
    final r = normaliseRole(debugRole ?? LocalStorageService.getActiveUserRole());
    if (_isGuardianRole(r)) return true;
    return mayDownload(branchId);
  }

  /// Whether a downloaded user account is kept on this PC: always for HQ accounts / a PC with
  /// no branch; otherwise accounts of this branch, accounts with no branch, and HQ-level
  /// accounts (they may sign in anywhere).
  ///
  /// The account signed in on THIS PC is always kept (2026-12-10): the Haji Camp server's
  /// account was saved as Sialkot, so the PC counted itself as Sialkot and threw away the
  /// corrected copy (branch Karachi) as "another branch's account". It stayed Sialkot for ever.
  static bool keepDownloadedAccount(Map account, {String? home, String? role, Map? signedIn}) {
    if (canAccessOtherBranches(role)) return true;
    if (isSignedInAccount(account, signedIn: signedIn)) return true;
    final h = home != null ? RequestCloudFeed.canonicalBranch(home) : homeBranch();
    if (h == null) return true;
    if (otherBranchRoles.contains(normaliseRole(account['role']?.toString()))) return true;
    final b = (account['branchId'] ?? account['branch'] ?? '').toString().toLowerCase().trim();
    if (_isWildcard(b)) return true;
    return isHomeBranch(b, home: h);
  }

  /// Whether [account] is the account signed in on this PC (same uid, or same e-mail).
  static bool isSignedInAccount(Map account, {Map? signedIn}) {
    final me = signedIn ?? LocalStorageService.getActiveUserData();
    if (me.isEmpty) return false;
    String s(dynamic v) => (v ?? '').toString().toLowerCase().trim();
    final myUid = s(me['uid'] ?? me['id']);
    final myEmail = s(me['email']);
    final uid = s(account['uid'] ?? account['id']);
    final email = s(account['email']);
    if (myUid.isNotEmpty && uid.isNotEmpty && myUid == uid) return true;
    return myEmail.contains('@') && email == myEmail;
  }

  // ── Upload gate (user, 2026-12-09) ─────────────────────────────────────────

  /// Queue types that may legitimately name another branch for a non-HQ user: an account or
  /// employee moving branch (the old branch's copy is removed), and requests.
  static const Set<String> crossBranchTypes = {
    'save_user', 'delete_user', 'update_user', 'save_employee', 'delete_employee',
    'update_request_status', 'approve_request', 'reject_request', 'request_approved',
    'request_rejected', 'request_created', 'save_edit_request', 'save_restock_request',
    'save_inventory_edit_request', 'save_token_exception_request', 'save_token_reversal_request',
  };

  static String _itemTop(Map item) {
    for (final f in const ['branchId', 'branch', 'branch_id']) {
      final v = (item[f] ?? '').toString().toLowerCase().trim();
      if (v.isNotEmpty) return v;
    }
    return '';
  }

  static String _itemInner(Map item) {
    final d = item['data'];
    if (d is! Map) return '';
    for (final f in const ['branchId', 'branch', 'branch_id']) {
      final v = (d[f] ?? '').toString().toLowerCase().trim();
      if (v.isNotEmpty) return v;
    }
    return '';
  }

  /// Why the upload queue must NOT send [item] now (null = send it). A held item stays in the
  /// queue untouched (nothing deleted) and is logged:
  ///  * the item is filed under one branch but its record says another (it would be uploaded
  ///    as the wrong branch's data);
  ///  * a non-HQ PC uploading another branch's record;
  ///  * an HQ account (no branch of its own) uploading a record with no branch at all
  ///    (it used to be filed under Karachi).
  static String? uploadHoldReason(Map item, {String? home, String? role}) {
    final type = (item['type'] ?? '').toString();
    final top = _itemTop(item);
    final inner = _itemInner(item);
    final topSet = !_isWildcard(top);
    final innerSet = !_isWildcard(inner);
    if (topSet && innerSet &&
        RequestCloudFeed.canonicalBranch(top) != RequestCloudFeed.canonicalBranch(inner) &&
        !isHomeBranch(inner, home: RequestCloudFeed.canonicalBranch(top)) &&
        !crossBranchTypes.contains(type)) {
      return 'filed under "$top" but the record is "$inner"';
    }
    final b = topSet ? top : (innerSet ? inner : '');
    final hq = canAccessOtherBranches(role);
    final myHome = home != null ? RequestCloudFeed.canonicalBranch(home) : homeBranch();
    if (b.isEmpty) {
      if (top == 'all' || top == 'global' || inner == 'all' || inner == 'global') return null; // app-wide
      if (hq && myHome == null && branchRecordTypes.contains(type)) {
        return 'no branch on the record (HQ account with no branch)';
      }
      return null; // this user's own record: their own branch
    }
    if (hq || myHome == null) return null;
    if (isHomeBranch(b, home: myHome)) return null;
    if (crossBranchTypes.contains(type)) return null;
    return 'record of branch "$b" on a $myHome PC';
  }

  static final Map<String, int> heldUploads = {};
  static final Map<String, DateTime> _heldLoggedAt = {};

  /// Counts and logs (one line per kind per 30 minutes) a held upload.
  static void noteHeldUpload(Map item, String reason) {
    final kind = '${recordBranch(item).toLowerCase()}/${item['type']}';
    heldUploads[kind] = (heldUploads[kind] ?? 0) + 1;
    final last = _heldLoggedAt[kind];
    if (last != null && DateTime.now().difference(last) < const Duration(minutes: 30)) return;
    _heldLoggedAt[kind] = DateTime.now();
    SyncLog.write('[BranchScope] held upload $kind: $reason (kept in the queue, not sent; '
        '${heldUploads[kind]} so far)');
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
