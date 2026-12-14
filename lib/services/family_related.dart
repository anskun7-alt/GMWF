// lib/services/family_related.dart
//
// "Fix family" also shows the OTHER people linked to a CNIC (user, 2026-12-11: "needs to
// know about the other patients as well"):
//   • names seen on this PC's tokens for the CNIC that have no patient record (e.g. an adult
//     deleted on 7 Dec whose children still come) — one tap adds them to the fix;
//   • records on the CNIC that were deleted (they can come back through Patients › Restore
//     deleted);
//   • records under ANOTHER CNIC that share a member's phone number. A different CNIC is a
//     different person (user, 2026-12-14: "they clearly have separate id card numbers"), so
//     these are never offered as a merge: an adult may be the spouse, a child may be the
//     spouse's child. A number used by more than [commonPhoneFamilies] other families (a
//     shop / neighbour / placeholder number) is left out.
// Also counts each member's visits and last visit from the same token scan.
// Read only; nothing is changed here.

import 'dart:async';

import 'family_fix.dart';
import 'family_name_rules.dart';
import 'patient_record_rules.dart';
import 'token_patient_rules.dart';

enum FamilyRelatedKind { onTokens, deleted, samePhone }

class FamilyRelatedPerson {
  FamilyRelatedPerson({
    required this.kind,
    required this.name,
    this.cnic = '',
    this.age,
    this.gender = '',
    this.isChild,
    this.visits = 0,
    this.lastSeen,
    this.recordKey = '',
    this.phone = '',
  });

  final FamilyRelatedKind kind;
  final String name;

  /// Dashed CNIC (for samePhone: the OTHER CNIC).
  final String cnic;
  final int? age;
  final String gender;

  /// From the token / record when it says; null when unknown.
  final bool? isChild;
  int visits;
  DateTime? lastSeen;
  final String recordKey;
  final String phone;
}

class FamilyMemberVisits {
  int count = 0;
  DateTime? last;
}

class FamilyRelatedResult {
  FamilyRelatedResult(this.people, this.visits);

  final List<FamilyRelatedPerson> people;

  /// Member record key → visits on this PC.
  final Map<String, FamilyMemberVisits> visits;
}

class FamilyRelated {
  FamilyRelated._();

  static String _digits(Object? v) => (v ?? '').toString().replaceAll(RegExp(r'\D'), '');

  static Map<String, dynamic> _plain(Object? v) =>
      v is Map ? Map<String, dynamic>.from(v.map((k, x) => MapEntry(k.toString(), x))) : <String, dynamic>{};

  /// The last 10 digits of a phone (0300… and 92300… compare equal); '' when too short.
  /// A phone shared by more other families than this says nothing about this family.
  static const int commonPhoneFamilies = 3;

  static String phoneKey(Object? v) {
    final d = _digits(v);
    return d.length < 10 ? '' : d.substring(d.length - 10);
  }

  static String _tokenFamily(Map<String, dynamic> t) {
    final pid = (t['patientId'] ?? '').toString();
    if (pid.contains('_child_')) {
      final d = _digits(pid.split('_child_').first);
      if (d.length == 13) return d;
    }
    for (final f in [t['guardianCnic'], t['cnic'], t['patientCnic']]) {
      final d = _digits(f);
      if (d.length == 13) return d;
    }
    return '';
  }

  static int? _age(Object? v) {
    final n = v is num ? v.toInt() : int.tryParse(_digits(v));
    return n == null || n <= 0 || n > 120 ? null : n;
  }

