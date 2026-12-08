// lib/services/family_name_rules.dart
//
// One family = everyone registered on one CNIC: the adult who owns the CNIC and the
// children (dependants) registered under it as guardian CNIC.
//
// Rule (user, 2026-12-07): two people in the same family can never have the same name —
// not two children, and not a child and the adult. Names are compared with
// `LocalStorageService.normalizeNameKey` (case, spaces and punctuation ignored, Urdu letters
// kept), so "Almas", "almas " and "ALMAS" are one name; "Almas Rafiq" is another.
//
// The same module plans the clean-up of records made before the rule (dry run first):
// children whose family has no adult, children named like the adult, and a second child
// with the same name as a sibling.

import 'package:gmwf/utils/quiet_log.dart';
import 'local_storage_service.dart';
import 'patient_record_rules.dart';

/// When a patient was registered: `registeredAt`, else `createdAt`, else
/// `registrationDate`. Reads ISO text, Firestore Timestamps, milliseconds, DateTime, the
/// dd-mm-yyyy text and the old six-digit ddmmyy stamp. Null when none is stored.
DateTime? patientRegisteredAt(Map p) {
  for (final k in const ['registeredAt', 'createdAt', 'registrationDate']) {
    final v = p[k];
    if (v == null) continue;
    DateTime? d;
    if (v is DateTime) {
      d = v;
    } else if (v is num) {
      d = DateTime.fromMillisecondsSinceEpoch(v.toInt());
    } else if (v.runtimeType.toString() == 'Timestamp') {
      try {
        d = (v as dynamic).toDate() as DateTime;
      } catch (e, st) { logQuiet(e, st, 'family_name_rules#1'); }
    } else if (v is Map && v['_seconds'] is num) {
      d = DateTime.fromMillisecondsSinceEpoch(((v['_seconds'] as num) * 1000).round());
    } else {
      final s = v.toString().trim();
      d = DateTime.tryParse(s);
      if (d == null) {
        final m = RegExp(r'^(\d{1,2})[-/. ](\d{1,2})[-/. ](\d{4})$').firstMatch(s);
        final six = RegExp(r'^(\d{2})(\d{2})(\d{2})$').firstMatch(s);
        if (m != null) {
          d = DateTime(int.parse(m[3]!), int.parse(m[2]!), int.parse(m[1]!));
        } else if (six != null) {
          d = DateTime(2000 + int.parse(six[3]!), int.parse(six[2]!), int.parse(six[1]!));
        }
      }
    }
    if (d != null && d.year >= 2000 && d.year <= 2100) return d.isUtc ? d.toLocal() : d;
  }
  return null;
}

/// An existing family member whose name clashes with the one being saved.
class FamilyNameClash {
  final String patientId;
  final String name;
  final bool isAdult;
  final int age;
  final String phone;
  final DateTime? registeredAt;

  const FamilyNameClash({
    required this.patientId,
    required this.name,
    required this.isAdult,
    required this.age,
    this.phone = '',
    this.registeredAt,
  });

  /// The clash for an existing record [p] (also used when Register finds the adult itself).
  factory FamilyNameClash.of(Map p, {String fallbackName = ''}) {
    final m = Map<String, dynamic>.from(p.map((k, v) => MapEntry(k.toString(), v)));
    final name = FamilyNameRules.nameOf(m);
    final phone = (m['phone'] ?? m['contactPhone'] ?? '').toString().trim();
    return FamilyNameClash(
      patientId: (m['patientId'] ?? m['id'] ?? '').toString().trim(),
      name: name.isNotEmpty ? name : fallbackName,
      isAdult: !FamilyNameRules.isChild(m),
      age: FamilyNameRules._ageOf(m),
      phone: phone == 'null' || phone == '0' ? '' : phone,
      registeredAt: patientRegisteredAt(m),
    );
  }

  /// Short title for a warning.
  String get title => 'Same name already in this family';

