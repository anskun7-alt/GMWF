// lib/services/request_cloud_feed.dart
//
// How a PC without a LAN link (HQ) gets requests and their decisions from the cloud
// (2026-12-03).
//
// The bug: the Requests screen and the bell read `branches/<b>/<collection>` with
// `.limit(100)` and no order. Firestore then returns the first 100 document ids only,
// so once a branch had more than 100 requests the newest ones (and decisions on them)
// never arrived, and a request that fell out of that window was reported "removed" and
// deleted from this PC. Two PCs with the same account showed different lists.
//
// Now:
//   • the live query is "every request still pending" (no limit);
//   • a request that leaves that query was decided (or deleted) somewhere: it is read
//     once and its decided copy is stored. It is deleted here only when it no longer
//     exists in the cloud;
//   • the Requests screen also fetches the last 100 decided ones for its history tabs.

import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'branch_scope.dart';
import 'local_storage_service.dart';

class RequestCloudFeed {
  RequestCloudFeed._();

  static const String editBox = 'local_edit_requests';
  static const List<String> collections = ['edit_requests', 'dispense_edit_requests', 'restock_requests'];

  /// Cloud branch ids to read for the branch chosen on screen ('all' = every branch).
  static List<String> branchesFor(String branchId, {Iterable<String> known = const []}) {
    var b = branchId.toLowerCase().trim();
    // Own branch only (user, 2026-12-09): a non-HQ account reads its own branch's requests,
    // whatever the screen / push payload named.
    final home = BranchScope.homeBranch();
    if (home != null && !BranchScope.canAccessOtherBranches() && canonicalBranch(b) != home) b = home;
    if (b.isEmpty || b == 'all' || b == 'global') {
      final all = <String>{'karachi', 'gujrat', 'grt', 'sialkot', 'skt', 'rawalpindi', 'rwp', 'jalalpurjattan', 'main'};
      for (final k in known) {
        final id = k.toLowerCase().trim();
        if (id.isNotEmpty && id != 'all' && id != 'global') all.add(id);
      }
      return all.toList();
    }
    if (b.contains('gujrat') || b == 'grt' || b == 'gjt') return ['gujrat', 'grt'];
    if (b.contains('sialkot') || b == 'skt') return ['sialkot', 'skt'];
    if (b.contains('rawalpindi') || b == 'rwp') return ['rawalpindi', 'rwp'];
    // Uploads go to 'jalalpurjattan'; the screen may hold 'jalalpur_jattan' / 'jlj'.
    if (b.contains('jalalpur') || b == 'jlj') return {'jalalpurjattan', b}.toList();
    // Karachi camps: uploads go to 'karachi'; older ones may sit under the camp id.
    if (canonicalBranch(b) == 'karachi') return {'karachi', 'saddar', 'haji_camp', b}.toList();
    return [b];
  }

  /// One spelling per branch for comparing request branches (never a session fallback).
  /// Known aliases: grt/gjt → gujrat, skt → sialkot, rwp/pindi → rawalpindi,
  /// jalalpur_jattan/jlj → jalalpurjattan, saddar/haji_camp/khi/karachi_* → karachi.
  static String canonicalBranch(String? branch) {
    final raw = (branch ?? '').toLowerCase().trim();
    if (raw.isEmpty) return '';
    if (raw.contains('karachi') || raw == 'khi' || raw.contains('saddar') || raw.contains('haji') || raw.contains('kapay')) {
      return 'karachi';
    }
    if (raw.contains('gujrat') || raw == 'grt' || raw == 'gjt') return 'gujrat';
    if (raw.contains('sialkot') || raw == 'skt') return 'sialkot';
    if (raw.contains('rawalpindi') || raw == 'rwp' || raw.contains('pindi')) return 'rawalpindi';
    if (raw.contains('jalalpur') || raw == 'jlj') return 'jalalpurjattan';
    return raw;
  }

  /// Whether a request of [requestBranch] belongs to [screenBranch] ('all' / 'global' = any).
  /// Pure: alias rules only.
  static bool sameBranch(String? requestBranch, String? screenBranch) {
    final s = (screenBranch ?? '').toLowerCase().trim();
    if (s.isEmpty || s == 'all' || s == 'global') return true;
    final r = (requestBranch ?? '').toLowerCase().trim();
    if (r.isEmpty) return true;
    return canonicalBranch(r) == canonicalBranch(s);
  }

