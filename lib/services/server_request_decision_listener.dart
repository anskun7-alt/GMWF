// lib/services/server_request_decision_listener.dart
//
// Decisions made on a PC with no LAN link (HQ) reach the LAN server and its desks
// (2026-12-04).
//
// The bug: HQ approves / rejects in the cloud only. Nothing on the LAN server listened to
// the cloud requests, so the desks kept showing the request as pending, and an approved
// token reversal or patient edit never reached the desks' data.
//
// Now the LAN server listens to its branch's pending requests (RequestCloudFeed.pending).
// A request that leaves that query is read once; when the cloud copy is decided and this
// PC still holds it as pending, the server
//   • stores the decided copy (never deletes anything),
//   • applies the data change on itself for the request types whose change travels as a
//     LAN event (token reversal, patient edit, token exception), through [serverApply],
//   • and sends the EXISTING LAN events to its desks: request_approved / request_rejected,
//     plus token_reversal_approved / patient_edit_approved / token_exception_approved.
// No new event types; message formats unchanged.

import 'package:gmwf/services/injection_visit.dart';
import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';

import '../utils/quiet_log.dart';
import 'family_fix.dart';
import 'local_storage_service.dart';
import 'request_cloud_feed.dart';

class ServerRequestDecisionListener {
  ServerRequestDecisionListener._();

  /// Set by the LAN server: sends one message to every desk.
  static void Function(Map<String, dynamic> payload)? serverBroadcast;

  /// Set by the LAN server: applies a data-change event on the server itself (as if a desk
  /// had sent it).
  static Future<void> Function(Map<String, dynamic> message)? serverApply;

  static final List<StreamSubscription> _subs = [];
  static String? _branch;
  static Timer? _restartTimer;
  static final Set<String> _handled = {};

  static Future<void> start(String branchId) async {
    final b = branchId.toLowerCase().trim();
    if (b.isEmpty || b == 'all' || b == 'global') return;
    if (_branch == b && _subs.isNotEmpty) return;
    await stop();
    _branch = b;
    for (final cloudBranch in RequestCloudFeed.branchesFor(b)) {
      for (final col in RequestCloudFeed.collections) {
        _listen(cloudBranch, col);
      }
    }
  }

  static Future<void> stop() async {
    _restartTimer?.cancel();
    for (final s in _subs) {
      await s.cancel();
    }
    _subs.clear();
  }

  static void _listen(String cloudBranch, String col) {
    var first = true;
    try {
      final sub = RequestCloudFeed.pending(cloudBranch, col).snapshots().listen((snap) {
        final pendingIds = {for (final d in snap.docs) d.id};
        for (final ch in snap.docChanges) {
          if (ch.type == DocumentChangeType.removed) {
            unawaited(_check(ch.doc.reference, cloudBranch, col));
          }
        }
        if (first) {
          first = false;
          // Decided while this server was off: local pending copies no longer pending in
          // the cloud. Read each once (bounded).
          unawaited(_checkStaleLocal(cloudBranch, col, pendingIds));
        }
      }, onError: (Object e) {
        debugPrint('[ServerRequestDecisions] $cloudBranch/$col listener failed: $e');
        _scheduleRestart();
      });
      _subs.add(sub);
    } catch (e) {
      debugPrint('[ServerRequestDecisions] could not listen to $cloudBranch/$col: $e');
      _scheduleRestart();
    }
  }

  static void _scheduleRestart() {
    if (_restartTimer?.isActive == true) return;
    _restartTimer = Timer(const Duration(minutes: 1), () {
      final b = _branch;
      if (b == null) return;
      _branch = null;
      unawaited(start(b));
    });
  }

  static Future<void> _checkStaleLocal(String cloudBranch, String col, Set<String> cloudPending) async {
    final ids = <String>[];
    for (final boxName in [RequestCloudFeed.editBox, LocalStorageService.restockRequestsBox]) {
      if (!Hive.isBoxOpen(boxName)) continue;
      final box = Hive.box(boxName);
      for (final k in box.keys) {
        final v = box.get(k);
        if (v is! Map) continue;
        if (LocalStorageService.isDecidedRequestStatus(v['status'])) continue;
        final c = (v['collection'] ?? (boxName == LocalStorageService.restockRequestsBox ? 'restock_requests' : 'edit_requests')).toString();
        if (c != col) continue;
        if (!RequestCloudFeed.sameBranch((v['branchId'] ?? '').toString(), cloudBranch)) continue;
        final id = k.toString();
        if (!cloudPending.contains(id)) ids.add(id);
      }
    }
    for (final id in ids.take(60)) {
      await _check(
        FirebaseFirestore.instance.collection('branches').doc(cloudBranch).collection(col).doc(id),
        cloudBranch,
        col,
      );
    }
  }

