// lib/services/payroll_payout_rules.dart
//
// One salary payout per employee per month (2026-12-05).
//
// Two offline PCs could each pay the same employee for the same month: every
// payout got a random id, so both copies reached the cloud as two records.
// Rules here:
// * A payout's id is fixed from employee + month: `payout_<employee>_<yyyy-MM>`;
//   after a reversal the next payout of that month is `..._r2`, `..._r3`.
//   Two PCs saving the same month therefore write the SAME record. Old payouts
//   keep their old (random) ids.
// * Every payout carries a `paymentToken` (made once when it is saved). Copies of
//   one payment share the token; two different payments never do. Two offline
//   PCs that both pay the month write the same id with different tokens: the
//   download keeps both (the second one under `<id>_dup_<token>`), nothing is
//   deleted, and the board shows "Paid twice — check" so a person reverses one.
//   Nothing is ever reversed automatically.
// * A payment counts as reversed when any copy of it (same token) is reversed.
//
// Pure functions over ledger maps, so the board, the dialog, the download and
// the tests all use the same rule.

import 'package:intl/intl.dart';

class PayrollPayoutRules {
  PayrollPayoutRules._();

  static final RegExp _unsafeIdChars = RegExp(r'[^A-Za-z0-9_\-]');

  /// The fixed id of an employee's payout for [monthKey] (yyyy-MM). Run 1 is the
  /// first payout of the month; run 2, 3 … only exist after a reversal.
  static String fixedPayoutId(String employeeId, String monthKey, {int run = 1}) {
    final emp = employeeId.trim().replaceAll(_unsafeIdChars, '_');
    final month = monthKey.trim().replaceAll(_unsafeIdChars, '_');
    final base = 'payout_${emp}_$month';
    return run <= 1 ? base : '${base}_r$run';
  }

  /// The id under which a second payment that landed on the same fixed id is kept.
  static String duplicateCopyId(String recordId, String paymentToken) {
    final t = paymentToken.replaceAll(_unsafeIdChars, '');
    final short = t.length > 8 ? t.substring(0, 8) : t;
    return '${recordId}_dup_$short';
  }

  static String _s(dynamic v) => (v ?? '').toString().trim();

  static String idOf(Map e) {
    final id = _s(e['localId']);
    return id.isNotEmpty ? id : _s(e['id']);
  }

  static bool isPayout(Map e) => _s(e['type']) == 'payout';

  static bool isReversed(Map e) => e['isVoided'] == true || _s(e['status']) == 'voided';

  /// Which payment a record belongs to. Records saved before 2026-12-05 have no
  /// token: each such record is its own payment.
  static String paymentKeyOf(Map e) {
    final t = _s(e['paymentToken']);
    return t.isNotEmpty ? t : 'id:${idOf(e)}';
  }

  static bool hasToken(Map e) => _s(e['paymentToken']).isNotEmpty;

  static DateTime _createdOf(Map e) =>
      DateTime.tryParse(_s(e['createdAt'])) ?? DateTime.tryParse(_s(e['date'])) ?? DateTime(2000);

  static int _byCreated(Map a, Map b) {
    final c = _createdOf(a).compareTo(_createdOf(b));
    return c != 0 ? c : idOf(a).compareTo(idOf(b));
  }

  /// Every payout record (reversed or not) of [employeeId] for [monthKey].
  static List<Map<String, dynamic>> payoutsFor(Iterable values, String employeeId, String monthKey) {
    final out = <Map<String, dynamic>>[];
    for (final v in values) {
      if (v is! Map || !isPayout(v)) continue;
      if (_s(v['employeeId']) != employeeId || _s(v['monthKey']) != monthKey) continue;
      out.add(Map<String, dynamic>.from(v));
    }
    return out;
  }

  /// The live (not reversed) payments among [records], one record per payment,
  /// earliest first. Copies of one payment (same token) count once, and a
  /// payment is reversed when any of its copies is.
  static List<Map<String, dynamic>> livePayments(Iterable<Map> records) {
    final byKey = <String, List<Map>>{};
    for (final r in records) {
      if (!isPayout(r)) continue;
      byKey.putIfAbsent(paymentKeyOf(r), () => []).add(r);
    }
    final out = <Map<String, dynamic>>[];
    for (final copies in byKey.values) {
      if (copies.any(isReversed)) continue;
      copies.sort(_byCreated);
      out.add(Map<String, dynamic>.from(copies.first));
    }
    out.sort(_byCreated);
    return out;
  }