  /// Branch ids this PC knows (for 'all').
  static List<String> knownBranchIds() {
    if (!Hive.isBoxOpen(LocalStorageService.branchesBox)) return const [];
    return [
      for (final item in Hive.box(LocalStorageService.branchesBox).values)
        if (item is Map && item['id'] != null) item['id'].toString(),
    ];
  }

  static CollectionReference<Map<String, dynamic>> _col(String branch, String col) =>
      FirebaseFirestore.instance.collection('branches').doc(branch).collection(col);

  /// Every request of one branch collection that is still waiting for a decision.
  static Query<Map<String, dynamic>> pending(String branch, String col) =>
      _col(branch, col).where('status', isEqualTo: 'pending');

  /// The latest decided requests (history tabs).
  static Query<Map<String, dynamic>> recentDecided(String branch, String col) =>
      _col(branch, col).orderBy('reviewedAt', descending: true).limit(100);

  /// A cloud document as the local record (same fields the screens always stored).
  static Map<String, dynamic> normalise(String id, Map data, String branch, String col) {
    final d = Map<String, dynamic>.from(data);
    d['id'] ??= id;
    d['requestId'] ??= id;
    d['branchId'] ??= branch;
    d['collection'] = col;
    if (col == 'restock_requests' && d['type'] == null) {
      d['type'] = 'add_stock';
      d['requestType'] = 'add_stock';
    }
    for (final f in const ['requestedAt', 'createdAt', 'reviewedAt', 'approvedAt']) {
      if (d[f] is Timestamp) d[f] = (d[f] as Timestamp).toDate().toIso8601String();
    }
    return d;
  }

  /// True when the local copy must stay: it is decided and the cloud copy still says
  /// pending (the decision has not been uploaded yet, or a late write reverted it).
  static bool localDecisionStands(Map? existing, Map incoming) {
    if (existing == null) return false;
    final remote = (incoming['status'] ?? 'pending').toString().toLowerCase().trim();
    return LocalStorageService.isDecidedRequestStatus(existing['status']) &&
        !LocalStorageService.isDecidedRequestStatus(remote);
  }

  /// The local copy of a request, from either box.
  static Map? localCopy(String id) {
    Map? pick(String boxName) {
      if (!Hive.isBoxOpen(boxName)) return null;
      final v = Hive.box(boxName).get(id);
      return v is Map ? v : null;
    }

    return pick(editBox) ?? pick(LocalStorageService.restockRequestsBox);
  }

  static Future<void> _put(String id, Map<String, dynamic> d, String col) async {
    if (col == 'restock_requests' && Hive.isBoxOpen(LocalStorageService.restockRequestsBox)) {
      await Hive.box(LocalStorageService.restockRequestsBox).put(id, d);
    }
    if (Hive.isBoxOpen(editBox)) await Hive.box(editBox).put(id, d);
  }

  static Future<void> _delete(String id, String col) async {
    if (Hive.isBoxOpen(editBox)) await Hive.box(editBox).delete(id);
    if (col == 'restock_requests' && Hive.isBoxOpen(LocalStorageService.restockRequestsBox)) {
      await Hive.box(LocalStorageService.restockRequestsBox).delete(id);
    }
  }

  /// What to do with the local copy once the cloud copy is known: 'keep' (local decision
  /// stands), 'store' (take the cloud copy) or 'delete' (gone from the cloud).
  static String actionFor({required Map? existing, required Map<String, dynamic>? cloud}) {
    if (cloud == null) return 'delete';
    if (localDecisionStands(existing, cloud)) return 'keep';
    return 'store';
  }

  /// A request left the pending query: it was decided on another PC, or deleted. Reads it
  /// once and stores what the cloud holds now. With no answer (offline) nothing changes.
  static Future<void> leftPending(DocumentSnapshot<Map<String, dynamic>> doc, String branch, String col) async {
    try {
      final fresh = await doc.reference.get(const GetOptions(source: Source.server)).timeout(const Duration(seconds: 10));
      final data = fresh.data();
      final cloud = (fresh.exists && data != null) ? normalise(doc.id, data, branch, col) : null;
      switch (actionFor(existing: localCopy(doc.id), cloud: cloud)) {
        case 'delete':
          await _delete(doc.id, col);
        case 'store':
          await _put(doc.id, cloud!, col);
      }
    } catch (e) {
      debugPrint('[RequestCloudFeed] ${doc.id} left pending, not re-read yet: $e');
    }
  }
}
