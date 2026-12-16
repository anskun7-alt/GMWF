// lib/services/stock/days_given.dart
//
// Days of medicine given at the dispense desk. They are always the doctor's days
// (`daysOfMedicine`): the dispenser cannot pick another number (user, 2026-12-16: it can be
// misused). Visits of 11-16 December 2026 may carry another number with a reason, from when
// the desk could pick it; reports still show those.
//
// Stored on the token / dispensary record (new optional fields; older builds ignore them):
//   daysGiven, daysGivenReason, daysGivenBy, daysGivenAt.

class DaysGiven {
  static const int minDays = 1;
  static int? _int(Object? v) {
    if (v is int) return v;
    if (v is num) return v.toInt();
    return int.tryParse(v?.toString() ?? '');
  }

  /// The doctor's days on a token / record (1 when missing).
  static int prescribed(Map? entry) {
    if (entry == null) return 1;
    final top = _int(entry['daysOfMedicine']);
    if (top != null && top >= 1) return top;
    final p = entry['prescription'];
    if (p is Map) {
      final d = _int(p['daysOfMedicine']);
      if (d != null && d >= 1) return d;
    }
    return 1;
  }

  /// Days actually given, or null when the token carries none (older builds / not dispensed).
  static int? recorded(Map? entry) {
    if (entry == null) return null;
    final d = _int(entry['daysGiven']);
    return d != null && d >= minDays ? d : null;
  }

  /// Days the stock was taken for: given when recorded, else the doctor's.
  static int of(Map? entry) => recorded(entry) ?? prescribed(entry);

  /// True when the dispenser gave another number of days than the doctor.
  static bool differs(Map? entry) {
    final g = recorded(entry);
    return g != null && g != prescribed(entry);
  }

  /// Fields saved on the token when dispensed.
  static Map<String, dynamic> fields({required int days, required String by, DateTime? at}) => {
        'daysGiven': days,
        'daysGivenBy': by,
        'daysGivenAt': (at ?? DateTime.now()).toIso8601String(),
      };

  static const List<String> fieldNames = ['daysGiven', 'daysGivenReason', 'daysGivenBy', 'daysGivenAt'];

  /// Copies the days-given fields of a dispense message / record onto [target] (receivers of
  /// `dispense_completed`, cloud upload). Nothing is copied when the message has none.
  static void copyInto(Map target, Map? source) {
    if (source == null) return;
    for (final f in fieldNames) {
      final v = source[f];
      if (v != null && v.toString().isNotEmpty) target[f] = v;
    }
  }

  /// Plain words: "2 days (doctor wrote 1: Patient lives far)" / "1 day".
  static String describe(Map? entry) {
    final g = of(entry);
    final base = '$g day${g == 1 ? '' : 's'}';
    if (!differs(entry)) return base;
    final p = prescribed(entry);
    final why = (entry?['daysGivenReason'] ?? '').toString().trim();
    return '$base (doctor wrote $p${why.isEmpty ? '' : ': $why'})';
  }
}
