// lib/services/request_decision_recorder.dart
//
// Records a decision on a request the same way on every screen (2026-12-04): this PC's
// boxes first, then the upload queue (not on a LAN desk: the LAN server uploads it), then
// the existing request_approved / request_rejected LAN event. Never waits on the cloud.
// Call it only AFTER the approved change was applied.

import 'package:flutter/foundation.dart';

import '../realtime/realtime_manager.dart';
import 'cloud/lan_firestore_gate.dart';
import 'local_storage_service.dart';

class RequestDecisionRecorder {
  RequestDecisionRecorder._();

  static Future<void> record({
    required String requestId,
    required String status, // 'approved' | 'rejected'
    required String branchId,
    required String collection,
    String? reviewerUid,
    String? reviewerName,
    String? reason,
  }) async {
    final nowIso = DateTime.now().toIso8601String();
    final fields = <String, dynamic>{
      'reviewedAt': nowIso,
      if (reviewerUid != null) 'reviewedBy': reviewerUid,
      if (reviewerName != null) 'reviewedByName': reviewerName,
      if (reason != null) 'doctorReason': reason,
      if (reason != null && status == 'rejected') 'rejectionReason': reason,
    };
    await LocalStorageService.markLocalRequestDecided(requestId, status, fields: fields);

    if (!LanFirestoreGate.isLanDesk) {
      await LocalStorageService.enqueueSync({
        'type': 'update_request_status',
        'requestId': requestId,
        'id': requestId,
        'status': status,
        'requestStatus': status, // enqueueSync overwrites 'status' with the queue state
        'collection': collection,
        'branchId': branchId,
        ...fields,
      });
    }

    try {
      RealtimeManager().sendMessage({
        'event_type': status == 'rejected' ? 'request_rejected' : 'request_approved',
        'branchId': branchId,
        'requestId': requestId,
        'id': requestId,
        'docId': requestId,
        'status': status,
        'collection': collection,
        ...fields,
      });
    } catch (e) {
      debugPrint('[RequestDecisionRecorder] LAN event failed: $e');
    }
  }
}
