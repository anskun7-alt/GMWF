// Salary security (user, 2026-12-04).
//
// The organisation keeps ONE whole salary of each employee as security.
// - It is collected from salary in chunks: each employee has a default monthly
//   amount (`securityMonthly`, may be 0) that the payout screen fills in; the
//   amount can be changed for any month (5k, 10k, 0…).
// - Target = the salary when collection started (`securityTarget`, set on the
//   first collection; it does NOT follow later increments).
// - Collected only from salary (no cash deposits).
// - On leaving: notice given at least 30 days before the last day → pay back;
//   otherwise → keep. The app suggests, a manager confirms with a reason and may
//   pay back part (the rest is kept).
//
// Everything lives in the salary ledger (synced like payouts):
// - a payout carries `securityDeduction` (older payouts: `otherDeductions` with
//   `otherDeductionsType == 'security'`);
// - `security_refund` = paid back, `security_forfeit` = kept by the organisation.
// Voided entries never count, so reversing a payout also reverses its security.

class SalarySecurity {
  static const int noticeDaysForRefund = 30;

  static double _num(dynamic v) => v is num ? v.toDouble() : (double.tryParse('${v ?? ''}') ?? 0.0);

  static bool _voided(Map e) => e['isVoided'] == true || e['voided'] == true;

  /// Amount collected from one ledger entry (0 for other entries).
  static double collectedIn(Map e) {
    if (_voided(e) || e['type'] != 'payout') return 0.0;
    final explicit = _num(e['securityDeduction']);
    final legacy = e['otherDeductionsType'] == 'security' ? _num(e['otherDeductions']) : 0.0;
    return explicit + legacy;
  }

  /// Totals for one employee from that employee's ledger entries.
  static SecuritySummary summarize(Map? employee, Iterable<Map> ledger) {
    double collected = 0, refunded = 0, kept = 0;
    final events = <Map>[];
    for (final e in ledger) {
      if (_voided(e)) continue;
      final c = collectedIn(e);
      if (c > 0) {
        collected += c;
        events.add(e);
      } else if (e['type'] == 'security_refund') {
        refunded += _num(e['amount']);
        events.add(e);
      } else if (e['type'] == 'security_forfeit') {
        kept += _num(e['amount']);
        events.add(e);
      }
    }
    events.sort((a, b) => '${b['date'] ?? b['createdAt'] ?? ''}'.compareTo('${a['date'] ?? a['createdAt'] ?? ''}'));
    return SecuritySummary(
      target: targetOf(employee),
      monthly: monthlyOf(employee),
      collected: collected,
      refunded: refunded,
      kept: kept,
      events: events,
    );
  }

  /// Fixed target; before the first collection it is the current salary.
  static double targetOf(Map? employee) {
    if (employee == null) return 0;
    final t = _num(employee['securityTarget']);
    if (t > 0) return t;
    return _num(employee['currentSalary']);
  }

  static double monthlyOf(Map? employee) => employee == null ? 0 : _num(employee['securityMonthly']);

  /// Default for this month's payout: the monthly amount, never past the target.
  static double suggestedDeduction(SecuritySummary s) {
    if (s.monthly <= 0 || s.settled) return 0;
    final left = s.target - s.held;
    if (left <= 0) return 0;
    return s.monthly < left ? s.monthly : left;
  }

  /// Suggestion when the employee leaves. `noticeDate` null = left without telling.
  static bool suggestRefund({DateTime? noticeDate, required DateTime lastDay}) {
    if (noticeDate == null) return false;
    final a = DateTime(noticeDate.year, noticeDate.month, noticeDate.day);
    final b = DateTime(lastDay.year, lastDay.month, lastDay.day);
    return b.difference(a).inDays >= noticeDaysForRefund;
  }
}

class SecuritySummary {
  final double target;
  final double monthly;
  final double collected;
  final double refunded;
  final double kept;
  final List<Map> events;

  const SecuritySummary({
    required this.target,
    required this.monthly,
    required this.collected,
    required this.refunded,
    required this.kept,
    required this.events,
  });

  /// Still held by the organisation.
  double get held => (collected - refunded - kept).clamp(0.0, double.infinity);
  bool get complete => target > 0 && collected >= target - 0.5;
  /// Paid back / kept at leaving and nothing left held.
  bool get settled => (refunded + kept) > 0 && held < 0.5;
}
