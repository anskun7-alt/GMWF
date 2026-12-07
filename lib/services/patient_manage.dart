// lib/services/patient_manage.dart
//
// Patients screen management (user, 2026-12-07): merge two records of one person, move a
// child (or a child wrongly saved as the CNIC's adult) into a family, and the one-name-per-
// family clean-up (option A, user 2026-12-07: only children with the same name as the
// family's adult or an older sibling record).
//
// Nothing is erased:
//  * the record that goes is first copied to `local_patients_merged` (with `mergedInto`,
//    who, when, why), then removed with the normal patient delete — on the shared deleted
//    list, so every PC drops it and it never comes back; the delete keeps all visits;
//  * the kept record gets the other's missing details (phone, gender, date of birth…) and
//    `mergedFrom`; it is saved and uploaded the normal way;
//  * this PC's tokens / prescriptions of the removed record are pointed at the kept one
//    (old id kept in `patientIdBeforeMerge`) and marked for upload, so the visit history
//    follows the person. Tokens held only on other PCs keep the old id.

import 'package:hive/hive.dart';

import 'family_name_rules.dart';
import 'local_storage_service.dart';
import 'patient_merge.dart';
import 'patient_record_rules.dart';

class PatientManage {
  PatientManage._();

  static const String cleanupRule = 'family_cleanup_v1';

  /// Details copied from the removed record when the kept one has none.
  static const List<String> fillFields = [
    'phone', 'contactPhone', 'gender', 'patientGender', 'bloodGroup', 'dob', 'dateOfBirth',
    'age', 'patientAge', 'address', 'status', 'profilePictureUrl',
  ];

  static bool _blank(Object? v) {
    final s = (v ?? '').toString().trim().toLowerCase();
    return s.isEmpty || s == 'null' || s == 'n/a' || s == 'unknown' || s == '0' || s == '-';
  }

  static Map<String, dynamic>? _get(Box box, String id) {
    for (final k in PatientRecordRules.idVariants(id)) {
      final v = box.get(k);
      if (v is Map) return Map<String, dynamic>.from(v.map((a, b) => MapEntry(a.toString(), b)));
    }
    final v = box.get(id);
    return v is Map ? Map<String, dynamic>.from(v.map((a, b) => MapEntry(a.toString(), b))) : null;
  }

  /// Why [keepId] and [otherId] cannot be merged, or null when they can.
  static String? cannotMerge(String keepId, String otherId) {
    if (keepId.trim().isEmpty || otherId.trim().isEmpty) return 'Pick two patients.';
    if (LocalStorageService.samePatientId(keepId, otherId)) {
      return 'These are the same record (stored twice); nothing to merge.';
    }
    return null;
  }

  /// Merges [otherId] into [keepId]. Returns the number of this PC's tokens / prescriptions
  /// pointed at the kept patient. Throws [StateError] with a plain message when refused.
  static Future<int> mergeInto({
    required String keepId,
    required String otherId,
    required String reason,
    String? by,
    String rule = 'manual_merge',
  }) async {
    final refuse = cannotMerge(keepId, otherId);
    if (refuse != null) throw StateError(refuse);
    final pBox = await LocalStorageService.ensureBoxOpen(LocalStorageService.patientsBox);
    final keep = _get(pBox, keepId);
    final other = _get(pBox, otherId);
    if (keep == null) throw StateError('The patient to keep is not on this PC.');
    if (other == null) throw StateError('The patient to merge is not on this PC.');
    final who = by ?? LocalStorageService.getActiveUsername();
    final at = DateTime.now().toUtc().toIso8601String();

    // 1. Copy of the record that goes (nothing erased).
    final merged = await LocalStorageService.ensureBoxOpen(PatientMerge.mergedBox);
    await merged.put('${otherId}__$at', {
      ...other,
      'mergedInto': keepId,
      'mergedAt': at,
      'mergedBy': who,
      'mergedReason': reason,
      'mergedRule': rule,
      'originalKey': otherId,
    });

    // 2. Kept record: missing details from the other, plus the merge trail.
    final updates = <String, dynamic>{};
    for (final f in fillFields) {
      if (_blank(keep[f]) && !_blank(other[f])) updates[f] = other[f];
    }
    final from = <String>{
      ...((keep['mergedFrom'] is List) ? (keep['mergedFrom'] as List).map((e) => e.toString()) : const <String>[]),
      otherId,
    };
    updates['mergedFrom'] = from.toList();
    updates['editReason'] = 'Merged "${FamilyNameRules.nameOf(other)}" ($otherId): $reason';
    updates['editedBy'] = who;
    final keptKey = await LocalStorageService.updatePatientWithCnicMigration(
      oldPatientId: (keep['patientId'] ?? keepId).toString(),
      updatedPatient: updates,
    );

    // 3. Visits follow the person (this PC).
    final moved = await repointHistory(fromId: otherId, toId: keptKey, toRecord: _get(pBox, keptKey) ?? keep);

    // 4. The other record goes the normal way (shared deleted list, all PCs, history kept).
    await LocalStorageService.deleteLocalPatient(
      (other['patientId'] ?? otherId).toString(),
      reason: 'Merged into ${FamilyNameRules.nameOf(keep)} ($keptKey): $reason',
      performedBy: who,
    );
    try {
      await LocalStorageService.recordPatientAuditLog(
        branchId: (keep['branchId'] ?? '').toString(),
        action: 'MERGE',
        patientId: keptKey,
        patientName: FamilyNameRules.nameOf(keep),
        performedBy: who,
        reason: 'Merged $otherId into $keptKey ($rule): $reason; $moved visits moved on this PC',
      );
    } catch (_) {}
    return moved;
  }

