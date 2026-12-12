// lib/services/stock/stock_delete_archive.dart
//
// Deleting a batch keeps its record and history like an archive (user, 2026-12-12):
//   • Units still in the batch need a "what happened" answer: Expired, Damaged, Lost /
//     missing, Thrown away, Returned to supplier, Kept for the next batch, Other (+ words).
//     They leave the shelf as ONE removal movement with that answer (reports show it under
//     "Damaged / expired / lost"). A batch holding 0 is a simple delete (no question).
//   • The deleted record keeps `deleteInfo` (why, what happened, units, who asked, who
//     approved, when) and travels with the record (LAN + cloud), so every PC can tell.
//   • Adding the same medicine again later asks "this was deleted on … because …: bring the
//     old units back, or start anew?". Old units never return by themselves. Bringing them
//     back goes inside the add-stock request (so a second person approves it) and happens at
//     most once per deleted batch (movement id made from that batch).

import 'stock_actions.dart';
import 'stock_add_approval.dart';
import 'stock_ledger.dart';
import 'stock_movement.dart';
import 'stock_pool.dart';
import 'stock_removal.dart';

class DeletedStock {
  final StockPool pool;
  final String medicineId;
  final String name;
  final String type;
  final String dose;
  final String expiry;
  final double units;
  final String fate;
  final String fateNote;
  final String reason;
  final String askedBy;
  final String approvedBy;
  final DateTime? at;
  final String requestId;

  const DeletedStock({
    required this.pool,
    required this.medicineId,
    required this.name,
    required this.type,
    required this.dose,
    required this.expiry,
    required this.units,
    required this.fate,
    required this.fateNote,
    required this.reason,
    required this.askedBy,
    required this.approvedBy,
    required this.at,
    required this.requestId,
    this.hasDetails = true,
    this.broughtBackAt,
  });

  /// False for a batch deleted before these details were kept (only the name and the day).
  final bool hasDetails;

  /// When its old units were brought back into a new batch (null = not brought back).
  final DateTime? broughtBackAt;

  String get fateLabel {
    final l = StockRemovalReason.label(fate);
    return fateNote.isEmpty ? l : '$l ($fateNote)';
  }

  Map<String, dynamic> toBringBack() => {
        'pool': pool.key,
        'medicineId': medicineId,
        'units': units,
        'name': name,
        'expiryDate': expiry,
        'fate': fate,
        'deleteRequestId': requestId,
      };
}

class StockDeleteArchive {
  StockDeleteArchive._();

  /// Request field holding the answer for the units left in the batch.
  static const String fateField = 'stockFate';

  /// Add-stock request field: deleted batches whose old units come back with it.
  static const String bringBackField = 'bringBack';

  static const String restoredRefPrefix = 'restored|';

  /// The answers a person picks for the units left in a deleted batch.
  static const List<String> fates = [
    StockRemovalReason.expired,
    StockRemovalReason.damaged,
    StockRemovalReason.lost,
    StockRemovalReason.thrownAway,
    StockRemovalReason.returned,
    StockRemovalReason.keptForNext,
    StockRemovalReason.other,
  ];

  static String _t(Object? v) {
    final s = (v ?? '').toString().trim();
    return s == 'null' ? '' : s;
  }

  static double _n(Object? v) => v is num ? v.toDouble() : double.tryParse(_t(v)) ?? 0;

  /// A plain sentence when the answer for [units] left in a batch is missing, else null.
  static String? checkFate(double units, String? fate, String? note) {
    if (units <= 0) return null;
    final f = _t(fate);
    if (f.isEmpty || !fates.contains(f)) return 'Say what happened to the ${_fmtUnits(units)} units still in this batch.';
    if (f == StockRemovalReason.other && _t(note).isEmpty) return 'Write what happened to the units (Other).';
    return null;
  }

  static String _fmtUnits(double v) => v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(1);

  /// The answer stored on a delete request / its item ({fate, note}); null when none.
  static ({String fate, String note})? fateOf(Map? request, [Map? item]) {
    for (final m in [item, request]) {
      final v = m?[fateField];
      if (v is Map && _t(v['fate']).isNotEmpty) return (fate: _t(v['fate']), note: _t(v['note']));
    }
    return null;
  }

