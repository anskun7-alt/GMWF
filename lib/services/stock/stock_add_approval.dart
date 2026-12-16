// lib/services/stock/stock_add_approval.dart
//
// New stock with or without approval, per branch (user, 2026-12-09).
//
//   • The switch is a branch desk setting (`stockAddNeedsApproval`, BranchDeskSettings):
//     set in Branches management, it reaches the branch's desks through the LAN server and
//     the cloud like dual tokens, so it works without a restart. Default: ON in Gujrat,
//     OFF in every other branch (user, 2026-12-16).
//   • ON: nobody adds stock alone, whatever the role. Update Stock and Add Medicine send
//     ONE `add_stock` request with the lines instead. It travels like every stock request
//     (saved on this PC, queued as save_inventory_edit_request, sent over the LAN as
//     request_created) and is decided on the Requests screen (Med Inventory lists it).
//   • OFF: the same lines go onto the shelf at once ([submit]). The record with the delivery
//     details is kept too, already marked approved (`noApprovalNeeded`), so every report
//     still says where the stock came from.
//   • Approving adds each line as one stock movement whose id comes from the request id
//     and the line number, so approving twice (or on two PCs) adds the stock once.
//     Nothing is written to the shelf before that; rejecting changes nothing.
//   • Only the stock book is used (StockActions): no quantity figure is ever written.

import 'package:gmwf/utils/quiet_log.dart';
import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';

import '../../realtime/realtime_events.dart';
import '../../realtime/realtime_manager.dart';
import '../branch_desk_settings.dart';
import '../camp_session_service.dart';
import '../cloud_messaging_service.dart';
import '../local_storage_service.dart';
import '../master_proforma_service.dart';
import '../sync_service.dart';
import 'expiry_format.dart';
import 'stock_actions.dart';
import 'stock_delete_archive.dart';
import 'stock_delivery.dart';
import 'stock_ledger.dart';
import 'stock_log.dart';
import 'stock_pool.dart';

/// One medicine of an add-stock request.
class StockAddLine {
  const StockAddLine({
    required this.name,
    required this.type,
    required this.qty,
    this.formula = '',
    this.dose = '',
    this.expiry = '',
    this.targetBatchId = '',
    this.newBatchId = '',
    this.codes = const {},
    this.bringBack = const [],
  });

  final String name;
  final String formula;
  final String type;
  final String dose;
  final double qty;

  /// Expiry month in any readable form, or '' (then the stock joins an existing batch).
  final String expiry;

  /// The batch the user picked, or the one this PC would have added to; '' when none.
  final String targetBatchId;

  /// The id a NEW batch gets when no batch can be joined at approval time.
  final String newBatchId;

  /// Catalogue codes kept on a new batch: barcode, rollNo, code, itemCode, packBarcode,
  /// isCustomized.
  final Map<String, dynamic> codes;

  /// Deleted batches of this medicine whose old units come back with this stock
  /// (StockDeletedStock.toBringBack); empty = start anew (user, 2026-12-12).
  final List<Map<String, dynamic>> bringBack;

  StockAddLine withBringBack(List<Map<String, dynamic>> v) => StockAddLine(
        name: name, type: type, qty: qty, formula: formula, dose: dose, expiry: expiry,
        targetBatchId: targetBatchId, newBatchId: newBatchId, codes: codes, bringBack: v);
}

class StockAddApproval {
  StockAddApproval._();

  static const String requestType = 'add_stock';

  /// Marks a request made here (older `add_stock` requests keep their old handler).
  static const String mark = 'stockAdd';

  /// The "new request" notice for supervisors. Tests turn it off (no notification plugin).
  static bool notifySupervisors = true;

  // ── The rule ───────────────────────────────────────────────────────────────

  /// Whether the switch is on for the branch / camp (a camp's own value wins over the
  /// branch's).
  static bool neededIn(String? branchId, {String? camp}) =>
      BranchDeskSettings.isStockAddApprovalNeeded(branchId ?? '', camp: StockPool.normalizeCamp(camp));

