// Same-student check at enrolment (tenth madrassa exception, user 2026-12-05).
//
// One Gujrat student was enrolled twice on the same day (two ids, each with its own daily-log
// days and its own fee). Before a NEW student is saved, students of the branch that look like
// the same child are shown so the teacher can stop. Never automatic: siblings share a guardian,
// so a match only warns.

class MadrassaStudentMatch {
  MadrassaStudentMatch._();

  static String _name(Object? v) => (v ?? '')
      .toString()
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9؀-ۿ]'), '');

  static String _digits(Object? v) => (v ?? '').toString().replaceAll(RegExp(r'\D'), '');

  /// Students in [students] that look like the child being enrolled: the same name AND one of
  /// the same guardian name / guardian CNIC / phone. With no guardian details at all, the same
  /// name alone counts. [ownId] (an edit) is skipped.
  static List<Map<String, dynamic>> likelySame({
    required List<Map<String, dynamic>> students,
    required String name,
    String guardianName = '',
    String guardianCnic = '',
    String phone = '',
    String? ownId,
  }) {
    final n = _name(name);
    if (n.isEmpty) return const [];
    final g = _name(guardianName);
    final gc = _digits(guardianCnic);
    final ph = _digits(phone);
    final noGuardianDetails = g.isEmpty && gc.length < 13 && ph.length < 10;
    final out = <Map<String, dynamic>>[];
    for (final s in students) {
      final id = (s['id'] ?? '').toString();
      if (ownId != null && ownId.isNotEmpty && id == ownId) continue;
      if (_name(s['name']) != n) continue;
      final sameGuardian = (g.isNotEmpty && _name(s['guardianName'] ?? s['fatherName']) == g) ||
          (gc.length == 13 && _digits(s['guardianCnic']) == gc) ||
          (ph.length >= 10 && _digits(s['contactPhone'] ?? s['phone']) == ph);
      if (sameGuardian || noGuardianDetails) out.add(s);
    }
    return out;
  }
}
