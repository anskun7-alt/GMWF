// lib/services/patient_insights.dart
//
// What the Patients screen shows next to each patient (user, 2026-12-07: "display more and
// better data and have even better management"):
//  * visits: count, first / last visit, last doctor, last diagnosis, the visit list
//    (from the tokens on this PC — tokens carry the doctor, diagnosis and medicines);
//  * family: the adult and the children on one CNIC;
//  * record health: problems to look at (no adult, same / similar name in the family,
//    missing details, a child saved as the adult, made by the old repair, not uploaded);
//  * who and where: registered by, branch / camp, last edit.
//
// Visits: the tokens box can hold 60,000+ tokens, so the index is built in small pieces
// (never one long block on the screen) and rebuilt only when the tokens box changes
// (LocalStorageService.entriesGeneration / size). Archived history (> 6 months, see
// DispensaryArchive) is not counted here.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:hive/hive.dart';

import 'family_name_rules.dart';
import 'local_storage_service.dart';
import 'patient_merge.dart';
import 'patient_record_rules.dart';

// ── Visits ────────────────────────────────────────────────────────────────────

class PatientVisit {
  PatientVisit({
    required this.serial,
    required this.at,
    required this.doctor,
    required this.diagnosis,
    required this.complaint,
    required this.medicines,
    required this.branch,
    required this.camp,
    required this.status,
    required this.tokenBy,
    required this.raw,
  });

  final String serial;
  final DateTime? at;
  final String doctor;
  final String diagnosis;
  final String complaint;
  final List<String> medicines;
  final String branch;
  final String camp;
  final String status;
  final String tokenBy;

  /// The stored token (read only).
  final Map raw;
}

class PatientVisitSummary {
  PatientVisitSummary(this.visits);

  /// Newest first.
  final List<PatientVisit> visits;

  int get count => visits.length;
  DateTime? get last => visits.isEmpty ? null : visits.first.at;
  DateTime? get first {
    for (final v in visits.reversed) {
      if (v.at != null) return v.at;
    }
    return null;
  }

  String get lastDoctor => visits.firstWhere((v) => v.doctor.isNotEmpty, orElse: () => _none).doctor;
  String get lastDiagnosis => visits.firstWhere((v) => v.diagnosis.isNotEmpty, orElse: () => _none).diagnosis;

  static final PatientVisit _none = PatientVisit(
      serial: '', at: null, doctor: '', diagnosis: '', complaint: '', medicines: const [], branch: '', camp: '', status: '', tokenBy: '', raw: const {});
}

class PatientVisitIndex {
  PatientVisitIndex._();

  /// Goes up each time a new index is ready (screens listen to it).
  static final ValueNotifier<int> revision = ValueNotifier<int>(0);

  static Map<String, PatientVisitSummary> _byPatient = const {};
  static String? _stamp;
  static bool _building = false;
  static bool _ready = false;

  static bool get ready => _ready;

  static Future<void>? _job;

  /// Waits until the index holds the tokens as they are now.
  static Future<void> whenFresh() async {
    ensureFresh();
    await _job;
    ensureFresh(); // tokens that came in while it was being built
    await _job;
  }

  /// One comparable key per patient id: adults by CNIC digits (dashed or plain is one
  /// patient), children by guardian digits + name key, anything else lower-cased.
  static String keyFor(String patientId) {
    final s = patientId.trim();
    if (s.isEmpty) return '';
    if (s.contains('_child_')) {
      final i = s.indexOf('_child_');
      final g = s.substring(0, i).replaceAll(RegExp(r'\D'), '');
      final prefix = g.length == 13 ? g : s.substring(0, i).toLowerCase();
      return '${prefix}_child_${LocalStorageService.normalizeNameKey(s.substring(i + 7))}';
    }
    if (RegExp(r'^[\d\-\s]+$').hasMatch(s)) return s.replaceAll(RegExp(r'\D'), '');
    return s.toLowerCase();
  }

  static String _s(Object? v) {
    final t = (v ?? '').toString().trim();
    final l = t.toLowerCase();
    return (l == 'null' || l == 'n/a' || l == 'unknown') ? '' : t;
  }

  static DateTime? visitTime(Map e) {
    final c = e['createdAt'];
    if (c is DateTime) return c;
    if (c is String) {
      final d = DateTime.tryParse(c);
      if (d != null) return d.isUtc ? d.toLocal() : d;
    }
    final ms = e['issuedAtMs'];
    if (ms is num && ms > 0) return DateTime.fromMillisecondsSinceEpoch(ms.toInt());
    final dk = _s(e['dateKey']);
    final m = RegExp(r'^(\d{2})(\d{2})(\d{2})$').firstMatch(dk);
    if (m != null) return DateTime(2000 + int.parse(m[3]!), int.parse(m[2]!), int.parse(m[1]!));
    return patientRegisteredAt(e);
  }