  /// Deletes one batch the archive way: the units left leave with [fate] (or "Batch deleted"
  /// for an old request with no answer), the record keeps `deleteInfo`, then it is hidden.
  /// Once per [requestId]. Returns the units written off.
  static Future<double> deleteBatch(
    StockPool pool,
    String medicineId, {
    required String requestId,
    required String reason,
    String? fate,
    String fateNote = '',
    String askedBy = '',
    String? approvedBy,
  }) async {
    await StockLedger.ensureOpen();
    final f = _t(fate).isEmpty ? StockRemovalReason.batchDeleted : _t(fate);
    final units = await StockRemoval.writeOffForDelete(pool, medicineId,
        requestId: requestId, reason: reason, approvedBy: approvedBy, fate: f, fateNote: fateNote);
    final now = DateTime.now().toIso8601String();
    await StockActions.saveDetails(pool, medicineId, {
      'deleteInfo': {
        'reason': reason.trim(),
        'fate': units > 0 ? f : '',
        'fateNote': units > 0 ? fateNote.trim() : '',
        'units': units,
        'requestId': requestId,
        'askedBy': askedBy,
        'approvedBy': approvedBy ?? '',
        'at': now,
      },
    });
    await StockActions.deleteBatch(pool, medicineId);
    return units;
  }

  static DeletedStock? _of(Map it, {bool legacy = false}) {
    if (it['deleted'] != true) return null;
    final raw = it['deleteInfo'];
    if (raw is! Map && !legacy) return null;
    final info = raw is Map ? raw : const {};
    final pool = StockPool.fromKey(_t(it['pool']));
    if (pool == null) return null;
    return DeletedStock(
      pool: pool,
      medicineId: _t(it['medicineId'] ?? it['id']),
      name: _t(it['name']),
      type: _t(it['type']),
      dose: _t(it['dose']),
      expiry: _t(it['expiryDate']),
      units: _n(info['units']),
      fate: _t(info['fate']),
      fateNote: _t(info['fateNote']),
      reason: _t(info['reason']),
      askedBy: _t(info['askedBy']),
      approvedBy: _t(info['approvedBy']),
      at: DateTime.tryParse(_t(info['at'])) ?? DateTime.tryParse(_t(it['deletedAt'])),
      requestId: _t(info['requestId']),
      hasDetails: raw is Map,
      broughtBackAt: DateTime.tryParse(_t(info['broughtBackAt'])),
    );
  }

  /// One deleted record as a [DeletedStock] (old deletes without details too).
  static DeletedStock? deletedOf(Map it) => _of(it, legacy: true);

  static String restoreOpId(StockPool pool, String fromId) =>
      StockMovement.deterministicId('rst', [pool.key, fromId, 'restored']);

  /// Whether the old units of a deleted batch were already brought back.
  static bool broughtBack(Map it, StockPool pool, String fromId) {
    final info = it['deleteInfo'];
    if (info is Map && _t(info['broughtBackAt']).isNotEmpty) return true;
    return StockLedger.hasMovement(restoreOpId(pool, fromId));
  }

  /// Deleted batches of the same medicine (name + form + strength) in [pool], newest first.
  /// [withUnitsOnly]: only those whose old units can still be brought back.
  static List<DeletedStock> deletedFor(StockPool pool, Map medicine, {bool withUnitsOnly = false}) {
    final out = <DeletedStock>[];
    for (final it in StockLedger.items(pool: pool.key, includeDeleted: true)) {
      if (it['deleted'] != true) continue;
      if (!StockAddApproval.sameMedicine(it, medicine)) continue;
      final d = _of(it);
      if (d == null) continue;
      if (withUnitsOnly && (d.units <= 0 || broughtBack(it, pool, d.medicineId))) continue;
      out.add(d);
    }
    out.sort((a, b) => (b.at ?? DateTime(0)).compareTo(a.at ?? DateTime(0)));
    return out;
  }

  /// A new batch must not reuse the id of a deleted one (its old history would mix in).
  static String freshBatchId(StockPool pool, String wanted) {
    var id = wanted;
    var n = 2;
    while (true) {
      final it = StockLedger.item(pool.key, id);
      if (it == null || it['deleted'] != true) return id;
      id = '$wanted-r$n';
      n++;
    }
  }

  /// Brings the old units of deleted batches back into [targetId] (inside an approved
  /// add-stock request). Once per deleted batch. Returns the units brought back.
  static Future<double> bringBack(
    StockPool pool,
    String targetId,
    List<Map> entries, {
    required String requestId,
    String? approvedBy,
  }) async {
    var total = 0.0;
    for (final e in entries) {
      final fromId = _t(e['medicineId']);
      if (fromId.isEmpty) continue;
      final from = StockLedger.item(pool.key, fromId);
      if (from == null) continue;
      final d = _of(from);
      if (d == null || d.units <= 0 || broughtBack(from, pool, fromId)) continue;
      await StockLedger.record(StockMovement(
        opId: restoreOpId(pool, fromId),
        pool: pool.key,
        medicineId: targetId,
        delta: d.units,
        kind: StockMoveKind.returned,
        at: DateTime.now(),
        by: approvedBy ?? '',
        ref: '$restoredRefPrefix$fromId|$requestId',
        name: d.name,
      ));
      total += d.units;
      // Mark it on the deleted record (kept hidden).
      final info = Map<String, dynamic>.from(from['deleteInfo'] as Map)
        ..['broughtBackAt'] = DateTime.now().toIso8601String()
        ..['broughtBackTo'] = targetId
        ..['broughtBackRequest'] = requestId;
      await StockActions.saveDetails(pool, fromId, {'deleteInfo': info});
      await StockActions.deleteBatch(pool, fromId);
    }
    return total;
  }

