import 'package:gmwf/utils/quiet_log.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:hive/hive.dart';

import 'deleted_records.dart';
import 'local_storage_service.dart';

/// Which copy of a user account wins, and when an account counts as deleted (2026-12-03).
///
/// Before this, nothing compared times: every upload forced the account back to "active",
/// every download overwrote this PC's copy (even an unsent edit), and a deleted account
/// lived on in other PCs and came back from there. Rules now:
/// * an edit carries `updatedAt` (UTC ISO) and `pendingSync: true` until uploaded;
/// * the newer `updatedAt` wins; an unsent local edit is only replaced by a NEWER cloud copy;
/// * a deleted account is on the shared list ([DeletedRecords.user], by uid, e-mail and
///   username) and is never written back by an upload, download or LAN message.
class UserRecordRules {
  UserRecordRules._();

  static String _s(Object? v) => (v ?? '').toString().trim().toLowerCase();

  /// The account's ids for the deleted list: uid (as is), e-mail and username (lower case).
  static List<String> idsOf({Object? uid, Object? email, Object? username}) => [
        (uid ?? '').toString().trim(),
        _s(email),
        _s(username),
      ].where((e) => e.isNotEmpty).toList();

  static bool isDeletedUser({Object? uid, Object? email, Object? username}) {
    final u = (uid ?? '').toString().trim();
    // The uid alone decides when there is one: a deleted account's username / e-mail may be
    // given to a NEW account later (new uid), which must not be treated as deleted.
    if (u.isNotEmpty) return DeletedRecords.isDeleted(DeletedRecords.user, u);
    return DeletedRecords.anyDeleted(DeletedRecords.user, [_s(email), _s(username)]);
  }

  static bool isDeletedRecord(Map m) =>
      isDeletedUser(uid: m['uid'] ?? m['id'], email: m['email'], username: m['usernameLower'] ?? m['username']);

  static DateTime? updatedAtOf(Map? m) {
    final v = m?['updatedAt'];
    if (v is Timestamp) return v.toDate().toUtc();
    if (v is DateTime) return v.toUtc();
    if (v is String) return DateTime.tryParse(v)?.toUtc();
    if (v is Map && v['_seconds'] is num) {
      return DateTime.fromMillisecondsSinceEpoch(((v['_seconds'] as num) * 1000).round(), isUtc: true);
    }
    return null;
  }

  /// Should a cloud / LAN copy replace this PC's copy?
  static bool takeIncoming(Map? local, Map incoming) {
    if (local == null) return true;
    final mine = updatedAtOf(local);
    final theirs = updatedAtOf(incoming);
    if (local['pendingSync'] == true) {
      // An unsent edit here: only a later edit made elsewhere replaces it.
      return mine != null && theirs != null && theirs.isAfter(mine);
    }
    if (mine != null && theirs != null && mine.isAfter(theirs)) return false;
    return true;
  }

  /// Is the account [uid] (copy [data] read from the cloud / LAN) deleted by the shared list?
  /// A copy that is not marked deleted and was changed AFTER the delete was restored on some
  /// PC: it is taken off this PC's list and counts as live.
  static bool listedDeleted(Map data, String uid) {
    final email = data['email'];
    final username = data['usernameLower'] ?? data['username'];
    if (!isDeletedUser(uid: uid, email: email, username: username)) return false;
    final markedDeleted = data['isDeleted'] == true || _s(data['status']) == 'deleted';
    if (markedDeleted) return true;
    final t = DeletedRecords.deletedAt(DeletedRecords.user, uid);
    final u = updatedAtOf(data);
    if (t != null && u != null && u.isAfter(t)) {
      DeletedRecords.remove(DeletedRecords.user, uid, cloud: false);
      return false;
    }
    return true;
  }

  static bool _isRootDoc(DocumentSnapshot d) => d.reference.parent.id == 'users' && d.reference.parent.parent == null;

  /// One cloud copy per account (by uid). The main record `users/<uid>` wins; a branch copy
  /// replaces it only when it is newer AND names the same branch. Without the main record,
  /// the newest branch copy is used. Docs with no uid are kept as they are.
  static List<DocumentSnapshot> pickAccountDocs(List<DocumentSnapshot> docs) {
    final byUid = <String, DocumentSnapshot>{};
    final rest = <DocumentSnapshot>[];
    for (final d in docs) {
      final raw = d.data();
      if (raw is! Map) continue;
      final uid = (raw['uid'] ?? raw['id'] ?? d.id).toString().trim();
      if (uid.isEmpty) {
        rest.add(d);
        continue;
      }
      final cur = byUid[uid];
      if (cur == null) {
        byUid[uid] = d;
        continue;
      }
      final curData = cur.data() as Map;
      final dRoot = _isRootDoc(d);
      final cRoot = _isRootDoc(cur);
      final dt = updatedAtOf(raw);
      final ct = updatedAtOf(curData);
      final newer = dt != null && (ct == null || dt.isAfter(ct));
      if (dRoot && !cRoot) {
        // Main record over a branch copy unless the branch copy is newer for the same branch.
        final sameBranch = _s(raw['branchId']) == _s(curData['branchId']);
        final branchNewer = ct != null && (dt == null || ct.isAfter(dt));
        if (!(sameBranch && branchNewer)) byUid[uid] = d;
      } else if (!dRoot && cRoot) {
        final sameBranch = _s(raw['branchId']) == _s(curData['branchId']);
        if (sameBranch && newer) byUid[uid] = d;
      } else if (newer) {
        byUid[uid] = d;
      }
    }
    return [...byUid.values, ...rest];
  }