  static List<String> _medicines(Map e) {
    final list = e['medicines'] ?? e['prescriptions'] ?? (e['prescription'] is Map ? (e['prescription'] as Map)['medicines'] : null);
    if (list is! List) return const [];
    return [
      for (final m in list)
        if (m is Map && _s(m['name']).isNotEmpty)
          [_s(m['name']), _s(m['dose'] ?? m['dosage']), _s(m['timing'])].where((x) => x.isNotEmpty).join(' · '),
    ];
  }

  static PatientVisit visitOf(Map e) => PatientVisit(
        serial: _s(e['serial'] ?? e['id']),
        at: visitTime(e),
        doctor: _s(e['doctorName'] ?? e['prescribedBy'] ?? e['activeDoctor']),
        diagnosis: _s(e['diagnosis'] ?? (e['prescription'] is Map ? (e['prescription'] as Map)['diagnosis'] : null)),
        complaint: _s(e['complaint'] ?? e['condition'] ?? e['visitReason']),
        medicines: _medicines(e),
        branch: _s(e['branchId']),
        camp: _s(e['campName'] ?? e['dispensaryName']),
        status: _s(e['status']),
        tokenBy: _s(e['createdByName'] ?? e['tokenBy'] ?? e['performedBy']),
        raw: e,
      );

  /// Pure: the visits of each patient in [entries] (same token under two keys counted once).
  static Map<String, PatientVisitSummary> buildFrom(Iterable<dynamic> entries) {
    final acc = <String, Map<String, PatientVisit>>{};
    for (final raw in entries) {
      _addOne(acc, raw);
    }
    return _finish(acc);
  }

  static void _addOne(Map<String, Map<String, PatientVisit>> acc, dynamic raw) {
    if (raw is! Map) return;
    final key = keyFor(_s(raw['patientId']));
    if (key.isEmpty) return;
    final serial = _s(raw['serial'] ?? raw['id']).toLowerCase();
    if (serial.isEmpty) return;
    final v = visitOf(raw);
    final m = acc.putIfAbsent(key, () => {});
    final prev = m[serial];
    // The copy with more detail wins (a doctor / diagnosis filled in later).
    if (prev == null || (prev.doctor.isEmpty && v.doctor.isNotEmpty) || (prev.medicines.isEmpty && v.medicines.isNotEmpty)) {
      m[serial] = v;
    }
  }

  static Map<String, PatientVisitSummary> _finish(Map<String, Map<String, PatientVisit>> acc) => {
        for (final e in acc.entries)
          e.key: PatientVisitSummary(e.value.values.toList()
            ..sort((a, b) => (b.at ?? DateTime(1900)).compareTo(a.at ?? DateTime(1900)))),
      };

  /// The visits as last indexed, without starting a new pass over the tokens.
  static PatientVisitSummary peek(String patientId) =>
      _byPatient[keyFor(patientId)] ?? PatientVisitSummary(const []);

  /// The visits of [patientId] (empty summary until the index is ready).
  static PatientVisitSummary of(String patientId) {
    ensureFresh();
    return _byPatient[keyFor(patientId)] ?? PatientVisitSummary(const []);
  }

  /// Starts a background rebuild when the tokens box changed. Never blocks.
  static void ensureFresh() {
    if (_building || !Hive.isBoxOpen(LocalStorageService.entriesBox)) return;
    final box = Hive.box(LocalStorageService.entriesBox);
    final stamp = '${LocalStorageService.entriesGeneration}|${box.length}';
    if (stamp == _stamp) return;
    _building = true;
    unawaited(_job = _rebuild(box, stamp));
  }

  static Future<void> _rebuild(Box box, String stamp) async {
    try {
      final keys = box.keys.toList();
      final acc = <String, Map<String, PatientVisit>>{};
      final sw = Stopwatch()..start();
      for (var i = 0; i < keys.length; i++) {
        _addOne(acc, box.get(keys[i]));
        if (sw.elapsedMilliseconds > 12) {
          await Future<void>.delayed(Duration.zero);
          sw.reset();
        }
      }
      _byPatient = _finish(acc);
      _stamp = stamp;
      _ready = true;
      revision.value++;
    } catch (e) {
      debugPrint('[PatientVisitIndex] rebuild failed: $e');
    } finally {
      _building = false;
    }
  }

  @visibleForTesting
  static void resetForTests() {
    _byPatient = const {};
    _stamp = null;
    _ready = false;
    _building = false;
  }
}

