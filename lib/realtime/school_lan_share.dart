// lib/realtime/school_lan_share.dart
//
// User, 2026-12-09: "the server will also now route the school data so that it is accessible
// for other connected users as well". A School record saved on one PC reached the other PCs of
// the branch only through the cloud (their next School sync, or never while the daily quota
// pause was on).
//
// How it works:
//  * When a School record is queued for upload (SchoolStore.put → enqueueSync), this PC also
//    sends it over the LAN as [event] (only while linked to the branch's server).
//  * The LAN server keeps a copy and forwards it to the branch's desks (own branch only, see
//    LanBranchGate). Every receiver merges it with the same rule as a cloud download
//    (SchoolMerge: last write wins on lastModified; a pending local edit is never replaced
//    by an older copy) and stores it without queueing an upload.
//  * The PC that saved the record still uploads it, once. Nobody else does.
//  * New event: older builds ignore it on desks. All PCs of a branch update together.

import 'package:flutter/foundation.dart';
import 'package:gmwf/utils/quiet_log.dart';

import '../pages/school/core/school_branch_id.dart';
import '../pages/school/core/school_merge.dart';
import '../pages/school/core/school_store.dart';
import '../services/branch_scope.dart';
import 'realtime_manager.dart';

class SchoolLanShare {
  SchoolLanShare._();

  /// PC → server → desks of the branch.
  static const String event = 'school_record_saved';

  /// Tests only: messages that would have been sent.
  @visibleForTesting
  static final List<Map<String, dynamic>> debugSent = [];
  @visibleForTesting
  static bool debugCapture = false;

  /// `branches/<b>/<school collection>` → (branch, collection), else null.
  static (String, SchoolCollection)? parsePath(String? colPath) {
    final parts = (colPath ?? '').split('/');
    if (parts.length != 3 || parts[0] != 'branches') return null;
    final c = SchoolCollection.byName(parts[2]);
    if (c == null) return null;
    final b = SchoolBranchId.normalize(parts[1]);
    if (b == SchoolBranchId.all) return null;
    return (b, c);
  }

  /// The LAN message for a queued School upload [item], or null when it is not one.
  static Map<String, dynamic>? messageFor(Map item) {
    final parsed = parsePath(item['collection']?.toString());
    if (parsed == null) return null;
    final docId = (item['docId'] ?? '').toString().trim();
    final data = item['data'];
    if (docId.isEmpty || data is! Map) return null;
    if ((item['action'] ?? 'set').toString().toLowerCase() == 'delete') return null; // nothing is deleted
    final record = Map<String, dynamic>.from(data)
      ..remove('localBox')
      ..remove('localKey');
    return {
      'event_type': event,
      'branchId': parsed.$1,
      'data': {
        'branchId': parsed.$1,
        'collection': parsed.$2.name,
        'docId': docId,
        'record': record,
      },
    };
  }

  /// Called for every queued upload: shares School records with the branch's other PCs.
  static void shareQueued(Map item) {
    try {
      final msg = messageFor(item);
      if (msg == null) return;
      if (debugCapture) {
        debugSent.add(msg);
        return;
      }
      final rm = RealtimeManager();
      if (!rm.isLinkAlive) return; // the cloud sync brings it later
      rm.sendMessage(msg);
    } catch (e, st) {
      logQuiet(e, st, 'school_lan_share#send');
    }
  }

  /// Applies a received [message]. Returns true when the local copy changed.
  static Future<bool> apply(Map message) async {
    try {
      final d = message['data'];
      if (d is! Map) return false;
      final c = SchoolCollection.byName((d['collection'] ?? '').toString());
      final branch = SchoolBranchId.normalize((d['branchId'] ?? message['branchId'] ?? '').toString());
      final id = (d['docId'] ?? '').toString().trim();
      final rec = d['record'];
      if (c == null || branch == SchoolBranchId.all || id.isEmpty || rec is! Map) return false;
      if (!BranchScope.isHomeBranch(branch)) return false; // another branch's record: not kept here
      await SchoolStore.openBox(c.box);
      final remote = SchoolStore.sanitize(rec);
      final local = SchoolStore.get(c, branch, id);
      final result = c.isDayLog ? SchoolMerge.mergeDayLog(local, remote) : SchoolMerge.mergeRecord(local, remote);
      if (identical(result.record, local)) return false;
      // Stored as received, never queued here: the PC that saved it uploads it.
      await SchoolStore.putFromCloud(c, branch, id, {...result.record, 'lanReceivedAt': DateTime.now().toIso8601String()});
      return true;
    } catch (e, st) {
      logQuiet(e, st, 'school_lan_share#apply');
      return false;
    }
  }
}
