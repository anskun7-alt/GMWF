// lib/services/family_fix.dart
//
// "Fix family" (user, 2026-12-09): when a broken family comes to the desk — two people
// saved as the CNIC's adult, a child saved as the adult, the adult saved as a child, no
// adult record at all, a member saved under an old token number — the receptionist decides
// who is who: which person holds the CNIC, who is a child, names, dates of birth, ages,
// genders, and who is removed from the family tree. It goes as ONE request (`family_fix`);
// on approval it overwrites those records and the family's shape.
//
// Nothing is erased:
//   • every record that changes or goes is first copied to `local_patients_merged`;
//   • a removed person goes through the normal patient delete (shared deleted list, visits
//     kept, can be brought back with Patients › Restore deleted);
//   • a person whose id changes keeps their visits on this PC (they follow the new id), and
//     the old cloud copy is MARKED `mergedInto`, never deleted.
// Ids: the CNIC holder is saved under the dashed CNIC; a child under
// `<dashed CNIC>_child_<name>` (the app's id rules).
// The request travels like a patient edit (saved, queued as save_edit_request, LAN
// request_created) and is decided on the Requests screen.

import 'package:gmwf/utils/quiet_log.dart';
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:hive/hive.dart';

import '../realtime/realtime_events.dart';
import '../realtime/realtime_manager.dart';
import 'family_name_rules.dart';
import 'local_storage_service.dart';
import 'patient_manage.dart';
import 'patient_merge.dart';
import 'patient_record_rules.dart';
import 'sync_service.dart';

/// What happens to one person of the family.
enum FamilyFixAction { keep, remove, add }

/// One person in a family fix: as the receptionist wants them after approval.
class FamilyFixMember {
  FamilyFixMember({
    this.recordKey = '',
    this.action = FamilyFixAction.keep,
    this.isHolder = false,
    this.name = '',
    this.gender = '',
    this.dob,
    this.age,
    this.phone = '',
    this.originalName = '',
    List<String>? aliasKeys,
  }) : aliasKeys = aliasKeys ?? <String>[];

  /// The stored record's key ('' for a person added here).
  String recordKey;
  FamilyFixAction action;

  /// The CNIC holder (the family's adult). Exactly one kept person holds the CNIC.
  bool isHolder;
  String name;
  String gender;
  DateTime? dob;
  int? age;
  String phone;

  /// The name as stored before the fix (for the approver's before → after).
  String originalName;

  /// Other keys holding the SAME person (e.g. the CNIC stored with and without dashes):
  /// tidied with [recordKey] on approval.
  List<String> aliasKeys;

  Map<String, dynamic> toMap() => {
        'recordKey': recordKey,
        'action': action.name,
        'isHolder': isHolder,
        'name': name.trim(),
        'gender': gender,
        if (dob != null) 'dob': DateTime(dob!.year, dob!.month, dob!.day).toIso8601String(),
        if (age != null) 'age': age,
        'phone': phone.trim(),
        'originalName': originalName,
        if (aliasKeys.isNotEmpty) 'aliasKeys': aliasKeys,
      };

  static FamilyFixMember fromMap(Map m) => FamilyFixMember(
        recordKey: (m['recordKey'] ?? '').toString(),
        action: FamilyFixAction.values.firstWhere((a) => a.name == m['action'], orElse: () => FamilyFixAction.keep),
        isHolder: m['isHolder'] == true,
        name: (m['name'] ?? '').toString(),
        gender: (m['gender'] ?? '').toString(),
        dob: DateTime.tryParse((m['dob'] ?? '').toString()),
        age: m['age'] is num ? (m['age'] as num).toInt() : int.tryParse((m['age'] ?? '').toString()),
        phone: (m['phone'] ?? '').toString(),
        originalName: (m['originalName'] ?? '').toString(),
        aliasKeys: m['aliasKeys'] is List ? [for (final k in m['aliasKeys'] as List) k.toString()] : null,
      );
}

class FamilyFix {
  FamilyFix._();

  static const String requestType = 'family_fix';
  static const String rule = 'family_fix';

  static String _digits(Object? v) => (v ?? '').toString().replaceAll(RegExp(r'\D'), '');

  static Map<String, dynamic> _plain(Object? v) =>
      v is Map ? Map<String, dynamic>.from(v.map((k, x) => MapEntry(k.toString(), x))) : <String, dynamic>{};

