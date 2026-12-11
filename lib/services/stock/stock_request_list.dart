// lib/services/stock/stock_request_list.dart
//
// The request lists of Med Inventory (Pending / History) — user, 2026-12-11: "they went but
// were not showing in the pending of the dispensar". The tabs read ONLY the cloud
// (`branches/<b>/edit_requests`). A LAN desk has its cloud link switched off, and a desk's
// request reaches the cloud only after the LAN server uploads it (and never while the daily
// limit is used up), so new-stock / edit requests sent from the desks never showed there.
//
// Now: this PC's own copies (saved here, or arrived over the LAN) are listed at once, and the
// cloud copies are added when the cloud answers. One entry per request id; a decided copy
// always wins over a pending one (a request decided on another PC never shows as pending
// again), and between two decided copies the one decided last wins.

import 'package:cloud_firestore/cloud_firestore.dart' show Timestamp;
import 'package:gmwf/services/local_storage_service.dart';
import 'package:gmwf/services/request_cloud_feed.dart';

class StockRequestList {
  static String idOf(Map data) =>
      (data['requestId'] ?? data['id'] ?? data['docId'] ?? '').toString().trim();

  static String branchOf(Map data) =>
      (data['branchId'] ?? data['branch'] ?? '').toString().trim();

  static DateTime? _time(Object? v) {
    if (v == null) return null;
    if (v is DateTime) return v;
    if (v is int) return DateTime.fromMillisecondsSinceEpoch(v);
    if (v is Timestamp) return v.toDate();
    return DateTime.tryParse(v.toString());
  }

  static DateTime? requestedAt(Map data) => _time(data['requestedAt'] ?? data['createdAt'] ?? data['timestamp']);

  /// Joins this PC's copies with the cloud copies. [include] picks the request kinds shown
  /// (edits, deletes, merges, new stock). Newest request first.
  static List<MapEntry<String, Map<String, dynamic>>> merge({
    required Iterable<Map> local,
    required Iterable<MapEntry<String, Map>> cloud,
    required String status,
    required String branch,
    required bool Function(Map<String, dynamic> data) include,
  }) {
    final byId = <String, Map<String, dynamic>>{};

    void take(String id, Map raw) {
      if (id.isEmpty) return;
      final data = Map<String, dynamic>.from(raw);
      final old = byId[id];
      if (old == null) {
        byId[id] = data;
        return;
      }
      final oldDecided = LocalStorageService.isDecidedRequestStatus(old['status']);
      final newDecided = LocalStorageService.isDecidedRequestStatus(data['status']);
      if (oldDecided && !newDecided) return;
      if (newDecided && !oldDecided) {
        byId[id] = {...old, ...data};
        return;
      }
      if (newDecided && oldDecided) {
        final a = _time(old['reviewedAt']);
        final b = _time(data['reviewedAt']);
        if (a != null && (b == null || !b.isAfter(a))) return;
      }
      byId[id] = {...old, ...data};
    }

    for (final m in local) {
      take(idOf(m), m);
    }
    for (final e in cloud) {
      take(e.key.trim().isNotEmpty ? e.key.trim() : idOf(e.value), e.value);
    }

    final out = <MapEntry<String, Map<String, dynamic>>>[];
    for (final e in byId.entries) {
      final d = e.value;
      if ((d['status'] ?? '').toString().toLowerCase().trim() != status) continue;
      if (!RequestCloudFeed.sameBranch(branchOf(d), branch)) continue;
      if (!include(d)) continue;
      out.add(e);
    }
    out.sort((a, b) {
      final ta = requestedAt(a.value);
      final tb = requestedAt(b.value);
      if (ta == null && tb == null) return 0;
      if (ta == null) return 1;
      if (tb == null) return -1;
      return tb.compareTo(ta);
    });
    return out;
  }
}
