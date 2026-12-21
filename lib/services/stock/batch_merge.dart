// lib/services/stock/batch_merge.dart
//
// Merge batches / remove a batch on request (user, 2026-12-07).
//
//   • The stock change itself is StockActions.mergeBatches (two once-only movements, the
//     emptied batch marked and hidden, nothing erased).
//   • Who merges directly: nobody since 2026-12-12 (user: "everything now needs approvals");
//     every merge is a request, approved by someone other than the asker.
//     Everyone else sends a `merge_batches` request with a required reason. It travels like
//     a `delete_medicine` request (saved on this PC, queued as save_inventory_edit_request,
//     sent over the LAN as request_created) and is approved on the Requests screen or in
//     Med Inventory. The movement ids come from the request id: approving it twice, or on
//     two PCs, moves the stock once.
//   • "Ask to remove" (a batch with no expiry): always a `delete_medicine` request with a
//     required reason; nobody deletes directly from there.

import 'package:gmwf/utils/quiet_log.dart';
import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../realtime/realtime_events.dart';
import '../../realtime/realtime_manager.dart';
import '../camp_session_service.dart';
import '../cloud_messaging_service.dart';
import '../local_storage_service.dart';
import '../sync_service.dart';
import 'expiry_format.dart';
import 'stock_actions.dart';
import 'stock_delete_archive.dart';
import 'stock_cloud.dart';
import 'stock_ledger.dart';
import 'stock_log.dart';
import 'stock_pool.dart';

class BatchMerge {
  BatchMerge._();

  static const String requestType = 'merge_batches';

  /// The "new request" notice for supervisors. Tests turn it off (no notification plugin).
  static bool notifySupervisors = true;

  /// May this user merge without asking? Never: every stock change needs approval (user,
  /// 2026-12-12), and nobody approves their own request.
  static bool canMergeDirectly({String? branchId}) => false;

  static String _id(Map b) => (b['medicineId'] ?? b['id'] ?? b['_docId'] ?? '').toString().trim();

  static num _qty(Map b) {
    final q = b['quantity'];
    final n = q is num ? q : num.tryParse(q?.toString() ?? '') ?? 0;
    return n < 0 ? 0 : n;
  }

  static String _fmt(num v) => v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(1);

  /// One plain line: what the merge does.
  static String summaryLine(Map from, Map into, {Object? expiry}) {
    final exp = ExpiryFormat.parseMonth(expiry) != null
        ? ExpiryFormat.toStored(expiry)
        : StockActions.mergedExpiryDefault(from['expiryDate'], into['expiryDate']);
    final total = _qty(from) + _qty(into);
    return '${_fmt(_qty(from))} moves into the kept batch, which then holds ${_fmt(total)}'
        '${exp.isEmpty ? '' : ' (expiry ${ExpiryFormat.display(exp)})'}. '
        'The other batch is hidden; its history is kept.';
  }

  static Map<String, dynamic> _item(Map b, StockPool pool, String role) => {
        'name': b['name'],
        'formula': b['formula'] ?? b['name'],
        'type': b['type'],
        'dose': b['dose'] ?? '',
        'expiryDate': ExpiryFormat.storedOrAsWritten(b['expiryDate'] ?? b['expiry']),
        'quantity': _qty(b),
        'medicineId': _id(b),
        'oldId': _id(b),
        'pool': pool.key,
        'campId': pool.camp ?? '',
        'dispensaryId': pool.camp ?? '',
        'mergeRole': role, // 'goes' | 'stays'
      };

  static ({String uid, String name}) _me() {
    final user = LocalStorageService.getActiveUserData();
    final name = LocalStorageService.getActiveUsername();
    final uid = (user['uid'] ?? user['id'] ?? '').toString().trim();
    return (uid: uid.isEmpty ? 'user' : uid, name: name);
  }

  static Future<void> _send(Map<String, dynamic> reqMap, String branchId, {required String noteType, required String note}) async {
    final requestId = reqMap['requestId'].toString();
    await LocalStorageService.saveLocalEditRequest(reqMap);
    await LocalStorageService.enqueueSync({
      'type': 'save_inventory_edit_request',
      'branchId': branchId,
      'requestId': requestId,
      'data': reqMap,
    });
    try {
      RealtimeManager().sendMessage({
        ...RealtimeEvents.payload(type: 'request_created', branchId: branchId, data: reqMap),
      });
    } catch (e) {
      debugPrint('[BatchMerge] LAN send failed: $e');
    }
    try {
      unawaited(SyncService().triggerUpload().catchError((Object _) {}));
    } catch (e, st) { logQuiet(e, st, 'batch_merge#1'); }
    if (!notifySupervisors) return;
    try {
      unawaited(CloudMessagingService()
          .notifySupervisorPendingRequests(
            branchId: branchId,
            campId: (reqMap['campId'] ?? '').toString(),
            requestType: noteType,
            details: note,
          )
          .catchError((Object e) => debugPrint('[BatchMerge] supervisor notification error: $e')));
    } catch (e) {
      debugPrint('[BatchMerge] supervisor notification error: $e');
    }
  }

