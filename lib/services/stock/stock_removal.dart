// lib/services/stock/stock_removal.dart
//
// Damaged / expired / lost stock (stock audit plan part 10, user 2026-12-11): units leave the
// shelf only through a `remove_stock` request with a reason, approved by a second person.
//
//   • The request names one batch, the units, the reason (Damaged, Expired, Lost / missing,
//     Returned to supplier, Other + text), who found it and a note. It travels like every
//     stock request (saved here, queued as save_inventory_edit_request, LAN request_created).
//   • Approving takes the units off as ONE movement: kind adjust (older builds apply it the
//     same way, the figure agrees on every PC), ref `removed|<reason>|<request id>`, id made
//     from the request id (approving twice / on two PCs takes it once). Reports read the ref
//     and show it as "Damaged / expired / lost", never as a correction.
//   • More than the shelf holds at approval time is refused (the approver sees the figure).
//   • Nobody approves their own request.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:hive/hive.dart';
import 'package:gmwf/utils/quiet_log.dart';

import '../../realtime/realtime_events.dart';
import '../../realtime/realtime_manager.dart';
import '../camp_session_service.dart';
import '../cloud_messaging_service.dart';
import '../local_storage_service.dart';
import '../sync_service.dart';
import 'expiry_format.dart';
import 'stock_ledger.dart';
import 'stock_log.dart';
import 'stock_movement.dart';
import 'stock_pool.dart';

class StockRemovalReason {
  static const String damaged = 'damaged';
  static const String expired = 'expired';
  static const String lost = 'lost';
  static const String returned = 'returned_to_supplier';
  static const String other = 'other';
  static const String thrownAway = 'thrown_away';

  /// Units of a deleted batch kept aside to go into the next batch of the medicine.
  static const String keptForNext = 'kept_for_next';

  /// The units of a batch whose delete was approved (never picked by hand).
  static const String batchDeleted = 'batch_deleted';

  /// The reasons a person picks.
  static const List<String> all = [damaged, expired, lost, thrownAway, returned, other];

  static String label(String r) => switch (r) {
        damaged => 'Damaged',
        expired => 'Expired',
        lost => 'Lost / missing',
        returned => 'Returned to supplier',
        thrownAway => 'Thrown away',
        keptForNext => 'Kept for the next batch',
        batchDeleted => 'Batch deleted',
        _ => 'Other',
      };
}

class StockRemoval {
  StockRemoval._();

  static const String requestType = 'remove_stock';
  static const String refPrefix = 'removed|';

  /// Tests turn the supervisor notice off (no notification plugin).
  static bool notifySupervisors = true;

  static String _t(Object? v) {
    final s = (v ?? '').toString().trim();
    return s == 'null' ? '' : s;
  }

  static String _fmt(num v) => v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(1);

  static ({String uid, String name}) _me() {
    final user = LocalStorageService.getActiveUserData();
    final name = LocalStorageService.getActiveUsername();
    final uid = _t(user['uid'] ?? user['id']);
    return (uid: uid.isEmpty ? 'user' : uid, name: name);
  }

  static bool isOurs(Map r) => _t(r['requestType'] ?? r['type']) == requestType;

  static bool isRemoval(StockMovement m) => m.ref.startsWith(refPrefix);

  /// The reason key of a removal movement ('' when not one).
  static String reasonOf(StockMovement m) {
    if (!isRemoval(m)) return '';
    final parts = m.ref.substring(refPrefix.length).split('|');
    return parts.isEmpty ? StockRemovalReason.other : parts.first;
  }

  /// "Damaged: removed from stock" style words for one removal movement.
  static String describe(StockMovement m) =>
      '${StockRemovalReason.label(reasonOf(m))}: removed from stock';

  /// The request id inside a removal ref ('' when none).
  static String requestIdOf(String ref) {
    if (!ref.startsWith(refPrefix)) return '';
    final parts = ref.substring(refPrefix.length).split('|');
    return parts.length < 2 ? '' : parts.sublist(1).join('|');
  }

