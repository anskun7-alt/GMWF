// lib/services/stock/days_given.dart
//
// Days of medicine given at the dispense desk. Normally the doctor's days (`daysOfMedicine`).
// A branch / camp where HQ switched "Dispenser can change days given" on (Branches management,
// `BranchDeskSettings.dispenserPicksDays`, default off; user 2026-12-18) lets the dispenser
// give 1-3 days with a reason; elsewhere the desk cannot pick (user, 2026-12-16: misuse).
// Money at reception always keeps the doctor's days.
//
// Stored on the token / dispensary record (new optional fields; older builds ignore them):
//   daysGiven, daysGivenReason, daysGivenBy, daysGivenAt.

class DaysGiven {
  static const int minDays = 1;
  static const int maxDays = 3;

  /// Reasons offered when the days given differ from the doctor's.
  static const List<String> reasons = [
    'Patient asked, doctor agreed',
    'Doctor told me in person',
    'Not enough stock for more days',
    'Patient lives far / travelling',
    'Medicine already at home for some days',
  ];

  /// A reason is needed (and must not be blank) whenever the days differ.
  static String? check({required int prescribed, required int given, required String reason}) {
    if (given < minDays || given > maxDays) return 'Pick 1, 2 or 3 days.';
    if (given != prescribed && reason.trim().isEmpty) {
      return 'Say why $given day${given == 1 ? '' : 's'} were given when the doctor wrote $prescribed.';
    }
    return null;
  }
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
  static Map<String, dynamic> fields({
    required int days,
    required String by,
    DateTime? at,
    int? prescribed,
    String reason = '',
  }) =>
      {
        'daysGiven': days,
        if (prescribed != null && days != prescribed && reason.trim().isNotEmpty) 'daysGivenReason': reason.trim(),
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