  /// Fills missing status fields with "active". Never overrides the record's own values.
  static void applyStatusDefaults(Map<String, dynamic> m) {
    final deleted = m['isDeleted'] == true || _s(m['status']) == 'deleted';
    final revoked = m['isRevoked'] == true || m['accessRevoked'] == true || _s(m['status']) == 'revoked';
    m['isDeleted'] ??= false;
    if (!deleted && !revoked) {
      m['status'] ??= 'active';
      m['accountStatus'] ??= m['status'];
      m['isActive'] ??= true;
      m['isRevoked'] ??= false;
      m['accessRevoked'] ??= false;
    }
  }

  /// Branches whose copy of the user must be removed because the user moved away from them.
  static List<String> staleBranchesOf(Map action, String currentBranch) {
    final raw = action['staleBranchIds'];
    if (raw is! List) return const [];
    final cur = _s(currentBranch);
    return raw
        .map((e) => _s(e))
        .where((b) => b.isNotEmpty && b != cur && b != 'all' && b != 'global')
        .toSet()
        .toList();
  }

  /// Every key of the users box holding a copy of this account.
  static List<dynamic> keysOf(Box box, {String uid = '', String email = '', String username = ''}) {
    final u = uid.trim();
    final e = _s(email);
    final n = _s(username);
    final out = <dynamic>{};
    for (final k in [
      if (u.isNotEmpty) u,
      if (u.isNotEmpty) 'user:$u',
      if (e.isNotEmpty) e,
      if (e.isNotEmpty) 'user:$e',
      if (n.isNotEmpty) n,
      if (n.isNotEmpty) 'user:$n',
    ]) {
      if (box.containsKey(k)) out.add(k);
    }
    for (final k in box.keys) {
      final v = box.get(k);
      if (v is! Map) continue;
      final vu = (v['uid'] ?? v['id'] ?? '').toString().trim();
      if (u.isNotEmpty && vu == u) {
        out.add(k);
      } else if (u.isEmpty || vu.isEmpty) {
        if ((e.isNotEmpty && _s(v['email']) == e) ||
            (n.isNotEmpty && (_s(v['usernameLower']) == n || _s(v['username']) == n))) {
          out.add(k);
        }
      }
    }
    return out.toList();
  }

  /// After a successful upload: clears `pendingSync` on this PC's copies, unless a newer
  /// edit was made after the uploaded one.
  static Future<void> markUploaded({required String uid, DateTime? uploadedUpdatedAt}) async {
    try {
      if (!Hive.isBoxOpen(LocalStorageService.usersBox)) return;
      final box = Hive.box(LocalStorageService.usersBox);
      final now = DateTime.now().toIso8601String();
      final puts = <dynamic, dynamic>{};
      for (final k in keysOf(box, uid: uid)) {
        final v = box.get(k);
        if (v is! Map) continue;
        final mine = updatedAtOf(v);
        if (uploadedUpdatedAt != null && mine != null && mine.isAfter(uploadedUpdatedAt)) continue;
        puts[k] = Map<String, dynamic>.from(v)
          ..['pendingSync'] = false
          ..['cloudPushedAt'] = now;
      }
      if (puts.isNotEmpty) await box.putAll(puts);
    } catch (e, st) { logQuiet(e, st, 'user_record_rules#1'); }
  }

  /// Removes from this PC every copy of the accounts on the shared deleted list.
  static Future<int> removeDeletedLocally() async {
    final deleted = DeletedRecords.ids(DeletedRecords.user);
    if (deleted.isEmpty || !Hive.isBoxOpen(LocalStorageService.usersBox)) return 0;
    final box = Hive.box(LocalStorageService.usersBox);
    final drop = <dynamic>[];
    for (final k in box.keys) {
      final v = box.get(k);
      if (v is Map && isDeletedRecord(v)) drop.add(k);
    }
    if (drop.isNotEmpty) await box.deleteAll(drop);
    return drop.length;
  }
}
