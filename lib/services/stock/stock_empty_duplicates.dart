// lib/services/stock/stock_empty_duplicates.dart
//
// Empty batches that should not be listed are retired (user, 2026-12-12: "removing it should
// not make it 0, it should remove it … same for other removed ones"; "make sure duplicates
// never happen"). Gujrat Doxycycline had a second record of one medicine at 0 that only made a
// second, confusing row in lists and the shelf checklist.
//
// A live batch whose true figure (quantityRaw) is exactly 0 is marked deleted on this PC when
//   (a) its last change was a removal (Take off / damaged / expired / lost / deleted: a
//       movement ref "removed|…"), or
//   (b) ANOTHER live batch of the same medicine (StockReader.groupKey) sits in the same pool /
//       camp (an empty extra record). When every batch of a medicine is 0, the newest stays.
// A batch emptied by dispensing alone (and the only one of its medicine) stays listed at 0, so
// staff see it ran out. A batch below 0 is never retired: that needs a shelf count.
// No units move (it holds none); the record and its history stay in storage (nothing is ever
// really deleted), with deleteInfo.auto = true; a new batch never reuses its id. Runs on every PC
// for what that PC sees: at start, on Med Inventory load, and right after a removal arrives.

import 'package:flutter/foundation.dart';

import '../../utils/quiet_log.dart';
import '../master_proforma_service.dart';
import 'stock_ledger.dart';
import 'stock_reader.dart';

class StockEmptyDuplicates {
  StockEmptyDuplicates._();

  /// Same text as StockRemoval.refPrefix (kept here so the ledger needs no removal import).
  static const String removalRefPrefix = 'removed|';

  static const String reasonDuplicate = 'Empty extra record (0 units; another batch of this medicine has the stock)';
  static const String reasonRemoved = 'Removed: all units taken off, so the batch is no longer listed';
  static const String reasonLeftover =
      'Leftover empty record from an old approval (no catalogue code; another batch of this medicine is listed)';

  /// Made by the old stale-approval bug: id starts "null--" (camp saved as the text "null")
  /// and its barcode is not a catalogue number.
  static bool isBrokenLeftover(Map r) {
    final id = (r['medicineId'] ?? r['id'] ?? '').toString().toLowerCase();
    if (!id.startsWith('null--')) return false;
    final bar = (r['barcode'] ?? r['rollNo'] ?? '').toString();
    return MasterProformaService.normalizeProformaBarcode(bar) == null;
  }

  static bool _running = false;
  static bool _again = false;

  static double _num(Object? v) => v is num ? v.toDouble() : double.tryParse(v?.toString() ?? '') ?? 0.0;

  static String _scope(Map b) =>
      '${(b['pool'] ?? '').toString().toLowerCase()}|${(b['campId'] ?? b['dispensaryId'] ?? '').toString().toLowerCase().trim()}';

  static bool _isEmpty(Map r) => _num(r['quantityRaw'] ?? r['quantity']).abs() < 0.0001;

  /// The records to retire, each with its reason. [lastRefOf] gives the ref of a record's
  /// newest movement ('' when none is kept).
  @visibleForTesting
  static List<({Map<String, dynamic> record, String reason})> pick(
    List<Map<String, dynamic>> records, {
    String Function(Map<String, dynamic> record)? lastRefOf,
  }) {
    final groups = <String, List<Map<String, dynamic>>>{};
    for (final r in records) {
      if (r['deleted'] == true) continue;
      final id = (r['medicineId'] ?? r['id'] ?? '').toString();
      if (id.isEmpty) continue;
      groups.putIfAbsent('${_scope(r)}|${StockReader.groupKey(r)}', () => []).add(r);
    }
    final out = <({Map<String, dynamic> record, String reason})>[];
    // (c) A leftover from the old stale-approval bug (§4s): id "null--…", a broken catalogue
    // code (Gujrat "t7") and 0 units, while another live batch of the same medicine and form
    // (any strength) is in the same place. It showed the doctor a medicine the branch never
    // stocked (Gujrat "CPM 5 mg" = catalogue 019, shelf has 017 4 mg), so it was prescribed as a
    // custom line and the dispenser saw 019 (2026-12-18).
    final byMedicine = <String, int>{};
    String medKey(Map r) {
      final k = StockReader.groupKey(r);
      final cut = k.lastIndexOf('|');
      return '${_scope(r)}|${cut < 0 ? k : k.substring(0, cut)}';
    }

    for (final r in records) {
      if (r['deleted'] == true) continue;
      byMedicine[medKey(r)] = (byMedicine[medKey(r)] ?? 0) + 1;
    }
    final junk = <Map<String, dynamic>>{};
    for (final r in records) {
      if (r['deleted'] == true || !_isEmpty(r) || !isBrokenLeftover(r)) continue;
      if ((byMedicine[medKey(r)] ?? 0) < 2) continue;
      out.add((record: r, reason: reasonLeftover));
      junk.add(r);
    }
    for (final list in groups.values) {
      list.removeWhere(junk.contains);
      final empties = list.where(_isEmpty).toList();
      if (empties.isEmpty) continue;
      final taken = <Map<String, dynamic>>{};
      for (final r in empties) {
        if ((lastRefOf?.call(r) ?? '').startsWith(removalRefPrefix)) {
          out.add((record: r, reason: reasonRemoved));
          taken.add(r);
        }
      }
      final rest = empties.where((r) => !taken.contains(r)).toList();
      if (rest.isEmpty || list.length < 2) continue;
      if (rest.length == list.length) {
        // All at 0 and none removed: keep the newest one so the medicine stays listed.
        rest.sort((a, b) => '${b['updatedAt'] ?? ''}'.compareTo('${a['updatedAt'] ?? ''}'));
        for (final r in rest.skip(1)) {
          out.add((record: r, reason: reasonDuplicate));
        }
      } else {
        for (final r in rest) {
          out.add((record: r, reason: reasonDuplicate));
        }
      }
    }
    return out;
  }

  /// Retires this PC's empty batches as above; returns how many.
  static Future<int> retire() async {
    if (!StockLedger.isOpen) return 0;
    if (_running) {
      _again = true;
      return 0;
    }
    _running = true;
    var n = 0;
    try {
      do {
        _again = false;
        final now = DateTime.now().toIso8601String();
        final picked = pick(
          StockLedger.items(),
          lastRefOf: (r) => StockLedger.lastMoveOf(
                (r['pool'] ?? '').toString().toLowerCase(),
                (r['medicineId'] ?? r['id']).toString(),
              )?.ref ??
              '',
        );
        for (final p in picked) {
          final pool = (p.record['pool'] ?? '').toString().toLowerCase();
          final id = (p.record['medicineId'] ?? p.record['id']).toString();
          final now0 = StockLedger.item(pool, id);
          if (now0 == null || now0['deleted'] == true) continue; // deleted meanwhile (its own delete)
          await StockLedger.markDeleted(pool, id, info: {
            'reason': p.reason,
            'fate': p.reason == reasonRemoved ? 'removed' : 'empty',
            'units': 0,
            'at': now,
            'auto': true,
          });
          n++;
        }
      } while (_again);
      if (n > 0) debugPrint('[StockEmptyDuplicates] retired $n empty batch(es)');
    } catch (e, st) {
      logQuiet(e, st, 'stock_empty_duplicates#1');
    } finally {
      _running = false;
    }
    return n;
  }
}
