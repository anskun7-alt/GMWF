// lib/services/stock/stock_request_wipe_guard.dart
//
// A stock request made BEFORE its place's stock was wiped is never applied after the wipe
// (user, 2026-12-12: "when we wiped why the wiped are coming back"). Gujrat was wiped on
// 1 Dec 17:06; an edit request for Doxycycline made on 2 Oct was approved on 3 Dec and
// re-created the old batch with its old units (the "99 / 59" pair). The approver is told why
// and the request can only be rejected.

import 'stock_ledger.dart';
import 'stock_pool.dart';

class StockRequestWipeGuard {
  StockRequestWipeGuard._();

  /// Request kinds that change stock figures or batches.
  static const Set<String> stockTypes = {
    'add_stock',
    'edit_medicine',
    'delete_medicine',
    'merge_batches',
    'remove_stock',
    'expiry_action',
    'register_medicine',
  };

  /// When the request was made: requestedAt / createdAt / timestamp, else the millis in its id.
  static DateTime? madeAt(Map request) {
    for (final k in const ['requestedAt', 'createdAt', 'timestamp']) {
      final v = request[k];
      if (v is DateTime) return v;
      if (v is num && v > 1e11) return DateTime.fromMillisecondsSinceEpoch(v.toInt());
      final t = DateTime.tryParse((v ?? '').toString());
      if (t != null) return t;
      // Firestore Timestamp (has toDate()) without importing cloud_firestore here.
      try {
        final d = (v as dynamic)?.toDate();
        if (d is DateTime) return d;
      } catch (_) {}
    }
    final id = (request['requestId'] ?? request['id'] ?? '').toString();
    for (final part in id.split(RegExp(r'[_\-]')).reversed) {
      final n = int.tryParse(part);
      if (n != null && n > 1000000000000 && n < 9999999999999) {
        return DateTime.fromMillisecondsSinceEpoch(n);
      }
    }
    return null;
  }

  /// A plain sentence when [request] was made before [pool]'s last wipe (so it must not be
  /// applied), else null. [wipedAtMs] is for tests; the app reads this PC's wipe time.
  static String? blockReason(Map request, StockPool? pool, {int? wipedAtMs}) {
    if (pool == null) return null;
    final type = (request['requestType'] ?? request['type'] ?? '').toString();
    if (!stockTypes.contains(type)) return null;
    final wiped = wipedAtMs ?? StockLedger.poolWipedAtMs(pool.key);
    if (wiped == null) return null;
    final made = madeAt(request);
    if (made == null || made.millisecondsSinceEpoch >= wiped) return null;
    final w = DateTime.fromMillisecondsSinceEpoch(wiped);
    String d(DateTime t) =>
        '${t.day.toString().padLeft(2, '0')}-${t.month.toString().padLeft(2, '0')}-${t.year}';
    return 'This request was made on ${d(made)}, before the stock here was wiped on ${d(w)}. '
        'Approving it would bring back stock that was wiped, so nothing was changed. '
        'Reject it, and ask for a new request if it is still needed.';
  }
}