  /// Plain words for a removal ref: "Damaged — 3 strips wet · found by X · asked by X ·
  /// approved by Y" (from the request on this PC; the reason alone when it is not here).
  static String noteForRef(String ref) {
    if (!ref.startsWith(refPrefix)) return '';
    final reason = StockRemovalReason.label(ref.substring(refPrefix.length).split('|').first);
    final id = requestIdOf(ref);
    Map? req;
    try {
      if (id.isNotEmpty && Hive.isBoxOpen('local_edit_requests')) {
        final box = Hive.box('local_edit_requests');
        final v = box.get(id);
        if (v is Map) {
          req = v;
        } else {
          for (final x in box.values) {
            if (x is Map && _t(x['requestId'] ?? x['id']) == id) {
              req = x;
              break;
            }
          }
        }
      }
    } catch (e, st) {
      logQuiet(e, st, 'stock_removal#note');
    }
    if (req == null) return reason;
    final info = req['removal'] is Map ? req['removal'] as Map : const {};
    final note = _t(info['note']);
    final found = _t(info['foundBy']);
    final asked = _t(req['requesterName'] ?? req['requestedByName']);
    final approved = _t(req['reviewedByName'] ?? req['approvedByName'] ?? req['reviewedBy']);
    return [
      note.isEmpty ? reason : '$reason — $note',
      if (found.isNotEmpty) 'found by $found',
      if (asked.isNotEmpty) 'asked by $asked',
      if (approved.isNotEmpty && !RegExp(r'^[A-Za-z0-9_\-]{20,}$').hasMatch(approved)) 'approved by $approved',
    ].join(' · ');
  }

  /// A plain sentence when the request cannot be sent, else null.
  static String? check({required double qty, required double onShelf, required String reason, required String note}) {
    if (qty <= 0) return 'Enter how many units to remove.';
    if (qty > onShelf + 1e-9) return 'Only ${_fmt(onShelf)} on the shelf in this batch.';
    if (!StockRemovalReason.all.contains(reason)) return 'Pick a reason.';
    if (reason == StockRemovalReason.other && note.trim().isEmpty) return 'Write what happened.';
    return null;
  }

  static bool isOwnRequest(Map request) {
    final me = _me();
    final by = _t(request['requestedBy']);
    return by.isNotEmpty && by != 'user' && by == me.uid;
  }

