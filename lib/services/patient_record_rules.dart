import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:hive/hive.dart';

import 'deleted_records.dart';
import 'local_storage_service.dart';

/// Which copy of a patient wins, and when a patient counts as deleted (2026-12-03).
///
/// Edits and deletes of patients "came back" because: every edit of an already uploaded
/// patient was dropped from the upload queue; `pendingSync` was never cleared (and was even
/// written into the cloud), so stale copies counted as newer for good; every token upload
/// wrote the token's old name / phone / age over the profile; and a delete was known only on
/// the PC that made it. Rules now:
/// * the newer `updatedAt` wins (compared as dates, not strings);
/// * `pendingSync` is local only — cleared after upload, never uploaded;
/// * a token upload never rewrites a profile this PC holds;
/// * a deleted patient is on the shared list ([DeletedRecords.patient]) with every spelling
///   of its id, and nothing writes it back.
class PatientRecordRules {
  PatientRecordRules._();

  static String _dashed13(String digits) =>
      '${digits.substring(0, 5)}-${digits.substring(5, 12)}-${digits.substring(12)}';

  /// The spellings one patient id can be stored under: with and without CNIC dashes, for an
  /// adult key and for the guardian part of a `<guardian>_child_<name>` key.
  static List<String> idVariants(String? id) {
    final s = (id ?? '').trim();
    if (s.isEmpty) return const [];
    final out = <String>{s};
    if (s.contains('_child_')) {
      final i = s.indexOf('_child_');
      final g = s.substring(0, i);
      final rest = s.substring(i);
      final digits = g.replaceAll('-', '');
      out.add('$digits$rest');
      if (RegExp(r'^\d{13}$').hasMatch(digits)) out.add('${_dashed13(digits)}$rest');
    } else {
      final digits = s.replaceAll('-', '');
      out.add(digits);
      if (RegExp(r'^\d{13}$').hasMatch(digits)) out.add(_dashed13(digits));
    }
    return out.toList();
  }

  static bool isDeleted(String? id) {
    final v = idVariants(id);
    return v.isNotEmpty && DeletedRecords.anyDeleted(DeletedRecords.patient, v);
  }

  static Future<void> markDeletedLocally(Iterable<String> ids) =>
      DeletedRecords.addAll(DeletedRecords.patient, ids.expand(idVariants));

  /// Registered again on purpose: takes every spelling of [id] off the list (here and cloud).
  static Future<void> undelete(String id) async {
    for (final v in idVariants(id)) {
      await DeletedRecords.remove(DeletedRecords.patient, v);
    }
  }

  static DateTime? updatedAtOf(Map? m) {
    final v = m?['updatedAt'];
    if (v is Timestamp) return v.toDate().toUtc();
    if (v is DateTime) return v.toUtc();
    if (v is String) return DateTime.tryParse(v)?.toUtc();
    return null;
  }

  /// True when [a] is strictly older than [b] (both dated).
  static bool isOlder(Map a, Map b) {
    final ta = updatedAtOf(a);
    final tb = updatedAtOf(b);
    return ta != null && tb != null && ta.isBefore(tb);
  }

  /// The upload copy: local-only flags removed.
  static Map<String, dynamic> forCloud(Map<String, dynamic> data) =>
      Map<String, dynamic>.from(data)
        ..remove('pendingSync')
        ..remove('syncStatus')
        ..remove('synced');

  /// After a successful upload of [patientId]: this PC's copy is marked uploaded, unless it
  /// was edited again after the uploaded version.
  static Future<void> markUploaded(String patientId, DateTime? uploadedUpdatedAt) async {
    try {
      if (!Hive.isBoxOpen(LocalStorageService.patientsBox)) return;
      final box = Hive.box(LocalStorageService.patientsBox);
      for (final k in idVariants(patientId)) {
        final r = box.get(k);
        if (r is! Map) continue;
        final mine = updatedAtOf(r);
        if (uploadedUpdatedAt != null && mine != null && mine.isAfter(uploadedUpdatedAt)) continue;
        await box.put(
            k,
            Map<String, dynamic>.from(r)
              ..['syncStatus'] = 'synced'
              ..['synced'] = true
              ..['pendingSync'] = false);
      }
    } catch (_) {}
  }

  /// The patient-profile write that goes with a token upload, or null for none.
  /// * deleted patient → none;
  /// * this PC holds the patient → ids only (the profile itself is uploaded by save_patient;
  ///   the token's visit-day name / phone / age must not overwrite a later edit);
  /// * this PC does not hold it → the token's details, as before (creates the profile).
  static Map<String, dynamic>? profileFromToken(String pid, Map data, String branchId) {
    final id = pid.trim();
    if (id.isEmpty || id.startsWith('unknown_')) return null;
    if (isDeleted(id)) return null;
    var known = false;
    try {
      if (Hive.isBoxOpen(LocalStorageService.patientsBox)) {
        final box = Hive.box(LocalStorageService.patientsBox);
        known = idVariants(id).any(box.containsKey);
      }
    } catch (_) {}
    if (known) {
      return {'id': id, 'patientId': id, 'branchId': branchId};
    }
    return {
      'id': id,
      'patientId': id,
      'name': data['patientName'] ?? data['name'],
      'cnic': data['patientCnic'] ?? data['cnic'],
      if (data['phone'] != null) 'phone': data['phone'],
      if (data['gender'] != null) 'gender': data['gender'],
      if (data['age'] != null) 'age': data['age'],
      'branchId': branchId,
      // No per-visit field, so CloudDb skips repeat writes of the same profile.
    };
  }
}
