// lib/services/stock/stock_delivery.dart
//
// Delivery details on every stock addition (stock audit plan part 2, user 2026-12-11):
// supplier, invoice / delivery-note number and who received it are REQUIRED; the date
// received defaults to today; a photo of the note is optional and stays on the PC that took
// it (box `stock_delivery_photos`, never uploaded).
//
// The details travel on the add-stock request (`delivery` map), which goes over the LAN and
// to the cloud like every request. Approved stock movements find their request
// (StockChangeStory), so every report can say where a delivery came from.

import 'package:gmwf/utils/quiet_log.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:intl/intl.dart';

class StockDelivery {
  const StockDelivery({
    required this.supplier,
    required this.invoiceNo,
    required this.receivedBy,
    required this.receivedOn,
    this.note = '',
    this.hasPhoto = false,
  });

  final String supplier;
  final String invoiceNo;
  final String receivedBy;

  /// Day the stock arrived.
  final DateTime receivedOn;
  final String note;

  /// A photo of the delivery note is kept on the PC that sent the request.
  final bool hasPhoto;

  static const String photoBox = 'stock_delivery_photos';
  static const String _suppliersKey = 'stock_suppliers_v1';

  /// A plain sentence when something required is missing, else null.
  static String? check({required String supplier, required String invoiceNo, required String receivedBy}) {
    final missing = [
      if (supplier.trim().isEmpty) 'supplier',
      if (invoiceNo.trim().isEmpty) 'invoice or delivery-note number',
      if (receivedBy.trim().isEmpty) 'who received it',
    ];
    if (missing.isEmpty) return null;
    return 'Please fill in: ${missing.join(', ')}.';
  }

  Map<String, dynamic> toMap() => {
        'supplier': supplier.trim(),
        'invoiceNo': invoiceNo.trim(),
        'receivedBy': receivedBy.trim(),
        'receivedOn': DateFormat('yyyy-MM-dd').format(receivedOn),
        if (note.trim().isNotEmpty) 'note': note.trim(),
        if (hasPhoto) 'hasPhoto': true,
      };

  static StockDelivery? fromMap(Object? raw) {
    if (raw is! Map) return null;
    String t(Object? v) => (v ?? '').toString().trim();
    final supplier = t(raw['supplier']);
    final invoice = t(raw['invoiceNo']);
    if (supplier.isEmpty && invoice.isEmpty) return null;
    return StockDelivery(
      supplier: supplier,
      invoiceNo: invoice,
      receivedBy: t(raw['receivedBy']),
      receivedOn: DateTime.tryParse(t(raw['receivedOn'])) ?? DateTime.now(),
      note: t(raw['note']),
      hasPhoto: raw['hasPhoto'] == true,
    );
  }

  /// The details of a request, or null (older requests have none).
  static StockDelivery? ofRequest(Map? request) => request == null ? null : fromMap(request['delivery']);

  /// "From ABC Pharma, invoice 1234, received by Irfan on 01-12-2026".
  String describe() {
    final parts = [
      'From $supplier',
      if (invoiceNo.isNotEmpty) 'invoice $invoiceNo',
      'received by ${receivedBy.isEmpty ? '—' : receivedBy} on ${DateFormat('dd-MM-yyyy').format(receivedOn)}',
      if (note.isNotEmpty) note,
      if (hasPhoto) 'photo of the note on the PC that entered it',
    ];
    return parts.join(', ');
  }

  /// The delivery of an approved addition, from its movement ref
  /// ("approved stock request · <request id>") and the requests saved on this PC.
  static StockDelivery? forMovementRef(String ref) {
    final i = ref.lastIndexOf('· ');
    if (i < 0) return null;
    final id = ref.substring(i + 2).trim();
    if (id.length < 8) return null;
    try {
      if (!Hive.isBoxOpen('local_edit_requests')) return null;
      final box = Hive.box('local_edit_requests');
      final direct = box.get(id);
      if (direct is Map) return ofRequest(direct);
      for (final v in box.values) {
        if (v is Map && (v['requestId'] ?? v['id']).toString() == id) return ofRequest(v);
      }
    } catch (e, st) {
      logQuiet(e, st, 'stock_delivery#forRef');
    }
    return null;
  }

  // ── Suppliers typed before (suggestions, this PC) ───────────────────────────

  static List<String> knownSuppliers() {
    try {
      if (!Hive.isBoxOpen('app_settings')) return const [];
      final v = Hive.box('app_settings').get(_suppliersKey);
      return v is List ? [for (final s in v) s.toString()] : const [];
    } catch (e, st) {
      logQuiet(e, st, 'stock_delivery#suppliers');
      return const [];
    }
  }

  static Future<void> rememberSupplier(String supplier) async {
    final s = supplier.trim();
    if (s.isEmpty) return;
    try {
      if (!Hive.isBoxOpen('app_settings')) return;
      final list = [s, ...knownSuppliers().where((e) => e.toLowerCase() != s.toLowerCase())];
      await Hive.box('app_settings').put(_suppliersKey, list.take(40).toList());
    } catch (e, st) {
      logQuiet(e, st, 'stock_delivery#remember');
    }
  }

  // ── Photo of the delivery note (this PC only) ──────────────────────────────

  static Future<void> savePhoto(String requestId, String base64) async {
    if (requestId.isEmpty || base64.isEmpty) return;
    try {
      final box = Hive.isBoxOpen(photoBox) ? Hive.box(photoBox) : await Hive.openBox(photoBox);
      await box.put(requestId, base64);
    } catch (e, st) {
      logQuiet(e, st, 'stock_delivery#savePhoto');
    }
  }

  static Future<String?> photoOf(String requestId) async {
    try {
      final box = Hive.isBoxOpen(photoBox) ? Hive.box(photoBox) : await Hive.openBox(photoBox);
      final v = box.get(requestId);
      return v is String && v.isNotEmpty ? v : null;
    } catch (e, st) {
      logQuiet(e, st, 'stock_delivery#photoOf');
      return null;
    }
  }
}
