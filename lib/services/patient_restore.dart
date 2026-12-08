// lib/services/patient_restore.dart
//
// Brings deleted patients back (user, 2026-12-08: "restore these deleted adults"; a
// deleted adult left its family's tokens as "Unknown Patient" and the desk could not
// register them again).
//
// A patient delete never erases the cloud record: it only MARKS it (`isDeleted`,
// `status: deleted`, `deletedAt`) and puts its id on the shared deleted list
// (`app_config/deleted_patients`), which every PC copies to its own list and then refuses
// that patient for good. A restore therefore:
//   1. clears the mark on the cloud record and stamps `restoredAt` / `updatedAt`;
//   2. takes every spelling of the id off the shared list and this PC's list;
//   3. drops a delete of it still waiting in this PC's upload queue;
//   4. stores the record on this PC again (audit line RESTORE_REGISTRATION).
// Other PCs take the patient back when the restored copy reaches them (cloud download or
// LAN): `PatientRecordRules.restoredSinceDelete` (restore newer than the delete they know).
// A delete made AFTER the restore wins again.

import 'package:cloud_firestore/cloud_firestore.dart';

import '../utils/quiet_log.dart';
import 'family_name_rules.dart';
import 'local_storage_service.dart';
import 'patient_record_rules.dart';

/// One deleted patient as the cloud holds it.
class DeletedPatient {
  DeletedPatient({required this.id, required this.branchId, required this.data});

  final String id;
  final String branchId;
  final Map<String, dynamic> data;

  String get name {
    final n = FamilyNameRules.nameOf(data);
    return n.isEmpty ? '(no name)' : n;
  }

  String get cnic => (data['cnic'] ?? data['patientCnic'] ?? data['guardianCnic'] ?? '').toString();

  bool get isChild => id.contains('_child_') || LocalStorageService.isChildPatientRecord(data);

  DateTime? get deletedAt {
    final v = data['deletedAt'];
    if (v is Timestamp) return v.toDate();
    if (v is DateTime) return v;
    if (v is String) return DateTime.tryParse(v);
    return null;
  }
}

class PatientRestore {
  PatientRestore._();

  /// Fields a delete wrote; removed from the stored copy on restore.
  static const _deleteFields = ['isDeleted', 'status', 'deletedAt', 'deleted', 'deleteReason'];

  /// Deleted patients of [branchIds] from the cloud (one query per branch). Throws when
  /// no branch could be read (no internet / daily limit), so the screen can say so.
  static Future<List<DeletedPatient>> loadFromCloud(List<String> branchIds, {FirebaseFirestore? db}) async {
    final fs = db ?? FirebaseFirestore.instance;
    final out = <DeletedPatient>[];
    Object? lastError;
    var anyRead = false;
    for (final b in branchIds.toSet()) {
      final branch = LocalStorageService.sanitizeBranchId(b);
      if (branch.isEmpty || branch == 'all' || branch == 'global') continue;
      try {
        final snap = await fs
            .collection('branches')
            .doc(branch)
            .collection('patients')
            .where('isDeleted', isEqualTo: true)
            .get()
            .timeout(const Duration(seconds: 20));
        anyRead = true;
        for (final d in snap.docs) {
          final data = Map<String, dynamic>.from(d.data());
          // A copy merged into another record is not a patient of its own.
          if ((data['mergedInto'] ?? '').toString().trim().isNotEmpty) continue;
          out.add(DeletedPatient(id: d.id, branchId: branch, data: data));
        }
      } catch (e, st) {
        lastError = e;
        logQuiet(e, st, 'patient_restore#load');
      }
    }
    if (!anyRead && lastError != null) throw lastError;
    out.sort((a, b) => (b.deletedAt ?? DateTime(2000)).compareTo(a.deletedAt ?? DateTime(2000)));
    return out;
  }

  /// The record as it is stored again: the delete's fields gone, restore stamped.
  static Map<String, dynamic> restoredCopy(Map<String, dynamic> data, {required String id, required String branchId, required DateTime at, String? by}) {
    final copy = Map<String, dynamic>.from(data)..removeWhere((k, _) => _deleteFields.contains(k));
    copy['patientId'] = id;
    copy['branchId'] = (copy['branchId'] ?? '').toString().trim().isEmpty ? branchId : copy['branchId'];
    copy['restoredAt'] = at.toUtc().toIso8601String();
    if (by != null && by.isNotEmpty) copy['restoredBy'] = by;
    copy['updatedAt'] = at.toUtc().toIso8601String();
    return copy;
  }

  /// Restores [rows]. Returns how many came back; [failed] gets the names that did not
  /// (cloud not reachable). Nothing is changed on this PC for a row whose cloud write failed.
  static Future<int> restore(
    List<DeletedPatient> rows, {
    String? reason,
    List<String>? failed,
    FirebaseFirestore? db,
  }) async {
    final fs = db ?? FirebaseFirestore.instance;
    final by = LocalStorageService.getActiveUsername();
    var done = 0;
    for (final r in rows) {
      final now = DateTime.now();
      try {
        // 1. Cloud record: mark cleared, restore stamped (merge: details are kept).
        await fs.collection('branches').doc(r.branchId).collection('patients').doc(r.id).set({
          'isDeleted': false,
          'status': FieldValue.delete(),
          'deletedAt': FieldValue.delete(),
          'restoredAt': now.toUtc().toIso8601String(),
          'restoredBy': by,
          'updatedAt': now.toUtc().toIso8601String(),
        }, SetOptions(merge: true)).timeout(const Duration(seconds: 10));
      } catch (e, st) {
        logQuiet(e, st, 'patient_restore#cloud');
        failed?.add(r.name);
        continue;
      }
      try {
        // 2. Shared list + this PC's list (every spelling).
        await PatientRecordRules.undelete(r.id);
        // 3. A delete of it still waiting here would delete it again.
        final variants = PatientRecordRules.idVariants(r.id).toSet();
        await LocalStorageService.removeQueuedSyncItems(
          types: const {'delete_patient'},
          matches: (item) => variants.contains((item['patientId'] ?? (item['data'] is Map ? item['data']['patientId'] : '') ?? '').toString().trim()),
        );
        // 4. Stored here again (a sync copy: the cloud already has it).
        final copy = restoredCopy(r.data, id: r.id, branchId: r.branchId, at: now, by: by);
        await LocalStorageService.saveLocalPatient(copy, isFromSync: true);
        await LocalStorageService.recordPatientAuditLog(
          branchId: r.branchId,
          action: 'RESTORE_REGISTRATION',
          patientId: r.id,
          patientName: r.name,
          patientCnic: r.cnic,
          performedBy: by,
          performedByRole: LocalStorageService.getActiveUserRole(),
          reason: (reason ?? '').trim().isEmpty ? 'Deleted patient restored' : reason!.trim(),
        );
        done++;
      } catch (e, st) {
        // The cloud copy is restored; other PCs take it back. This PC gets it on its
        // next download.
        logQuiet(e, st, 'patient_restore#local');
        done++;
      }
    }
    return done;
  }
}
