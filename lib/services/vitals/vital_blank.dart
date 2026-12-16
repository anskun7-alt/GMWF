// "0/0", "0" and "00" are not readings. Reception types them because BP and temperature must be
// filled to issue a token, so every screen shows them as not measured (user, 2026-12-16).

bool vitalNotMeasured(Object? v) {
  final s = (v ?? '').toString().trim().toUpperCase();
  if (s.isEmpty || s == '-' || s == '—' || s == 'N/A' || s == 'NULL') return true;
  final numbers = RegExp(r'\d+(?:\.\d+)?').allMatches(s).map((m) => double.parse(m[0]!)).toList();
  return numbers.isNotEmpty && numbers.every((n) => n == 0);
}
