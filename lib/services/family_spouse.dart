// lib/services/family_spouse.dart
//
// Husband / wife link between two CNIC holders (user, 2026-12-12: "adding a spouse for the
// guardian so their children are shared as well — no matter whom we search, both their
// registered children will be shown").
//
// Where it is kept: on the CNIC HOLDER's patient record, field `spouses`:
//   [{cnic: '42301-…-1', name: 'Ayesha', at: <ISO UTC>, by: 'name', removed: false, request: id}]
// The record already travels everywhere (LAN, cloud, newest wins), so the link needs no new
// event or document. Both holders get the entry when both are on the PC; when only one is,
// the other side is still found by reading the link backwards.
// A removal is kept as `removed: true` with a newer `at` (never deleted); the newest entry
// for a pair, from either side, decides.
// Children are NOT moved: each child stays under the parent it was registered with; the
// link only makes them show under the other parent too.

import 'dart:async';

import 'package:hive/hive.dart';

import 'family_name_rules.dart';
import 'local_storage_service.dart';
import 'patient_record_rules.dart';

class SpouseLink {
  const SpouseLink({required this.cnic, required this.name, this.at, this.by = ''});

  /// The spouse's CNIC, with dashes.
  final String cnic;
  final String name;
  final DateTime? at;
  final String by;
}

class FamilySpouse {
  FamilySpouse._();

  static const String field = 'spouses';

  /// Set on a record that is shown only because of a spouse link (display only, never saved).
  static const String sharedViaField = '__sharedViaSpouse';

  static String _digits(Object? v) => (v ?? '').toString().replaceAll(RegExp(r'\D'), '');

  static DateTime _at(Map e) => DateTime.tryParse((e['at'] ?? '').toString()) ?? DateTime.fromMillisecondsSinceEpoch(0);

  /// The family CNIC (13 digits) a stored record belongs to, '' when none.
  static String familyOf(Map p, [Object? key]) {
    final rec = p.map((k, v) => MapEntry(k.toString(), v));
    final fam = FamilyNameRules.familyCnicOf(rec, key);
    if (fam.length == 13) return fam;
    for (final f in [rec['cnic'], rec['patientCnic'], rec['guardianCnic']]) {
      final d = _digits(f);
      if (d.length == 13) return d;
    }
    return '';
  }

  /// The raw link entries kept on one record.
  static List<Map<String, dynamic>> entriesOn(Map p) {
    final raw = p[field];
    if (raw is! List) return const [];
    return [
      for (final e in raw)
        if (e is Map && _digits(e['cnic']).length == 13) e.map((k, v) => MapEntry(k.toString(), v)),
    ];
  }

  /// Adds / removes a link on one holder record (the newest entry per spouse wins).
  static Map<String, dynamic> withEntry(Map<String, dynamic> record, Map<String, dynamic> entry) {
    final list = [for (final e in entriesOn(record)) if (_digits(e['cnic']) != _digits(entry['cnic'])) e];
    list.add(entry);
    return {...record, field: list};
  }

  // ── Index (rebuilt only after the patients box changes) ─────────────────────

  static Box? _box;
  static StreamSubscription? _watch;
  static bool _dirty = true;
  static Map<String, List<Map<String, dynamic>>> _pairs = const {}; // cnic → link entries (with 'other' + 'otherName')

  static void _ensure() {
    if (!Hive.isBoxOpen(LocalStorageService.patientsBox)) return;
    final box = Hive.box(LocalStorageService.patientsBox);
    if (!identical(box, _box)) {
      _watch?.cancel();
      _box = box;
      _dirty = true;
      _watch = box.watch().listen((_) => _dirty = true);
    }
    if (!_dirty) return;
    _pairs = buildIndex(box.toMap().entries);
    _dirty = false;
  }

  /// cnic (digits) → every link entry naming it, from either side. For tests and the index.
  static Map<String, List<Map<String, dynamic>>> buildIndex(Iterable<MapEntry<dynamic, dynamic>> patients) {
    final out = <String, List<Map<String, dynamic>>>{};
    for (final e in patients) {
      final p = e.value;
      if (p is! Map || p['isDeleted'] == true) continue;
      final links = entriesOn(p);
      if (links.isEmpty) continue;
      final own = familyOf(p, e.key);
      if (own.length != 13) continue;
      final ownName = FamilyNameRules.nameOf(p.map((k, v) => MapEntry(k.toString(), v)));
      for (final l in links) {
        final other = _digits(l['cnic']);
        if (other == own) continue;
        (out[own] ??= []).add({...l, 'other': other, 'otherName': (l['name'] ?? '').toString()});
        (out[other] ??= []).add({...l, 'other': own, 'otherName': ownName});
      }
    }
    return out;
  }

  /// The spouses of [cnic] that are linked now.
  static List<SpouseLink> spousesOf(String cnic, {Map<String, List<Map<String, dynamic>>>? index}) {
    final want = _digits(cnic);
    if (want.length != 13) return const [];
    if (index == null) _ensure();
    final entries = (index ?? _pairs)[want] ?? const [];
    final newest = <String, Map<String, dynamic>>{};
    for (final e in entries) {
      final o = e['other'] as String;
      final cur = newest[o];
      if (cur == null || _at(e).isAfter(_at(cur)) || (_at(e) == _at(cur) && e['removed'] == true)) newest[o] = e;
    }
    // A name seen on either side (the backwards copy names the holder whose record it is).
    final names = <String, String>{};
    for (final e in entries) {
      final n = (e['otherName'] ?? '').toString().trim();
      if (n.isNotEmpty) names[e['other'] as String] = n;
    }
    return [
      for (final e in newest.values)
        if (e['removed'] != true)
          SpouseLink(
            cnic: PatientRecordRules.dashedCnic(e['other'] as String),
            name: names[e['other']] ?? '',
            at: _at(e),
            by: (e['by'] ?? '').toString(),
          ),
    ];
  }