  /// Sends a `merge_batches` request. [from] goes, [into] stays (records as read from the
  /// stock book, with `quantity`). Returns the request id.
  static Future<String> sendRequest({
    required StockPool pool,
    required Map from,
    required Map into,
    required String reason,
    Object? expiry,
    String? branchId,
  }) async {
    final why = reason.trim();
    if (why.isEmpty) throw 'Write the reason first.';
    final fromId = _id(from), intoId = _id(into);
    if (fromId.isEmpty || intoId.isEmpty || fromId == intoId) throw 'Pick two different batches.';
    final me = _me();
    final branch = (branchId ?? '').trim().isEmpty ? pool.branch : branchId!.trim();
    final camp = pool.camp ?? '';
    final campLabel = camp.isEmpty ? '' : CampSessionService.getCampLabel(camp);
    final keepExpiry = ExpiryFormat.parseMonth(expiry) != null
        ? ExpiryFormat.toStored(expiry)
        : StockActions.mergedExpiryDefault(from['expiryDate'], into['expiryDate']);
    final requestId = 'req_merge_${me.uid}_${DateTime.now().millisecondsSinceEpoch}';
    final items = [_item(from, pool, 'goes'), _item(into, pool, 'stays')];
    final summary = summaryLine(from, into, expiry: keepExpiry);
    final reqMap = <String, dynamic>{
      'id': requestId,
      'requestId': requestId,
      'requestType': requestType,
      'requestedBy': me.uid,
      'requestedByName': me.name,
      'requesterName': me.name,
      'requestedAt': DateTime.now().toIso8601String(),
      'status': 'pending',
      'reason': why,
      'campId': camp,
      'dispensaryId': camp,
      'campName': campLabel,
      'campLabel': campLabel,
      'branchId': branch,
      'pool': pool.key,
      'docId': fromId,
      'summary': summary,
      'merge': {'pool': pool.key, 'fromId': fromId, 'intoId': intoId, 'expiry': keepExpiry},
      'originalData': {
        'name': from['name'],
        'type': from['type'],
        'dose': from['dose'],
        'expiryDate': from['expiryDate'],
        'quantity': _qty(from),
        'campId': camp,
        'dispensaryId': camp,
        'campName': campLabel,
      },
      'draftItems': items,
      'items': items,
    };
    await _send(reqMap, branch,
        noteType: 'Merge Batches',
        note: 'Request to merge two batches of ${from['name'] ?? 'a medicine'} submitted for approval');
    await StockLog.record({
      'id': 'log_$requestId',
      'action': 'merge_requested',
      'requestId': requestId,
      'medicineName': (from['name'] ?? '').toString(),
      'medicineType': (from['type'] ?? '').toString(),
      'dose': (from['dose'] ?? '').toString(),
      'medicineId': intoId,
      'mergedFromId': fromId,
      'pool': pool.key,
      'reason': why,
      'performedBy': me.uid,
      'performedByName': me.name,
      'branchId': branch,
      'campId': camp,
    });
    return requestId;
  }

  /// The (pool, from, into, expiry) of a `merge_batches` request, or null when it names none.
  static ({StockPool pool, String fromId, String intoId, String expiry})? targetOf(Map request) {
    final m = request['merge'];
    var poolKey = '', fromId = '', intoId = '', expiry = '';
    if (m is Map) {
      poolKey = (m['pool'] ?? '').toString();
      fromId = (m['fromId'] ?? '').toString().trim();
      intoId = (m['intoId'] ?? '').toString().trim();
      expiry = (m['expiry'] ?? '').toString();
    }
    if (poolKey.isEmpty) poolKey = (request['pool'] ?? '').toString();
    final pool = StockPool.fromKey(poolKey);
    if (pool == null || fromId.isEmpty || intoId.isEmpty) return null;
    return (pool: pool, fromId: fromId, intoId: intoId, expiry: expiry);
  }

  /// The stored ids of a merge's two batches on this PC (the id as sent, or without / with
  /// the "null--" camp prefix of old records), or null when either is not here at all.
  /// A batch already removed counts as here (mergeBatches then says what happened).
  @visibleForTesting
  static ({String fromId, String intoId})? resolveIds(String fromId, String intoId, StockPool pool) {
    String? find(String id) {
      for (final c in [id, if (id.startsWith('null--')) id.substring(6) else 'null--$id']) {
        if (c.isNotEmpty && StockLedger.item(pool.key, c) != null) return c;
      }
      return null;
    }
    final f = find(fromId.trim());
    final i = find(intoId.trim());
    if (f == null || i == null) return null;
    return (fromId: f, intoId: i);
  }