  /// Whether new stock in [branchId] / [camp] goes as a request: where the branch switch is
  /// on (Gujrat by default), for every role. Nobody approves their own request
  /// ([isOwnRequest]).
  static bool mustAsk(String? branchId, {String? camp}) => neededIn(branchId, camp: camp);

  /// On the record of stock added without approval (the branch does not ask for it).
  static const String noApprovalMark = 'noApprovalNeeded';

  /// Adds new stock the way the place asks for it: a request where approval is needed, else
  /// straight onto the shelf. `added` = it is on the shelf now.
  static Future<({String id, bool added})> submit({
    required StockPool pool,
    required List<StockAddLine> lines,
    String? branchId,
    String? month,
    String source = 'Update Stock',
    StockDelivery? delivery,
    String? deliveryPhoto,
  }) async {
    final direct = !mustAsk(pool.branch, camp: pool.camp);
    final id = await sendRequest(
      pool: pool,
      lines: lines,
      branchId: branchId,
      month: month,
      source: source,
      delivery: delivery,
      deliveryPhoto: deliveryPhoto,
      direct: direct,
    );
    return (id: id, added: direct);
  }

  /// True when [request] was sent by the signed-in user (they may not approve it).
  static bool isOwnRequest(Map request) {
    final me = _me();
    final by = _text(request['requestedBy']);
    if (by.isNotEmpty && by != 'user' && by == me.uid) return true;
    final byName = _text(request['requesterName'] ?? request['requestedByName']).toLowerCase();
    return by.isEmpty && byName.isNotEmpty && byName == me.name.trim().toLowerCase();
  }

  /// Who may change the medicine rules of a branch / camp (new stock needs approval, the
  /// dispenser sees medicine names): HQ and the Chairman only (user, 2026-12-09). Branch
  /// managers, supervisors and everyone else see what is set.
  static bool canChangeSetting(String? role) {
    var r = (role ?? '').toLowerCase().replaceAll('_', ' ').trim();
    if (r.isEmpty) r = LocalStorageService.getActiveUserRole().toLowerCase().replaceAll('_', ' ').trim();
    return r.contains('chairman') || r.contains('hq') || r.contains('head office') || r.contains('headquarter');
  }

  static bool isOurs(Map request) {
    final t = (request['requestType'] ?? request['type'] ?? '').toString();
    return t == requestType && request[mark] is Map;
  }

  // ── Matching a line to a batch ─────────────────────────────────────────────

  static String _text(Object? v) {
    final s = (v ?? '').toString().trim();
    return s == 'null' ? '' : s;
  }

  static String _nameKey(Object? v) =>
      MasterProformaService.cleanBrandToFormula(_text(v).toLowerCase()).toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim();

  static String _typeKey(Object? v) => _text(v).toLowerCase().replaceAll(RegExp(r'\s+'), '');

  // Spaces removed on both sides ("200 mg" = "200mg"); "Standard" is not a dose.
  static String _doseKey(Object? v) {
    final d = _text(v).toLowerCase().replaceAll(RegExp(r'\s+'), '');
    return d == 'standard' ? '' : d;
  }

  static String _batchId(Map b) => _text(b['medicineId'] ?? b['id'] ?? b['_docId']);

  /// The same medicine: name (or formula) + form + strength, or the same catalogue code.
  /// The rule Add Medicine uses for "is there a batch of this already".
  static bool sameMedicine(Map batch, Map item) {
    final names = {_nameKey(item['name']), _nameKey(item['formula'])}..remove('');
    final batchNames = {_nameKey(batch['name']), _nameKey(batch['formula'])}..remove('');
    final dose = _doseKey(item['dose']);
    if (names.intersection(batchNames).isNotEmpty &&
        _typeKey(batch['type'] ?? batch['dosageForm']) == _typeKey(item['type']) &&
        (dose.isEmpty || _doseKey(batch['dose']) == dose)) {
      return true;
    }
    final code = _text(item['code'] ?? item['itemCode']).toLowerCase();
    final batchCode = _text(batch['code'] ?? batch['itemCode']).toLowerCase();
    return code.isNotEmpty && batchCode.isNotEmpty && code == batchCode;
  }

