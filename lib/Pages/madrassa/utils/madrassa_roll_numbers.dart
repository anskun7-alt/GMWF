// lib/pages/madrassa/utils/madrassa_roll_numbers.dart
//
// Roll numbers for new madrassa students (user, 2026-12-04: "new students get
// a roll number automatically from the last roll number" of the branch).
// The next number is the highest number already used in the branch + 1, so a
// number is never handed out twice, even when a student has left. The form
// keeps it editable.

class MadrassaRollNumbers {
  MadrassaRollNumbers._();

  static final _trailingDigits = RegExp(r'(\d+)\s*$');

  /// The next roll number after every roll in [existingRolls].
  /// Keeps the style of the highest one: "GRT-012" → "GRT-013", "45" → "46".
  /// No numbered roll yet → "1".
  static String next(Iterable<String> existingRolls) {
    String? bestRaw;
    var best = -1;
    for (final r in existingRolls) {
      final t = r.trim();
      final m = _trailingDigits.firstMatch(t);
      if (m == null) continue;
      final n = int.tryParse(m.group(1)!) ?? -1;
      if (n > best) {
        best = n;
        bestRaw = t;
      }
    }
    if (bestRaw == null) return '1';
    final m = _trailingDigits.firstMatch(bestRaw)!;
    final digits = m.group(1)!;
    final prefix = bestRaw.substring(0, m.start);
    final nextNum = (best + 1).toString().padLeft(digits.length, '0');
    return '$prefix$nextNum';
  }

  /// Same roll number, ignoring case, spaces and leading zeros ("GRT-012" = "grt-12").
  static String key(String roll) {
    final t = roll.trim().toLowerCase().replaceAll(RegExp(r'\s+'), '');
    final m = _trailingDigits.firstMatch(t);
    if (m == null) return t;
    return '${t.substring(0, m.start)}${int.parse(m.group(1)!)}';
  }

  /// True when [roll] is already used by another student in [students]
  /// (a student's own record, [ownId], does not count).
  static bool isTaken(String roll, List<Map<String, dynamic>> students, {String ownId = ''}) {
    final k = key(roll);
    if (k.isEmpty) return false;
    return students.any((s) {
      final id = (s['id'] ?? '').toString();
      if (ownId.isNotEmpty && id == ownId) return false;
      return key((s['rollNumber'] ?? '').toString()) == k;
    });
  }
}