  /// Finds the related people of family [cnic]. [members] = FamilyFix.membersOf(...) (key →
  /// record). Yields every 1,500 records so a big history never freezes the screen.
  static Future<FamilyRelatedResult> find({
    required String cnic,
    required Map<String, Map<String, dynamic>> members,
    required Iterable<MapEntry<dynamic, dynamic>> patients,
    required Iterable<MapEntry<dynamic, dynamic>> tokens,
  }) async {
    final want = _digits(cnic);
    final out = <FamilyRelatedPerson>[];
    final visits = <String, FamilyMemberVisits>{};
    if (want.length != 13) return FamilyRelatedResult(out, visits);

    // Member names and ids, to tell "a member's visit" from "someone with no record".
    final memberByName = <String, String>{};
    final memberById = <String, String>{};
    final memberPhones = <String>{};
    for (final e in members.entries) {
      final n = FamilyNameRules.nameKey(FamilyNameRules.nameOf(e.value));
      if (n.isNotEmpty) memberByName[n] = e.key;
      memberById[e.key.toLowerCase()] = e.key;
      final pid = (e.value['patientId'] ?? e.value['id'] ?? '').toString().toLowerCase();
      if (pid.isNotEmpty) memberById[pid] = e.key;
      for (final a in (e.value[FamilyFix.aliasField] as List? ?? const [])) {
        memberById[a.toString().toLowerCase()] = e.key;
      }
      final ph = phoneKey(e.value['phone']);
      if (ph.isNotEmpty) memberPhones.add(ph);
    }

    // 1. Tokens on this CNIC.
    final onTokens = <String, FamilyRelatedPerson>{};
    var i = 0;
    for (final e in tokens) {
      if (++i % 1500 == 0) await Future<void>.delayed(Duration.zero);
      final t = _plain(e.value);
      if (t.isEmpty || _tokenFamily(t) != want) continue;
      final at = TokenPatientRules.visitDay(t);
      final name = TokenPatientRules.tokenName(t).trim();
      final nk = FamilyNameRules.nameKey(name);
      final pid = (t['patientId'] ?? '').toString().toLowerCase();
      final member = memberById[pid] ?? (nk.isEmpty ? null : memberByName[nk]);
      if (member != null) {
        final v = visits.putIfAbsent(member, FamilyMemberVisits.new);
        v.count++;
        if (at != null && (v.last == null || at.isAfter(v.last!))) v.last = at;
        continue;
      }
      if (nk.isEmpty || name.toLowerCase() == 'unknown patient') continue;
      final p = onTokens.putIfAbsent(
        nk,
        () => FamilyRelatedPerson(
          kind: FamilyRelatedKind.onTokens,
          name: name,
          cnic: PatientRecordRules.dashedCnic(want),
          age: _age(t['age'] ?? t['patientAge']),
          gender: (t['gender'] ?? t['patientGender'] ?? '').toString(),
          isChild: pid.contains('_child_') ? true : (t['isAdult'] == true ? false : (t['isAdult'] == false ? true : null)),
          phone: (t['phone'] ?? t['patientPhone'] ?? '').toString(),
        ),
      );
      p.visits++;
      if (at != null && (p.lastSeen == null || at.isAfter(p.lastSeen!))) p.lastSeen = at;
    }

    // 2. Deleted records on this CNIC, 3. same phone under another CNIC.
    final deleted = <String, FamilyRelatedPerson>{};
    final samePhone = <String, FamilyRelatedPerson>{};
    i = 0;
    for (final e in patients) {
      if (++i % 1500 == 0) await Future<void>.delayed(Duration.zero);
      final p = _plain(e.value);
      if (p.isEmpty) continue;
      final key = e.key.toString();
      final fam = FamilyFix.familyOf(p, key);
      final pid = (p['patientId'] ?? p['id'] ?? key).toString();
      final isDel = p['isDeleted'] == true || (PatientRecordRules.isDeleted(pid) && PatientRecordRules.isDeleted(key));
      final name = FamilyNameRules.nameOf(p);
      final nk = FamilyNameRules.nameKey(name);
      if (fam == want) {
        if (!isDel || members.containsKey(key) || nk.isEmpty || memberByName.containsKey(nk)) continue;
        deleted.putIfAbsent(
          nk,
          () => FamilyRelatedPerson(
            kind: FamilyRelatedKind.deleted,
            name: name,
            cnic: PatientRecordRules.dashedCnic(want),
            age: FamilyNameRules.ageInYears(p) > 0 ? FamilyNameRules.ageInYears(p) : null,
            gender: (p['gender'] ?? '').toString(),
            isChild: FamilyNameRules.isChild(p),
            recordKey: key,
            lastSeen: DateTime.tryParse((p['deletedAt'] ?? '').toString()),
          ),
        );
        continue;
      }
      if (isDel || fam.isEmpty || memberPhones.isEmpty) continue;
      final ph = phoneKey(p['phone']);
      if (ph.isEmpty || !memberPhones.contains(ph)) continue;
      samePhone.putIfAbsent(
        '$fam|$nk',
        () => FamilyRelatedPerson(
          kind: FamilyRelatedKind.samePhone,
          name: name.isEmpty ? 'No name saved' : name,
          cnic: PatientRecordRules.dashedCnic(fam),
          age: FamilyNameRules.ageInYears(p) > 0 ? FamilyNameRules.ageInYears(p) : null,
          gender: (p['gender'] ?? '').toString(),
          isChild: FamilyNameRules.isChild(p),
          recordKey: key,
          phone: (p['phone'] ?? '').toString(),
        ),
      );
    }
    // A name both deleted and seen on tokens shows once, as deleted (it can be restored).
    for (final k in deleted.keys) {
      final t = onTokens.remove(k);
      if (t != null) {
        deleted[k]!.visits = t.visits;
      }
    }

    // Leave out numbers many families use.
    final familiesPerPhone = <String, Set<String>>{};
    for (final p in samePhone.values) {
      (familiesPerPhone[phoneKey(p.phone)] ??= {}).add(_digits(p.cnic));
    }
    samePhone.removeWhere((_, p) => (familiesPerPhone[phoneKey(p.phone)]?.length ?? 0) > commonPhoneFamilies);

    int byLast(FamilyRelatedPerson a, FamilyRelatedPerson b) =>
        (b.lastSeen ?? DateTime(2000)).compareTo(a.lastSeen ?? DateTime(2000));
    out
      ..addAll(onTokens.values.toList()..sort(byLast))
      ..addAll(deleted.values.toList()..sort(byLast))
      ..addAll(samePhone.values.toList()..sort((a, b) => a.cnic.compareTo(b.cnic)));
    return FamilyRelatedResult(out, visits);
  }
}