  /// Sends one `remove_stock` request for [batch] (a stock-book record of [pool]). Returns the
  /// request id. Nothing leaves the shelf here.
  static Future<String> sendRequest({
    required StockPool pool,
    required Map batch,
    required double qty,
    required String reason,
    String note = '',
    String foundBy = '',
    String? branchId,
  }) async {
    final id = _t(batch['medicineId'] ?? batch['id'] ?? batch['_docId']);
    if (id.isEmpty) throw 'This stock record has no id.';
    final onShelf = StockLedger.quantityOf(pool.key, id);
    final err = check(qty: qty, onShelf: onShelf, reason: reason, note: note);
    if (err != null) throw err;
    final me = _me();
    final branch = _t(branchId).isEmpty ? pool.branch : _t(branchId);
    final camp = pool.camp ?? '';
    final campLabel = camp.isEmpty ? '' : CampSessionService.getCampLabel(camp);
    final name = _t(batch['name']);
    final expiry = ExpiryFormat.storedOrAsWritten(batch['expiryDate'] ?? batch['expiry']);
    final requestId = 'req_remove_${me.uid}_${DateTime.now().millisecondsSinceEpoch}';
    final why = StockRemovalReason.label(reason);
    final item = <String, dynamic>{
      'name': name,
      'formula': _t(batch['formula']).isEmpty ? name : _t(batch['formula']),
      'type': _t(batch['type']),
      'dose': _t(batch['dose']),
      'expiryDate': expiry,
      'quantity': qty == qty.roundToDouble() ? qty.toInt() : qty,
      'onShelfWhenAsked': onShelf,
      'medicineId': id,
      'pool': pool.key,
      'campId': camp,
      'dispensaryId': camp,
    };
    final summary = 'Takes ${_fmt(qty)} of $name'
        '${expiry.isEmpty ? '' : ' (expiry ${ExpiryFormat.display(expiry)})'} off the shelf: $why'
        '${note.trim().isEmpty ? '' : ' — ${note.trim()}'}. '
        '${_fmt(onShelf)} on the shelf when asked. Nothing is removed until it is approved.';
    final reqMap = <String, dynamic>{
      'id': requestId,
      'requestId': requestId,
      'requestType': requestType,
      'type': requestType,
      'requestedBy': me.uid,
      'requestedByName': me.name,
      'requesterName': me.name,
      'requestedAt': DateTime.now().toIso8601String(),
      'status': 'pending',
      'reason': '$why${note.trim().isEmpty ? '' : ': ${note.trim()}'}',
      'removal': {
        'reason': reason,
        'note': note.trim(),
        'foundBy': foundBy.trim().isEmpty ? me.name : foundBy.trim(),
        'qty': qty,
        'pool': pool.key,
        'medicineId': id,
      },
      'campId': camp,
      'dispensaryId': camp,
      'campName': campLabel,
      'campLabel': campLabel,
      'branchId': branch,
      'pool': pool.key,
      'docId': id,
      'summary': summary,
      'originalData': {...item, 'quantity': onShelf, 'campName': campLabel},
      'draftItems': [item],
      'items': [item],
    };

    await LocalStorageService.saveLocalEditRequest(reqMap);
    await LocalStorageService.enqueueSync({
      'type': 'save_inventory_edit_request',
      'branchId': branch,
      'requestId': requestId,
      'data': reqMap,
    });
    try {
      RealtimeManager().sendMessage({
        ...RealtimeEvents.payload(type: 'request_created', branchId: branch, data: reqMap),
      });
    } catch (e) {
      debugPrint('[StockRemoval] LAN send failed: $e');
    }
    try {
      unawaited(SyncService().triggerUpload().catchError((Object _) {}));
    } catch (e, st) {
      logQuiet(e, st, 'stock_removal#upload');
    }
    if (notifySupervisors) {
      try {
        unawaited(CloudMessagingService()
            .notifySupervisorPendingRequests(
              branchId: branch,
              campId: camp,
              requestType: 'Remove from stock',
              details: 'Request to remove ${_fmt(qty)} of $name ($why) submitted for approval',
            )
            .catchError((Object e) => debugPrint('[StockRemoval] notification error: $e')));
      } catch (e) {
        debugPrint('[StockRemoval] notification error: $e');
      }
    }
    await StockLog.record({
      'id': 'log_$requestId',
      'action': 'remove_requested',
      'requestId': requestId,
      'medicineName': name,
      'medicineType': _t(batch['type']),
      'dose': _t(batch['dose']),
      'medicineId': id,
      'pool': pool.key,
      'quantityRequested': qty,
      'reason': reqMap['reason'],
      'performedBy': me.uid,
      'performedByName': me.name,
      'branchId': branch,
      'campId': camp,
    });
    return requestId;
  }