  /// Plain message for staff.
  String message(String newName) {
    final who = isAdult ? 'the adult (CNIC holder)' : 'a child';
    final ageText = age > 0 ? ', $age yrs' : '';
    return '"$name" is already registered on this CNIC as $who$ageText. '
        'Two people in one family cannot have the same name. '
        'If it is the same person, select them from the search instead. '
        'If it is a different person, write the full name (for example with the father\'s name).';
  }
}

class FamilyNameRules {
  FamilyNameRules._();

  static String _digits(Object? v) => (v ?? '').toString().replaceAll(RegExp(r'\D'), '');

  static bool _validCnic(String d) => d.length == 13 && !RegExp(r'^0+$').hasMatch(d);

  static String nameKey(Object? name) => LocalStorageService.normalizeNameKey((name ?? '').toString());

  static Map<String, dynamic> _asMap(Map raw) =>
      Map<String, dynamic>.from(raw.map((k, v) => MapEntry(k.toString(), v)));

  static int _ageOf(Map m) {
    for (final v in [m['age'], m['patientAge']]) {
      final n = v is num ? v.toInt() : int.tryParse(v?.toString() ?? '');
      if (n != null && n > 0) return n;
    }
    return 0;
  }

  static String _idOf(Map<String, dynamic> p, [Object? key]) =>
      (p['patientId'] ?? p['id'] ?? key ?? '').toString().trim();

  static bool isChild(Map<String, dynamic> p) => LocalStorageService.isChildPatientRecord(p);

  /// The family CNIC (13 digits) of a patient record, or '' when it has none.
  /// Adult: its own CNIC. Child: the guardian CNIC, else the CNIC part of a `_child_` id.
  static String familyCnicOf(Map<String, dynamic> p, [Object? key]) {
    final id = _idOf(p, key);
    if (isChild(p) || id.contains('_child_')) {
      final g = _digits(p['guardianCnic'] ?? p['guardian_cnic']);
      if (_validCnic(g)) return g;
      if (id.contains('_child_')) {
        final fromId = _digits(id.split('_child_').first);
        if (_validCnic(fromId)) return fromId;
      }
      final own = _digits(p['cnic'] ?? p['patientCnic']);
      return _validCnic(own) ? own : '';
    }
    final own = _digits(p['cnic'] ?? p['patientCnic']);
    if (_validCnic(own)) return own;
    final fromId = _digits(id);
    return _validCnic(fromId) && RegExp(r'^[\d\-\s]+$').hasMatch(id) ? fromId : '';
  }

  /// True when both records carry a family CNIC and the two are different: then they are
  /// different people, whatever their name and phone. Used so a token is never shown on
  /// another family's record because the name and phone happen to be the same
  /// (reception search, user 2026-12-07: one "Ans" token showed on three "Ans" records).
  static bool familiesDiffer(Map a, Map b) {
    final fa = familyCnicOf(_asMap(a));
    final fb = familyCnicOf(_asMap(b));
    return fa.isNotEmpty && fb.isNotEmpty && fa != fb;
  }

  /// The display name of a patient record.
  static String nameOf(Map<String, dynamic> p) {
    final n = LocalStorageService.resolveCanonicalPatientName(p);
    if (n.isNotEmpty) return n;
    return (p['name'] ?? p['patientName'] ?? p['fullName'] ?? '').toString().trim();
  }

  static bool _isRemoved(Map<String, dynamic> p, String id) {
    if (p['isDeleted'] == true || p['deleted'] == true) return true;
    final st = (p['status'] ?? '').toString().toLowerCase().trim();
    if (st == 'deleted') return true;
    return PatientRecordRules.isDeleted(id);
  }

