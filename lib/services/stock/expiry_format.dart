// lib/services/stock/expiry_format.dart
//
// ONE stored form for a medicine batch's expiry (user, 2026-12-07).
//
//   • An expiry is a MONTH. It is stored day-first like every date in the app: `01-MM-yyyy`
//     (dd-MM-yyyy with the day always 01, e.g. `01-08-2027`).
//   • That text does NOT sort by date: every sort / FEFO order / "expires soon" check must
//     use the parsed month ([parseMonth] / [monthKey] / [compare]), never the text.
//   • Every WRITE of an expiry goes through [ExpiryFormat.toStored] (or [storedOrAsWritten]
//     where an unreadable text must not be lost). StockSync.saveDetails does it for every
//     details save made on this PC, and RequestUtils.generateDocId for every NEW batch id.
//   • Every COMPARISON uses the parsed month ([sameMonth] / [monthKey]), never the text.
//   • Old values ("2027-08-01" from Add Medicine, "08-2027" from the edit sheet) are NOT
//     rewritten in bulk: a batch's text changes only when its details are saved anyway.
//     Readers keep reading every old form for ever.
//   • Reading is `parseExpiryMonth` (expiry_rules.dart), unchanged: never month-first
//     ("05-08-2027" is 5 August, never 8 May). The only addition here is a month NAME
//     ("Aug 2027"), which cannot be misread.

import 'expiry_rules.dart';

class ExpiryFormat {
  ExpiryFormat._();

  static const List<String> _monthNames = [
    'jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'oct', 'nov', 'dec',
  ];
  static final RegExp _named = RegExp(r'^([A-Za-z]{3,9})[\s\-/.,]+(\d{4})$');

  static String _text(Object? raw) {
    final s = (raw ?? '').toString().trim();
    return s == 'null' ? '' : s;
  }

  /// First day of the expiry month, or null when [raw] is empty or not a date.
  /// Accepts a DateTime, every stored text form, and "Aug 2027" / "August 2027".
  static DateTime? parseMonth(Object? raw) {
    if (raw is DateTime) return DateTime(raw.year, raw.month);
    final s = _text(raw);
    if (s.isEmpty) return null;
    final named = _named.firstMatch(s);
    if (named != null) {
      final word = named.group(1)!.toLowerCase();
      final m = _monthNames.indexWhere((n) => word == n || word == _fullName(n) || (word == 'sept' && n == 'sep'));
      final y = int.tryParse(named.group(2)!);
      if (m < 0 || y == null || y < 2000 || y > 2100) return null;
      return DateTime(y, m + 1);
    }
    return parseExpiryMonth(s);
  }

  static String _fullName(String short) => const {
        'jan': 'january', 'feb': 'february', 'mar': 'march', 'apr': 'april', 'may': 'may',
        'jun': 'june', 'jul': 'july', 'aug': 'august', 'sep': 'september', 'oct': 'october',
        'nov': 'november', 'dec': 'december',
      }[short]!;

  static String _stored(DateTime m) =>
      '01-${m.month.toString().padLeft(2, '0')}-${m.year.toString().padLeft(4, '0')}';

  /// The stored form `01-MM-yyyy`, or '' when [raw] is empty or cannot be read.
  static String toStored(Object? raw) {
    final m = parseMonth(raw);
    return m == null ? '' : _stored(m);
  }

  /// The stored form when [raw] can be read; otherwise the text as written (trimmed), so
  /// an unreadable old value is never wiped by a details save.
  static String storedOrAsWritten(Object? raw) {
    final m = parseMonth(raw);
    return m == null ? _text(raw) : _stored(m);
  }

  /// What a user sees where an expiry is shown as a date: `01-MM-yyyy` (the stored form).
  /// Unreadable text is shown as it is.
  static String display(Object? raw) => storedOrAsWritten(raw);

  /// What is put into a month-only typing box: `MM-yyyy`. Unreadable text as it is.
  static String typed(Object? raw) {
    final m = parseMonth(raw);
    if (m == null) return _text(raw);
    return '${m.month.toString().padLeft(2, '0')}-${m.year.toString().padLeft(4, '0')}';
  }