  static Future<void> _check(DocumentReference<Map<String, dynamic>> ref, String cloudBranch, String col) async {
    try {
      final fresh = await ref.get(const GetOptions(source: Source.server)).timeout(const Duration(seconds: 10));
      final data = fresh.data();
      if (!fresh.exists || data == null) return; // not uploaded yet, or gone: never delete here
      final cloud = RequestCloudFeed.normalise(ref.id, data, cloudBranch, col);
      final status = (cloud['status'] ?? '').toString().toLowerCase().trim();
      if (!LocalStorageService.isDecidedRequestStatus(status)) return;
      final local = RequestCloudFeed.localCopy(ref.id);
      if (local != null && LocalStorageService.isDecidedRequestStatus(local['status'])) return;
      if (!_handled.add('${ref.id}:$status')) return;
      await applyCloudDecision(cloud, branch: _branch ?? cloudBranch);
    } catch (e) {
      debugPrint('[ServerRequestDecisions] ${ref.id} not read yet: $e');
    }
  }

  /// The LAN messages that carry a cloud decision to the desks (existing events only).
  /// Pure; tested in sandbox/request_approval_fixes_test.dart.
  static List<Map<String, dynamic>> lanMessagesFor(Map<String, dynamic> req, {required String branch}) {
    final id = (req['requestId'] ?? req['id'] ?? '').toString();
    final status = (req['status'] ?? '').toString().toLowerCase().trim();
    final col = (req['collection'] ?? 'edit_requests').toString();
    final type = (req['requestType'] ?? req['type'] ?? '').toString().toLowerCase().trim();
    if (id.isEmpty) return const [];
    final decision = <String, dynamic>{
      'requestId': id,
      'id': id,
      'docId': id,
      'status': status,
      'collection': col,
      'branchId': branch,
      for (final f in const ['reviewedAt', 'reviewedBy', 'reviewedByName', 'doctorReason', 'rejectionReason'])
        if (req[f] != null) f: req[f].toString(),
    };
    final out = <Map<String, dynamic>>[];
    if (status == 'approved') {
      if (type == 'token_reversal') {
        final serial = (req['tokenSerial'] ?? req['tokenId'] ?? '').toString().trim();
        if (serial.isNotEmpty) {
          final q = (req['queueType'] ?? 'zakat').toString().toLowerCase();
          out.add({
            'event_type': 'token_reversal_approved',
            'branchId': branch,
            'data': {
              'branchId': branch,
              'requestId': id,
              'tokenSerial': serial,
              'serial': serial,
              'queueType': q.contains('non') ? 'non-zakat' : (q.contains('gmwf') ? 'gmwf' : 'zakat'),
              if (req['campId'] != null) 'campId': req['campId'],
              if (req['dispensaryTag'] != null) 'dispensaryTag': req['dispensaryTag'],
            },
          });
        }
      } else if (type == 'patient_edit') {
        final pid = (req['patientId'] ?? '').toString().trim();
        final changes = req['draftData'] ?? req['proposedData'];
        if (pid.isNotEmpty && changes is Map && changes.isNotEmpty) {
          out.add({
            'event_type': 'patient_edit_approved',
            'branchId': branch,
            'data': {
              'branchId': branch,
              'patientId': pid,
              'changes': Map<String, dynamic>.from(changes),
            },
          });
        }
      } else if (type == 'token_exception') {
        final pid = (req['patientId'] ?? '').toString().trim();
        if (pid.isNotEmpty) {
          out.add({
            'event_type': 'token_exception_approved',
            'branchId': branch,
            'data': {
              'branchId': branch,
              'requestId': id,
              'patientId': pid,
              if (InjectionVisit.isEmergency(req)) InjectionVisit.emergencyField: true,
              'reason': (req['doctorReason'] ?? 'Approved').toString(),
              'approvedBy': (req['reviewedByName'] ?? req['reviewedBy'] ?? 'HQ').toString(),
              if (req['medicineName'] != null) 'medicineName': req['medicineName'],
              // The day it was approved: one decided while the server was off is not for today.
              if (req['reviewedAt'] != null) 'approvedAt': req['reviewedAt'].toString(),
            },
          });
        }
      }
      out.add({'event_type': 'request_approved', ...decision, 'data': decision});
    } else if (status == 'rejected') {
      out.add({'event_type': 'request_rejected', ...decision, 'data': decision});
    }
    return out;
  }

