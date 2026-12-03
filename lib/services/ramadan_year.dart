// lib/services/ramadan_year.dart
//
// Which Ramadan a Rations / Libaas entry belongs to (user, 2026-12-03).
//
// The year is kept as the HIJRI year (1447, 1448 …) in the field
// `ramadanYear`. A Gregorian year is not enough: some Gregorian years hold
// two Ramadans (2030 has Ramadan 1451 in January and 1452 in December).
//
// Rule: an entry belongs to the next Ramadan that has not ended yet on the
// day it was made. Registration happens in the months before Ramadan, so an
// entry made in December 2026 is for Ramadan 1448 (Feb–Mar 2027).
//
// Ramadan start dates are worked out from Ramadan 1447 (18 Feb 2026) with the
// average Islamic year (354.367 days). That is right to within a day or two,
// which is enough here: a Ramadan is counted as ending 31 days after it
// starts (so Eid day still belongs to it), and registration never happens in
// those border days anyway.

class RamadanYear {
  RamadanYear._();

  static const String field = 'ramadanYear';

  static final DateTime _anchorStart = DateTime(2026, 2, 18); // 1 Ramadan 1447
  static const int _anchorHijri = 1447;
  static const double _hijriYearDays = 354.36707;
  static const int _countedDays = 31;

  /// First day of Ramadan in Hijri year [hijri] (approximate, ±1–2 days).
  static DateTime startOf(int hijri) {
    final days = ((hijri - _anchorHijri) * _hijriYearDays).round();
    return _anchorStart.add(Duration(days: days));
  }

  /// The day after which an entry no longer counts for [hijri].
  static DateTime endOf(int hijri) => startOf(hijri).add(const Duration(days: _countedDays));

  /// Gregorian year in which Ramadan [hijri] falls (1448 → 2027).
  static int gregorianYearOf(int hijri) => startOf(hijri).year;

  /// The Ramadan an entry made on [date] is for.
  static int forDate(DateTime date) {
    final day = DateTime(date.year, date.month, date.day);
    // Rough guess first, then step to the exact one.
    var h = _anchorHijri + (day.difference(_anchorStart).inDays / _hijriYearDays).floor();
    while (!day.isBefore(endOf(h))) {
      h++;
    }
    while (h > 1 && day.isBefore(endOf(h - 1))) {
      h--;
    }
    return h;
  }

  /// The Ramadan new entries are for today.
  static int current([DateTime? now]) => forDate(now ?? DateTime.now());

  /// "Ramadan 1448 (2027)".
  static String label(int hijri) => 'Ramadan $hijri (${gregorianYearOf(hijri)})';

  /// Year of a saved entry: its `ramadanYear`, or for older entries saved
  /// before the field existed, worked out from `registeredAt`. Nothing is
  /// written back; the entry itself is never changed by reading it.
  static int ofEntry(Map entry, {DateTime? fallbackNow}) {
    final raw = entry[field];
    if (raw is int && raw > 1300) return raw;
    final parsed = int.tryParse((raw ?? '').toString().trim());
    if (parsed != null && parsed > 1300) return parsed;
    final at = DateTime.tryParse((entry['registeredAt'] ?? '').toString());
    if (at != null) return forDate(at.toLocal());
    return current(fallbackNow);
  }

  /// Years for the picker: every year that has entries, plus the current
  /// Ramadan and the next one, newest first.
  static List<int> pickerYears(Iterable<Map> entries, {DateTime? now}) {
    final cur = current(now);
    final years = <int>{cur, cur + 1};
    for (final e in entries) {
      years.add(ofEntry(e, fallbackNow: now));
    }
    final list = years.toList()..sort((a, b) => b.compareTo(a));
    return list;
  }
}