  /// "Brought back from a deleted batch" words for a movement; '' when not one.
  static bool isRestore(StockMovement m) => m.ref.startsWith(restoredRefPrefix);

  static String describe(DeletedStock d) {
    String day(DateTime t) =>
        '${t.day.toString().padLeft(2, '0')}-${t.month.toString().padLeft(2, '0')}-${t.year}';
    final when = d.at == null ? '' : ' on ${day(d.at!)}';
    final who = d.approvedBy.isNotEmpty ? ' (approved by ${d.approvedBy})' : '';
    final why = d.reason.isEmpty ? '' : ' Reason: ${d.reason}.';
    final left = d.units > 0 ? ' ${_fmtUnits(d.units)} units left in it: ${d.fateLabel}.' : '';
    return 'Deleted$when$who.$why$left';
  }
}

/// Plain words for a delete request (Requests screen "What approving does").
class StockDeleteSummary {
  StockDeleteSummary._();

  static String _t(Object? v) {
    final s = (v ?? '').toString().trim();
    return s == 'null' ? '' : s;
  }

  static String of(Map request) {
    final raw = request['draftItems'] ?? request['items'];
    final items = raw is List ? raw.whereType<Map>().toList() : const <Map>[];
    final parts = <String>[];
    for (final it in items.isEmpty ? [request['originalData'] is Map ? request['originalData'] as Map : const {}] : items) {
      final what = [_t(it['name']), _t(it['type']), _t(it['dose'])].where((s) => s.isNotEmpty).join(' ');
      if (what.isEmpty) continue;
      final exp = _t(it['expiryDate']);
      final q = it['quantity'];
      final units = q is num ? q.toDouble() : double.tryParse(_t(q)) ?? 0;
      final fate = StockDeleteArchive.fateOf(request, it);
      final u = units == units.roundToDouble() ? units.toInt().toString() : units.toStringAsFixed(1);
      var line = 'Deletes $what${exp.isEmpty ? '' : ' (expiry $exp)'} from this branch only.';
      if (units > 0) {
        line += fate == null
            ? ' The $u units in it are taken off as "Batch deleted" (this request does not say what happened to them).'
            : ' The $u units in it are taken off as: ${StockRemovalReason.label(fate.fate)}'
                '${fate.note.isEmpty ? '' : ' (${fate.note})'}.';
        if (fate?.fate == StockRemovalReason.keptForNext) {
          line += ' They can be added back when this medicine is next added.';
        }
      } else {
        line += ' It holds no stock.';
      }
      parts.add(line);
    }
    final who = _t(request['requestedByName'] ?? request['requesterName']);
    final why = _t(request['reason']);
    return [
      ...parts,
      if (who.isNotEmpty) 'Asked by $who${why.isEmpty ? '' : ' · reason: $why'}.',
      'The record and its history are kept, with who asked and who approved.',
    ].join('\n');
  }
}

/// Every deleted batch of some places, newest first, for the Deleted tab (old deletes made
/// before details were kept are listed too, with what is known).
class StockDeletedList {
  StockDeletedList._();

  static List<DeletedStock> of(Iterable<StockPool> pools) {
    final out = <DeletedStock>[];
    final seen = <String>{};
    for (final p in pools) {
      if (!seen.add(p.key)) continue;
      for (final it in StockLedger.items(pool: p.key, includeDeleted: true)) {
        if (it['deleted'] != true) continue;
        if ((it['name'] ?? '').toString().trim().isEmpty) continue; // nameless junk, nothing to show
        final d = StockDeleteArchive.deletedOf(it);
        if (d != null) out.add(d);
      }
    }
    out.sort((a, b) => (b.at ?? DateTime(0)).compareTo(a.at ?? DateTime(0)));
    return out;
  }

  /// Search on name / form / strength / reason / people.
  static bool matches(DeletedStock d, String q) {
    final s = q.trim().toLowerCase();
    if (s.isEmpty) return true;
    return [d.name, d.type, d.dose, d.reason, d.askedBy, d.approvedBy, d.fateLabel, d.expiry]
        .any((x) => x.toLowerCase().contains(s));
  }
}