  /// One name for a couple's family: the smaller of the two CNICs (digits), or [cnic] itself.
  static String rootOf(String cnic) {
    var root = _digits(cnic);
    for (final s in spousesOf(root)) {
      final d = _digits(s.cnic);
      if (d.compareTo(root) < 0) root = d;
    }
    return root;
  }

  /// The spouse [cnic] is already linked to, other than [except] (user, 2026-12-14: "one person
  /// cannot be a spouse to another person" = one spouse per person). Null = free to link.
  static SpouseLink? linkedElsewhere(String cnic, String except, {Map<String, List<Map<String, dynamic>>>? index}) {
    final ex = _digits(except);
    for (final s in spousesOf(cnic, index: index)) {
      if (_digits(s.cnic) != ex) return s;
    }
    return null;
  }

  /// "Already the spouse of Sameena (42301-â€¦)" for [link], used wherever a link is refused.
  static String alreadyLinkedText(SpouseLink link) =>
      'Already the spouse of ${link.name.isEmpty ? link.cnic : '${link.name} (${link.cnic})'}. Unlink that first.';

  /// 'm' / 'f' / '' for a gender text.
  static String genderKey(Object? g) {
    final l = (g ?? '').toString().trim().toLowerCase();
    return l.startsWith('f') ? 'f' : (l.startsWith('m') ? 'm' : '');
  }

  /// The gender of the CNIC holder (adult) saved for [cnic] ('' = not known here).
  static String holderGender(String cnic, {Iterable<MapEntry<dynamic, dynamic>>? patients}) {
    final want = _digits(cnic);
    if (want.length != 13) return '';
    final entries = patients ??
        (Hive.isBoxOpen(LocalStorageService.patientsBox)
            ? Hive.box(LocalStorageService.patientsBox).toMap().entries
            : const <MapEntry<dynamic, dynamic>>[]);
    for (final e in entries) {
      final p = e.value;
      if (p is! Map || p['isDeleted'] == true) continue;
      if (e.key.toString().contains('_child_') || p['isAdult'] == false) continue;
      if (familyOf(p, e.key) != want) continue;
      final g = genderKey(p['gender'] ?? p['patientGender']);
      if (g.isNotEmpty) return g;
    }
    return '';
  }

  /// Why two people cannot be spouses (user, 2026-12-14: "same gender cannot be spouses"),
  /// or null. Unknown genders are not refused.
  static String? cannotBeSpouses(String genderA, String genderB) {
    final a = genderKey(genderA), b = genderKey(genderB);
    if (a.isEmpty || b.isEmpty || a != b) return null;
    return 'Both are ${a == 'f' ? 'female' : 'male'}: a husband and wife must be one male and one female.';
  }

  /// Adds the linked spouses' families to a family list (reception): the spouse and the
  /// children registered under the spouse, each marked [sharedViaField] with the spouse's
  /// name. Records already in the list are not added twice. Display only.
  static List<Map<String, dynamic>> withSpouseFamilies(
    List<Map<String, dynamic>> family, {
    Iterable<MapEntry<dynamic, dynamic>>? patients,
  }) {
    if (family.isEmpty) return family;
    final entries = patients ??
        (Hive.isBoxOpen(LocalStorageService.patientsBox)
            ? Hive.box(LocalStorageService.patientsBox).toMap().entries
            : const <MapEntry<dynamic, dynamic>>[]);
    final index = patients == null ? null : buildIndex(entries);
    final families = {for (final p in family) familyOf(p, p['patientId'] ?? p['id'])}..remove('');
    final spouses = <String, String>{}; // spouse cnic digits → name
    for (final f in families) {
      final myGender = holderGender(f, patients: entries);
      for (final s in spousesOf(f, index: index)) {
        final d = _digits(s.cnic);
        // An old link between two people of one gender is not shown as a couple.
        if (cannotBeSpouses(myGender, holderGender(d, patients: entries)) != null) continue;
        if (!families.contains(d)) spouses[d] = s.name;
      }
    }
    if (spouses.isEmpty) return family;
    String idOf(Map p) => _digits(p['patientId'] ?? p['id']) + (p['patientId'] ?? p['id'] ?? '').toString().split('_child_').skip(1).join();
    final seen = {for (final p in family) idOf(p)};
    final out = [...family];
    final byFamily = <String, List<MapEntry<dynamic, dynamic>>>{};
    for (final e in entries) {
      final p = e.value;
      if (p is! Map || p['isDeleted'] == true) continue;
      final f = familyOf(p, e.key);
      if (spouses.containsKey(f)) (byFamily[f] ??= []).add(e);
    }
    for (final s in spouses.entries) {
      final members = byFamily[s.key] ?? const [];
      final holderName = s.value.isNotEmpty
          ? s.value
          : members
              .map((e) => e.value as Map)
              .where((p) => !FamilyNameRules.isChild(p.map((k, v) => MapEntry(k.toString(), v))))
              .map((p) => FamilyNameRules.nameOf(p.map((k, v) => MapEntry(k.toString(), v))))
              .firstWhere((n) => n.isNotEmpty, orElse: () => PatientRecordRules.dashedCnic(s.key));
      for (final e in members) {
        final p = (e.value as Map).map((k, v) => MapEntry(k.toString(), v));
        if (PatientRecordRules.isGone((p['patientId'] ?? e.key).toString(), p)) continue;
        if (!seen.add(idOf(p))) continue;
        out.add({...p, sharedViaField: holderName});
      }
    }
    return out;
  }
}
