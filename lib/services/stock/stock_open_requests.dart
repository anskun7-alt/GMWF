// lib/services/stock/stock_open_requests.dart
//
// Which medicines already have a stock request waiting (user, 2026-12-16: "we need to know
// which meds are already requested on the update medicine screen"). Read only: built from the
// requests on this PC (sent here, or arrived over the LAN), so a desk sees them with no
// internet and they go away as soon as the decision arrives.

import 'package:hive/hive.dart';

import '../../utils/quiet_log.dart';
import '../local_storage_service.dart';
import 'expiry_format.dart';
import 'stock_add_approval.dart';
import 'stock_change_story.dart';
import 'stock_pool.dart';
import 'stock_request_list.dart';

enum StockRequestKind { add, remove, count, edit, delete, merge, other }

/// One medicine of one waiting request.
class StockOpenRequest {
  const StockOpenRequest({
    required this.requestId,
    required this.kind,
    required this.item,
    required this.batchIds,
    this.pool,
    this.qty,
    this.by = '',
    this.at,
    this.mine = false,
  });

  final String requestId;
  final StockRequestKind kind;

  /// The medicine as the request names it (name, formula, type, dose, barcode, expiry).
  final Map<String, dynamic> item;
  final Set<String> batchIds;
  final String? pool;

  /// Units asked for, signed (+ in, − out); null when the request changes no quantity.
  final double? qty;
  final String by;
  final DateTime? at;

  /// Sent by the signed-in user.
  final bool mine;

  static String _n(double v) => v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(1);

  /// "+50", "−3", or what is asked when no quantity changes.
  String get short {
    final q = qty;
    if (q != null && q != 0) return q > 0 ? '+${_n(q)}' : '−${_n(-q)}';
    return switch (kind) {
      StockRequestKind.delete => 'Delete',
      StockRequestKind.merge => 'Merge',
      StockRequestKind.other => 'Request',
      _ => 'Edit',
    };
  }

  String get what {
    final exp = (item['expiryDate'] ?? '').toString().trim();
    final month = ExpiryFormat.parseMonth(exp) == null ? '' : ', expiry ${ExpiryFormat.display(exp)}';
    final q = qty == null ? '' : _n(qty!.abs());
    return switch (kind) {
      StockRequestKind.add => 'Add $q$month',
      StockRequestKind.remove => 'Take off $q$month',
      StockRequestKind.count => 'Correct the figure by $short$month',
      StockRequestKind.delete => 'Delete this batch$month',
      StockRequestKind.merge => 'Merge two batches',
      StockRequestKind.edit => 'Edit the details$month',
      StockRequestKind.other => 'Stock request$month',
    };
  }
}

class StockOpenRequests {
  StockOpenRequests._();

  static const String boxName = 'local_edit_requests';

  static String _s(Object? v) {
    final s = (v ?? '').toString().trim();
    return s == 'null' ? '' : s;
  }

  static double? _num(Object? v) => v is num ? v.toDouble() : double.tryParse(_s(v));

  static StockRequestKind? _kindOf(Map r) {
    final t = _s(r['requestType'] ?? r['type']).toLowerCase();
    return switch (t) {
      'add_stock' || 'register_medicine' => StockRequestKind.add,
      'remove_stock' => StockRequestKind.remove,
      'edit_medicine' => StockRequestKind.edit,
      'delete_medicine' => StockRequestKind.delete,
      'merge_batches' => StockRequestKind.merge,
      'expiry_action' => StockRequestKind.other,
      _ => null, // not a stock request
    };
  }

  static String? _poolOf(Map r, Map item) {
    final explicit = _s(item['pool']).isNotEmpty ? _s(item['pool']) : _s(r['pool']);
    if (explicit.isNotEmpty) return StockPool.fromKey(explicit)?.key;
    return StockPool.of(_s(r['branchId']), _s(r['campId'] ?? r['dispensaryId']))?.key;
  }

