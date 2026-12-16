// Which visit of the patient a token is: 1st, 2nd, 3rd… (branch patient records).
//
// The screen used to count only the last 8 days, so a patient who came three weeks ago showed
// as "1st Visit" (user, 2026-12-16). Now every token this PC holds counts (about 6 months; older
// history is in the archive). Two tokens on one day are one visit; vitals-only tokens are not
// visits. A token says which visit it WAS, so looking at an old day does not count later visits.

import 'camp_session_service.dart';
import 'local_storage_service.dart';
import 'patient_insights.dart';
import '../utils/string_similarity_helper.dart';

class VisitNumber {
  VisitNumber._();

  static String _digits(Object? v) => '${v ?? ''}'.replaceAll(RegExp(r'\D'), '');

  static String _nameOf(Map e) {
    final raw = LocalStorageService.firstRealValue([e['patientName'], e['name'], e['fullName']]);
    final key = LocalStorageService.normalizeNameKey(raw.replaceFirst(
        RegExp(r'^\s*(m|md|muhammad|mohammad|mohammed|mohd)[\s.]+', caseSensitive: false), ''));
    return key;
  }

  static int _ageOf(Map e) {
    final v = e['age'] ?? e['patientAge'];
    return v is num ? v.toInt() : int.tryParse('${v ?? ''}'.trim()) ?? 0;
  }

  /// CNICs typed only to fill the box (00000…, 11111…): many people share them.
  static bool _isPlaceholder(String patientId) {
    final head = _digits(patientId.split('_child_').first);
    return head.length == 13 && RegExp(r'^(\d)\1{4}').hasMatch(head);
  }

  static bool _alike(String a, String b) {
    if (a == b || a.contains(b) || b.contains(a)) return true;
    // Spellings: "omar" / "umar", "saleem" / "salim".
    final limit = (a.length < b.length ? a.length : b.length) <= 5 ? 1 : 2;
    return StringSimilarityHelper.levenshteinDistance(a, b) <= limit;
  }

  /// Two tokens on one patient id are the same person, unless the name AND the age say
  /// otherwise (relatives who came on one CNIC).
  static bool samePerson(Map a, Map b) {
    final na = _nameOf(a), nb = _nameOf(b);
    if (_isPlaceholder('${a['patientId'] ?? ''}')) return na.isNotEmpty && na == nb;
    if (na.isEmpty || nb.isEmpty || _alike(na, nb)) return true;
    final x = _ageOf(a), y = _ageOf(b);
    return x <= 0 || y <= 0 || (x - y).abs() <= 3;
  }

  static bool _counts(Map e) {
    final s = '${e['status'] ?? ''}'.toLowerCase();
    return e['isDeleted'] != true &&
        e['vitalsOnly'] != true &&
        e['isVitalsOnly'] != true &&
        !const {'deleted', 'void', 'cancelled', 'rejected'}.contains(s);
  }

  /// The day a token belongs to (its number says so, else its date key, else when it was made).
  static DateTime? dayOf(Map e) {
    for (final k in [
      CampSessionService.getDateKeyFromSerial('${e['serial'] ?? e['id'] ?? ''}'),
      '${e['dateKey'] ?? ''}'.trim(),
    ]) {
      final m = RegExp(r'^(\d{2})(\d{2})(\d{2})$').firstMatch(k);
      if (m != null) return DateTime(2000 + int.parse(m[3]!), int.parse(m[2]!), int.parse(m[1]!));
    }
    final t = PatientVisitIndex.visitTime(e);
    return t == null ? null : DateTime(t.year, t.month, t.day);
  }

  /// [visits]: the stored tokens of the same patient id.
  static ({int number, DateTime? last}) of(Map token, Iterable<Map> visits) {
    final day = dayOf(token);
    final before = <DateTime>{};
    for (final v in visits) {
      if (!_counts(v) || !samePerson(token, v)) continue;
      final d = dayOf(v);
      if (d != null && (day == null || d.isBefore(day))) before.add(d);
    }
    final sorted = before.toList()..sort();
    return (number: before.length + 1, last: sorted.isEmpty ? null : sorted.last);
  }

  /// Sets `totalVisits` (this token's visit number) and `lastVisitAt` on every row.
  /// [fresh] false: the index as it is (today's list refreshes on every message, and only
  /// earlier days matter for it).
  static Future<void> fill(List<Map<String, dynamic>> rows, {bool fresh = true}) async {
    if (rows.isEmpty) return;
    if (fresh || !PatientVisitIndex.ready) await PatientVisitIndex.whenFresh();
    for (final r in rows) {
      final id = '${r['patientId'] ?? ''}'.trim();
      final v = id.isEmpty
          ? (number: 1, last: null)
          : of(r, PatientVisitIndex.peek(id).visits.map((x) => x.raw));
      r['totalVisits'] = v.number;
      r['lastVisitAt'] = v.last?.toIso8601String();
    }
  }

  /// "1st visit", "2nd visit", "13th visit".
  static String label(int n) {
    final t = n % 100;
    final end = (t >= 11 && t <= 13) ? 'th' : switch (n % 10) { 1 => 'st', 2 => 'nd', 3 => 'rd', _ => 'th' };
    return '$n$end visit';
  }
}