  static bool _usable(Map b) => b['deleted'] != true && _text(b['mergedInto']).isEmpty;

  /// The batches of [item]'s medicine among [batches] (one pool), as stored.
  static List<Map<String, dynamic>> batchesOf(Iterable<Map> batches, Map item) => [
        for (final b in batches)
          if (_usable(b) && sameMedicine(b, item)) Map<String, dynamic>.from(b),
      ];

  /// Where a line goes at approval time: the batch named when the request was made (if it
  /// is still there and its expiry month fits), else the batch of the same medicine and
  /// expiry month, else one that has no expiry yet, else null (= a new batch).
  static Map<String, dynamic>? batchFor(Iterable<Map> poolBatches, Map item) {
    final expiry = _text(item['expiryDate']);
    final named = _text(item['medicineId']);
    if (named.isNotEmpty) {
      for (final b in poolBatches) {
        if (_batchId(b) == named && _usable(b) && ExpiryFormat.fitsBatch(expiry, b['expiryDate'] ?? b['expiry'])) {
          return Map<String, dynamic>.from(b);
        }
      }
    }
    return ExpiryFormat.batchToJoin(batchesOf(poolBatches, item), expiry);
  }

  // ── Sending ────────────────────────────────────────────────────────────────

  static ({String uid, String name}) _me() {
    final user = LocalStorageService.getActiveUserData();
    final name = LocalStorageService.getActiveUsername();
    final uid = (user['uid'] ?? user['id'] ?? '').toString().trim();
    return (uid: uid.isEmpty ? 'user' : uid, name: name);
  }

  static String _pcName() {
    if (kIsWeb) return 'web';
    try {
      return Platform.localHostname;
    } catch (_) {
      return '';
    }
  }

  static String _fmt(num v) => v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(1);

  /// One plain line for the approver: what approving does.
  static String summaryOf(List<Map<String, dynamic>> items, {bool direct = false}) {
    final tail = direct ? '' : ' Nothing is added until it is approved.';
    final total = items.fold<num>(0, (n, i) => n + ((i['quantity'] as num?) ?? 0));
    if (items.length == 1) {
      final i = items.first;
      final exp = _text(i['expiryDate']);
      return 'Adds ${_fmt(total)} of ${i['name']} to the shelf'
          '${exp.isEmpty ? '' : ' (expiry ${ExpiryFormat.display(exp)})'}.$tail';
    }
    return 'Adds ${items.length} medicines (${_fmt(total)} units in all) to the shelf.$tail';
  }

