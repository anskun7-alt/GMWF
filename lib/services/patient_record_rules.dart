import 'package:gmwf/utils/quiet_log.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:hive/hive.dart';

import 'cloud/cloud_db.dart';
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

  /// One CNIC rule (user, 2026-12-05; DATA_MERGE_PLAN Step C): a CNIC is stored WITH dashes,
  /// `99999-9999999-9`. [raw] typed or scanned with spaces, dots, dashes in other places or
  /// Urdu digits (۰–۹ / ٠–٩) becomes the dashed form when it holds exactly 13 digits and nothing
  /// else; anything else (empty, partial, letters) comes back trimmed and unchanged.
  static String dashedCnic(Object? raw) {
    final s = (raw ?? '').toString().trim();
    if (s.isEmpty) return s;
    final ascii = s.replaceAllMapped(RegExp('[۰-۹٠-٩]'), (m) {
      final c = m[0]!.codeUnitAt(0);
      return String.fromCharCode(48 + (c >= 0x06F0 ? c - 0x06F0 : c - 0x0660));
    });
    if (!RegExp(r'^[\d\s\-._/]+$').hasMatch(ascii)) return s;
    final digits = ascii.replaceAll(RegExp(r'\D'), '');
    return digits.length == 13 ? _dashed13(digits) : s;
  }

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

  /// The patient stored under any spelling of [id] (dashed / plain CNIC, either child form),
  /// trying [id] itself first; null when none. A patient is kept under its dashed key, while
  /// tokens and prescriptions carry the plain id (Step A.8).
  static Map<String, dynamic>? patientFor(Box box, String? id) {
    for (final k in idVariants(id)) {
      final v = box.get(k);
      if (v is Map) return Map<String, dynamic>.from(v);
    }
    return null;
  }

  static bool isDeleted(String? id) {
    final v = idVariants(id);
    return v.isNotEmpty && DeletedRecords.anyDeleted(DeletedRecords.patient, v);
  }

  /// True when a record HELD on this PC is a deleted patient: marked so itself, or its id is on
  /// the deleted list and the record was not changed after that delete. A person registered or
  /// fixed again under an old id is back, although the old id is still listed (2026-12-16).
  static bool isGone(String? id, Map record) {
    if (record['isDeleted'] == true || record['deleted'] == true) return true;
    if ((record['status'] ?? '').toString().toLowerCase().trim() == 'deleted') return true;
    if (!isDeleted(id)) return false;
    DateTime? deleted;
    for (final v in idVariants(id)) {
      final t = DeletedRecords.deletedAt(DeletedRecords.patient, v);
      if (t != null && (deleted == null || t.isAfter(deleted))) deleted = t;
    }
    final changed = updatedAtOf(record);
    return deleted == null || changed == null || !changed.isAfter(deleted);
  }

  static Future<void> markDeletedLocally(Iterable<String> ids, {DateTime? at}) =>
      DeletedRecords.addAll(DeletedRecords.patient, ids.expand(idVariants), at: at);

  /// Registered again on purpose: takes every spelling of [id] off the list (here and cloud).
  static Future<void> undelete(String id) async {
    for (final v in idVariants(id)) {
      await DeletedRecords.remove(DeletedRecords.patient, v);
    }
  }

  /// Takes every spelling of [id] off THIS PC's deleted list only (the cloud list was
  /// already cleared by the PC that restored the patient).
  static Future<void> undeleteLocally(String id) async {
    for (final v in idVariants(id)) {
      await DeletedRecords.remove(DeletedRecords.patient, v, cloud: false);
    }
  }

  /// When a deleted patient was brought back (`restoredAt` on the record), or null.
  static DateTime? restoredAtOf(Map? m) {
    final v = m?['restoredAt'];
    if (v is Timestamp) return v.toDate().toUtc();
    if (v is DateTime) return v.toUtc();
    if (v is String) return DateTime.tryParse(v)?.toUtc();
    return null;
  }

  /// A copy of a patient this PC has on its deleted list, carrying a restore that is NEWER
  /// than the delete this PC knows of (user, 2026-12-08: "restore these deleted adults"):
  /// the patient is back, so this PC takes it off its own list. A delete made after the
  /// restore (or a copy with no restore) keeps the patient deleted.
  static bool restoredSinceDelete(String? id, Map? copy) {
    final restored = restoredAtOf(copy);
    if (restored == null || copy?['isDeleted'] == true) return false;
    if ((copy?['status'] ?? '').toString().toLowerCase().trim() == 'deleted') return false;
    DateTime? deleted;
    for (final v in idVariants(id)) {
      final t = DeletedRecords.deletedAt(DeletedRecords.patient, v);
      if (t != null && (deleted == null || t.isAfter(deleted))) deleted = t;
    }
    return deleted == null || restored.isAfter(deleted);
  }

  // ── An old delete must not undo a later restore (user, 2026-12-09: "restored on all the
  //    PCs and branches and cloud everywhere"). On 8 Dec ~100 restored patients were deleted
  //    again by deletes made on 7 Dec that were still waiting somewhere. A delete now carries
  //    the time it was made (`deleteMadeAt`); before it is sent, the cloud record is checked,
  //    and a delete made before the record's `restoredAt` is dropped. A delete with no known
  //    time (older builds) is dropped too when the record was restored: a restore is a
  //    deliberate senior action, the delete can simply be made again.

  /// When a queued / LAN delete was made, or null (older builds did not say).
  static DateTime? deleteMadeAtOf(Map? m) {
    final v = m?['deleteMadeAt'] ?? m?['deletedAt'];
    if (v is Timestamp) return v.toDate().toUtc();
    if (v is DateTime) return v.toUtc();
    if (v is int) return DateTime.fromMillisecondsSinceEpoch(v).toUtc();
    if (v is String) return DateTime.tryParse(v)?.toUtc();
    return null;
  }

  /// When a delete that came over the LAN was made: the time the deleting PC put in it, else
  /// the time its message was made (older desks), else null.
  static DateTime? deleteMadeAtFromMessage(Map? data, Map? message) =>
      deleteMadeAtOf(data) ??
      DateTime.tryParse((message?['timestamp'] ?? '').toString())?.toUtc();

  /// True when a delete made at [madeAt] is older than the restore at [restoredAt] (or its
  /// time is unknown and the record was restored): the delete must not be applied.
  static bool deleteOvertakenByRestore({DateTime? madeAt, DateTime? restoredAt}) {
    if (restoredAt == null) return false;
    if (madeAt == null) return true;
    return madeAt.toUtc().isBefore(restoredAt.toUtc());
  }

  /// The newest `restoredAt` on the cloud copies of [patientId] (every id spelling) in
  /// [branchId], or null when none was restored. REST first, SDK as a fallback. Throws when
  /// no copy could be read at all (offline / daily limit): the delete then waits and is
  /// checked again, never sent blind.
  static Future<DateTime?> cloudRestoredAt(CloudDb db, String branchId, String patientId) async {
    DateTime? newest;
    var answered = false;
    for (final v in idVariants(patientId)) {
      final doc = db.collection('branches').doc(branchId).collection('patients').doc(v);
      Object? raw;
      var ok = false;
      try {
        final r = await doc.restFieldString('restoredAt');
        if (r != null) {
          ok = true;
          raw = r.$2;
        }
      } catch (e, st) { logQuiet(e, st, 'patient_record_rules#rest'); }
      if (!ok) {
        try {
          final snap = await doc.get(const GetOptions(source: Source.server)).timeout(const Duration(seconds: 8));
          ok = true;
          raw = snap.data()?['restoredAt'];
        } catch (e, st) { logQuiet(e, st, 'patient_record_rules#sdk'); }
      }
      if (!ok) continue;
      answered = true;
      final t = restoredAtOf({'restoredAt': raw});
      if (t != null && (newest == null || t.isAfter(newest))) newest = t;
    }
    if (!answered) {
      throw StateError('Network unreachable: could not check whether patient $patientId was restored');
    }
    return newest;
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

  /// Set on a CNIC holder's record when the CNIC passed to ANOTHER person (family fix,
  /// 2026-12-16): the record keeps its key, the person under it is somebody else.
  static const String holderChangedAt = 'holderChangedAt';

  static String _holderAt(Map m) => (m[holderChangedAt] ?? '').toString().trim();

  /// [incoming] is the new person under this key: taken whole, never joined with [existing]
  /// (the daughter's blood group and allergies are not the mother's).
  static bool isNewHolderCopy(Map existing, Map incoming) {
    final a = _holderAt(existing), b = _holderAt(incoming);
    return b.isNotEmpty && b.compareTo(a) > 0;
  }

  /// [incoming] is an old copy of the person who held this key before: not used.
  static bool isOldHolderCopy(Map existing, Map incoming) {
    final a = _holderAt(existing), b = _holderAt(incoming);
    return a.isNotEmpty && b.compareTo(a) < 0 && isOlder(incoming, existing);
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
        // Already marked: no rewrite (Step E.5, never write a record that has not changed).
        if (r['syncStatus'] == 'synced' && r['synced'] == true && r['pendingSync'] == false) continue;
        await box.put(
            k,
            Map<String, dynamic>.from(r)
              ..['syncStatus'] = 'synced'
              ..['synced'] = true
              ..['pendingSync'] = false);
      }
    } catch (e, st) { logQuiet(e, st, 'patient_record_rules#1'); }
  }

  /// True for a patient category (Zakat / Non-Zakat / GMWF, any spelling, Karachi "Standard"
  /// / "20 PKR" = Zakat). A token state (waiting, completed, pending, skipped …) is not.
  static bool isPatientCategory(Object? v) {
    final s = (v ?? '').toString().toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
    return const {'zakat', 'nonzakat', 'gmwf', 'standard', '20pkr', '100pkr'}.contains(s);
  }

  /// True when [id] is the token's own number rather than a patient id: equal to the token's
  /// serial / token number, or shaped like a day serial (6 date digits, then letters / numbers,
  /// e.g. `051226-HAJI-012`, `051226M012`) and neither a CNIC nor a child id.
  static bool isTokenNumber(String id, Map data) {
    final s = id.trim().toUpperCase();
    if (s.isEmpty || s.contains('_CHILD_')) return false;
    for (final f in const ['serial', 'tokenSerial', 'tokenNumber', 'token']) {
      final v = (data[f] ?? '').toString().trim().toUpperCase();
      if (v.isNotEmpty && v == s) return true;
    }
    final digits = s.replaceAll(RegExp(r'\D'), '');
    if (digits.length == 13 && RegExp(r'^[\d\-\s]+$').hasMatch(s)) return false;
    return RegExp(r'^\d{6}[-_ ]?[A-Z]').hasMatch(s);
  }

  /// The patient-profile write that goes with a token upload, or null for none.
  /// * deleted patient → none;
  /// * this PC holds the patient → ids only (the profile itself is uploaded by save_patient;
  ///   the token's visit-day name / phone / age must not overwrite a later edit);
  /// * this PC does not hold it → the token's details, as before (creates the profile).
  static Map<String, dynamic>? profileFromToken(String pid, Map data, String branchId) {
    final id = pid.trim();
    if (id.isEmpty || id.startsWith('unknown_')) return null;
    // A token without a patientId used to fall back to its own id = the token number, and a
    // patient profile was created under that number (Karachi: `DDMMYY-HAJI-NNN` patients).
    if (isTokenNumber(id, data)) return null;
    if (isDeleted(id)) return null;
    var known = false;
    try {
      if (Hive.isBoxOpen(LocalStorageService.patientsBox)) {
        final box = Hive.box(LocalStorageService.patientsBox);
        known = idVariants(id).any(box.containsKey);
      }
    } catch (e, st) { logQuiet(e, st, 'patient_record_rules#2'); }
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
