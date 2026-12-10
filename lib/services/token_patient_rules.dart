// lib/services/token_patient_rules.dart
//
// Which patient a token is for (user, 2026-12-09).
//
// Reported: reception issued a token for Amina, the doctor prescribed to Amina, but the
// dispenser saw another family member (Huzaifa); later the dispenser's screen turned to
// Amina too. Found on this PC: tokens named "Amina" whose `patientId` is the record of
// another person (`…_child_ghulammustafa` on the same CNIC, `…_child_aizal` on another
// CNIC). The family clean-ups (restores, "make the adult", renames) left some patient ids
// that, on one PC or another, hold a different person than the token was issued for.
// The dispenser screen looked the patient up by that id and showed the RECORD's name, age
// and gender before the token's own name — so it showed whoever the id held on that PC,
// until that PC's copy of the record caught up.
//
// Rule: the name on the token is the person the token was issued for (the person the
// doctor saw and prescribed to). A patient record found by the token's id is used only
// when it is that same person:
//   • the token names nobody (blank / "Unknown Patient"), or
//   • the record's name is the token's name (letters and digits compared, any script), or
//   • the record was renamed on purpose after the token was made (`nameEditedAt` later
//     than the token's time) — a rename made while the patient waits still shows.
// Otherwise the record is someone else: the token's name, age and gender are shown.
// Display only: nothing stored changes.

import 'package:gmwf/utils/quiet_log.dart';

import 'local_storage_service.dart';

class TokenPatientRules {
  TokenPatientRules._();

  static String _key(Object? v) => LocalStorageService.normalizeNameKey((v ?? '').toString());

  /// The token's own patient name, or '' when it names nobody.
  static String tokenName(Map? token) {
    if (token == null) return '';
    return LocalStorageService.resolveFirstValidPatientName([token['patientName'], token['name'], token['fullName']]);
  }

  static DateTime? _time(Object? v) {
    if (v == null) return null;
    if (v is DateTime) return v;
    if (v is num) return DateTime.fromMillisecondsSinceEpoch(v.toInt());
    if (v is String) return DateTime.tryParse(v);
    try {
      final d = (v as dynamic).toDate();
      if (d is DateTime) return d;
    } catch (e, st) { logQuiet(e, st, 'token_patient_rules#1'); }
    return DateTime.tryParse(v.toString());
  }

  static DateTime? _tokenTime(Map token) {
    for (final k in const ['createdAt', 'timestamp', 'issuedAt', 'tokenTime']) {
      final t = _time(token[k]);
      if (t != null) return t;
    }
    return null;
  }

  /// Whether [record] (found by the token's patient id) is the person [token] was issued
  /// for. A null record is not.
  static bool recordIsTokenPerson(Map? record, Map? token) {
    if (record == null) return false;
    final tName = tokenName(token);
    if (tName.isEmpty) return true; // the token names nobody: the record is all we have
    final rName = LocalStorageService.resolveCanonicalPatientName(Map<String, dynamic>.from(record));
    if (rName.isEmpty) return true; // a nameless record cannot contradict the token
    if (_key(rName) == _key(tName)) return true;
    // Renamed on purpose after the token was made.
    final edited = _time(record['nameEditedAt']);
    final made = token == null ? null : _tokenTime(token);
    return edited != null && made != null && edited.isAfter(made);
  }

  // ── Which tokens a patient edit may rewrite (2026-12-09) ─────────────────────
  //
  // Saving a patient record used to stamp the new name, age and gender on EVERY token with
  // that id — and, for an adult, on every adult token on the same CNIC — so an approved edit
  // or a family fix rewrote past visits (Areena's 3 Dec visit became "Sameena, 51"; the
  // dispenser saw a token "turn into" another name). Past visits keep the name they were
  // issued with; only the id that links them to the patient follows an id change.

  /// The fields a PAST visit takes from a patient save: the link to the patient only.
  static const List<String> linkFields = ['patientId', 'cnic', 'patientCnic', 'guardianCnic', 'isAdult'];

  /// The day a token / prescription is for: its own time, else its `dateKey` (ddMMyy).
  static DateTime? visitDay(Map v) {
    for (final k in const ['createdAt', 'timestamp', 'issuedAt', 'date']) {
      final t = _time(v[k]);
      if (t != null) return DateTime(t.year, t.month, t.day);
    }
    final dk = (v['dateKey'] ?? '').toString().trim();
    final m = RegExp(r'^(\d{2})(\d{2})(\d{2})$').firstMatch(dk);
    if (m != null) {
      final d = int.parse(m.group(1)!), mo = int.parse(m.group(2)!), y = 2000 + int.parse(m.group(3)!);
      if (mo >= 1 && mo <= 12 && d >= 1 && d <= 31) return DateTime(y, mo, d);
    }
    final iso = DateTime.tryParse(dk);
    return iso == null ? null : DateTime(iso.year, iso.month, iso.day);
  }

  /// Whether a patient save may rewrite this token / prescription's name, age and gender:
  /// a visit of today or yesterday (the night shift crosses midnight). Older visits, and
  /// records with no readable day, are history.
  static bool isActiveVisit(Map v, {DateTime? now}) {
    final n = now ?? DateTime.now();
    final today = DateTime(n.year, n.month, n.day);
    final day = visitDay(v);
    return day != null && !day.isBefore(today.subtract(const Duration(days: 1)));
  }

  /// [record] when it is the token's person, else null (so callers fall back to the
  /// token's own fields).
  static Map<String, dynamic>? recordFor(Map? record, Map? token) =>
      recordIsTokenPerson(record, token) ? (record == null ? null : Map<String, dynamic>.from(record)) : null;
}