  /// Sends ONE `add_stock` request for [lines] (lines with no quantity are left out).
  /// Returns the request id. Nothing is added to the stock here, unless [direct] (a place
  /// that needs no approval, see [submit]): then the stock is added first and the record is
  /// kept already approved.
  static Future<String> sendRequest({
    required StockPool pool,
    required List<StockAddLine> lines,
    String? branchId,
    String? month,
    String reason = '',
    String source = 'Update Stock',
    // Delivery details (required for every addition, stock audit plan part 2).
    StockDelivery? delivery,
    String? deliveryPhoto,
    bool direct = false,
  }) async {
    final real = lines.where((l) => l.qty > 0 && l.name.trim().isNotEmpty && l.type.trim().isNotEmpty).toList();
    if (real.isEmpty) throw 'Enter a quantity first.';
    if (delivery == null) throw 'Delivery details are needed for new stock.';
    final deliveryError = StockDelivery.check(
        supplier: delivery.supplier, invoiceNo: delivery.invoiceNo, receivedBy: delivery.receivedBy);
    if (deliveryError != null) throw deliveryError;
    final me = _me();
    final branch = (branchId ?? '').trim().isEmpty ? pool.branch : branchId!.trim();
    final camp = pool.camp ?? '';
    final campLabel = camp.isEmpty ? '' : CampSessionService.getCampLabel(camp);
    final requestId = 'req_stock_${me.uid}_${DateTime.now().millisecondsSinceEpoch}';
    final items = <Map<String, dynamic>>[
      for (final l in real)
        {
          ...l.codes,
          'name': l.name.trim(),
          'formula': l.formula.trim().isEmpty ? l.name.trim() : l.formula.trim(),
          'type': l.type.trim(),
          'dose': l.dose.trim(),
          'quantity': l.qty == l.qty.roundToDouble() ? l.qty.toInt() : l.qty,
          'expiryDate': ExpiryFormat.storedOrAsWritten(l.expiry),
          'medicineId': l.targetBatchId.trim(),
          'newBatchId': l.newBatchId.trim(),
          'pool': pool.key,
          'campId': camp,
          'dispensaryId': camp,
          'campName': campLabel,
          if (l.bringBack.isNotEmpty) StockDeleteArchive.bringBackField: l.bringBack,
        },
    ];
    final back = [
      for (final l in real)
        for (final e in l.bringBack)
          'Also brings back ${_fmt(_qtyOf(e['units']))} old units of ${l.name} from a deleted batch.',
    ];
    final summary = [
      '${summaryOf(items, direct: direct)} Delivery: ${delivery.describe()}.',
      ...back,
    ].join(' ');
    final reqMap = <String, dynamic>{
      'id': requestId,
      'requestId': requestId,
      'requestType': requestType,
      'type': requestType,
      'requestedBy': me.uid,
      'requestedByName': me.name,
      'requesterName': me.name,
      'requestedAt': DateTime.now().toIso8601String(),
      'status': 'pending',
      'reason': reason.trim(),
      'campId': camp,
      'dispensaryId': camp,
      'campName': campLabel,
      'campLabel': campLabel,
      'branchId': branch,
      'pool': pool.key,
      'summary': summary,
      mark: {'v': 1, 'pool': pool.key, 'month': month ?? '', 'source': source},
      'delivery': delivery.toMap(),
      'deliveryPc': _pcName(),
      'draftItems': items,
      'items': items,
    };
    if (direct) {
      final at = DateTime.now().toIso8601String();
      reqMap.addAll({
        noApprovalMark: true,
        'status': 'approved',
        'reviewedAt': at,
        'approvedAt': at,
        'reviewedBy': me.uid,
        'reviewedByName': me.name,
      });
      // The shelf first: when a line cannot be added this throws and nothing is recorded.
      await _apply(reqMap);
    }
    if (deliveryPhoto != null && deliveryPhoto.isNotEmpty) {
      await StockDelivery.savePhoto(requestId, deliveryPhoto);
    }

    await LocalStorageService.saveLocalEditRequest(reqMap);
    await LocalStorageService.enqueueSync({
      'type': 'save_inventory_edit_request',
      'branchId': branch,
      'requestId': requestId,
      'data': reqMap,
    });
    try {
      RealtimeManager().sendMessage({
        ...RealtimeEvents.payload(type: 'request_created', branchId: branch, data: reqMap),
      });
    } catch (e) {
      debugPrint('[StockAddApproval] LAN send failed: $e');
    }
    try {
      unawaited(SyncService().triggerUpload().catchError((Object _) {}));
    } catch (e, st) { logQuiet(e, st, 'stock_add_approval#1'); }
    if (direct) return requestId; // nothing to decide: no notice, no "asked" line
    if (notifySupervisors) {
      try {
        unawaited(CloudMessagingService()
            .notifySupervisorPendingRequests(
              branchId: branch,
              campId: camp,
              requestType: 'New Stock',
              details: real.length == 1
                  ? 'Request to add ${_fmt(real.first.qty)} of ${real.first.name} submitted for approval'
                  : 'Request to add ${real.length} medicines to stock submitted for approval',
            )
            .catchError((Object e) => debugPrint('[StockAddApproval] supervisor notification error: $e')));
      } catch (e) {
        debugPrint('[StockAddApproval] supervisor notification error: $e');
      }
    }
    await StockLog.record({
      'id': 'log_$requestId',
      'action': 'add_stock_requested',
      'requestId': requestId,
      'medicineName': real.length == 1 ? real.first.name : '${real.length} medicines',
      'medicineId': real.length == 1 ? real.first.targetBatchId : '',
      'quantityRequested': real.fold<double>(0, (n, l) => n + l.qty),
      'pool': pool.key,
      'reason': reason.trim(),
      'details': 'Asked for approval to add: '
          '${real.map((l) => '${_fmt(l.qty)} × ${l.name}').join(', ')}',
      'performedBy': me.uid,
      'performedByName': me.name,
      'branchId': branch,
      'campId': camp,
    });
    return requestId;
  }