  /// The family's CNIC (13 digits) of a stored record: its own CNIC for the holder, the
  /// guardian CNIC for a child, the digits of a `_child_` id. '' when none.
  static String familyOf(Map<String, dynamic> p, [Object? key]) {
    final fam = FamilyNameRules.familyCnicOf(p, key);
    if (fam.length == 13) return fam;
    for (final f in [p['cnic'], p['patientCnic'], p['guardianCnic']]) {
      final d = _digits(f);
      if (d.length == 13) return d;
    }
    return '';
  }

  /// Key under which [membersOf] lists the other keys of the same person.
  static const String aliasField = '__aliasKeys';

  /// Everyone stored on this PC under family [cnic] (adults, children, and records kept
  /// under an old token number), not deleted. Key → record. One entry per person: the same
  /// person stored under two keys (same id and same name) is listed once, its other keys in
  /// [aliasField].
  static Map<String, Map<String, dynamic>> membersOf(Iterable<MapEntry<dynamic, dynamic>> patients, String cnic) {
    final want = _digits(cnic);
    final out = <String, Map<String, dynamic>>{};
    if (want.length != 13) return out;
    final byPerson = <String, String>{}; // id + name → first key
    for (final e in patients) {
      final p = _plain(e.value);
      if (p.isEmpty || p['isDeleted'] == true) continue;
      final pid = (p['patientId'] ?? p['id'] ?? e.key).toString();
      if (PatientRecordRules.isDeleted(pid) && PatientRecordRules.isDeleted(e.key.toString())) continue;
      if (familyOf(p, e.key) != want) continue;
      final idKey = pid.contains('_child_')
          ? '${_digits(pid.split('_child_').first)}_child_${FamilyNameRules.nameKey(pid.split('_child_').sublist(1).join())}'
          : _digits(pid);
      final person = '$idKey|${FamilyNameRules.nameKey(FamilyNameRules.nameOf(p))}';
      final first = byPerson[person];
      if (first != null) {
        (out[first]![aliasField] as List<String>).add(e.key.toString());
        continue;
      }
      byPerson[person] = e.key.toString();
      out[e.key.toString()] = {...p, aliasField: <String>[]};
    }
    return out;
  }

  /// Whether a family needs fixing, and why (empty = looks right). For the desk's hint.
  static List<String> problems(Map<String, Map<String, dynamic>> members) {
    final out = <String>[];
    final adults = members.values.where((p) => !FamilyNameRules.isChild(p)).toList();
    if (adults.isEmpty && members.isNotEmpty) out.add('No CNIC holder (adult) is saved for this family.');
    if (adults.length > 1) out.add('${adults.length} people are saved as the CNIC holder.');
    for (final p in adults) {
      final a = FamilyNameRules.ageInYears(p);
      if (a > 0 && a < 18) out.add('${FamilyNameRules.nameOf(p)} is saved as the adult but is $a.');
    }
    for (final p in members.values.where(FamilyNameRules.isChild)) {
      final a = FamilyNameRules.ageInYears(p);
      if (a >= 18 && adults.isEmpty) out.add('${FamilyNameRules.nameOf(p)} ($a) is saved as a child; may be the adult.');
    }
    final names = <String, int>{};
    for (final p in members.values) {
      final k = FamilyNameRules.nameKey(FamilyNameRules.nameOf(p));
      if (k.isNotEmpty) names[k] = (names[k] ?? 0) + 1;
    }
    if (names.values.any((n) => n > 1)) out.add('Two records carry the same name.');
    if (members.keys.any((k) => !k.contains('_child_') && _digits(k).length != 13)) {
      out.add('A record is stored under an old token number instead of the CNIC.');
    }
    for (final p in members.values) {
      if (FamilyNameRules.nameOf(p).isEmpty) out.add('A record has no name.');
    }
    return out;
  }

  /// Why [members] cannot be sent, or null when they can.
  static String? check(String cnic, List<FamilyFixMember> members, {required String reason}) {
    if (_digits(cnic).length != 13) return 'The family CNIC must have 13 digits.';
    if (reason.trim().isEmpty) return 'Write the reason first.';
    final kept = members.where((m) => m.action != FamilyFixAction.remove).toList();
    if (members.isEmpty) return 'Nothing to change.';
    if (kept.isEmpty) return null; // the whole family is removed
    final holders = kept.where((m) => m.isHolder).length;
    if (holders == 0) return 'Pick the CNIC holder (the adult whose CNIC this is), or add them.';
    if (holders > 1) return 'Only one person can hold the CNIC.';
    final seen = <String>{};
    for (final m in kept) {
      final n = FamilyNameRules.nameKey(m.name);
      if (n.isEmpty) return 'Every person needs a name.';
      if (!seen.add(n)) {
        return 'Two people in the family cannot have the same name ("${m.name.trim()}"). '
            'If they are one person, remove one of them.';
      }
      final age = m.age ?? (m.dob == null ? null : _ageFrom(m.dob!));
      if (m.isHolder && age != null && age > 0 && age < 18) {
        return '${m.name.trim()} is $age: the CNIC holder must be 18 or older.';
      }
    }
    return null;
  }