  /// Points this PC's tokens and prescriptions of [fromId] at [toId]. Returns how many.
  static Future<int> repointHistory({
    required String fromId,
    required String toId,
    required Map<String, dynamic> toRecord,
  }) async {
    var n = 0;
    final isChild = toId.contains('_child_');
    final name = FamilyNameRules.nameOf(toRecord);
    for (final boxName in [LocalStorageService.entriesBox, LocalStorageService.prescriptionsBox]) {
      final box = await LocalStorageService.ensureBoxOpen(boxName);
      for (final k in box.keys.toList()) {
        final v = box.get(k);
        if (v is! Map) continue;
        final pid = (v['patientId'] ?? '').toString().trim();
        if (pid.isEmpty || !LocalStorageService.samePatientId(pid, fromId)) continue;
        final m = Map<String, dynamic>.from(v.map((a, b) => MapEntry(a.toString(), b)));
        m['patientIdBeforeMerge'] = pid;
        m['patientId'] = toId;
        m['isAdult'] = !isChild;
        if (name.isNotEmpty) {
          m['patientName'] = name;
          if (m.containsKey('name')) m['name'] = name;
          if (m.containsKey('fullName')) m['fullName'] = name;
        }
        m['updatedAt'] = DateTime.now().toIso8601String();
        m['pendingSync'] = true;
        m['syncStatus'] = 'pending';
        m['synced'] = false;
        await box.put(k, m);
        n++;
      }
    }
    return n;
  }

  /// Moves [patientId] into the family of [guardianCnic] as a child (also turns a child
  /// wrongly saved as the CNIC's adult into a child). Refused when that family already has
  /// someone with the same name. Returns the new id.
  static Future<String> moveToFamily({
    required String patientId,
    required String guardianCnic,
    required String reason,
  }) async {
    final g = guardianCnic.replaceAll(RegExp(r'\D'), '');
    if (g.length != 13) throw StateError('A CNIC has 13 digits.');
    final pBox = await LocalStorageService.ensureBoxOpen(LocalStorageService.patientsBox);
    final p = _get(pBox, patientId);
    if (p == null) throw StateError('This patient is not on this PC.');
    final name = FamilyNameRules.nameOf(p);
    final clash = FamilyNameRules.findClash(name: name, familyCnic: g, patients: pBox.values, selfId: patientId);
    if (clash != null) throw StateError(clash.message(name));
    final adult = adultOf(pBox.values, g);
    return LocalStorageService.updatePatientWithCnicMigration(
      oldPatientId: (p['patientId'] ?? patientId).toString(),
      oldCnic: (p['cnic'] ?? '').toString(),
      updatedPatient: {
        'isAdult': false,
        'guardianCnic': PatientRecordRules.dashedCnic(g),
        'cnic': null,
        if (adult != null) 'guardianName': FamilyNameRules.nameOf(adult),
        'editReason': 'Moved to family ${PatientRecordRules.dashedCnic(g)}: $reason',
        'editedBy': LocalStorageService.getActiveUsername(),
      },
    );
  }

  /// The adult record of family [cnic] among [patients], or null.
  static Map<String, dynamic>? adultOf(Iterable<dynamic> patients, String cnic) {
    final g = cnic.replaceAll(RegExp(r'\D'), '');
    for (final raw in patients) {
      if (raw is! Map) continue;
      final p = Map<String, dynamic>.from(raw.map((a, b) => MapEntry(a.toString(), b)));
      if (FamilyNameRules.isChild(p)) continue;
      if (FamilyNameRules.familyCnicOf(p) == g && !PatientRecordRules.isDeleted((p['patientId'] ?? '').toString())) return p;
    }
    return null;
  }

  /// Option A (user, 2026-12-07): the children with the same name as the family's adult or
  /// an older sibling record, from this PC's patients. Read only.
  static Future<List<Map<String, dynamic>>> sameNamePlan() async {
    final pBox = await LocalStorageService.ensureBoxOpen(LocalStorageService.patientsBox);
    return FamilyNameRules.planCleanup(pBox.toMap())
        .where((r) => r['reason'] == FamilyNameRules.reasonSameAsAdult || r['reason'] == FamilyNameRules.reasonSameAsSibling)
        .where((r) => (r['sameAs'] ?? '').toString().isNotEmpty)
        .toList();
  }

  /// Runs option A: each same-name child is merged into the person it repeats.
  /// Returns (done, failed).
  static Future<(int, int)> runSameNameCleanup({String? by}) async {
    var done = 0, failed = 0;
    for (final r in await sameNamePlan()) {
      try {
        await mergeInto(
          keepId: r['sameAs'].toString(),
          otherId: r['patientId'].toString(),
          reason: 'One name per family clean-up (same name as ${r['reason'] == FamilyNameRules.reasonSameAsAdult ? 'the adult' : 'a sibling'})',
          by: by,
          rule: cleanupRule,
        );
        done++;
      } catch (_) {
        failed++;
      }
    }
    return (done, failed);
  }
}
