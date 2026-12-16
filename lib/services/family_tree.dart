// lib/services/family_tree.dart
//
// One family as people see it (user, 2026-12-16): "the male is always the father, the female
// is the mother, and both share the same children … the father, mother and children will all be
// shown" — whoever is searched or stands at the desk.
//
//   • A family = everyone on one CNIC, joined with the linked husband's / wife's CNIC
//     (FamilySpouse). The link counts from both sides.
//   • The same family comes out the same way round from either side: father first.
//   • A linked spouse with no record on this PC is named in [FamilyTree.missing].
// Read only: no record and no link is changed. Used by reception's list, the doctor's desk and
// the Patients screen; never work the family out a second way.

import 'package:hive/hive.dart';

import 'camp_session_service.dart';
import 'family_name_rules.dart';
import 'family_spouse.dart';
import 'local_storage_service.dart';
import 'patient_allergies.dart';
import 'patient_lookup.dart';
import 'patient_record_rules.dart';
import 'today_tokens_cache.dart';

class FamilyPerson {
  FamilyPerson(this.record)
      : id = (record['patientId'] ?? record['id'] ?? '').toString(),
        name = FamilyNameRules.nameOf(record),
        isChild = FamilyNameRules.isChild(record),
        gender = FamilySpouse.genderKey(record['gender'] ?? record['patientGender']),
        age = _age(record),
        cnic = FamilySpouse.familyOf(record, record['patientId'] ?? record['id']);

  static int? _age(Map r) {
    final a = FamilyNameRules.ageInYears(r);
    return a > 0 ? a : null;
  }

  final Map<String, dynamic> record;
  final String id;
  final String name;
  final bool isChild;

  /// 'm' / 'f' / ''.
  final String gender;
  final int? age;

  /// The family CNIC (13 digits).
  final String cnic;

  List<PatientAllergy> get allergies => PatientAllergies.of(record);
  List<PatientAllergy> get illnesses => PatientAllergies.of(record, kind: HealthKind.illness);

  /// The same person each time the family is read.
  String get key => _key;

  String get _key => '$cnic|${isChild ? 'c' : 'a'}|${FamilyNameRules.nameKey(name)}';
}

/// One allergy or long-term illness in the family, and where everybody stands.
class FamilyHealthItem {
  FamilyHealthItem(this.key, this.name, this.kind);

  final String key;
  final String name;
  final HealthKind kind;
  final List<FamilyPerson> has = [];
  final List<FamilyPerson> immune = [];
  final List<FamilyPerson> unknown = [];

  String get title => kind == HealthKind.allergy ? '$name allergy' : name;
}

/// A token of today for somebody in the family.
class FamilyToken {
  const FamilyToken({required this.serial, required this.name, required this.status, required this.vitalsOnly, this.person});

  final String serial;
  final String name;
  final String status;
  final bool vitalsOnly;
  final FamilyPerson? person;
}

class FamilyTree {
  FamilyTree._(this.parents, this.children, this.others, this.missing, this.cnics);

  /// Father first, then mother (one person when no spouse is linked).
  final List<FamilyPerson> parents;

  /// Children of both parents, oldest first.
  final List<FamilyPerson> children;

  /// More adults saved on the same CNIC (a wrong record: Fix family).
  final List<FamilyPerson> others;

  /// A linked spouse whose record is not on this PC.
  final List<SpouseLink> missing;

  /// The family CNICs (13 digits).
  final Set<String> cnics;

  List<FamilyPerson> get everyone => [...parents, ...children, ...others];
  bool get couple => parents.length + missing.length > 1;

  /// More adults than this on one CNIC = a placeholder number many patients share, not a family.
  static const int _maxAdults = 3;

  // ── Building ───────────────────────────────────────────────────────────────

  static Map<String, dynamic> _plain(Map p) => p.map((k, v) => MapEntry(k.toString(), v));