  /// Checks [name] against everyone else in the family of [familyCnic].
  /// [selfId] is the record being edited (never a clash with itself).
  /// Returns the first clash, or null when the name is free.
  static FamilyNameClash? findClash({
    required String name,
    required String familyCnic,
    required Iterable<dynamic> patients,
    String? selfId,
  }) {
    final want = nameKey(name);
    final fam = _digits(familyCnic);
    if (want.isEmpty || !_validCnic(fam)) return null;
    final self = (selfId ?? '').trim();
    for (final raw in patients) {
      if (raw is! Map) continue;
      final p = _asMap(raw);
      final id = _idOf(p);
      if (self.isNotEmpty && id.isNotEmpty && LocalStorageService.samePatientId(id, self)) continue;
      if (_isRemoved(p, id)) continue;
      if (familyCnicOf(p) != fam) continue;
      final names = <String>{
        nameKey(nameOf(p)),
        nameKey(p['name']),
        nameKey(p['patientName']),
      }..remove('');
      // A child's own id carries its name; count it too (old records with the
      // guardian's name in the name fields).
      if (id.contains('_child_')) {
        final fromId = nameKey(id.split('_child_').sublist(1).join('_child_'));
        if (fromId.isNotEmpty && names.isEmpty) names.add(fromId);
      }
      if (names.contains(want)) {
        final c = FamilyNameClash.of(p, fallbackName: name);
        return FamilyNameClash(
          patientId: id,
          name: c.name,
          isAdult: c.isAdult,
          age: c.age,
          phone: c.phone,
          registeredAt: c.registeredAt,
        );
      }
    }
    return null;
  }

  /// [findClash] over the patients stored on this PC.
  static Future<FamilyNameClash?> findClashLocal({
    required String name,
    required String familyCnic,
    String? selfId,
  }) async {
    final box = await LocalStorageService.ensureBoxOpen(LocalStorageService.patientsBox);
    return findClash(name: name, familyCnic: familyCnic, patients: box.values, selfId: selfId);
  }

  // ── Clean-up plan for records made before the rule ────────────────────────

  static const String reasonOrphan = 'no_adult';
  static const String reasonNoCnic = 'no_guardian_cnic';
  static const String reasonSameAsAdult = 'same_name_as_adult';
  static const String reasonSameAsSibling = 'same_name_as_sibling';

  /// A person aged 18 or more who is saved as a child record: the family's adult, wrongly
  /// saved. Never a reason to remove anyone.
  static const String reasonGrownChild = 'adult_saved_as_child';

  /// The age in years of a record, or 0 when it has none. Reads `age` / `patientAge`; a
  /// value that is a birth year (1900 … this year, e.g. "2020" typed in the age box) is
  /// turned into an age; else the date of birth.
  static int ageInYears(Map p, {DateTime? today}) {
    final now = today ?? DateTime.now();
    for (final v in [p['age'], p['patientAge']]) {
      final n = v is num ? v.toInt() : int.tryParse((v ?? '').toString().trim());
      if (n == null || n <= 0) continue;
      if (n <= 120) return n;
      if (n >= 1900 && n <= now.year) return now.year - n;
    }
    for (final v in [p['dob'], p['dateOfBirth']]) {
      final d = v == null ? null : LocalStorageService.tryParseDob(v);
      if (d == null || d.isAfter(now)) continue;
      var a = now.year - d.year;
      if (now.month < d.month || (now.month == d.month && now.day < d.day)) a--;
      if (a > 0 && a <= 120) return a;
    }
    return 0;
  }

  /// A child record of a person aged 18 or more (user, 2026-12-07: "18+ counts as the
  /// adult"): the family is NOT without an adult — its adult was saved as a child.
  static bool isGrownChildRecord(Map<String, dynamic> p, {DateTime? today}) =>
      isChild(p) && ageInYears(p, today: today) >= 18;