  /// Stores the decided cloud copy here, applies data changes on the server, and tells the desks.
  static Future<void> applyCloudDecision(Map<String, dynamic> cloud, {required String branch}) async {
    final id = (cloud['requestId'] ?? cloud['id'] ?? '').toString();
    if (id.isEmpty) return;
    final status = (cloud['status'] ?? '').toString().toLowerCase().trim();
    final fields = <String, dynamic>{
      for (final f in const ['reviewedAt', 'reviewedBy', 'reviewedByName', 'doctorReason', 'rejectionReason', 'acknowledgedAt'])
        if (cloud[f] != null) f: cloud[f].toString(),
    };
    // Keep a local record even when this PC never held the request.
    final local = RequestCloudFeed.localCopy(id);
    if (local == null && Hive.isBoxOpen(RequestCloudFeed.editBox)) {
      await Hive.box(RequestCloudFeed.editBox).put(id, LocalStorageService.sanitize(Map<String, dynamic>.from(cloud)));
    }
    await LocalStorageService.markLocalRequestDecided(id, status, fields: fields);

    for (final msg in lanMessagesFor({...?local?.cast<String, dynamic>(), ...cloud}, branch: branch)) {
      final ev = msg['event_type'];
      // sanitize: cloud Timestamps inside the request cannot be JSON-encoded for the LAN.
      final payload = Map<String, dynamic>.from(LocalStorageService.sanitize({...msg, '_serverPush': true}));
      if (ev != 'request_approved' && ev != 'request_rejected') {
        try {
          await serverApply?.call(payload);
        } catch (e) {
          debugPrint('[ServerRequestDecisions] server apply $ev failed: $e');
        }
      }
      try {
        serverBroadcast?.call(payload);
      } catch (e) {
        debugPrint('[ServerRequestDecisions] broadcast $ev failed: $e');
      }
    }
    debugPrint('[ServerRequestDecisions] $id $status in the cloud → desks told');
    final whole = {...?local?.cast<String, dynamic>(), ...cloud};
    if (status == 'approved' &&
        (whole['requestType'] ?? whole['type'] ?? '').toString().toLowerCase().trim() == FamilyFix.requestType) {
      unawaited(_followFamilyFix(id, whole, branch));
    }
  }

  /// A family fix approved at HQ: HQ uploads the decision first and the patients right after,
  /// so this server looks for them a few times, then stores them and tells the desks.
  static Future<void> _followFamilyFix(String id, Map<String, dynamic> request, String branch) async {
    final want = FamilyFix.keptCount(request);
    for (final wait in const [3, 10, 30, 90, 300]) {
      await Future<void>.delayed(Duration(seconds: wait));
      if (_branch == null) return; // the server was stopped
      try {
        final snap = await FirebaseFirestore.instance
            .collection('branches').doc((request['cloudBranch'] ?? branch).toString())
            .collection('patients').where('familyFix', isEqualTo: id)
            .get(const GetOptions(source: Source.server)).timeout(const Duration(seconds: 10));
        if (snap.docs.length < want && wait != 300) continue;
        final msgs = await FamilyFix.storeFromCloud(request, [
          for (final d in snap.docs) {...d.data(), 'patientId': d.id, 'id': d.id},
        ], branch: branch);
        for (final m in msgs) {
          serverBroadcast?.call(Map<String, dynamic>.from(LocalStorageService.sanitize({...m, '_serverPush': true})));
        }
        return;
      } catch (e, st) {
        logQuiet(e, st, 'server_request_decision#family');
      }
    }
  }
}