  /// Applies an approved `merge_batches` request. Throws a plain sentence when the merge
  /// cannot be made (the request then stays pending and the approver can reject it).
  /// Approving again (another PC, the other screen) moves nothing more.
  static Future<double> applyRequest(Map request, {String? approvedBy}) async {
    final reqId = (request['requestId'] ?? request['id'] ?? '').toString().trim();
    final t = targetOf(request);
    if (t == null) throw 'This merge request does not say which batches to merge.';
    if (reqId.isEmpty) throw 'This merge request has no id.';
    await StockLedger.ensureOpen();
    // The approving PC must hold both batches of that place. An HQ PC often has no copy of a
    // camp's stock (2026-12-21: "One of the batches is not in this stock place any more" on
    // every Haji Camp merge): read the place's stock from the cloud once, then look again.
    // The old code made the missing batches up from the request as new stock-ins, which
    // uploaded and could double the stock in the cloud.
    var ids = resolveIds(t.fromId, t.intoId, t.pool);
    if (ids == null) {
      await StockCloud.download(t.pool, full: true);
      ids = resolveIds(t.fromId, t.intoId, t.pool);
    }
    if (ids == null) {
      throw 'This PC does not have both batches of ${t.pool.camp == null || t.pool.camp!.isEmpty ? t.pool.branch : CampSessionService.getCampLabel(t.pool.camp!)}, '
          'and they could not be read from the cloud (no internet, or the daily limit is used up). '
          'Nothing was merged; the request stays pending. Try again later, or approve it on a PC of that place.';
    }
    final res = await StockActions.mergeBatches(
      t.pool,
      ids.fromId,
      ids.intoId,
      mergeId: reqId,
      by: approvedBy,
      reason: (request['reason'] ?? 'approved merge request').toString(),
      expiry: t.expiry,
    );
    if (!res.ok) throw res.error ?? 'The batches could not be merged.';
    return res.moved;
  }

  /// Sends a `delete_medicine` request for one batch (the existing request type and route).
  /// A reason is required. Returns the request id.
  static Future<String> sendRemoveRequest({
    required StockPool pool,
    required Map batch,
    required String reason,
    String? branchId,
    // What happened to the units left ({fate, note}), 2026-12-12; null = none left / not said.
    Map<String, dynamic>? fate,
  }) async {
    final why = reason.trim();
    if (why.isEmpty) throw 'Write the reason first.';
    final docId = _id(batch);
    if (docId.isEmpty) throw 'This stock record has no id, so it cannot be removed here.';
    final me = _me();
    final branch = (branchId ?? '').trim().isEmpty ? pool.branch : branchId!.trim();
    final camp = pool.camp ?? '';
    final campLabel = camp.isEmpty ? '' : CampSessionService.getCampLabel(camp);
    final item = <String, dynamic>{
      ..._item(batch, pool, 'goes')..remove('mergeRole'),
      'reason': why,
      'campName': campLabel,
      if (fate != null) StockDeleteArchive.fateField: fate,
    };
    final requestId = 'req_del_${me.uid}_${DateTime.now().millisecondsSinceEpoch}';
    final reqMap = <String, dynamic>{
      'id': requestId,
      'requestId': requestId,
      'requestType': 'delete_medicine',
      if (fate != null) StockDeleteArchive.fateField: fate,
      'requestedBy': me.uid,
      'requestedByName': me.name,
      'requesterName': me.name,
      'requestedAt': DateTime.now().toIso8601String(),
      'status': 'pending',
      'reason': why,
      'campId': camp,
      'dispensaryId': camp,
      'campName': campLabel,
      'campLabel': campLabel,
      'branchId': branch,
      'pool': pool.key,
      'docId': docId,
      'originalData': {
        'name': batch['name'],
        'type': batch['type'],
        'dose': batch['dose'],
        'expiryDate': batch['expiryDate'],
        'quantity': _qty(batch),
        'campId': camp,
        'dispensaryId': camp,
        'campName': campLabel,
      },
      'draftItems': [item],
      'items': [item],
    };
    await _send(reqMap, branch,
        noteType: 'Inventory Delete',
        note: 'Request to remove ${batch['name'] ?? 'a medicine'} (no expiry date) submitted for approval');
    await StockLog.record({
      'id': 'log_$requestId',
      'action': 'delete_requested',
      'requestId': requestId,
      'medicineName': (batch['name'] ?? '').toString(),
      'medicineType': (batch['type'] ?? '').toString(),
      'dose': (batch['dose'] ?? '').toString(),
      'medicineId': docId,
      'pool': pool.key,
      'expiryDate': batch['expiryDate'],
      'quantityBefore': _qty(batch),
      'reason': why,
      'performedBy': me.uid,
      'performedByName': me.name,
      'branchId': branch,
      'campId': camp,
    });
    return requestId;
  }
}
