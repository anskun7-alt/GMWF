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

import 'package:gmwf/utils/quiet_log.dart';
import 'package:hive/hive.dart';

import 'branch_scope.dart';
import 'cloud/lan_firestore_gate.dart';
import 'family_name_rules.dart';
import 'local_storage_service.dart';
import 'patient_merge.dart';
import 'patient_record_rules.dart';
import 'patient_allergies.dart';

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
    final allergies = PatientAllergies.join(keep[PatientAllergies.field], other[PatientAllergies.field]);
    if (allergies != null) updates[PatientAllergies.field] = allergies;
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
    } catch (e, st) { logQuiet(e, st, 'patient_manage#1'); }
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
    final fromPlain = fromId.trim().replaceAll('-', '');
    for (final boxName in [LocalStorageService.entriesBox, LocalStorageService.prescriptionsBox]) {
      final box = await LocalStorageService.ensureBoxOpen(boxName);
      for (final k in box.keys.toList()) {
        final v = box.get(k);
        if (v is! Map) continue;
        final pid = (v['patientId'] ?? '').toString().trim();
        if (pid.isEmpty) continue;
        // Cheap look first (both ids without dashes); the exact rule decides.
        if (pid != fromId && pid.replaceAll('-', '') != fromPlain) continue;
        if (!LocalStorageService.samePatientId(pid, fromId)) continue;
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

  static const String madeAdultRule = 'adult_saved_as_child';

  /// Why the child record [p] cannot become the adult of its CNIC, or null when it can
  /// (user, 2026-12-07: a person aged 18+ saved as a child is the family's adult).
  static String? cannotMakeAdult(Map<String, dynamic> p, Iterable<dynamic> patients) {
    final id = (p['patientId'] ?? p['id'] ?? '').toString().trim();
    if (!FamilyNameRules.isChild(p)) return 'This record is already saved as an adult.';
    final fam = FamilyNameRules.familyCnicOf(p, id);
    if (fam.isEmpty) return 'This record has no guardian CNIC, so there is no CNIC to make them the adult of.';
    final age = FamilyNameRules.ageInYears(p);
    if (age < 18) {
      return age == 0
          ? 'This record has no age. Write the age first (Edit details); only a person aged 18 or more can be the CNIC holder.'
          : 'Aged $age: only a person aged 18 or more can be the CNIC holder.';
    }
    final adult = adultOf(patients, fam);
    if (adult != null) {
      return 'CNIC ${PatientRecordRules.dashedCnic(fam)} already has an adult: ${FamilyNameRules.nameOf(adult)}. '
          'If it is the same person use "Merge with…"; if not, this person needs their own CNIC (Edit details).';
    }
    return null;
  }

  /// Makes the child record [patientId] the adult (CNIC holder) of its guardian CNIC.
  /// Nothing is erased: the record as it was is copied to `local_patients_merged`; it is
  /// saved under the dashed CNIC the normal way (queued for upload); this PC's visits follow;
  /// the old child copy in the cloud is MARKED `mergedInto` (never deleted), so no PC
  /// downloads it again. Returns the new id. Throws [StateError] with a plain message.
  static Future<String> makeAdult({required String patientId, required String reason, String? by}) async {
    final pBox = await LocalStorageService.ensureBoxOpen(LocalStorageService.patientsBox);
    final oldKey = PatientRecordRules.idVariants(patientId).firstWhere(pBox.containsKey, orElse: () => '');
    if (oldKey.isEmpty) throw StateError('This patient is not on this PC.');
    final old = Map<String, dynamic>.from((pBox.get(oldKey) as Map).map((k, v) => MapEntry(k.toString(), v)));
    final refuse = cannotMakeAdult(old, pBox.values);
    if (refuse != null) throw StateError(refuse);
    final fam = FamilyNameRules.familyCnicOf(old, oldKey);
    final dashed = PatientRecordRules.dashedCnic(fam);
    if (pBox.containsKey(dashed) || pBox.containsKey(fam)) {
      throw StateError('CNIC $dashed already has a record. Open it and use "Merge with…".');
    }
    final who = by ?? LocalStorageService.getActiveUsername();
    final at = DateTime.now().toUtc().toIso8601String();
    final name = FamilyNameRules.nameOf(old);

    final merged = await LocalStorageService.ensureBoxOpen(PatientMerge.mergedBox);
    await merged.put('${oldKey}__$at', {
      ...old,
      'mergedInto': dashed,
      'mergedAt': at,
      'mergedBy': who,
      'mergedReason': reason,
      'mergedRule': madeAdultRule,
      'originalKey': oldKey,
    });

    final newKey = await LocalStorageService.updatePatientWithCnicMigration(
      oldPatientId: oldKey,
      updatedPatient: {
        'isAdult': true,
        'cnic': dashed,
        'editReason': 'Was saved as a child; now the adult of $dashed: $reason',
        'editedBy': who,
      },
    );
    for (final k in PatientRecordRules.idVariants(patientId)) {
      if (k != newKey && pBox.containsKey(k)) await pBox.delete(k);
    }
    final now = _get(pBox, newKey) ?? old;
    final moved = await repointHistory(fromId: oldKey, toId: newKey, toRecord: now);
    final branch = (now['branchId'] ?? old['branchId'] ?? '').toString();
    await LocalStorageService.enqueueSync({
      'type': 'mark_patient_merged',
      'branchId': branch,
      'patientId': oldKey,
      'mergedInto': newKey,
      'mergedAt': at,
    });
    try {
      await LocalStorageService.recordPatientAuditLog(
        branchId: branch,
        action: 'EDIT',
        patientId: newKey,
        patientName: name,
        patientCnic: dashed,
        performedBy: who,
        reason: 'Was saved as a child ($oldKey); now the adult of $dashed: $reason; $moved visits moved on this PC',
      );
    } catch (e, st) { logQuiet(e, st, 'patient_manage#2'); }
    return newKey;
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
  /// The same name in one family is always the same person, whatever the ages (user,
  /// 2026-12-16). Each row also carries `keepAge`, the age of the record that stays.
  static Future<List<Map<String, dynamic>>> sameNamePlan() async {
    final pBox = await LocalStorageService.ensureBoxOpen(LocalStorageService.patientsBox);
    final out = <Map<String, dynamic>>[];
    for (final r in FamilyNameRules.planCleanup(pBox.toMap())) {
      if (r['reason'] != FamilyNameRules.reasonSameAsAdult && r['reason'] != FamilyNameRules.reasonSameAsSibling) continue;
      final keepId = (r['sameAs'] ?? '').toString();
      if (keepId.isEmpty) continue;
      final child = _get(pBox, r['patientId'].toString());
      final keep = _get(pBox, keepId);
      if (child == null || keep == null) continue;
      final a = FamilyNameRules.ageInYears(child), b = FamilyNameRules.ageInYears(keep);
      out.add({...r, 'age': a, 'keepAge': b});
    }
    return out;
  }

  static const String autoRule = 'adult_and_child_auto';
  static bool _autoRunning = false;

  /// Every start (user, 2026-12-16: "if an Ahmed is shown in a family as child and adult we
  /// will remove the child and only keep the adult"): the child record goes, the adult stays
  /// (of two children with one name the older record stays), through [mergeInto] (copy kept,
  /// details filled, visits follow, all PCs told). Only branches this PC may change. LAN desks leave it to their server PC. A child put back afterwards is left alone.
  static Future<int> runAdultChildCleanup() async {
    if (_autoRunning || LanFirestoreGate.isLanDesk) return 0;
    _autoRunning = true;
    var done = 0;
    try {
      final rows = (await sameNamePlan())
          .where((r) => BranchScope.canAccessOtherBranches() || BranchScope.isHomeBranch(r['branchId'].toString()))
          .toList();
      if (rows.isEmpty) return 0;
      final merged = await LocalStorageService.ensureBoxOpen(PatientMerge.mergedBox);
      final before = <String>{
        for (final v in merged.values)
          if (v is Map && v['mergedRule'] == autoRule) (v['originalKey'] ?? '').toString(),
      };
      for (final r in rows) {
        final id = r['patientId'].toString();
        if (before.contains(id)) continue;
        try {
          await mergeInto(
            keepId: r['sameAs'].toString(),
            otherId: id,
            reason: r['reason'] == FamilyNameRules.reasonSameAsAdult
                ? 'Saved twice, as the adult and as a child'
                : 'The same child saved twice',
            by: 'Automatic clean-up',
            rule: autoRule,
          );
          done++;
        } catch (e, st) { logQuiet(e, st, 'patient_manage#auto'); }
        await Future<void>.delayed(const Duration(milliseconds: 16));
      }
    } catch (e, st) {
      logQuiet(e, st, 'patient_manage#auto-plan');
    } finally {
      _autoRunning = false;
    }
    return done;
  }

  /// Runs option A for [rows] (from [sameNamePlan]; null = all): each same-name
  /// child is merged into the person it repeats. Returns (done, failed).
  static Future<(int, int)> runSameNameCleanup({String? by, List<Map<String, dynamic>>? rows}) async {
    var done = 0, failed = 0;
    for (final r in rows ?? await sameNamePlan()) {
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
