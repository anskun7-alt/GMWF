// lib/realtime/lan_old_token_rules.dart
//
// Rules that keep old tokens from flooding the LAN (freeze of 2026-12-04, measured
// 2026-12-05: a desk queued ~1,600 tokens dated Dec 2025 → Dec 2026; the server could not
// ACK them in time and forwarded every re-send to every desk, so all PCs froze).
//
// 1. Desk push loop: an old token is sent to the LAN server at most [maxOldPushesPerPass]
//    per pass, whether or not it is pending, and none while the desk's outbox already holds
//    [outboxBackoffAt] or more items waiting for an ACK.
// 2. LAN server: a token message for a day more than [forwardDays] days back is saved, ACKed
//    and uploaded as before, but not forwarded to the other desks. A message that carries
//    stock movements is always forwarded (other desks apply them), and so is one whose day
//    cannot be read.

class LanOldTokenRules {
  LanOldTokenRules._();

  /// A token is "old" for the push loop after this many hours.
  static const int oldAfterHours = 48;

  /// Old tokens pushed to the LAN server per pass.
  static const int maxOldPushesPerPass = 100;

  /// No old tokens are pushed while the outbox holds this many items or more.
  static const int outboxBackoffAt = 250;

  /// The server forwards token messages of today and this many days back.
  static const int forwardDays = 2;

  static const Set<String> tokenEvents = {
    'save_entry',
    'token_created',
    'save_prescription',
    'prescription_created',
    'dispense_completed',
  };

  /// The token's day from a "ddMMyy" date key, or from the first six digits of its serial
  /// ("220926-GRT-013", "031126M-SADD-001", "karachi-220926-…"). Null when neither reads.
  static DateTime? tokenDay({Object? dateKey, Object? serial}) {
    final fromKey = _parseDdMmYy(dateKey?.toString().trim() ?? '');
    if (fromKey != null) return fromKey;
    final s = serial?.toString() ?? '';
    final m = RegExp(r'(?:^|-)(\d{6})[A-Za-z]?-').firstMatch(s);
    return m == null ? null : _parseDdMmYy(m.group(1)!);
  }

  static DateTime? _parseDdMmYy(String k) {
    if (k.length != 6 || int.tryParse(k) == null) return null;
    final d = int.parse(k.substring(0, 2));
    final mo = int.parse(k.substring(2, 4));
    final y = 2000 + int.parse(k.substring(4, 6));
    if (d < 1 || d > 31 || mo < 1 || mo > 12) return null;
    final dt = DateTime(y, mo, d);
    // 31-02 and the like roll over into another month: not a real date.
    if (dt.month != mo || dt.day != d) return null;
    return dt;
  }

  /// When a stored token was made: its created time, else its day (date key / serial).
  static DateTime? recordTime(Map data) {
    final raw = data['createdAt'] ?? data['time'] ?? data['timestamp'] ?? data['date'];
    final dt = raw != null ? DateTime.tryParse(raw.toString()) : null;
    return dt ?? tokenDay(dateKey: data['dateKey'], serial: data['serial']);
  }

  /// Old for the desk push loop: made more than [oldAfterHours] hours ago.
  static bool isOldRecord(DateTime? made, {DateTime? now}) =>
      made != null && (now ?? DateTime.now()).difference(made).inHours > oldAfterHours;

  /// Whether the LAN server forwards this message to the other desks.
  static bool serverForwards(String? eventType, Map message, {DateTime? now}) {
    if (eventType == null || !tokenEvents.contains(eventType)) return true;
    final data = message['data'] is Map ? message['data'] as Map : message;
    if (_hasItems(data['stockMoves']) || _hasItems(message['stockMoves']) ||
        _hasItems(data['deductedBatches']) || _hasItems(message['deductedBatches'])) {
      return true;
    }
    final day = tokenDay(
      dateKey: data['dateKey'] ?? message['dateKey'],
      serial: data['serial'] ?? message['serial'],
    );
    if (day == null) return true;
    final n = now ?? DateTime.now();
    final firstForwarded = DateTime(n.year, n.month, n.day).subtract(const Duration(days: forwardDays));
    return !day.isBefore(firstForwarded);
  }

  static bool _hasItems(Object? v) => v is List && v.isNotEmpty;
}