// ── Family + record health ───────────────────────────────────────────────────

class PatientProblem {
  const PatientProblem(this.key, this.label, this.detail);
  final String key;
  final String label;
  final String detail;

  static const noAdult = 'no_adult';
  static const sameName = 'same_name';
  static const similarName = 'similar_name';
  static const missingDetails = 'missing_details';
  static const adultUnder18 = 'adult_under_18';
  static const childOver18 = 'child_over_18';
  static const madeByRepair = 'made_by_repair';
  static const notUploaded = 'not_uploaded';

  /// Labels in the order the filter lists them.
  static const labels = <String, String>{
    sameName: 'Same name in family',
    similarName: 'Similar name in family',
    noAdult: 'Child with no adult',
    adultUnder18: 'Saved as adult, under 18',
    childOver18: 'Saved as child, 18 or older',
    missingDetails: 'Missing gender or CNIC',
    madeByRepair: 'Made by old repair',
    notUploaded: 'Not uploaded yet',
  };
}

class PatientFamily {
  PatientFamily(this.cnic);
  final String cnic;
  final List<Map<String, dynamic>> adults = [];
  final List<Map<String, dynamic>> children = [];
  List<Map<String, dynamic>> get members => [...adults, ...children];
  int get size => adults.length + children.length;
}

/// Families and problems of one patient list (the screen's list, one row per patient).
class PatientInsights {
  PatientInsights._(this.families, this._familyOf, this._problems, this._sameAs);

  final Map<String, PatientFamily> families;
  final Map<String, String> _familyOf; // patient key → family CNIC
  final Map<String, List<PatientProblem>> _problems; // patient key → problems
  final Map<String, String> _sameAs; // same-name child key → patient id it duplicates

  static String _id(Map<String, dynamic> p) => (p['patientId'] ?? p['id'] ?? '').toString().trim();
  static String keyOf(Map<String, dynamic> p) => PatientVisitIndex.keyFor(_id(p));

  PatientFamily? familyOf(Map<String, dynamic> p) => families[_familyOf[keyOf(p)] ?? ''];
  List<PatientProblem> problemsOf(Map<String, dynamic> p) => _problems[keyOf(p)] ?? const [];
  bool has(Map<String, dynamic> p, String problem) => problemsOf(p).any((x) => x.key == problem);

  /// For a same-name child: the id of the person it repeats (the adult or the older sibling).
  String? sameAsOf(Map<String, dynamic> p) => _sameAs[keyOf(p)];

  int count(String problem) => _problems.values.where((l) => l.any((x) => x.key == problem)).length;

  static int _ageOf(Map p) {
    for (final v in [p['age'], p['patientAge']]) {
      final n = v is num ? v.toInt() : int.tryParse(v?.toString() ?? '');
      if (n != null && n > 0) return n;
    }
    return 0;
  }

  /// Small edit distance (≤ 3 steps matter), for "similar name".
  static int _distance(String a, String b) {
    if ((a.length - b.length).abs() > 3) return 99;
    var prev = List<int>.generate(b.length + 1, (i) => i);
    for (var i = 1; i <= a.length; i++) {
      final cur = List<int>.filled(b.length + 1, 0)..[0] = i;
      for (var j = 1; j <= b.length; j++) {
        final cost = a[i - 1] == b[j - 1] ? 0 : 1;
        cur[j] = [prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + cost].reduce((x, y) => x < y ? x : y);
      }
      prev = cur;
    }
    return prev[b.length];
  }

  /// Two different name keys that look like one person ("shaheer" / "mshaheer" / "mshahir",
  /// "almas" / "almasrafiq").
  static bool similarNames(String a, String b) {
    if (a.isEmpty || b.isEmpty || a == b) return false;
    final short = a.length <= b.length ? a : b;
    final long = a.length <= b.length ? b : a;
    if (short.length >= 3 && long.contains(short)) return true;
    return short.length >= 4 && _distance(a, b) <= 2;
  }