  /// The medicines of one request; empty when it is decided or no stock request.
  static List<StockOpenRequest> ofRequest(Map r) {
    if (_s(r['status']).toLowerCase() != 'pending') return const [];
    var kind = _kindOf(r);
    if (kind == null) return const [];
    final me = LocalStorageService.getActiveUserData();
    final myUid = _s(me['uid'] ?? me['id']);
    final orig = r['originalData'] is Map ? Map<String, dynamic>.from(r['originalData'] as Map) : <String, dynamic>{};
    List items = const [];
    for (final k in const ['items', 'draftItems']) {
      if (r[k] is List && (r[k] as List).isNotEmpty) {
        items = r[k] as List;
        break;
      }
    }
    if (items.isEmpty) items = [orig.isNotEmpty ? orig : r];
    final oneItem = items.length == 1;
    final out = <StockOpenRequest>[];
    for (final raw in items.whereType<Map>()) {
      // An edit names only what changes; the rest comes from the batch as it was.
      final item = <String, dynamic>{
        if (oneItem) ...orig,
        for (final e in raw.entries)
          if (_s(e.value).isNotEmpty) e.key.toString(): e.value,
      };
      double? qty;
      var k = kind;
      switch (kind) {
        case StockRequestKind.add:
          qty = _num(raw['quantity']);
        case StockRequestKind.remove:
          final q = _num((r['removal'] is Map ? (r['removal'] as Map)['qty'] : null) ?? raw['quantity']);
          qty = q == null ? null : -q;
        case StockRequestKind.edit:
          final to = _num(raw['quantity']), from = _num(orig['quantity']);
          if (to != null && from != null && to != from) {
            qty = to - from;
            k = StockRequestKind.count;
          }
        default:
          break;
      }
      out.add(StockOpenRequest(
        requestId: StockRequestList.idOf(r),
        kind: k,
        item: item,
        batchIds: oneItem
            ? StockChangeStory.batchIdsOf(r)
            : {
                for (final f in const ['medicineId', 'oldId', 'docId'])
                  if (_s(raw[f]).isNotEmpty) _s(raw[f]),
              },
        pool: _poolOf(r, raw),
        qty: qty,
        by: _s(r['requesterName'] ?? r['requestedByName']),
        at: StockRequestList.requestedAt(r),
        mine: myUid.isNotEmpty && _s(r['requestedBy']) == myUid,
      ));
    }
    return out;
  }

  /// Every medicine with a request waiting in [pools], newest first.
  static List<StockOpenRequest> waiting(Iterable<StockPool> pools, {Iterable<Map>? requests}) {
    final keys = {for (final p in pools) p.key};
    final out = <StockOpenRequest>[];
    try {
      final source = requests ?? (Hive.isBoxOpen(boxName) ? Hive.box(boxName).values.whereType<Map>() : const <Map>[]);
      for (final r in source) {
        for (final o in ofRequest(r)) {
          if (o.pool != null && keys.contains(o.pool)) out.add(o);
        }
      }
    } catch (e, st) {
      logQuiet(e, st, 'stock_open_requests#waiting');
    }
    out.sort((a, b) => (b.at ?? DateTime(2000)).compareTo(a.at ?? DateTime(2000)));
    return out;
  }

  /// The waiting requests about [med]'s medicine (any of its expiry months) in its pool.
  static List<StockOpenRequest> forMedicine(Iterable<StockOpenRequest> all, Map med) {
    final pool = _s(med['pool']);
    final ids = {
      _s(med['medicineId']), _s(med['id']), _s(med['_docId']),
      if (med['_docIds'] is List) ...(med['_docIds'] as List).map(_s),
    }..remove('');
    return [
      for (final o in all)
        if ((pool.isEmpty || o.pool == pool) &&
            (o.batchIds.any(ids.contains) || StockAddApproval.sameMedicine(med, o.item)))
          o,
    ];
  }
}
