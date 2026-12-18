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
// Change CNIC (user, 2026-12-16: "all from the same place"): the family gets another CNIC; each
// child moves along, stays, or goes to the spouse's CNIC (`moveTo`); a CNIC already in use is
// joined when it is the same person (`joinNew`), else only the children can move there; the
// spouse stays linked, and their CNIC can change in the same request (`spouseNewCnic`).
// A build without these fields refuses `joinNew` (CNIC in use) and ignores the others, so all
// PCs of a branch are updated together.
// The request travels like a patient edit (saved, queued as save_edit_request, LAN
// request_created) and is decided on the Requests screen.

import 'package:gmwf/utils/quiet_log.dart';
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:hive/hive.dart';

import '../realtime/realtime_events.dart';
import '../realtime/realtime_manager.dart';
import 'branch_scope.dart';
import 'family_name_rules.dart';
import 'family_spouse.dart';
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
    this.bloodGroup = '',
    this.originalName = '',
    this.moveTo = '',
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

  /// Blood group ('' = not set; then the stored one is kept).
  String bloodGroup;

  /// The name as stored before the fix (for the approver's before → after).
  String originalName;

  /// A child that goes to another CNIC than the rest of the family ('' = with the CNIC holder):
  /// the spouse's, another family's, or the old one when the family's CNIC changes.
  String moveTo;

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
        if (bloodGroup.isNotEmpty) 'bloodGroup': bloodGroup,
        'originalName': originalName,
        if (moveTo.isNotEmpty) 'moveTo': moveTo,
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
        bloodGroup: (m['bloodGroup'] ?? '').toString(),
        originalName: (m['originalName'] ?? '').toString(),
        moveTo: (m['moveTo'] ?? '').toString(),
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
    for (final e in members.entries) {
      final odd = keyProblem(e.key, e.value);
      if (odd != null) out.add('${FamilyNameRules.nameOf(e.value)}: $odd.');
    }
    for (final p in members.values) {
      if (FamilyNameRules.nameOf(p).isEmpty) out.add('A record has no name.');
    }
    return out;
  }

  /// What is odd about where a record is stored, in plain words; null when nothing is. It used
  /// to say "an old token number" for every id that is not a CNIC, also when there was no token
  /// at all (user, 2026-12-16).
  static String? keyProblem(String key, Map<String, dynamic> p) {
    if (key.contains('_child_') || _digits(key).length == 13) return null;
    if (RegExp(r'^0+$').hasMatch(familyOf(p, key))) return 'no real CNIC yet, write it under Change CNIC';
    if (RegExp(r'^\d{6}[A-Za-z]?-').hasMatch(key)) {
      return 'saved under token number $key instead of the CNIC, put right when a fix is approved';
    }
    return 'saved without the CNIC as its number, put right when a fix is approved';
  }

  /// Why [members] cannot be sent, or null when they can.
  static String? check(
    String cnic,
    List<FamilyFixMember> members, {
    required String reason,
    String newCnic = '',
    String familyPhone = '',
    bool requireHolderAge = false,
    bool newCnicTaken = false,
  }) {
    final all = missing(cnic, members,
        reason: reason,
        newCnic: newCnic,
        familyPhone: familyPhone,
        requireHolderAge: requireHolderAge,
        newCnicTaken: newCnicTaken);
    return all.isEmpty ? null : all.first;
  }

  /// EVERYTHING still missing or wrong, in screen order (user, 2026-12-14: "automatically show
  /// what is missing so the user knows"). Empty = ready to send.
  static List<String> missing(
    String cnic,
    List<FamilyFixMember> members, {
    required String reason,
    String newCnic = '',
    String familyPhone = '',
    bool requireHolderAge = false,
    bool newCnicTaken = false,
  }) {
    final out = <String>[];
    final kept = members.where((m) => m.action != FamilyFixAction.remove).toList();
    if (members.isEmpty) out.add('Nothing to change yet.');
    if (kept.isNotEmpty) {
      final holders = kept.where((m) => m.isHolder).length;
      if (holders == 0) out.add('Pick the CNIC holder (the adult whose CNIC this is), or add them.');
      if (holders > 1) out.add('Only one person can hold the CNIC.');
      final seen = <String>{};
      var nameless = 0;
      for (final m in kept) {
        final n = FamilyNameRules.nameKey(m.name);
        if (n.isEmpty) {
          nameless++;
          continue;
        }
        if (!seen.add('$n|${m.isHolder ? '' : _digits(m.moveTo)}')) {
          out.add('Two people have the same name ("${m.name.trim()}"). If they are one person, remove one.');
        }
        final age = m.age ?? (m.dob == null ? null : _ageFrom(m.dob!));
        if (m.isHolder && age != null && age > 0 && age < 18) {
          out.add('${m.name.trim()} is $age: the CNIC holder must be 18 or older.');
        }
        if (m.isHolder && requireHolderAge && (age == null || age <= 0)) {
          out.add('Write the age or date of birth of ${m.name.trim()} (the CNIC holder).');
        }
      }
      if (nameless == 1) out.add('One person has no name.');
      if (nameless > 1) out.add('$nameless people have no name.');
    }
    if (_digits(cnic).length != 13) out.add('The family CNIC must have 13 digits.');
    if (newCnic.trim().isNotEmpty) {
      final n = _digits(newCnic);
      if (n.length != 13) {
        out.add('The corrected CNIC needs 13 digits (${n.length} typed).');
      } else if (n == _digits(cnic)) {
        out.add('The corrected CNIC is the same as the old one.');
      } else if (newCnicTaken) {
        out.add('${PatientRecordRules.dashedCnic(n)} is already used. Choose under Change CNIC: '
            'the same person, or only the children move there.');
      }
    }
    final phoneErr = phoneProblem(familyPhone);
    if (phoneErr != null) out.add(phoneErr);
    if (reason.trim().isEmpty) out.add('Write the reason.');
    return out;
  }

  /// Why a family phone cannot be used, or null ('' = no family phone).
  static String? phoneProblem(String phone) {
    final d = _digits(phone);
    if (d.isEmpty) return null;
    final local = d.startsWith('92') && d.length == 12 ? '0${d.substring(2)}' : d;
    if (local.length != 11 || !local.startsWith('03')) {
      return 'The family phone must be a mobile number like 0300-1234567.';
    }
    return null;
  }

  /// The family phone as stored (0300-1234567), '' when none.
  static String cleanPhone(String phone) {
    final d = _digits(phone);
    if (d.isEmpty) return '';
    final local = d.startsWith('92') && d.length == 12 ? '0${d.substring(2)}' : d;
    return local.length == 11 ? '${local.substring(0, 4)}-${local.substring(4)}' : phone.trim();
  }

  /// Blood groups offered in the window.
  static const List<String> bloodGroups = ['A+', 'A-', 'B+', 'B-', 'AB+', 'AB-', 'O+', 'O-'];

  /// The lines for the family-wide changes (CNIC, phone, spouses).
  static List<String> extraLines({
    String oldCnic = '',
    String newCnic = '',
    String familyPhone = '',
    List<Map<String, dynamic>> spouseAdd = const [],
    List<Map<String, dynamic>> spouseRemove = const [],
    bool spousesSharePhone = false,
    List<Map<String, dynamic>> childMerges = const [],
    String joinName = '',
    bool joinNew = false,
    Map<String, dynamic> spouseNewCnic = const {},
  }) {
    String who(Map s) => (s['name'] ?? '').toString().trim().isEmpty ? '' : '${s['name']} · ';
    return [
      if (_digits(newCnic).length == 13)
        'Correct the family CNIC: ${PatientRecordRules.dashedCnic(_digits(oldCnic))} → '
            '${PatientRecordRules.dashedCnic(_digits(newCnic))}',
      if (joinNew)
        joinName.isEmpty
            ? 'The children already saved on ${PatientRecordRules.dashedCnic(_digits(newCnic))} join this family'
            : 'Join with "$joinName" on ${PatientRecordRules.dashedCnic(_digits(newCnic))}: the same person, '
                'visits and children are put together',
      if (_digits(spouseNewCnic['newCnic']).length == 13)
        'Change the spouse\'s CNIC: ${who(spouseNewCnic)}${PatientRecordRules.dashedCnic(_digits(spouseNewCnic['cnic']))} → '
            '${PatientRecordRules.dashedCnic(_digits(spouseNewCnic['newCnic']))}, with everyone on it',
      if (cleanPhone(familyPhone).isNotEmpty) 'Family phone ${cleanPhone(familyPhone)} for everyone in the family',
      for (final s in spouseAdd)
        "Link spouse ${who(s)}CNIC ${PatientRecordRules.dashedCnic(_digits(s['cnic']))}: both families' children show under either CNIC",
      for (final s in spouseRemove) 'Unlink spouse ${who(s)}CNIC ${PatientRecordRules.dashedCnic(_digits(s['cnic']))}',
      if (spousesSharePhone && cleanPhone(familyPhone).isNotEmpty)
        "The spouse's family uses the same phone ${cleanPhone(familyPhone)}",
      for (final m in childMerges)
        'Same child saved twice: keep "${m['keepName']}", merge "${m['dropName']}" into it (visits follow)',
    ];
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
                '${m.name.trim()}: ${m.isHolder ? 'CNIC holder' : 'child'}'
                '${!m.isHolder && _digits(m.moveTo).length == 13 ? ', on CNIC ${PatientRecordRules.dashedCnic(_digits(m.moveTo))}' : ''}',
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
    String newCnic = '',
    String familyPhone = '',
    List<Map<String, dynamic>> spouseAdd = const [],
    List<Map<String, dynamic>> spouseRemove = const [],
    bool spousesSharePhone = false,
    List<Map<String, dynamic>> childMerges = const [],
    bool joinNew = false,
    String joinName = '',
    Map<String, dynamic> spouseNewCnic = const {},
  }) async {
    final why = reason.trim();
    final refuse = check(cnic, members, reason: why, newCnic: newCnic, familyPhone: familyPhone);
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
      if (_digits(newCnic).length == 13) 'newCnic': PatientRecordRules.dashedCnic(_digits(newCnic)),
      if (cleanPhone(familyPhone).isNotEmpty) 'familyPhone': cleanPhone(familyPhone),
      if (spouseAdd.isNotEmpty) 'spouseAdd': spouseAdd,
      if (spouseRemove.isNotEmpty) 'spouseRemove': spouseRemove,
      if (spousesSharePhone && cleanPhone(familyPhone).isNotEmpty) 'spousesSharePhone': true,
      if (childMerges.isNotEmpty) 'childMerges': childMerges,
      if (joinNew) ...{'joinNew': true, 'joinName': joinName},
      if (_digits(spouseNewCnic['newCnic']).length == 13) 'spouseNewCnic': spouseNewCnic,
      'originalMembers': {for (final e in originals.entries) e.key: LocalStorageService.sanitize(e.value)},
      'summary': [
        ...extraLines(oldCnic: cnic, newCnic: newCnic, familyPhone: familyPhone, spouseAdd: spouseAdd, spouseRemove: spouseRemove,
            spousesSharePhone: spousesSharePhone, childMerges: childMerges,
            joinNew: joinNew, joinName: joinName, spouseNewCnic: spouseNewCnic),
        ...summaryLines(members),
      ].join('\n'),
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

  /// A stored family as it is, for moving it to another CNIC without other changes.
  static List<FamilyFixMember> membersAsStored(Map<String, Map<String, dynamic>> members) => [
        for (final e in members.entries)
          FamilyFixMember(
            recordKey: e.key,
            isHolder: !FamilyNameRules.isChild(e.value),
            name: FamilyNameRules.nameOf(e.value),
            originalName: FamilyNameRules.nameOf(e.value),
            aliasKeys: [for (final k in e.value[aliasField] as List? ?? const []) k.toString()],
          ),
      ];

  /// The adult saved in [family] (from [membersOf]), or null.
  static MapEntry<String, Map<String, dynamic>>? adultOf(Map<String, Map<String, dynamic>> family) =>
      family.entries.where((e) => !FamilyNameRules.isChild(e.value)).firstOrNull;

  /// Why a family whose spouses are [spouses] cannot be joined with the one on [newCnic], or null.
  static String? joinSpouseProblem(String newCnic, Iterable<String> spouses) {
    for (final s in spouses) {
      if (_digits(s) == _digits(newCnic)) {
        return '${PatientRecordRules.dashedCnic(_digits(newCnic))} is the spouse\'s CNIC: husband and wife are two people.';
      }
      final other = FamilySpouse.linkedElsewhere(newCnic, s);
      if (other != null) return FamilySpouse.alreadyLinkedText(other);
    }
    return null;
  }

  /// Why the spouse's family [cnic] cannot get [newCnic], or null.
  static String? spouseCnicProblem(
      Iterable<MapEntry<dynamic, dynamic>> patients, String cnic, String newCnic, {String familyNewCnic = ''}) {
    final n = _digits(newCnic);
    if (n.length != 13) return 'The spouse\'s new CNIC needs 13 digits (${n.length} typed).';
    if (n == _digits(cnic)) return 'The spouse\'s new CNIC is the same as the old one.';
    if (n == _digits(familyNewCnic)) return 'Husband and wife cannot have the same CNIC.';
    final theirs = membersOf(patients, cnic);
    if (theirs.isEmpty) return 'The spouse\'s record is not on this PC, so their CNIC cannot be changed here.';
    if (membersOf(patients, n).isNotEmpty) {
      return '${PatientRecordRules.dashedCnic(n)} is already used. Open the spouse and use Fix family there.';
    }
    final bad = check(cnic, membersAsStored(theirs), reason: 'x', newCnic: n);
    return bad == null ? null : 'The spouse\'s family needs its own Fix family first: $bad';
  }

  /// Applies an approved family fix on this PC. Throws [StateError] with a plain sentence
  /// when it cannot (the request then stays pending). Returns one line per person.
  static Future<List<String>> apply(Map request, {String? approvedBy}) async {
    final reqId = (request['requestId'] ?? request['id'] ?? '').toString();
    final oldCnic = _digits(request['familyCnic'] ?? request['patientId']);
    final members = membersFrom(request);
    if (oldCnic.length != 13 || members.isEmpty) throw StateError('This family fix names no family.');
    final newCnic = _digits(request['newCnic']);
    final familyPhone = cleanPhone((request['familyPhone'] ?? '').toString());
    List<Map<String, dynamic>> listOf(Object? v) =>
        v is List ? [for (final e in v) if (e is Map) e.map((k, x) => MapEntry(k.toString(), x))] : const [];
    final spouseRemove = listOf(request['spouseRemove']);

    final pBox = await LocalStorageService.ensureBoxOpen(LocalStorageService.patientsBox);
    // Husband and wife are one male and one female: a same-gender link is never applied.
    final holderG = members
        .where((m) => m.isHolder && m.action != FamilyFixAction.remove)
        .map((m) => m.gender)
        .firstWhere((g) => g.isNotEmpty, orElse: () => '');
    final refusedSpouses = <String>[];
    final spouseAdd = [
      for (final sp in listOf(request['spouseAdd']))
        if (FamilySpouse.cannotBeSpouses(holderG, FamilySpouse.holderGender(_digits(sp['cnic']), patients: pBox.toMap().entries)) == null &&
            FamilySpouse.linkedElsewhere(_digits(sp['cnic']), oldCnic) == null)
          sp
        else
          ...(() { refusedSpouses.add((sp['name'] ?? sp['cnic']).toString()); return const <Map<String, dynamic>>[]; })(),
    ];
    final movedTo = newCnic.length == 13 ? newCnic : '';
    // Another family is on the new CNIC: only when the request says they belong together.
    final joinNew = request['joinNew'] == true && movedTo.isNotEmpty;
    final there = movedTo.isEmpty
        ? const <String, Map<String, dynamic>>{}
        : membersOf(pBox.toMap().entries, movedTo);
    final newTaken = !joinNew && there.isNotEmpty;
    if (joinNew) {
      if (there.isEmpty) {
        throw StateError('The family on ${PatientRecordRules.dashedCnic(movedTo)} is not on this PC. Approve it on a PC that has it.');
      }
      final otherBranch = there.values
          .map((p) => (p['branchId'] ?? '').toString())
          .firstWhere((b) => b.isNotEmpty && !BranchScope.canAccessOtherBranches() && !BranchScope.isHomeBranch(b), orElse: () => '');
      if (otherBranch.isNotEmpty) {
        throw StateError('The family on ${PatientRecordRules.dashedCnic(movedTo)} is in $otherBranch: HQ has to approve this.');
      }
      final unlink = {for (final sp in spouseRemove) _digits(sp['cnic'])};
      final stays = [
        for (final sp in FamilySpouse.spousesOf(oldCnic)) if (!unlink.contains(_digits(sp.cnic))) _digits(sp.cnic),
        for (final sp in spouseAdd) _digits(sp['cnic']),
      ];
      final bad = joinSpouseProblem(movedTo, stays);
      if (bad != null) throw StateError(bad);
    }
    final oldSpouses = FamilySpouse.spousesOf(oldCnic, index: FamilySpouse.buildIndex(pBox.toMap().entries));
    final spouseMove = request['spouseNewCnic'] is Map ? _plain(request['spouseNewCnic']) : const <String, dynamic>{};
    if (spouseMove.isNotEmpty) {
      final bad = spouseCnicProblem(pBox.toMap().entries, (spouseMove['cnic'] ?? '').toString(),
          (spouseMove['newCnic'] ?? '').toString(), familyNewCnic: movedTo.isEmpty ? oldCnic : movedTo);
      if (bad != null) throw StateError(bad);
    }
    final refuse = check(oldCnic, members,
        reason: (request['reason'] ?? 'approved').toString(),
        newCnic: movedTo,
        familyPhone: familyPhone,
        newCnicTaken: newTaken);
    if (refuse != null) throw StateError(refuse);
    // The family's CNIC from now on (the corrected one when the request fixes it).
    final cnic = movedTo.isNotEmpty ? movedTo : oldCnic;
    final merged = await LocalStorageService.ensureBoxOpen(PatientMerge.mergedBox);
    final who = approvedBy ?? LocalStorageService.getActiveUsername();
    final at = DateTime.now().toUtc().toIso8601String();
    final dashed = PatientRecordRules.dashedCnic(cnic);
    final reason = (request['reason'] ?? '').toString();
    final branchOf = (request['branchId'] ?? '').toString();
    final done = <String>[
      for (final n in refusedSpouses) '$n: not linked as spouse (same gender, or already linked to another spouse)',
    ];

    // The stored records the request names (a record may be gone: approved on another PC).
    // Read once, before anything changes: a key may pass from one member to another (the
    // daughter was kept under the CNIC that the mother now gets). Reading it live gave the
    // mother's new record for the daughter, and then deleted it (2026-12-16).
    final before = <String, Map<String, dynamic>>{
      for (final m in members)
        for (final k in [m.recordKey, ...m.aliasKeys])
          if (k.isNotEmpty && pBox.get(k) is Map) k: _plain(pBox.get(k)),
    };
    // A kept person whose record is not under the requested key on THIS PC (Karachi,
    // 2026-12-18: "Bisma is not on this PC any more", the approver's PC never had Saddar's
    // record, or holds it under another key). Found, in order: one of its other keys; the same
    // person on this PC under the family (same name); the copy the request carries
    // (originalMembers, the record as the receptionist saw it). A person deleted since is never
    // brought back from that copy.
    final requestCopies = request['originalMembers'] is Map ? _plain(request['originalMembers']) : const <String, dynamic>{};
    Map<String, Map<String, dynamic>>? familyHere;
    for (final m in members) {
      if (m.action != FamilyFixAction.keep || m.recordKey.isEmpty || before.containsKey(m.recordKey)) continue;
      final alias = m.aliasKeys.where(before.containsKey).firstOrNull;
      if (alias != null) {
        m.aliasKeys
          ..remove(alias)
          ..add(m.recordKey);
        m.recordKey = alias;
        continue;
      }
      familyHere ??= membersOf(pBox.toMap().entries, oldCnic);
      final want = FamilyNameRules.nameKey(m.originalName.isNotEmpty ? m.originalName : m.name);
      final taken = {for (final x in members) x.recordKey};
      final same = familyHere.entries
          .where((e) => !taken.contains(e.key) && FamilyNameRules.nameKey(FamilyNameRules.nameOf(e.value)) == want)
          .firstOrNull;
      if (same != null) {
        m.recordKey = same.key;
        before[same.key] = _plain(same.value)..remove(aliasField);
        continue;
      }
      final copy = requestCopies[m.recordKey];
      if (copy is Map) {
        final rec = _plain(copy)..remove(aliasField);
        final pid = (rec['patientId'] ?? rec['id'] ?? m.recordKey).toString();
        if (rec['isDeleted'] == true || PatientRecordRules.isDeleted(pid) || PatientRecordRules.isDeleted(m.recordKey)) continue;
        before[m.recordKey] = rec;
      }
    }
    Map<String, dynamic>? stored(String key) => before[key];

    // Everyone kept must still be here: checked before the first change, so a family is never
    // left half fixed.
    for (final m in members) {
      if (m.action == FamilyFixAction.keep && stored(m.recordKey) == null) {
        final person = m.originalName.isNotEmpty ? m.originalName : m.name;
        throw StateError(requestCopies[m.recordKey] is Map
            ? '$person was deleted after this fix was asked for. Restore them first (Patients › Restore deleted), '
                'then approve again; or reject this fix and send a new one.'
            : 'This PC has no record of $person and the request carries no copy (sent by an older version). '
                'Approve it on a PC of that branch, or reject it and send the fix again.');
      }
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
    // Where each person goes: with the CNIC holder, or a child to another CNIC.
    final families = <String, Map<String, Map<String, dynamic>>>{if (movedTo.isNotEmpty) cnic: there};
    Map<String, Map<String, dynamic>> familyAt(String d) =>
        families[d] ??= d == oldCnic ? const {} : membersOf(pBox.toMap().entries, d);
    for (final m in members) {
      familyAt(_cnicFor(m, cnic));
    }
    /// Somebody already saved at the new place who is this same person (the CNIC holder of a
    /// joined family; a child with the same name): the two records become one.
    String? sameThere(FamilyFixMember m) {
      final d = _cnicFor(m, cnic);
      if (m.action != FamilyFixAction.keep || d == oldCnic) return null;
      final at = familyAt(d);
      if (m.isHolder) return joinNew ? adultOf(at)?.key : null;
      final n = FamilyNameRules.nameKey(m.name);
      return at.entries.where((e) => FamilyNameRules.nameKey(FamilyNameRules.nameOf(e.value)) == n).firstOrNull?.key;
    }

    final joins = {
      for (final m in members)
        if (sameThere(m) case final String k) m: k,
    };
    String idFor(FamilyFixMember m) => joins[m] ?? targetId(_cnicFor(m, cnic), m);
    final keptTargets = {
      for (final m in members)
        if (m.action != FamilyFixAction.remove) idFor(m),
      for (final f in families.values) ...f.keys,
    };
    /// Still somebody's key after the fix.
    bool keptKey(String k) => keptTargets.any((t) => LocalStorageService.samePatientId(t, k));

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
    final holderName = ordered.isEmpty || !ordered.first.isHolder
        ? ''
        : (joins[ordered.first] != null ? FamilyNameRules.nameOf(adultOf(there)!.value) : ordered.first.name.trim());
    // A key that passes to another member is emptied first (its copy is kept), so the new
    // person's record is never joined with the old person's details.
    final passed = <String, Map<String, dynamic>>{}; // new id -> the person who had it
    for (final m in ordered) {
      if (m.action != FamilyFixAction.keep || joins[m] != null) continue;
      for (final k in [m.recordKey, ...m.aliasKeys]) {
        final s = stored(k);
        if (s == null || LocalStorageService.samePatientId(k, idFor(m)) || !keptKey(k)) continue;
        await keepCopy(k, s, idFor(m), 'Family fix of $dashed: $reason');
        await pBox.delete(k);
        for (final t in keptTargets) {
          if (LocalStorageService.samePatientId(t, k)) passed[t] = s;
        }
      }
    }
    final nowId = <String, String>{}; // old id -> where that person is now
    for (final m in ordered) {
      final s = m.action == FamilyFixAction.add ? null : stored(m.recordKey);
      final newId = idFor(m);
      final had = passed[newId];
      final oldPid = s == null ? '' : (s['patientId'] ?? s['id'] ?? m.recordKey).toString();
      final home = _cnicFor(m, cnic);
      final homeDashed = PatientRecordRules.dashedCnic(home);
      if (joins[m] != null) {
        // The same person is already saved there: one record, all visits.
        final keepId = joins[m]!;
        final kept = FamilyNameRules.nameOf(_plain(pBox.get(keepId)));
        final moved = await PatientManage.mergeInto(
            keepId: keepId, otherId: m.recordKey, reason: 'Family fix of $dashed: $reason', by: who, rule: rule);
        final now = _plain(pBox.get(keepId));
        if ((idCount[oldPid] ?? 0) <= 1 && !LocalStorageService.samePatientId(oldPid, m.recordKey)) {
          await PatientManage.repointHistory(fromId: oldPid, toId: keepId, toRecord: now);
        }
        for (final k in [m.recordKey, ...m.aliasKeys]) {
          final a = stored(k);
          if (a == null || keptKey(k)) continue;
          if (k != m.recordKey) await keepCopy(k, a, keepId, 'Same person; family fix of $dashed');
          await pBox.delete(k);
          _tellKeyMoved(k, keepId, pBox.get(keepId), branchOf);
        }
        await LocalStorageService.updatePatientWithCnicMigration(oldPatientId: keepId, updatedPatient: {
          if (familyPhone.isNotEmpty) ...{'phone': familyPhone, 'familyPhone': familyPhone},
          if (m.isHolder)
            FamilySpouse.field: _holderSpouses(now, [
              for (final sp in oldSpouses) {'cnic': sp.cnic, 'name': sp.name},
              ...spouseAdd,
            ], spouseRemove, who: who, at: at, reqId: reqId),
          'familyFix': reqId,
          'updatedAt': at,
        });
        nowId[m.recordKey] = nowId[oldPid] = keepId;
        done.add('${m.name.trim()}: joined with $kept ($keepId), $moved visits moved');
        continue;
      }
      final guardian = home == cnic ? holderName : FamilyNameRules.nameOf(adultOf(familyAt(home))?.value ?? const {});
      final age = m.age ?? (m.dob == null ? null : _ageFrom(m.dob!));
      final name = m.name.trim();
      final renamed = s != null && FamilyNameRules.nameKey(FamilyNameRules.nameOf(s)) != FamilyNameRules.nameKey(name);
      final record = <String, dynamic>{
        // Nothing personal of the one who had this key before (empty, so the cloud copy is
        // emptied too); the family's category stays.
        if (had != null) ...{
          for (final k in had.keys)
            if (_personal.contains(k)) k: null,
          for (final k in const ['status', 'category', 'patientCategory'])
            if (had[k] != null) k: had[k],
        },
        ...?s,
        if (had != null && m.isHolder) PatientRecordRules.holderChangedAt: at,
        'patientId': newId,
        'id': newId,
        'name': name,
        'patientName': name,
        'fullName': name,
        'isAdult': m.isHolder,
        if (m.isHolder) ...{'cnic': dashed, 'patientCnic': dashed, 'guardianCnic': null, 'guardianName': null},
        if (!m.isHolder) ...{'cnic': null, 'patientCnic': null, 'guardianCnic': homeDashed, if (guardian.isNotEmpty) 'guardianName': guardian},
        if (m.gender.isNotEmpty) ...{'gender': m.gender, 'patientGender': m.gender},
        if (m.dob != null) ...{'dob': m.dob!.toIso8601String(), 'dateOfBirth': m.dob!.toIso8601String()},
        if (age != null && age > 0) ...{'age': age, 'patientAge': age},
        if (familyPhone.isNotEmpty) ...{'phone': familyPhone, 'familyPhone': familyPhone}
        else if (m.phone.trim().isNotEmpty) 'phone': m.phone.trim(),
        if (m.bloodGroup.isNotEmpty) 'bloodGroup': m.bloodGroup,
        if (m.isHolder) FamilySpouse.field: _holderSpouses(s, spouseAdd, spouseRemove, who: who, at: at, reqId: reqId),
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
      if (s != null) nowId[m.recordKey] = nowId[oldPid] = savedId;
      // The record's old key, if different, goes (its copy is kept above).
      if (s != null && m.recordKey != savedId && !keptKey(m.recordKey)) {
        await pBox.delete(m.recordKey);
        _tellKeyMoved(m.recordKey, savedId, pBox.get(savedId), branchOf);
      }
      for (final k in m.aliasKeys) {
        final a = stored(k);
        if (a == null || k == savedId) continue;
        await keepCopy(k, a, savedId, 'Same person as ${m.recordKey}; family fix of $dashed');
        if (keptKey(k)) continue;
        await pBox.delete(k);
        _tellKeyMoved(k, savedId, pBox.get(savedId), branchOf);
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
      // One turn for the screen between two people.
      await Future<void>.delayed(Duration.zero);
    }

    // 3. The spouse's own holder record on this PC gets the other side of each link (also
    //    when the family's CNIC was corrected: the old CNIC's link is closed, the new one made).
    final dashedNow = PatientRecordRules.dashedCnic(cnic);
    final holderNow = holderName;
    final spouseUpdates = <String, List<Map<String, dynamic>>>{};
    for (final sp in spouseAdd) {
      spouseUpdates[_digits(sp['cnic'])] = [
        {'cnic': dashedNow, 'name': holderNow, 'at': at, 'by': who, 'request': reqId},
      ];
    }
    for (final sp in spouseRemove) {
      spouseUpdates[_digits(sp['cnic'])] = [
        {'cnic': dashedNow, 'name': holderNow, 'at': at, 'by': who, 'request': reqId, 'removed': true},
      ];
    }
    if (movedTo.isNotEmpty) {
      for (final sp in FamilySpouse.spousesOf(oldCnic, index: FamilySpouse.buildIndex(pBox.toMap().entries))) {
        final d = _digits(sp.cnic);
        if (spouseUpdates.containsKey(d)) continue;
        spouseUpdates[d] = [
          {'cnic': PatientRecordRules.dashedCnic(oldCnic), 'at': at, 'by': who, 'request': reqId, 'removed': true},
          {'cnic': dashedNow, 'name': holderNow, 'at': at, 'by': who, 'request': reqId},
        ];
      }
    }
    for (final u in spouseUpdates.entries) {
      if (u.key.length != 13) continue;
      final holders = membersOf(pBox.toMap().entries, u.key).entries.where((e) => !FamilyNameRules.isChild(e.value));
      if (holders.isEmpty) continue; // not on this PC: found backwards from this family's record
      final key = holders.first.key;
      var rec = _plain(pBox.get(key));
      rec.remove(aliasField);
      for (final entry in u.value) {
        rec = FamilySpouse.withEntry(rec, entry);
      }
      rec['updatedAt'] = at;
      await LocalStorageService.updatePatientWithCnicMigration(
        oldPatientId: (rec['patientId'] ?? key).toString(),
        updatedPatient: rec,
      );
      done.add('${FamilyNameRules.nameOf(rec)}: spouse link updated');
    }

    // 4. Spouses may share the family phone (user, 2026-12-14): every member of each linked
    //    spouse's CNIC on this PC gets it. Only when the request asks and gives a phone.
    if (request['spousesSharePhone'] == true && familyPhone.isNotEmpty) {
      final removed = {for (final sp in spouseRemove) _digits(sp['cnic'])};
      final spouseCnics = <String>{
        for (final sp in spouseAdd) _digits(sp['cnic']),
        for (final sp in FamilySpouse.spousesOf(cnic, index: FamilySpouse.buildIndex(pBox.toMap().entries)))
          _digits(sp.cnic),
      }..removeWhere((d) => d.length != 13 || d == cnic || removed.contains(d));
      for (final d in spouseCnics) {
        for (final e in membersOf(pBox.toMap().entries, d).entries) {
          final rec = _plain(pBox.get(e.key));
          if (rec.isEmpty || cleanPhone((rec['phone'] ?? '').toString()) == familyPhone) continue;
          rec
            ..remove(aliasField)
            ..['phone'] = familyPhone
            ..['familyPhone'] = familyPhone
            ..['updatedAt'] = at;
          await LocalStorageService.updatePatientWithCnicMigration(
            oldPatientId: (rec['patientId'] ?? e.key).toString(),
            updatedPatient: rec,
          );
          done.add('${FamilyNameRules.nameOf(rec)}: shares the family phone');
        }
      }
    }

    // 5. The same child saved on both spouses' CNICs (user, 2026-12-14): merged on approval.
    for (final m in listOf(request['childMerges'])) {
      String now(Object? id) => nowId['${id ?? ''}'] ?? '${id ?? ''}';
      final keep = now(m['keep']), drop = now(m['drop']);
      if (keep.isEmpty || drop.isEmpty || LocalStorageService.samePatientId(keep, drop)) continue;
      try {
        final moved = await PatientManage.mergeInto(
          keepId: keep,
          otherId: drop,
          reason: 'Same child on both spouses\' CNICs (family fix): $reason',
          by: who,
          rule: 'spouse_child_same',
        );
        done.add('${m['dropName']} merged into ${m['keepName']} ($moved visits)');
      } on StateError catch (e) {
        done.add('${m['dropName']}: not merged (${e.message})');
      }
    }

    // 6. The spouse's CNIC changes too: their whole family moves, the link follows.
    if (spouseMove.isNotEmpty) {
      final theirs = _digits(spouseMove['cnic']);
      done.addAll(await apply({
        'requestId': reqId,
        'familyCnic': theirs,
        'newCnic': spouseMove['newCnic'],
        'members': [for (final m in membersAsStored(membersOf(pBox.toMap().entries, theirs))) m.toMap()],
        'branchId': branchOf,
        'reason': reason,
        'requesterName': request['requesterName'],
      }, approvedBy: who));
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

  /// The CNIC (digits) [m] is kept under when the family is on [cnic].
  static String _cnicFor(FamilyFixMember m, String cnic) {
    final d = _digits(m.moveTo);
    return m.isHolder || d.length != 13 ? cnic : d;
  }

  /// Details that belong to the person, not to the CNIC.
  static const Set<String> _personal = {
    'dob', 'dateOfBirth', 'patientDob', 'age', 'patientAge', 'gender', 'patientGender', 'bloodGroup',
    'vitals', 'weight', 'lastWeight', 'height', 'allergies', 'nameUrdu', 'fatherName', 'nameEditedAt',
    'photo', 'photoUrl', 'imageUrl', 'guardianCnic', 'guardianName', FamilySpouse.field,
  };

  /// The branch's other PCs drop the old key too (existing LAN message, sent after the saved
  /// record). They only got the new record before, so the person stayed listed twice there.
  static void _tellKeyMoved(String oldKey, String newKey, Object? record, String branch) {
    if (record is! Map) return;
    try {
      final rec = _plain(record);
      final b = (rec['branchId'] ?? branch).toString();
      RealtimeManager().sendMessage(RealtimeEvents.payload(
        type: 'migrate_patient_key',
        branchId: b,
        data: {'branchId': b, 'oldPatientId': oldKey, 'newPatientId': newKey, 'patient': LocalStorageService.sanitize(rec)},
      ));
    } catch (e, st) { logQuiet(e, st, 'family_fix#moved'); }
  }

  // ── A fix approved at HQ (no LAN link) ─────────────────────────────────────

  /// How many saved people an approved fix leaves (what the cloud should hold for it).
  static int keptCount(Map request) =>
      membersFrom(request).where((m) => m.action != FamilyFixAction.remove).length +
      (request['spouseNewCnic'] is Map ? int.tryParse('${request['spouseNewCnic']['people']}') ?? 0 : 0);

  /// Stores on the LAN server a family fix that was approved at HQ and reached the cloud
  /// ([patients] = the cloud records carrying this request's id), and returns the LAN
  /// messages that bring the desks up to date (existing events only). Before, the desks got
  /// these patients only with the next patient download (2026-12-16).
  static Future<List<Map<String, dynamic>>> storeFromCloud(Map request, List<Map<String, dynamic>> patients,
      {required String branch}) async {
    final out = <Map<String, dynamic>>[];
    // Nothing uploaded yet (a fix that only removes people has nothing to wait for).
    if (patients.isEmpty && keptCount(request) > 0) return out;
    final cnic = _digits(request['newCnic']).length == 13 ? _digits(request['newCnic']) : _digits(request['familyCnic']);
    final pBox = await LocalStorageService.ensureBoxOpen(LocalStorageService.patientsBox);
    final sm = request['spouseNewCnic'] is Map ? request['spouseNewCnic'] as Map : const {};
    final spouseOld = _digits(sm['cnic']), spouseNew = _digits(sm['newCnic']);
    final members = [
      for (final m in membersFrom(request)) m..moveTo = _digits(m.moveTo) == spouseOld && spouseNew.isNotEmpty ? spouseNew : m.moveTo,
      // The spouse's family moved as it was stored.
      if (spouseNew.length == 13)
        for (final m in membersAsStored(membersOf(pBox.toMap().entries, spouseOld))) m..moveTo = m.isHolder ? '' : spouseNew,
    ];
    final spouseHolders = {
      if (spouseNew.length == 13)
        for (final k in membersOf(pBox.toMap().entries, spouseOld).keys) k,
    };
    String targetOf(FamilyFixMember m) => targetId(
        m.isHolder && spouseHolders.contains(m.recordKey) ? spouseNew : _cnicFor(m, cnic), m);
    final kept = {for (final m in members) if (m.action != FamilyFixAction.remove) targetOf(m)};
    bool isKept(String k) => kept.any((t) => LocalStorageService.samePatientId(t, k));
    final madeAt = DateTime.tryParse((request['reviewedAt'] ?? '').toString()) ?? DateTime.now();
    Map<String, dynamic> msg(String type, Map<String, dynamic> data) =>
        {'event_type': type, 'branchId': branch, 'data': {'branchId': branch, ...data}};

    for (final m in members.where((m) => m.action == FamilyFixAction.remove)) {
      for (final k in [m.recordKey, ...m.aliasKeys]) {
        if (k.isEmpty) continue;
        final s = pBox.get(k);
        final pid = s is Map ? (s['patientId'] ?? s['id'] ?? k).toString() : k;
        if (isKept(pid) || isKept(k)) {
          if (!isKept(k)) await LocalStorageService.removeLocalPatientKey(k);
          continue;
        }
        await LocalStorageService.deleteLocalPatient(pid, fromSync: true, madeAt: madeAt);
        if (pid != k) await LocalStorageService.removeLocalPatientKey(k);
        out.add(msg(RealtimeEvents.deletePatient, {'patientId': pid, 'deletedAt': madeAt.toUtc().toIso8601String()}));
      }
    }
    for (final p in patients) {
      await LocalStorageService.saveLocalPatient({...p, 'branchId': branch}, isFromSync: true);
      out.add(msg(RealtimeEvents.savePatient, LocalStorageService.sanitize({...p, 'branchId': branch})));
    }
    for (final m in members.where((m) => m.action == FamilyFixAction.keep)) {
      final to = targetOf(m);
      final now = LocalStorageService.getLocalPatient(to);
      if (now == null) continue;
      for (final k in [m.recordKey, ...m.aliasKeys]) {
        if (k.isEmpty || LocalStorageService.samePatientId(k, to) || isKept(k)) continue;
        await LocalStorageService.removeLocalPatientKey(k);
        await LocalStorageService.updateActiveEntriesForPatient(branch, k, now);
        out.add(msg('migrate_patient_key',
            {'oldPatientId': k, 'newPatientId': to, 'patient': LocalStorageService.sanitize(now)}));
      }
    }
    return out;
  }

  /// The holder's spouse list after the request: what was stored, plus links added / removed.
  static List<Map<String, dynamic>> _holderSpouses(
    Map<String, dynamic>? stored,
    List<Map<String, dynamic>> add,
    List<Map<String, dynamic>> remove, {
    required String who,
    required String at,
    required String reqId,
  }) {
    var rec = <String, dynamic>{...?stored};
    void put(Map s, bool removed) {
      if (_digits(s['cnic']).length != 13) return;
      rec = FamilySpouse.withEntry(rec, {
        'cnic': PatientRecordRules.dashedCnic(_digits(s['cnic'])),
        'name': (s['name'] ?? '').toString().trim(),
        'at': at,
        'by': who,
        'request': reqId,
        if (removed) 'removed': true,
      });
    }

    for (final s in add) {
      put(s, false);
    }
    for (final s in remove) {
      put(s, true);
    }
    return FamilySpouse.entriesOn(rec);
  }

  /// For tests: whether a box holds a record under [key].
  @visibleForTesting
  static bool has(Box box, String key) => box.containsKey(key);
}