  static PatientInsights build(List<Map<String, dynamic>> patients) {
    final families = <String, PatientFamily>{};
    final familyOf = <String, String>{};
    final problems = <String, List<PatientProblem>>{};
    final sameAs = <String, String>{};
    void add(Map<String, dynamic> p, String key, String detail) =>
        problems.putIfAbsent(keyOf(p), () => []).add(PatientProblem(key, PatientProblem.labels[key]!, detail));

    for (final p in patients) {
      final k = keyOf(p);
      if (k.isEmpty) continue;
      final fam = FamilyNameRules.familyCnicOf(p);
      if (fam.isNotEmpty) {
        final f = families.putIfAbsent(fam, () => PatientFamily(fam));
        (FamilyNameRules.isChild(p) ? f.children : f.adults).add(p);
        familyOf[k] = fam;
      }
      final check = PatientMerge.cleanupCheck(_id(p), p);
      if (!check.gender || !check.ids) {
        add(p, PatientProblem.missingDetails, [if (!check.gender) 'no gender', if (!check.ids) 'no CNIC / guardian CNIC'].join(', '));
      }
      if ((p['recoveredBy'] ?? '').toString().trim().isNotEmpty) {
        add(p, PatientProblem.madeByRepair, 'Rebuilt from a token by the one-time repair, not registered by staff.');
      }
      if (p['pendingSync'] == true || (p['syncStatus'] ?? '').toString() == 'pending') {
        add(p, PatientProblem.notUploaded, 'Saved on this PC, waiting to upload.');
      }
      if (!FamilyNameRules.isChild(p) && _ageOf(p) > 0 && _ageOf(p) < 18) {
        add(p, PatientProblem.adultUnder18, 'Aged ${_ageOf(p)} but saved as the CNIC holder. Use "Move to a family" if a parent is registered.');
      }
      // 18 or older but saved as a child: this person is the family's adult (or a second
      // adult of the CNIC). The family is not "without an adult"; nobody is to be deleted.
      if (FamilyNameRules.isGrownChildRecord(p)) {
        add(p, PatientProblem.childOver18,
            'Aged ${FamilyNameRules.ageInYears(p)} but saved as a child. This is an adult of the family: do not delete; use "Make the adult".');
      }
    }

    // Family checks: no adult, same name (the cleanup plan's rule), similar names.
    final byKey = <String, Map<String, dynamic>>{for (final p in patients) _id(p): p};
    for (final row in FamilyNameRules.planCleanup(byKey)) {
      final p = byKey[row['key']];
      if (p == null) continue;
      switch (row['reason']) {
        case FamilyNameRules.reasonOrphan:
        case FamilyNameRules.reasonNoCnic:
          add(p, PatientProblem.noAdult, row['reason'] == FamilyNameRules.reasonNoCnic
              ? 'No guardian CNIC.'
              : 'No adult on CNIC ${PatientRecordRules.dashedCnic(row['familyCnic'])} in this list (another PC may have one).');
        case FamilyNameRules.reasonSameAsAdult:
        case FamilyNameRules.reasonSameAsSibling:
          final other = (row['sameAs'] ?? '').toString();
          sameAs[keyOf(p)] = other;
          add(p, PatientProblem.sameName,
              'Same name as ${row['reason'] == FamilyNameRules.reasonSameAsAdult ? 'the adult' : 'an older record of a sibling'} ($other).');
      }
    }
    for (final f in families.values) {
      final members = f.members;
      if (members.length < 2) continue;
      for (var i = 0; i < members.length; i++) {
        for (var j = i + 1; j < members.length; j++) {
          final a = members[i], b = members[j];
          final na = FamilyNameRules.nameKey(FamilyNameRules.nameOf(a));
          final nb = FamilyNameRules.nameKey(FamilyNameRules.nameOf(b));
          if (!similarNames(na, nb)) continue;
          add(a, PatientProblem.similarName, 'Looks like "${FamilyNameRules.nameOf(b)}" in the same family.');
          add(b, PatientProblem.similarName, 'Looks like "${FamilyNameRules.nameOf(a)}" in the same family.');
        }
      }
    }
    return PatientInsights._(families, familyOf, problems, sameAs);
  }
}

// ── Who and where ────────────────────────────────────────────────────────────

class PatientWho {
  /// Staff name for a stored uid / name (falls back to the stored text).
  static String staffName(Object? uidOrName) {
    final s = (uidOrName ?? '').toString().trim();
    if (s.isEmpty) return '';
    final u = LocalStorageService.getLocalUserByUid(s);
    if (u != null) {
      for (final k in const ['name', 'displayName', 'fullName', 'username']) {
        final v = (u[k] ?? '').toString().trim();
        if (v.isNotEmpty) return v;
      }
    }
    // A raw uid (28 letters / digits, no spaces) is not a name.
    if (RegExp(r'^[A-Za-z0-9]{20,}$').hasMatch(s)) return '';
    return s;
  }

  static String registeredBy(Map p) =>
      staffName(p['createdByName']) .isNotEmpty ? staffName(p['createdByName']) : staffName(p['createdBy'] ?? p['registeredBy']);

  static String lastEditedBy(Map p) => staffName(p['editedBy'] ?? p['updatedBy'] ?? p['approvedBy']);
}