  static int _ageFrom(DateTime dob, {DateTime? today}) {
    final t = today ?? DateTime.now();
    var a = t.year - dob.year;
    if (t.month < dob.month || (t.month == dob.month && t.day < dob.day)) a--;
    return a < 0 ? 0 : a;
  }

  /// The id a kept person gets.
  static String targetId(String cnic, FamilyFixMember m) {
    final dashed = PatientRecordRules.dashedCnic(_digits(cnic));
    if (m.isHolder) return dashed;
    final key = m.name.trim().replaceAll(RegExp(r'\s+'), '_').replaceAll(LocalStorageService.nonIdChars, '').toLowerCase();
    return '${dashed}_child_$key';
  }

  /// One line per person for the approver: what approving does.
  static List<String> summaryLines(List<FamilyFixMember> members) => [
        for (final m in members)
          switch (m.action) {
            FamilyFixAction.remove => 'Remove ${m.originalName.isNotEmpty ? m.originalName : m.name} from the family',
            FamilyFixAction.add => 'Add ${m.name.trim()} as ${m.isHolder ? 'the CNIC holder' : 'a child'}',
            FamilyFixAction.keep => '${m.originalName.isNotEmpty && FamilyNameRules.nameKey(m.originalName) != FamilyNameRules.nameKey(m.name) ? '${m.originalName} → ' : ''}'
                '${m.name.trim()}: ${m.isHolder ? 'CNIC holder' : 'child'}',
          },
      ];

  // ── Sending ────────────────────────────────────────────────────────────────

  /// Sends the family fix for approval. Returns the request id. Changes nothing yet.
  static Future<String> sendRequest({
    required String cnic,
    required String branchId,
    required List<FamilyFixMember> members,
    required String reason,
    Map<String, Map<String, dynamic>> originals = const {},
  }) async {
    final why = reason.trim();
    final refuse = check(cnic, members, reason: why);
    if (refuse != null) throw StateError(refuse);
    final user = LocalStorageService.getActiveUserData();
    final uid = (user['uid'] ?? user['id'] ?? '').toString().trim();
    final me = LocalStorageService.getActiveUsername();
    final dashed = PatientRecordRules.dashedCnic(_digits(cnic));
    final holder = members.where((m) => m.isHolder && m.action != FamilyFixAction.remove);
    final requestId = 'req_family_fix_${uid.isEmpty ? 'desk' : uid}_${DateTime.now().millisecondsSinceEpoch}';
    final reqMap = <String, dynamic>{
      'id': requestId,
      'requestId': requestId,
      'type': requestType,
      'requestType': requestType,
      'collection': 'edit_requests',
      'status': 'pending',
      'branchId': branchId,
      'familyCnic': dashed,
      'patientId': dashed,
      'cnic': dashed,
      'patientName': holder.isEmpty ? 'Family $dashed' : holder.first.name.trim(),
      'members': [for (final m in members) m.toMap()],
      'originalMembers': {for (final e in originals.entries) e.key: LocalStorageService.sanitize(e.value)},
      'summary': summaryLines(members).join('\n'),
      'reason': why,
      'requestedBy': uid.isEmpty ? me : uid,
      'requestedByName': me,
      'requesterName': me,
      'requestedAt': DateTime.now().toIso8601String(),
      'targetRole': 'supervisor',
    };
    await LocalStorageService.saveLocalEditRequest(reqMap);
    await LocalStorageService.enqueueSync({
      'type': 'save_edit_request',
      'branchId': branchId,
      'requestId': requestId,
      'collection': 'edit_requests',
      'data': reqMap,
    });
    try {
      RealtimeManager().sendMessage({
        ...RealtimeEvents.payload(type: RealtimeEvents.requestCreated, branchId: branchId, data: reqMap),
      });
    } catch (e) {
      debugPrint('[FamilyFix] LAN send failed: $e');
    }
    try {
      unawaited(SyncService().triggerUpload(urgent: true).catchError((Object _) {}));
    } catch (e, st) { logQuiet(e, st, 'family_fix#1'); }
    return requestId;
  }

