// lib/services/queue_rx_compact.dart
//
// Upload-queue items for a token (save_entry / save_prescription / update_serial_status)
// carried the same medicine list up to four times: data.medicines, data.prescriptions,
// data.prescription.medicines and data.prescription.prescriptions (2026-12-04 logs: the
// prescription stored three times per item). The queue keeps ONE copy (data.medicines) and
// lists the dropped places in `_rxSameAs`; [expand] puts them back before upload, so the
// uploader sees exactly the old shape. An item without `_rxSameAs` (older builds) is
// returned unchanged. Only exact copies are dropped.

import 'package:collection/collection.dart';

class QueueRxCompact {
  QueueRxCompact._();

  static const String marker = '_rxSameAs';
  static const _eq = DeepCollectionEquality();

  /// Returns [action] with exact copies of data.medicines removed (marked in data._rxSameAs).
  static Map<String, dynamic> compact(Map<String, dynamic> action) {
    final rawData = action['data'];
    if (rawData is! Map) return action;
    final data = Map<String, dynamic>.from(rawData);
    final meds = data['medicines'];
    if (meds is! List || meds.isEmpty) return action;
    final dropped = <String>[
      ...((data[marker] as List?)?.map((e) => e.toString()) ?? const <String>[]),
    ];
    if (data.containsKey('prescriptions') && _eq.equals(data['prescriptions'], meds)) {
      data.remove('prescriptions');
      dropped.add('prescriptions');
    }
    final rx = data['prescription'];
    if (rx is Map) {
      final rxCopy = Map<String, dynamic>.from(rx);
      for (final f in const ['medicines', 'prescriptions']) {
        if (rxCopy.containsKey(f) && _eq.equals(rxCopy[f], meds)) {
          rxCopy.remove(f);
          dropped.add('prescription.$f');
        }
      }
      data['prescription'] = rxCopy;
    }
    if (dropped.isEmpty) return action;
    data[marker] = dropped.toSet().toList();
    return {...action, 'data': data};
  }

  /// Puts back the copies [compact] removed. Safe on any item.
  static Map<String, dynamic> expand(Map<String, dynamic> action) {
    final rawData = action['data'];
    if (rawData is! Map || rawData[marker] is! List) return action;
    final data = Map<String, dynamic>.from(rawData);
    final dropped = (data.remove(marker) as List).map((e) => e.toString()).toList();
    final meds = data['medicines'];
    for (final f in dropped) {
      if (f == 'prescriptions') {
        data['prescriptions'] ??= meds;
      } else if (f.startsWith('prescription.')) {
        final rx = data['prescription'] is Map ? Map<String, dynamic>.from(data['prescription'] as Map) : <String, dynamic>{};
        rx[f.substring('prescription.'.length)] ??= meds;
        data['prescription'] = rx;
      }
    }
    return {...action, 'data': data};
  }

  /// The medicine list of a queued item, whatever shape it is in.
  static List? medicinesOf(Map action) {
    final d = action['data'];
    if (d is! Map) return null;
    final rx = d['prescription'];
    final v = d['medicines'] ?? d['prescriptions'] ??
        (rx is Map ? (rx['medicines'] ?? rx['prescriptions']) : null);
    return v is List ? v : null;
  }
}