  /// [people] (search results) put into families, in the order they were found. People with no
  /// CNIC, or on a placeholder CNIC, each stand alone.
  static List<FamilyTree> groupsOf(Iterable<Map> people) {
    final byCnic = <String, List<FamilyPerson>>{};
    final order = <String>[];
    final seen = <String>{};
    var n = 0;
    for (final raw in people) {
      final p = FamilyPerson(_plain(raw));
      if (p.cnic.isNotEmpty && !seen.add(p._key)) continue;
      final key = p.cnic.isNotEmpty ? p.cnic : 'alone${n++}';
      if (!byCnic.containsKey(key)) order.add(key);
      (byCnic[key] ??= []).add(p);
    }
    final out = <FamilyTree>[];
    final done = <String>{};
    for (final cnic in order) {
      if (!done.add(cnic)) continue;
      final mine = byCnic[cnic]!;
      if (cnic.startsWith('alone') || mine.where((p) => !p.isChild).length > _maxAdults) {
        for (final p in mine) {
          out.add(FamilyTree._(p.isChild ? const [] : [p], p.isChild ? [p] : const [], const [], const [], const {}));
        }
        continue;
      }
      final all = [...mine];
      final cnics = {cnic};
      final missing = <SpouseLink>[];
      final myGender = _holder(mine, cnic)?.gender ?? FamilySpouse.holderGender(cnic);
      for (final s in FamilySpouse.spousesOf(cnic)) {
        final d = s.cnic.replaceAll(RegExp(r'\D'), '');
        var theirs = byCnic[d] ?? const <FamilyPerson>[];
        if (_holder(theirs, d) == null) {
          final here = [for (final r in PatientLookup.family(d)) FamilyPerson(r)];
          if (here.where((p) => !p.isChild).length <= _maxAdults) {
            theirs = [...theirs, for (final p in here) if (seen.add(p._key)) p];
          }
        }
        final g = _holder(theirs, d)?.gender ?? FamilySpouse.holderGender(d);
        if (FamilySpouse.cannotBeSpouses(myGender, g) != null || done.contains(d)) continue;
        done.add(d);
        cnics.add(d);
        all.addAll(theirs);
        if (_holder(theirs, d) == null) missing.add(s);
      }
      final parents = [
        for (final c in cnics)
          if (_holder(all, c) case final FamilyPerson h) h,
      ]..sort((a, b) => _rank(a).compareTo(_rank(b)));
      final children = all.where((p) => p.isChild).toList()
        ..sort((a, b) => (b.age ?? -1).compareTo(a.age ?? -1));
      final others = all.where((p) => !p.isChild && !parents.contains(p)).toList();
      out.add(FamilyTree._(parents, children, others, missing, cnics));
    }
    return out;
  }

  static int _rank(FamilyPerson p) => p.gender == 'm' ? 0 : (p.gender == 'f' ? 2 : 1);

  /// The CNIC holder: the adult kept under the CNIC itself, else the first adult on it.
  static FamilyPerson? _holder(List<FamilyPerson> people, String cnic) {
    final adults = people.where((p) => !p.isChild && p.cnic == cnic).toList();
    if (adults.isEmpty) return null;
    return adults.firstWhere((p) => p.id.replaceAll(RegExp(r'[-\s]'), '') == cnic, orElse: () => adults.first);
  }

  /// Search results with the rest of each family added: both parents and all children, whether
  /// the CNIC, the phone, a child or the spouse was searched. A long list (a common name) is
  /// left as it is. People of the spouse's CNIC carry [FamilySpouse.sharedViaField].
  static List<Map<String, dynamic>> expand(List<Map<String, dynamic>> found, {int maxFamilies = 6}) {
    final cnics = <String>{for (final p in found) FamilySpouse.familyOf(p, p['patientId'] ?? p['id'])}..remove('');
    if (cnics.isEmpty || cnics.length > maxFamilies) return found;
    final seen = {for (final p in found) FamilyPerson(p)._key};
    final out = [...found];
    for (final c in cnics) {
      final members = PatientLookup.family(c);
      if (members.where((m) => !FamilyNameRules.isChild(m)).length > _maxAdults) continue;
      for (final m in members) {
        if (seen.add(FamilyPerson(m)._key)) out.add(m);
      }
    }
    return FamilySpouse.withSpouseFamilies(out);
  }