  // ── Applying an approved request ───────────────────────────────────────────

  static List<Map<String, dynamic>> _itemsOf(Map request) {
    for (final k in const ['draftItems', 'items']) {
      final v = request[k];
      if (v is List && v.isNotEmpty) {
        return [for (final e in v) if (e is Map) Map<String, dynamic>.from(e)];
      }
    }
    return const [];
  }

  static double _qtyOf(Object? v) => v is num ? v.toDouble() : double.tryParse(_text(v)) ?? 0;

  /// Adds the stock of an approved request made by [sendRequest]. Each line is ONE
  /// movement with an id made from the request id and the line number: approving again
  /// (another PC, the other screen) adds nothing more. Throws a plain sentence when a line
  /// cannot be added (the request then stays pending). Returns the lines added.
  static Future<int> applyRequest(Map request, {String? approvedBy}) async {
    final reqId = _text(request['requestId'] ?? request['id']);
    if (reqId.isEmpty) throw 'This stock request has no id.';
    // A second person approves (stock audit plan D3): never the one who asked.
    if (isOwnRequest(request)) {
      throw 'You sent this stock request yourself. Another approver must approve it.';
    }
    return _apply(request, approvedBy: approvedBy);
  }

  static Future<int> _apply(Map request, {String? approvedBy}) async {
    final reqId = _text(request['requestId'] ?? request['id']);
    final direct = request[noApprovalMark] == true;
    final refText = direct ? 'stock added, no approval needed' : 'approved stock request';
    final info = request[mark];
    final month = info is Map ? _text(info['month']) : '';
    final items = _itemsOf(request);
    if (items.isEmpty) throw 'This stock request lists no medicines.';
    await StockLedger.ensureOpen();

    // Everything is checked first, so a request is never half added.
    final plan = <({StockPool pool, String id, bool isNew, Map<String, dynamic> item, double qty, Map<String, dynamic>? details})>[];
    for (final item in items) {
      final qty = _qtyOf(item['quantity']);
      if (qty <= 0) continue;
      final name = _text(item['name']);
      final pool = StockPool.fromKey(_text(item['pool']).isNotEmpty
          ? _text(item['pool'])
          : (info is Map && _text(info['pool']).isNotEmpty ? _text(info['pool']) : _text(request['pool'])));
      if (pool == null) throw 'This request does not say which branch / camp the stock is for.';
      final expiry = _text(item['expiryDate']);
      final poolBatches = StockLedger.items(pool: pool.key);
      final named = _text(item['medicineId']);
      // This PC holds no stock of that pool (an HQ PC), so it cannot look for the batch:
      // the stock goes to the batch the requester's PC named, with its name and form, so
      // the record is never nameless here. The branch's PCs already hold that batch.
      if (poolBatches.isEmpty && named.isNotEmpty) {
        plan.add((
          pool: pool,
          id: named,
          isNew: false,
          item: item,
          qty: qty,
          details: {
            'name': name,
            'formula': _text(item['formula']).isEmpty ? name : _text(item['formula']),
            'type': _text(item['type']),
            'dose': _text(item['dose']),
            if (ExpiryFormat.parseMonth(expiry) != null) 'expiryDate': ExpiryFormat.toStored(expiry),
          },
        ));
        continue;
      }
      final target = batchFor(poolBatches, item);
      if (target != null) {
        final hadNoExpiry = ExpiryFormat.parseMonth(target['expiryDate'] ?? target['expiry']) == null;
        plan.add((
          pool: pool,
          id: _batchId(target),
          isNew: false,
          item: item,
          qty: qty,
          details: hadNoExpiry && ExpiryFormat.parseMonth(expiry) != null ? {'expiryDate': ExpiryFormat.toStored(expiry)} : null,
        ));
        continue;
      }
      // A new batch always has an expiry month (user, 2026-12-07).
      if (ExpiryFormat.parseMonth(expiry) == null) {
        throw '$name has no batch here to add to, and the request gives no expiry month. '
            'Reject it and ask for it again with the expiry.';
      }
      // Never reuse the id of a deleted batch (its old history would mix in), 2026-12-12.
      final wantedId = _text(item['newBatchId']);
      final newId = wantedId.isEmpty ? '' : StockDeleteArchive.freshBatchId(pool, wantedId);
      if (newId.isEmpty) throw '$name: this request cannot open a new batch (no batch id). Reject it and ask again.';
      final now = DateTime.now().toIso8601String();
      plan.add((
        pool: pool,
        id: newId,
        isNew: true,
        item: item,
        qty: qty,
        details: {
          'docId': newId,
          'id': newId,
          'medicineId': newId,
          for (final k in const ['code', 'itemCode', 'barcode', 'rollNo', 'packBarcode'])
            if (_text(item[k]).isNotEmpty) k: _text(item[k]),
          'name': name,
          'formula': _text(item['formula']).isEmpty ? name : _text(item['formula']),
          'type': _text(item['type']),
          'dose': _text(item['dose']),
          'expiryDate': ExpiryFormat.toStored(expiry),
          'isCustomized': item['isCustomized'] == true,
          'branchId': _text(request['branchId']).isEmpty ? pool.branch : _text(request['branchId']),
          'dispensaryId': pool.camp ?? '',
          'campId': pool.camp ?? '',
          'addedBy': _text(request['requesterName'] ?? request['requestedByName']),
          'approvedByName': approvedBy ?? '',
          'createdAt': now,
          'lastUpdated': now,
        },
      ));
    }
    if (plan.isEmpty) throw 'This stock request lists no quantity to add.';

    var n = 0;
    for (final (i, p) in plan.indexed) {
      final opKey = 'stockreq-$reqId-$i';
      if (p.isNew) {
        await StockActions.addBatch(p.pool, p.id, p.details!,
            initialQty: p.qty, ref: '$refText (new batch) · $reqId', opKey: opKey, month: month.isEmpty ? null : month);
      } else {
        await StockActions.restock(p.pool, p.id, p.qty,
            details: p.details, ref: '$refText · $reqId', opKey: opKey, month: month.isEmpty ? null : month);
      }
      // Old units of a deleted batch, only when the requester chose "bring back".
      final back = p.item[StockDeleteArchive.bringBackField];
      if (back is List && back.isNotEmpty) {
        await StockDeleteArchive.bringBack(p.pool, p.id, back.whereType<Map>().toList(),
            requestId: reqId, approvedBy: approvedBy);
      }
      n++;
      await StockLog.record({
        'id': 'log_${reqId}_$i',
        'action': 'add_stock',
        'requestId': reqId,
        'medicineName': _text(p.item['name']),
        'medicineFormula': _text(p.item['formula']),
        'medicineType': _text(p.item['type']),
        'medicineDose': _text(p.item['dose']),
        'medicineId': p.id,
        'docId': p.id,
        'quantityAdded': p.qty == p.qty.roundToDouble() ? p.qty.toInt() : p.qty,
        'expiryDate': _text(p.item['expiryDate']),
        'isNewBatch': p.isNew,
        'pool': p.pool.key,
        'branchId': _text(request['branchId']).isEmpty ? p.pool.branch : _text(request['branchId']),
        'dispensaryId': p.pool.camp ?? 'all',
        'campId': p.pool.camp ?? 'all',
        'source': direct ? 'Stock added' : 'Approved stock request',
        'performedBy': _text(request['requestedBy']),
        'performedByName': _text(request['requesterName'] ?? request['requestedByName']),
        'approvedByName': approvedBy ?? '',
        'details': 'Added +${_fmt(p.qty)} of ${_text(p.item['name'])} — '
            '${direct ? 'added' : 'asked'} by ${_text(request['requesterName'] ?? request['requestedByName'])}'
            '${direct ? '' : ', approved by ${approvedBy ?? '—'}'}',
      });
    }
    return n;
  }
}