  /// Before an approved delete hides a batch: the units it still holds leave through ONE
  /// removal movement ("Batch deleted", with the request's reason), so reports show where
  /// they went. Only this pool's stock changes; the master proforma is never touched. Once
  /// per request (id from the request id). Returns the units written off.
  static Future<double> writeOffForDelete(
    StockPool pool,
    String medicineId, {
    required String requestId,
    String reason = '',
    String? approvedBy,
    // What happened to the units (StockDeleteArchive.fates); "Batch deleted" when not said.
    String fate = StockRemovalReason.batchDeleted,
    String fateNote = '',
  }) async {
    try {
      await StockLedger.ensureOpen();
      final opId = StockMovement.deterministicId('rmv', [pool.key, medicineId, 'del', requestId]);
      if (StockLedger.hasMovement(opId)) return 0;
      final left = StockLedger.quantityOf(pool.key, medicineId);
      if (left <= 0) return 0;
      final item = StockLedger.item(pool.key, medicineId);
      await StockLedger.record(StockMovement(
        opId: opId,
        pool: pool.key,
        medicineId: medicineId,
        delta: -left,
        kind: StockMoveKind.adjust,
        at: DateTime.now(),
        by: approvedBy ?? LocalStorageService.getActiveUsername(),
        ref: '$refPrefix$fate|$requestId',
        name: _t(item?['name']),
      ));
      await StockLog.record({
        'id': 'log_${requestId}_${medicineId}_writeoff',
        'action': 'remove_stock',
        'requestId': requestId,
        'medicineName': _t(item?['name']),
        'medicineId': medicineId,
        'pool': pool.key,
        'quantityRemoved': left,
        'reason': [
          'Batch deleted',
          if (reason.trim().isNotEmpty) reason.trim(),
          if (fate != StockRemovalReason.batchDeleted)
            'units: ${StockRemovalReason.label(fate)}${fateNote.trim().isEmpty ? '' : ' (${fateNote.trim()})'}',
        ].join(': '),
        'approvedByName': approvedBy ?? '',
      });
      return left;
    } catch (e, st) {
      logQuiet(e, st, 'stock_removal#deleteWriteOff');
      return 0;
    }
  }

  /// Takes the units of an approved `remove_stock` request off the shelf. Throws a plain
  /// sentence when it cannot be done (the request then stays pending). Approving again takes
  /// nothing more. Returns the units removed.
  static Future<double> applyRequest(Map request, {String? approvedBy}) async {
    final reqId = _t(request['requestId'] ?? request['id']);
    if (reqId.isEmpty) throw 'This request has no id.';
    if (isOwnRequest(request)) throw 'You sent this request yourself. Another approver must approve it.';
    final info = request['removal'];
    if (info is! Map) throw 'This request does not say what to remove.';
    final pool = StockPool.fromKey(_t(info['pool']).isEmpty ? _t(request['pool']) : _t(info['pool']));
    final id = _t(info['medicineId']);
    final q = info['qty'];
    final qty = q is num ? q.toDouble() : double.tryParse(_t(q)) ?? 0;
    final reason = StockRemovalReason.all.contains(_t(info['reason'])) ? _t(info['reason']) : StockRemovalReason.other;
    if (pool == null || id.isEmpty || qty <= 0) throw 'This request does not say what to remove.';
    await StockLedger.ensureOpen();

    final opId = StockMovement.deterministicId('rmv', [pool.key, id, reqId]);
    final already = StockLedger.hasMovement(opId);
    if (!already) {
      final onShelf = StockLedger.quantityOf(pool.key, id);
      if (qty > onShelf + 1e-9) {
        throw 'The shelf holds only ${_fmt(onShelf)} in this batch now, not ${_fmt(qty)}. '
            'Reject it and ask again with the right number.';
      }
      final item = StockLedger.item(pool.key, id);
      await StockLedger.record(StockMovement(
        opId: opId,
        pool: pool.key,
        medicineId: id,
        delta: -qty,
        kind: StockMoveKind.adjust,
        at: DateTime.now(),
        by: approvedBy ?? LocalStorageService.getActiveUsername(),
        ref: '$refPrefix$reason|$reqId',
        name: _t(item?['name'] ?? (request['items'] is List && (request['items'] as List).isNotEmpty
            ? ((request['items'] as List).first as Map)['name']
            : '')),
      ));
      await StockLog.record({
        'id': 'log_${reqId}_done',
        'action': 'remove_stock',
        'requestId': reqId,
        'medicineName': _t(item?['name']),
        'medicineId': id,
        'pool': pool.key,
        'quantityRemoved': qty,
        'reason': _t(request['reason']),
        'performedBy': _t(request['requestedBy']),
        'performedByName': _t(request['requesterName'] ?? request['requestedByName']),
        'approvedByName': approvedBy ?? '',
        'details': 'Removed -${_fmt(qty)} (${StockRemovalReason.label(reason)}) — asked by '
            '${_t(request['requesterName'] ?? request['requestedByName'])}, approved by ${approvedBy ?? '—'}',
      });
    }
    return qty;
  }
}