  static int _memoGeneration = -1;
  static final Map<String, FamilyTree?> _memo = {};

  /// The family of the person a token (or patient record) is for; null when there is nobody
  /// else. The result is kept until the patients change.
  static FamilyTree? of(Map? token) {
    if (token == null || !Hive.isBoxOpen(LocalStorageService.patientsBox)) return null;
    final id = (token['patientId'] ?? token['id'] ?? '').toString();
    final key = '$id|${token['patientName'] ?? token['name']}|${token['guardianCnic']}';
    final generation = PatientLookup.generation;
    if (generation != _memoGeneration) {
      _memo.clear();
      _memoGeneration = generation;
    }
    if (_memo.containsKey(key)) return _memo[key];
    final hit = PatientLookup.forToken(token);
    final me = hit != null && hit.same ? hit.record : _plain(token);
    final cnic = FamilySpouse.familyOf(me, me['patientId'] ?? id);
    final family = cnic.isEmpty
        ? null
        : groupsOf(expand([me])).where((g) => g.cnics.contains(cnic)).firstOrNull;
    return _memo[key] = (family == null || family.everyone.length + family.missing.length < 2) ? null : family;
  }

  /// Which of [everyone] the token is for.
  FamilyPerson? personOf(Map? token) {
    if (token == null) return null;
    final id = (token['patientId'] ?? token['id'] ?? '').toString();
    final name = FamilyNameRules.nameKey(FamilyNameRules.nameOf(_plain(token)));
    final variants = PatientRecordRules.idVariants(id);
    final sameId = everyone.where((p) => variants.contains(p.id)).toList();
    final sameName = name.isEmpty ? const <FamilyPerson>[] : everyone.where((p) => FamilyNameRules.nameKey(p.name) == name).toList();
    for (final p in sameId) {
      if (sameName.contains(p)) return p;
    }
    if (sameName.length == 1) return sameName.first;
    if (sameName.length > 1) {
      final c = FamilySpouse.familyOf(token, id);
      return sameName.where((p) => p.cnic == c).firstOrNull ?? sameName.first;
    }
    return name.isEmpty ? sameId.firstOrNull : null;
  }

  /// For a desk's list of today's tokens: serial → the family it belongs to, only where more than
  /// one of [tokens] does. A couple is one family; placeholder CNICs are left out.
  static Map<String, String> familiesIn(Iterable<Map> tokens) {
    final byFamily = <String, List<Map>>{};
    for (final t in tokens) {
      final cnic = FamilySpouse.familyOf(t, t['patientId']);
      if (cnic.isNotEmpty) (byFamily[FamilySpouse.rootOf(cnic)] ??= []).add(t);
    }
    final out = <String, String>{};
    for (final e in byFamily.entries) {
      if (e.value.length < 2) continue;
      final adults = {
        for (final t in e.value)
          if (!FamilyNameRules.isChild(_plain(t))) FamilyNameRules.nameKey(FamilyNameRules.nameOf(_plain(t))),
      };
      if (adults.length > _maxAdults) continue;
      for (final t in e.value) {
        out[(t['serial'] ?? t['id'] ?? '').toString()] = e.key;
      }
    }
    return out;
  }

  // ── Words ──────────────────────────────────────────────────────────────────

  static String _by(String g, String m, String f, String none) => g == 'm' ? m : (g == 'f' ? f : none);

  /// What [p] is in the family itself: Father / Mother, Husband / Wife, Son / Daughter.
  String roleOf(FamilyPerson p) {
    if (children.contains(p)) return _by(p.gender, 'Son', 'Daughter', 'Child');
    if (others.contains(p)) return 'Also on this CNIC';
    if (children.isNotEmpty) return _by(p.gender, 'Father', 'Mother', 'Parent');
    if (couple) return _by(p.gender, 'Husband', 'Wife', 'Spouse');
    return 'CNIC holder';
  }