  /// "yyyy-MM" for grouping / comparing, or '' when there is no readable month.
  static String monthKey(Object? raw) {
    final m = parseMonth(raw);
    return m == null ? '' : '${m.year.toString().padLeft(4, '0')}-${m.month.toString().padLeft(2, '0')}';
  }

  /// Order by expiry month, earliest first; no readable expiry sorts last.
  static int compare(Object? a, Object? b) {
    final ka = monthKey(a);
    final kb = monthKey(b);
    return (ka.isEmpty ? '9999-99' : ka).compareTo(kb.isEmpty ? '9999-99' : kb);
  }

  /// Same expiry month. Two empty values are the same; two unreadable texts are the same
  /// only when they are the same text.
  static bool sameMonth(Object? a, Object? b) {
    final ma = parseMonth(a);
    final mb = parseMonth(b);
    if (ma != null && mb != null) return ma.year == mb.year && ma.month == mb.month;
    if (ma != null || mb != null) return false;
    return _text(a).toLowerCase() == _text(b).toLowerCase();
  }

  /// The rule for "may this new stock join that batch" (Add Medicine, Update Stock, approved
  /// requests): the same expiry month, or the batch has no readable expiry yet, or the new
  /// stock gives none.
  static bool fitsBatch(Object? newExpiry, Object? batchExpiry) {
    final want = parseMonth(newExpiry);
    if (want == null) return true;
    final have = parseMonth(batchExpiry);
    return have == null || (have.year == want.year && have.month == want.month);
  }

  /// Of the batches of ONE medicine in one pool, the batch new stock with [newExpiry] joins:
  /// first a batch of the same expiry month, else one with no readable expiry yet, else
  /// null (a new batch is opened). With no readable [newExpiry] it is the first batch.
  static T? batchToJoin<T extends Map>(Iterable<T> sameMedicineBatches, Object? newExpiry) {
    final want = parseMonth(newExpiry);
    T? noExpiry;
    for (final b in sameMedicineBatches) {
      if (want == null) return b;
      final have = parseMonth(b['expiryDate'] ?? b['expiry']);
      if (have == null) {
        noExpiry ??= b;
      } else if (have.year == want.year && have.month == want.month) {
        return b;
      }
    }
    return noExpiry;
  }

  /// Which way a stored text is written (for the read-only data probe):
  /// 'none', '01-MM-yyyy' (the stored form), 'dd-MM-yyyy' (another day), 'yyyy-MM-01',
  /// 'yyyy-MM-dd', 'yyyy-MM', 'MM-yyyy', or 'other'.
  static String shapeOf(Object? raw) {
    final s = _text(raw);
    if (s.isEmpty) return 'none';
    if (RegExp(r'^01-\d{2}-\d{4}$').hasMatch(s)) return '01-MM-yyyy';
    if (RegExp(r'^\d{4}-\d{2}-01$').hasMatch(s)) return 'yyyy-MM-01';
    if (RegExp(r'^\d{4}[-/.]\d{1,2}[-/.]\d{1,2}').hasMatch(s)) return 'yyyy-MM-dd';
    if (RegExp(r'^\d{4}[-/.]\d{1,2}$').hasMatch(s)) return 'yyyy-MM';
    if (RegExp(r'^\d{1,2}[-/.]\d{1,2}[-/.]\d{2,4}$').hasMatch(s)) return 'dd-MM-yyyy';
    if (RegExp(r'^\d{1,2}[-/.]\d{2,4}$').hasMatch(s)) return 'MM-yyyy';
    return 'other';
  }

  /// [details] with a readable `expiryDate` put into the stored form. Returns the SAME map
  /// when nothing changes (no key, not text, unreadable, or already stored form).
  static Map<String, dynamic> detailsForSave(Map<String, dynamic> details) {
    if (!details.containsKey('expiryDate')) return details;
    final v = details['expiryDate'];
    if (v is! String && v is! DateTime) return details;
    final stored = storedOrAsWritten(v);
    if (v is String && stored == v) return details;
    return Map<String, dynamic>.from(details)..['expiryDate'] = stored;
  }
}