  /// Children to move aside, with the reason. [patients] maps the Hive key to the record.
  /// Rules:
  ///  * a child with no guardian CNIC, or whose family has no adult record → [reasonOrphan] /
  ///    [reasonNoCnic]. A family member aged 18+ saved as a child counts as the family's
  ///    adult: nobody in that family is an orphan, and that member is listed as
  ///    [reasonGrownChild] (to be made the adult, never removed);
  ///  * a child with the same name as the family's adult → [reasonSameAsAdult];
  ///  * two children with the same name in one family → the one kept is the oldest record
  ///    (earliest createdAt, then the dashed key); the others → [reasonSameAsSibling].
  /// Deleted records are skipped. Adults are never listed.
  static List<Map<String, dynamic>> planCleanup(Map<dynamic, dynamic> patients) {
    final adultsByFamily = <String, List<Map<String, dynamic>>>{};
    final grownByFamily = <String, List<Map<String, dynamic>>>{};
    final children =<MapEntry<String, Map<String, dynamic>>>[];
    for (final e in patients.entries) {
      final raw = e.value;
      if (raw is! Map) continue;
      final p = _asMap(raw);
      final key = e.key.toString();
      final id = _idOf(p, key);
      if (_isRemoved(p, id)) continue;
      if (isChild(p)) {
        children.add(MapEntry(key, p));
        if (isGrownChildRecord(p)) {
          final fam = familyCnicOf(p, key);
          if (fam.isNotEmpty) grownByFamily.putIfAbsent(fam, () => []).add(p);
        }
      } else {
        final fam = familyCnicOf(p, key);
        if (fam.isNotEmpty) adultsByFamily.putIfAbsent(fam, () => []).add(p);
      }
    }

    Map<String, dynamic> row(String key, Map<String, dynamic> p, String reason, String fam, [String? sameAs]) => {
          'key': key,
          'patientId': _idOf(p, key),
          'name': nameOf(p),
          'branchId': (p['branchId'] ?? '').toString(),
          'familyCnic': fam,
          'age': _ageOf(p),
          'reason': reason,
          if (sameAs != null) 'sameAs': sameAs,
          'createdAt': (p['createdAt'] ?? p['registeredAt'] ?? '').toString(),
          'createdBy': (p['createdBy'] ?? '').toString(),
          'recoveredBy': (p['recoveredBy'] ?? '').toString(),
        };

    final out = <Map<String, dynamic>>[];
    final sameNameGroups = <String, List<MapEntry<String, Map<String, dynamic>>>>{};

    for (final c in children) {
      final p = c.value;
      final fam = familyCnicOf(p, c.key);
      if (fam.isEmpty) {
        out.add(row(c.key, p, reasonNoCnic, ''));
        continue;
      }
      final adults = adultsByFamily[fam] ?? const <Map<String, dynamic>>[];
      final grown = isGrownChildRecord(p);
      if (adults.isEmpty) {
        if (grown) {
          // The adult of this family, saved as a child.
          out.add(row(c.key, p, reasonGrownChild, fam));
          continue;
        }
        if ((grownByFamily[fam] ?? const []).isEmpty) {
          out.add(row(c.key, p, reasonOrphan, fam));
          continue;
        }
      }
      final n = nameKey(nameOf(p));
      final adult = adults.firstWhere((a) => n.isNotEmpty && nameKey(nameOf(a)) == n, orElse: () => const {});
      if (adult.isNotEmpty) {
        out.add(row(c.key, p, reasonSameAsAdult, fam, _idOf(adult)));
        continue;
      }
      if (n.isEmpty) continue;
      sameNameGroups.putIfAbsent('$fam|$n', () => []).add(c);
    }

    int compare(MapEntry<String, Map<String, dynamic>> a, MapEntry<String, Map<String, dynamic>> b) {
      final ca = (a.value['createdAt'] ?? '').toString();
      final cb = (b.value['createdAt'] ?? '').toString();
      if (ca.isNotEmpty && cb.isNotEmpty && ca != cb) return ca.compareTo(cb);
      if (ca.isEmpty != cb.isEmpty) return ca.isEmpty ? 1 : -1;
      final da = a.key.contains('-') ? 0 : 1;
      final db = b.key.contains('-') ? 0 : 1;
      if (da != db) return da - db;
      return a.key.compareTo(b.key);
    }

    for (final g in sameNameGroups.entries) {
      if (g.value.length < 2) continue;
      final sorted = [...g.value]..sort(compare);
      final keep = sorted.first;
      for (final other in sorted.skip(1)) {
        // The same id stored under a dashed and a plain key is one record twice, not two
        // siblings: that is for the patient merge (DATA_MERGE_PLAN Step B), not this list.
        if (LocalStorageService.samePatientId(_idOf(other.value, other.key), _idOf(keep.value, keep.key))) continue;
        out.add(row(other.key, other.value, reasonSameAsSibling, g.key.split('|').first, _idOf(keep.value, keep.key)));
      }
    }
    return out;
  }
}