  /// What [p] is to [me]: "Mother", "Wife", "Brother" …
  String relationTo(FamilyPerson? me, FamilyPerson p) {
    if (me == null || identical(me, p) || others.contains(me) || others.contains(p)) return roleOf(p);
    if (me.isChild) return p.isChild ? _by(p.gender, 'Brother', 'Sister', 'Brother / sister') : roleOf(p);
    return p.isChild ? roleOf(p) : _by(p.gender, 'Husband', 'Wife', 'Spouse');
  }

  /// What a spouse with no record on this PC is ("Father" when the mother is here).
  String missingRole() {
    final g = parents.isEmpty ? '' : parents.first.gender;
    final other = g == 'm' ? 'f' : (g == 'f' ? 'm' : '');
    return children.isNotEmpty ? _by(other, 'Father', 'Mother', 'Parent') : _by(other, 'Husband', 'Wife', 'Spouse');
  }

  // ── Allergies and illnesses ────────────────────────────────────────────────

  /// Every allergy / illness somebody in the family has or is immune to.
  List<FamilyHealthItem> health(HealthKind kind) {
    final items = <String, FamilyHealthItem>{};
    final state = <String, Map<FamilyPerson, bool>>{};
    for (final p in everyone) {
      for (final immune in const [false, true]) {
        for (final a in PatientAllergies.of(p.record, kind: kind, immune: immune)) {
          items.putIfAbsent(a.key, () => FamilyHealthItem(a.key, a.name, kind));
          (state[a.key] ??= {})[p] = immune;
        }
      }
    }
    for (final i in items.values) {
      for (final p in everyone) {
        final s = state[i.key]![p];
        (s == null ? i.unknown : (s ? i.immune : i.has)).add(p);
      }
    }
    return items.values.toList();
  }

  /// "whole family", "whole family except Son Ali (immune)", or who has it and who is immune.
  /// Never "whole family" while somebody is not known or has no record on this PC.
  String whoHas(FamilyHealthItem i, FamilyPerson? me) {
    String names(List<FamilyPerson> l) =>
        [for (final p in l) identical(p, me) ? 'this patient' : '${relationTo(me, p)} ${p.name}'].join(', ');
    if (i.has.length > 1 && i.unknown.isEmpty && missing.isEmpty) {
      return i.immune.isEmpty ? 'whole family' : 'whole family except ${names(i.immune)} (immune)';
    }
    return [
      if (i.has.isNotEmpty) names(i.has),
      if (i.immune.isNotEmpty) 'immune: ${names(i.immune)}',
    ].join(' · ');
  }

  // ── Today ──────────────────────────────────────────────────────────────────

  /// Today's tokens of everyone in the family (this branch, this PC), in token order.
  List<FamilyToken> tokensToday(String branchId) {
    if (cnics.isEmpty) return const [];
    final today = CampSessionService.resolveShiftAndDateKey(null, branchId).dateKey;
    final out = <FamilyToken>[];
    for (final t in TodayTokensCache.forBranch(branchId)) {
      if (CampSessionService.tokenDateKey(t, branchId) != today) continue;
      if (!cnics.contains(FamilySpouse.familyOf(t, t['patientId']))) continue;
      if (const {'deleted', 'cancelled', 'expired', 'void'}.contains((t['status'] ?? '').toString().toLowerCase().trim())) {
        continue;
      }
      out.add(FamilyToken(
        serial: (t['serial'] ?? '').toString(),
        name: FamilyNameRules.nameOf(t),
        status: (t['status'] ?? 'waiting').toString().toLowerCase(),
        vitalsOnly: t['isVitalsOnly'] == true ||
            t['vitalsOnly'] == true ||
            (t['visitReason'] ?? '').toString().toLowerCase().contains('vitals'),
        person: personOf(t),
      ));
    }
    return out..sort((a, b) => a.serial.compareTo(b.serial));
  }
}