  // ── Applying an approved request ───────────────────────────────────────────

  static List<FamilyFixMember> membersFrom(Map request) {
    final raw = request['members'];
    if (raw is! List) return const [];
    return [for (final m in raw) if (m is Map) FamilyFixMember.fromMap(m)];
  }

  /// Applies an approved family fix on this PC. Throws [StateError] with a plain sentence
  /// when it cannot (the request then stays pending). Returns one line per person.
  static Future<List<String>> apply(Map request, {String? approvedBy}) async {
    final reqId = (request['requestId'] ?? request['id'] ?? '').toString();
    final cnic = _digits(request['familyCnic'] ?? request['patientId']);
    final members = membersFrom(request);
    if (cnic.length != 13 || members.isEmpty) throw StateError('This family fix names no family.');
    final refuse = check(cnic, members, reason: (request['reason'] ?? 'approved').toString());
    if (refuse != null) throw StateError(refuse);

    final pBox = await LocalStorageService.ensureBoxOpen(LocalStorageService.patientsBox);
    final merged = await LocalStorageService.ensureBoxOpen(PatientMerge.mergedBox);
    final who = approvedBy ?? LocalStorageService.getActiveUsername();
    final at = DateTime.now().toUtc().toIso8601String();
    final dashed = PatientRecordRules.dashedCnic(cnic);
    final reason = (request['reason'] ?? '').toString();
    final branchOf = (request['branchId'] ?? '').toString();
    final done = <String>[];

    // The stored records the request names (a record may be gone: approved on another PC).
    Map<String, dynamic>? stored(String key) {
      if (key.isEmpty) return null;
      final v = pBox.get(key);
      return v is Map ? _plain(v) : null;
    }

    // Old patient ids used by more than one stored member (records kept under old token
    // numbers often share the CNIC's id): their visits cannot be told apart, so they are
    // not moved (they stay with the CNIC holder's id).
    final idCount = <String, int>{};
    for (final m in members) {
      final s = stored(m.recordKey);
      if (s == null) continue;
      final pid = (s['patientId'] ?? s['id'] ?? m.recordKey).toString();
      idCount[pid] = (idCount[pid] ?? 0) + 1;
    }
    final keptTargets = {
      for (final m in members)
        if (m.action != FamilyFixAction.remove) targetId(cnic, m),
    };

    Future<void> keepCopy(String key, Map<String, dynamic> rec, String into, String why) => merged.put('${key}__$at', {
          ...rec,
          'mergedInto': into,
          'mergedAt': at,
          'mergedBy': who,
          'mergedReason': why,
          'mergedRule': rule,
          'originalKey': key,
          'familyFixRequest': reqId,
        });

    // 1. Removals first (frees names and the CNIC id).
    final deletedIds = <String>{};
    for (final m in members.where((m) => m.action == FamilyFixAction.remove)) {
      final s = stored(m.recordKey);
      if (s == null) {
        done.add('${m.originalName}: already gone on this PC');
        continue;
      }
      final name = FamilyNameRules.nameOf(s);
      final pid = (s['patientId'] ?? s['id'] ?? m.recordKey).toString();
      await keepCopy(m.recordKey, s, '', 'Removed from family $dashed: $reason');
      await pBox.delete(m.recordKey);
      for (final k in m.aliasKeys) {
        final a = stored(k);
        if (a == null) continue;
        await keepCopy(k, a, '', 'Removed from family $dashed: $reason');
        await pBox.delete(k);
      }
      // The normal delete (shared deleted list, cloud mark, audit) — unless the id is still
      // somebody's after the fix (a record kept under an old token number with the CNIC's id).
      if (!keptTargets.any((t) => LocalStorageService.samePatientId(t, pid)) &&
          !deletedIds.any((d) => LocalStorageService.samePatientId(d, pid))) {
        deletedIds.add(pid);
        await LocalStorageService.deleteLocalPatient(pid, reason: 'Removed from family $dashed (family fix): $reason', performedBy: who, approvedBy: who);
      }
      done.add('$name: removed from the family');
    }

    // 2. The CNIC holder, then the children.
    final ordered = [
      ...members.where((m) => m.action != FamilyFixAction.remove && m.isHolder),
      ...members.where((m) => m.action != FamilyFixAction.remove && !m.isHolder),
    ];
    final holderName = ordered.isEmpty || !ordered.first.isHolder ? '' : ordered.first.name.trim();
    for (final m in ordered) {
      final s = m.action == FamilyFixAction.add ? null : stored(m.recordKey);
      if (m.action == FamilyFixAction.keep && s == null) {
        throw StateError('${m.originalName.isNotEmpty ? m.originalName : m.name} is not on this PC any more '
            '(changed or removed elsewhere). Reject this fix and send it again.');
      }
      final newId = targetId(cnic, m);
      final oldPid = s == null ? '' : (s['patientId'] ?? s['id'] ?? m.recordKey).toString();
      final age = m.age ?? (m.dob == null ? null : _ageFrom(m.dob!));
      final name = m.name.trim();
      final renamed = s != null && FamilyNameRules.nameKey(FamilyNameRules.nameOf(s)) != FamilyNameRules.nameKey(name);
      final record = <String, dynamic>{
        ...?s,
        'patientId': newId,
        'id': newId,
        'name': name,
        'patientName': name,
        'fullName': name,
        'isAdult': m.isHolder,
        if (m.isHolder) ...{'cnic': dashed, 'patientCnic': dashed, 'guardianCnic': null, 'guardianName': null},
        if (!m.isHolder) ...{'cnic': null, 'patientCnic': null, 'guardianCnic': dashed, if (holderName.isNotEmpty) 'guardianName': holderName},
        if (m.gender.isNotEmpty) ...{'gender': m.gender, 'patientGender': m.gender},
        if (m.dob != null) ...{'dob': m.dob!.toIso8601String(), 'dateOfBirth': m.dob!.toIso8601String()},
        if (age != null && age > 0) ...{'age': age, 'patientAge': age},
        if (m.phone.trim().isNotEmpty) 'phone': m.phone.trim(),
        if (branchOf.isNotEmpty && (s?['branchId'] ?? '').toString().isEmpty) 'branchId': branchOf,
        'isDeleted': false,
        'mergedInto': '',
        if (renamed || m.action == FamilyFixAction.add) 'nameEditedAt': at,
        'updatedAt': at,
        'editReason': 'Family fix ($dashed): $reason',
        'editedBy': (request['requesterName'] ?? who).toString(),
        'approvedBy': who,
        'familyFix': reqId,
      };
      if (s != null) await keepCopy(m.recordKey, s, newId, 'Family fix of $dashed: $reason');
      final savedId = await LocalStorageService.updatePatientWithCnicMigration(
        oldPatientId: newId,
        updatedPatient: record,
      );
      // The record's old key, if different, goes (its copy is kept above).
      if (s != null && m.recordKey != savedId && pBox.containsKey(m.recordKey)) await pBox.delete(m.recordKey);
      for (final k in m.aliasKeys) {
        final a = stored(k);
        if (a == null || k == savedId) continue;
        await keepCopy(k, a, savedId, 'Same person as ${m.recordKey}; family fix of $dashed');
        await pBox.delete(k);
      }
      // Visits follow the person on this PC; the old cloud copy is marked (not deleted).
      if (s != null && oldPid.isNotEmpty && !LocalStorageService.samePatientId(oldPid, savedId)) {
        if ((idCount[oldPid] ?? 0) <= 1 && !keptTargets.any((t) => LocalStorageService.samePatientId(t, oldPid))) {
          final now = _plain(pBox.get(savedId));
          await PatientManage.repointHistory(fromId: oldPid, toId: savedId, toRecord: now.isEmpty ? record : now);
          await LocalStorageService.enqueueSync({
            'type': 'mark_patient_merged',
            'branchId': (record['branchId'] ?? branchOf).toString(),
            'patientId': oldPid,
            'mergedInto': savedId,
            'mergedAt': at,
          });
        }
      }
      done.add('$name: ${m.isHolder ? 'CNIC holder' : 'child'} ($savedId)');
    }

    try {
      await LocalStorageService.recordPatientAuditLog(
        branchId: branchOf,
        action: 'EDIT',
        patientId: dashed,
        patientName: holderName.isEmpty ? 'Family $dashed' : holderName,
        patientCnic: dashed,
        performedBy: (request['requesterName'] ?? '').toString(),
        approvedBy: who,
        reason: 'Family fix: ${done.join('; ')}. Reason: $reason',
      );
    } catch (e, st) { logQuiet(e, st, 'family_fix#2'); }
    for (final b in [pBox, merged]) {
      try {
        await b.flush();
      } catch (e, st) { logQuiet(e, st, 'family_fix#3'); }
    }
    return done;
  }

  /// For tests: whether a box holds a record under [key].
  @visibleForTesting
  static bool has(Box box, String key) => box.containsKey(key);
}