  /// Live payments of every employee for [monthKey], earliest first.
  static Map<String, List<Map<String, dynamic>>> livePaymentsByEmployee(Iterable values, String monthKey) {
    final byEmp = <String, List<Map>>{};
    for (final v in values) {
      if (v is! Map || !isPayout(v)) continue;
      if (_s(v['monthKey']) != monthKey) continue;
      final emp = _s(v['employeeId']);
      if (emp.isEmpty) continue;
      byEmp.putIfAbsent(emp, () => []).add(v);
    }
    return {
      for (final e in byEmp.entries)
        if (livePayments(e.value).isNotEmpty) e.key: livePayments(e.value),
    };
  }

  /// The first run number whose fixed id is free on this PC. A run whose record
  /// exists (live or reversed) is taken, so a reversed run is never reused.
  static int nextRun(Iterable values, String employeeId, String monthKey) {
    final taken = <String>{};
    for (final r in payoutsFor(values, employeeId, monthKey)) {
      taken.add(idOf(r));
    }
    var run = 1;
    while (taken.contains(fixedPayoutId(employeeId, monthKey, run: run))) {
      run++;
    }
    return run;
  }

  /// Employees paid more than once for [monthKey] → their live payments (earliest first).
  static Map<String, List<Map<String, dynamic>>> doublePayouts(Iterable values, String monthKey) {
    final all = livePaymentsByEmployee(values, monthKey);
    return {
      for (final e in all.entries)
        if (e.value.length > 1) e.key: e.value,
    };
  }

  /// Ids of the records to mark "possible duplicate" (every live payment after
  /// the earliest one in an employee + month) → the id of that earliest payment.
  static Map<String, String> duplicateMarks(Iterable values) {
    final groups = <String, List<Map>>{};
    for (final v in values) {
      if (v is! Map || !isPayout(v)) continue;
      final emp = _s(v['employeeId']);
      final month = _s(v['monthKey']);
      if (emp.isEmpty || month.isEmpty) continue;
      groups.putIfAbsent('$emp|$month', () => []).add(v);
    }
    final marks = <String, String>{};
    for (final g in groups.values) {
      final live = livePayments(g);
      if (live.length < 2) continue;
      final firstId = idOf(live.first);
      final firstKey = paymentKeyOf(live.first);
      for (final r in g) {
        if (isReversed(r) || paymentKeyOf(r) == firstKey) continue;
        marks[idOf(r)] = firstId;
      }
    }
    return marks;
  }

  static String _money(dynamic v) {
    final n = v is num ? v.toDouble() : (double.tryParse(_s(v)) ?? 0.0);
    return 'PKR ${NumberFormat('#,###').format(n)}';
  }

  /// "PKR 28,000 paid by ali on 05-12-2026 10:15 on PC OFFICE-1" (parts that are
  /// not known are left out).
  static String describePayment(Map p) {
    final parts = <String>[_money(p['amount'])];
    final by = _s(p['recordedBy']);
    if (by.isNotEmpty) parts.add('paid by $by');
    final when = DateTime.tryParse(_s(p['createdAt']));
    if (when != null) parts.add('on ${DateFormat('dd-MM-yyyy hh:mm a').format(when.toLocal())}');
    final pc = _s(p['paidOnPc']);
    if (pc.isNotEmpty) parts.add('on PC $pc');
    return parts.join(' ');
  }

  static String monthTitle(String monthKey) {
    final d = DateTime.tryParse('$monthKey-01');
    return d == null ? monthKey : DateFormat('MMMM yyyy').format(d);
  }

  /// The message shown when a payout is refused because [existing] is live.
  static String alreadyPaidMessage(Map existing, {String? employeeName}) {
    final who = (employeeName ?? _s(existing['employeeName'])).trim();
    final month = monthTitle(_s(existing['monthKey']));
    return 'Salary for ${who.isEmpty ? 'this employee' : who} for $month is already paid: '
        '${describePayment(existing)}. If that payout was wrong, reverse it first, then pay again.';
  }
}

/// Thrown by FinanceLocalStorage.saveLedgerEntry when the employee already has a
/// live payout for that month.
class PayoutAlreadyPaidException implements Exception {
  PayoutAlreadyPaidException(this.existing, this.message);
  final Map<String, dynamic> existing;
  final String message;
  @override
  String toString() => message;
}

/// Result of the check made before paying.
class PayoutCheck {
  PayoutCheck({required this.existing, required this.cloudChecked, this.message = ''});

  /// The live payout that blocks paying again (null = may pay).
  final Map<String, dynamic>? existing;

  /// False when the cloud could not be reached in time (only this PC was checked).
  final bool cloudChecked;
  final String message;

  bool get allowed => existing == null;
}
