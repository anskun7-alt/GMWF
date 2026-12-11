// lib/services/stock/stock_actions.dart
//
// What screens call to CHANGE stock. Every change becomes a movement (StockLedger) that is
// applied here at once and sent on by StockSync. No screen writes the stock box directly.

import '../local_storage_service.dart';
import '../master_proforma_service.dart';
import 'expiry_format.dart';
import 'expiry_rules.dart';
import 'nebulization_kit.dart';
import 'stock_ledger.dart';
import 'stock_log.dart';
import 'stock_month_book.dart';
import 'stock_movement.dart';
import 'stock_pool.dart';
import 'stock_reader.dart';
import 'stock_sync.dart';

class StockActions {
  StockActions._();

  static String get _who => LocalStorageService.getActiveUsername();

  /// Pool of a record read through StockReader / StockLedger.
  static StockPool? poolOf(Map item) => StockPool.fromKey(item['pool']?.toString());

  /// Adds [qty] units to a batch (restock, proforma receipt). Returns the movement, or null
  /// if [qty] is not positive. [opKey] makes it once-only (e.g. an approved request id).
  static Future<StockMovement?> restock(
    StockPool pool,
    String medicineId,
    double qty, {
    Map<String, dynamic>? details,
    String ref = '',
    String? opKey,

    /// Month ("yyyy-MM") to book this stock under in the month-wise ledger; null = now.
    String? month,
  }) async {
    if (qty <= 0 || medicineId.trim().isEmpty) return null;
    await StockLedger.sanitizeNegativesOnce();
    if (details != null) await StockSync.saveDetails(pool, medicineId, details);
    final m = StockMovement(
      opId: opKey == null
          ? StockMovement.newId('rst')
          : StockMovement.deterministicId('rst', [pool.key, medicineId, opKey]),
      pool: pool.key,
      medicineId: medicineId.trim(),
      delta: qty,
      kind: StockMoveKind.restock,
      at: DateTime.now(),
      by: _who,
      ref: ref,
      name: (details?['name'] ?? StockLedger.item(pool.key, medicineId)?['name'] ?? '').toString(),
      month: month ?? '',
    );
    await StockLedger.record(m);
    return m;
  }

  /// Sets a batch to a counted figure (stock count, or a quantity typed in an edit dialog).
  /// Recorded as the difference from what this PC shows now, so changes other PCs made in
  /// the meantime are kept. Returns null when nothing changes.
  static Future<StockMovement?> setCounted(
    StockPool pool,
    String medicineId,
    double counted, {
    String reason = 'stock count',
  }) async {
    if (counted < 0) counted = 0;
    await StockLedger.sanitizeNegativesOnce();
    final it = StockLedger.item(pool.key, medicineId);
    final shown = it == null ? 0.0 : StockReader.qty(it);
    final delta = double.parse((counted - shown).toStringAsFixed(4));
    if (delta == 0) return null;
    // Once-only per (figure shown, figure counted, day): the same count made on two PCs, or
    // the same request approved on two PCs, is one movement instead of two.
    final day = DateTime.now().toIso8601String().substring(0, 10);
    final m = StockMovement(
      opId: StockMovement.deterministicId('cnt', [pool.key, medicineId.trim(), '$shown', '$counted', day, reason]),
      pool: pool.key,
      medicineId: medicineId.trim(),
      delta: delta,
      kind: StockMoveKind.count,
      at: DateTime.now(),
      by: _who,
      ref: reason,
      name: (it?['name'] ?? '').toString(),
    );
    await StockLedger.record(m);
    return m;
  }

  /// An approved edit request SETS the batch to the approved figure (user, 2026-12-05: "we
  /// need to overwrite it from approvals"). Recorded as one counted movement from what this
  /// PC holds now to [approved], once-only per [requestId]: approving the same request on two
  /// PCs moves stock once. Without a request id it falls back to [setCounted].
  ///
  /// No overwrites (user, 2026-12-11: "only addition and subtraction will happen for the
  /// requests"): when [askedFrom] (the figure the requester saw) is known, approval adds or
  /// takes off exactly the difference asked for (approved − askedFrom); dispenses made while
  /// the request waited stay counted. Only an old request that never stored that figure falls
  /// back to the difference from the figure now.
  static Future<StockMovement?> setApprovedQuantity(StockPool pool, String medicineId, double approved,
      {String? requestId, String name = '', String reason = 'edit approved', double? askedFrom}) async {
    if (approved < 0) approved = 0;
    final rid = (requestId ?? '').trim();
    if (rid.isEmpty && askedFrom == null) return setCounted(pool, medicineId, approved, reason: reason);
    await StockLedger.sanitizeNegativesOnce();
    final it = StockLedger.item(pool.key, medicineId.trim());
    final now = it == null ? 0.0 : StockReader.qty(it);
    final delta = askedFrom != null ? approved - askedFrom : approved - now;
    return countDifference(pool, medicineId, delta,
        name: name.isNotEmpty ? name : (it?['name'] ?? '').toString(),
        reason: askedFrom != null ? '$reason (${_fmtQ(askedFrom)} → ${_fmtQ(approved)})' : reason,
        opKey: rid.isEmpty ? null : 'set-$rid');
  }

  static String _fmtQ(double v) => v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(1);

  /// Records a counted correction of exactly [delta] (used when the record is below 0, where
  /// [setCounted] would start from the displayed 0 instead of the true figure).
  /// [opKey] makes it once-only (e.g. an approved request id): approving the same request on
  /// two PCs then moves stock once, not twice.
  static Future<StockMovement?> countDifference(StockPool pool, String medicineId, double delta,
      {String name = '', String reason = 'stock count', String? opKey}) async {
    if (delta == 0 || medicineId.trim().isEmpty) return null;
    await StockLedger.sanitizeNegativesOnce();
    final m = StockMovement(
      opId: opKey == null
          ? StockMovement.newId('cnt')
          : StockMovement.deterministicId('cnt', [pool.key, medicineId, opKey]),
      pool: pool.key,
      medicineId: medicineId.trim(),
      delta: double.parse(delta.toStringAsFixed(4)),
      kind: StockMoveKind.count,
      at: DateTime.now(),
      by: _who,
      ref: reason,
      name: name,
    );
    await StockLedger.record(m);
    return m;
  }

  /// A new batch (new medicine registration / proforma import) with its first stock.
  static Future<void> addBatch(
    StockPool pool,
    String medicineId,
    Map<String, dynamic> details, {
    double initialQty = 0,
    String ref = 'new batch',
    String? opKey,
    String? month,
  }) async {
    await StockSync.saveDetails(pool, medicineId, details);
    if (initialQty > 0) {
      await restock(pool, medicineId, initialQty, ref: ref, opKey: opKey ?? 'initial', month: month);
    }
  }

  /// Name, price, expiry, … — never quantity.
  static Future<void> saveDetails(StockPool pool, String medicineId, Map<String, dynamic> details) =>
      StockSync.saveDetails(pool, medicineId, details);

  /// Hides a batch everywhere (kept for history).
  static Future<void> deleteBatch(StockPool pool, String medicineId) => StockSync.deleteBatch(pool, medicineId);

  // ── Merge two batches of one medicine (user, 2026-12-07) ──────────────────────────────

  /// The expiry the kept batch carries after a merge when the user picked none: the kept
  /// batch's own; the other one's when the kept batch has none; the EARLIER month when the
  /// two differ (safer: nothing is given out after its real expiry). '' when neither has one.
  static String mergedExpiryDefault(Object? fromExpiry, Object? intoExpiry) {
    final f = ExpiryFormat.parseMonth(fromExpiry);
    final i = ExpiryFormat.parseMonth(intoExpiry);
    if (i == null) return f == null ? '' : ExpiryFormat.toStored(f);
    if (f == null) return ExpiryFormat.toStored(i);
    return ExpiryFormat.toStored(f.isBefore(i) ? f : i);
  }

  /// True when the user has to choose the month (both batches have one and they differ).
  static bool mergedExpiryNeedsChoice(Object? fromExpiry, Object? intoExpiry) {
    final f = ExpiryFormat.parseMonth(fromExpiry);
    final i = ExpiryFormat.parseMonth(intoExpiry);
    return f != null && i != null && !ExpiryFormat.sameMonth(f, i);
  }

  static Map<String, dynamic> _asShown(Map<String, dynamic> item) {
    final m = Map<String, dynamic>.from(item);
    if (m['isCustomized'] != true && m['userEdited'] != true) {
      try {
        MasterProformaService.alignStockItemByCode(m);
      } catch (_) {
        // Compared as stored.
      }
    }
    return m;
  }

  /// Merges batch [fromId] INTO batch [intoId] of the same medicine in the same [pool].
  ///
  /// Stock only moves through movements (§4d): one takes everything [fromId] holds now, one
  /// puts the same amount into [intoId]. Both ids come from [mergeId] (a request id, or a
  /// new id for a direct merge), so approving the same request twice, or on two PCs, moves
  /// the stock once. The emptied batch is then marked (`mergedInto`, `mergedAt`, `mergedBy`,
  /// `mergeReason`) and hidden exactly like a batch removed by an approved delete request
  /// ([deleteBatch]): it stays stored with its history. The kept batch keeps its own name,
  /// form, strength and codes. Its expiry becomes [expiry] when that is one of the two
  /// batches' months, else [mergedExpiryDefault].
  ///
  /// Refused (nothing changes) when the batches are not in the same pool, are the same
  /// batch, are missing / removed, or are not the same medicine (name + form + strength).
  static Future<({bool ok, String? error, double moved, bool alreadyMerged, String expiry})> mergeBatches(
    StockPool pool,
    String fromId,
    String intoId, {
    StockPool? intoPool,
    String? mergeId,
    String? by,
    String reason = '',
    Object? expiry,
  }) async {
    ({bool ok, String? error, double moved, bool alreadyMerged, String expiry}) refuse(String why) =>
        (ok: false, error: why, moved: 0.0, alreadyMerged: false, expiry: '');
    fromId = fromId.trim();
    intoId = intoId.trim();
    if (fromId.isEmpty || intoId.isEmpty) return refuse('A batch has no id, so it cannot be merged.');
    if (intoPool != null && intoPool.key != pool.key) {
      return refuse('The two batches are in different stock places. Only batches of the same place can be merged.');
    }
    if (fromId == intoId) return refuse('Pick two different batches.');
    await StockLedger.ensureOpen();
    await StockLedger.sanitizeNegativesOnce();
    final from = StockLedger.item(pool.key, fromId);
    final into = StockLedger.item(pool.key, intoId);
    if (from == null || into == null) {
      return refuse('One of the batches is not in this stock place any more.');
    }
    if (into['deleted'] == true) return refuse('The batch to keep was removed. Nothing was merged.');
    if (from['deleted'] == true) {
      if ((from['mergedInto'] ?? '').toString() == intoId) {
        return (
          ok: true,
          error: null,
          moved: 0.0,
          alreadyMerged: true,
          expiry: ExpiryFormat.storedOrAsWritten(into['expiryDate'] ?? into['expiry']),
        );
      }
      return refuse('That batch was already removed. Nothing was merged.');
    }
    if (StockReader.groupKey(_asShown(from)) != StockReader.groupKey(_asShown(into))) {
      return refuse('These are not the same medicine (name, form and strength must match).');
    }

    final mid = (mergeId ?? '').trim().isEmpty ? StockMovement.newId('mrg') : mergeId!.trim();
    final who = (by ?? '').trim().isEmpty ? _who : by!.trim();
    final outId = StockMovement.deterministicId('mrg', [pool.key, mid, 'out', fromId]);
    final inId = StockMovement.deterministicId('mrg', [pool.key, mid, 'in', intoId]);
    final outKnown = StockLedger.movement(outId);
    final inKnown = StockLedger.movement(inId);
    final shown = StockReader.qty(from);
    // A half-made merge (one movement known) is completed with the SAME amount.
    final amount = outKnown != null
        ? -outKnown.delta
        : inKnown != null
            ? inKnown.delta
            : double.parse((shown > 0 ? shown : 0.0).toStringAsFixed(4));
    final at = DateTime.now();
    final moves = <StockMovement>[
      if (amount > 0 && outKnown == null)
        StockMovement(
          opId: outId,
          pool: pool.key,
          medicineId: fromId,
          delta: -amount,
          kind: StockMoveKind.adjust,
          at: at,
          by: who,
          ref: '${StockMonthBook.mergeRefPrefix}$mid|to|$intoId',
          name: (from['name'] ?? '').toString(),
        ),
      if (amount > 0 && inKnown == null)
        StockMovement(
          opId: inId,
          pool: pool.key,
          medicineId: intoId,
          delta: amount,
          kind: StockMoveKind.adjust,
          at: at,
          by: who,
          ref: '${StockMonthBook.mergeRefPrefix}$mid|from|$fromId',
          name: (into['name'] ?? '').toString(),
        ),
    ];
    final applied = moves.isEmpty ? const <StockMovement>[] : await StockLedger.recordAll(moves);
    final moved = applied.any((m) => m.opId == inId) ? amount : 0.0;

    // Expiry of the kept batch: one of the two months only.
    final fromExp = from['expiryDate'] ?? from['expiry'];
    final intoExp = into['expiryDate'] ?? into['expiry'];
    var keepExpiry = mergedExpiryDefault(fromExp, intoExp);
    final asked = ExpiryFormat.parseMonth(expiry);
    if (asked != null && (ExpiryFormat.sameMonth(asked, fromExp) || ExpiryFormat.sameMonth(asked, intoExp))) {
      keepExpiry = ExpiryFormat.toStored(asked);
    }
    if (keepExpiry.isNotEmpty && !ExpiryFormat.sameMonth(keepExpiry, intoExp)) {
      await StockSync.saveDetails(pool, intoId, {'expiryDate': keepExpiry});
    }

    // Mark, then hide (the details save clears a hidden mark, so the order matters).
    await StockSync.saveDetails(pool, fromId, {
      'mergedInto': intoId,
      'mergedAt': at.toIso8601String(),
      'mergedBy': who,
      'mergeReason': reason,
      'mergeId': mid,
    });
    await StockSync.deleteBatch(pool, fromId);

    await StockLog.record({
      'id': 'log_merge_${StockMovement.deterministicId('m', [pool.key, mid, fromId, intoId])}',
      'action': 'batches_merged',
      'medicineName': (into['name'] ?? from['name'] ?? '').toString(),
      'medicineType': (into['type'] ?? '').toString(),
      'dose': (into['dose'] ?? '').toString(),
      'medicineId': intoId,
      'mergedFromId': fromId,
      'mergedIntoId': intoId,
      'quantityMoved': amount,
      'expiryBefore': ExpiryFormat.storedOrAsWritten(intoExp),
      'expiryDate': keepExpiry,
      'mergedFromExpiry': ExpiryFormat.storedOrAsWritten(fromExp),
      'pool': pool.key,
      'branchId': pool.branch,
      'reason': reason,
      'mergeId': mid,
      'performedByName': who,
    });
    return (ok: true, error: null, moved: moved, alreadyMerged: false, expiry: keepExpiry);
  }

  /// Takes stock for one dispensed token. [lines] are the prescription lines; [days] the
  /// course length. Ids are derived from the token, so dispensing the same token again
  /// (resend, crash, second click) can never take the stock twice.
  ///
  /// Never takes more than a batch holds. Returns the movements made and, per line index,
  /// the units that could not be taken (stock short).
  static Future<({List<StockMovement> moves, Map<int, double> short, Map<String, double> packShort})> dispense({
    required StockPool pool,
    required String serial,
    String entryUid = '',
    required List<Map<String, dynamic>> lines,
    required int days,
    String? cannulaSize,
  }) async {
    // Once per token on this PC: a second dispense of the same token (double click, resend,
    // restart) takes nothing, even if the batches changed in between.
    final claimKey = 'stock_disp|${pool.key}|${serial.trim().toLowerCase()}|${entryUid.trim().toLowerCase()}';
    final flags = await LocalStorageService.ensureBoxOpen('app_flags');
    if (flags.containsKey(claimKey)) {
      return (moves: const <StockMovement>[], short: const <int, double>{}, packShort: const <String, double>{});
    }
    await flags.put(claimKey, DateTime.now().toIso8601String());
    await StockLedger.sanitizeNegativesOnce();

    final groups = StockReader.groups(pool, excludeSerial: serial);
    final moves = <StockMovement>[];
    final short = <int, double>{};
    // Units already taken in this call per batch (two lines of the same medicine).
    final takenHere = <String, double>{};
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      final units = line['_units'] is num ? (line['_units'] as num).toDouble() : StockMath.lineUnits(line, days);
      if (units <= 0) continue;
      // Bought outside / custom lines take no stock (2026-12-04).
      if (!NebulizationKit.isKitLine(line) && !StockReader.lineTakesStock(line)) continue;
      // Nebulization: 0.5 ml Ventolin + 1 ml saline per nebulization, from the bottles.
      if (NebulizationKit.isKitLine(line)) {
        final count = units.ceil();
        final p = NebulizationKit.plan(pool, count, takenHere: takenHere);
        for (final e in p.bottles.entries) {
          if (e.value <= 0) continue;
          takenHere[e.key] = (takenHere[e.key] ?? 0) + e.value;
          moves.add(StockMovement(
            opId: StockMovement.deterministicId('neb', [pool.key, serial, entryUid, i, e.key]),
            pool: pool.key,
            medicineId: e.key,
            delta: -e.value,
            kind: StockMoveKind.dispense,
            at: DateTime.now(),
            by: _who,
            ref: '$serial|L$i',
            name: (p.batches[e.key]?['name'] ?? NebulizationKit.name).toString(),
          ));
        }
        if (p.covered < count) short[i] = (count - p.covered).toDouble();
        continue;
      }
      final g = StockReader.groupForLine(pool, line, within: groups);
      if (g == null) {
        short[i] = units;
        continue;
      }
      var left = units;
      for (final b in g.batches) {
        if (left <= 0) break;
        if (isBatchExpired(b)) continue; // expired stock is never dispensed
        final id = (b['medicineId'] ?? b['id']).toString();
        final have = StockReader.qty(b) - (takenHere[id] ?? 0);
        if (have <= 0) continue;
        final take = left <= have ? left : have;
        takenHere[id] = (takenHere[id] ?? 0) + take;
        left -= take;
        moves.add(StockMovement(
          opId: StockMovement.deterministicId('disp', [pool.key, serial, entryUid, i, id]),
          pool: pool.key,
          medicineId: id,
          delta: -take,
          kind: StockMoveKind.dispense,
          at: DateTime.now(),
          by: _who,
          ref: '$serial|L$i',
          name: (b['name'] ?? line['name'] ?? '').toString(),
        ));
      }
      if (left > 1e-9) short[i] = left;
    }

    // Packaging: one envelope per patient, one empty bottle per syrup medicine. Taken with
    // the same once-per-token ids as the medicines. When the shelf has none the medicines
    // are still given; the shortfall is noted in the month book.
    final packShort = <String, double>{};
    if (moves.isNotEmpty) {
      var syrups = 0;
      for (var i = 0; i < lines.length; i++) {
        final line = lines[i];
        if (!StockMath.isSyrup(line['type']?.toString(), (line['name'] ?? line['formula'])?.toString())) continue;
        final units = line['_units'] is num ? (line['_units'] as num).toDouble() : StockMath.lineUnits(line, days);
        if (units > (short[i] ?? 0)) syrups++; // at least part of it was given
      }
      final all = StockReader.batches(pool);
      Future<void> takePack(String kind, String label, bool Function(Map b) match, double units,
          {bool Function(Map b)? first}) async {
        if (units <= 0) return;
        var batches = all.where(match).toList();
        if (batches.isEmpty) return; // this pool does not track the item
        StockReader.sortFefo(batches);
        // A chosen kind (cannula size) is taken first; the rest stay in first-to-expire
        // order behind it and are used only when the chosen one runs out.
        if (first != null) batches = [...batches.where(first), ...batches.where((b) => !first(b))];
        var left = units;
        for (final b in batches) {
          if (left <= 0) break;
          final id = (b['medicineId'] ?? b['id']).toString();
          final have = StockReader.qty(b) - (takenHere[id] ?? 0);
          if (have <= 0) continue;
          final take = left <= have ? left : have;
          takenHere[id] = (takenHere[id] ?? 0) + take;
          left -= take;
          moves.add(StockMovement(
            opId: StockMovement.deterministicId(kind, [pool.key, serial, entryUid, id]),
            pool: pool.key,
            medicineId: id,
            delta: -take,
            kind: StockMoveKind.dispense,
            at: DateTime.now(),
            by: _who,
            ref: '$serial|$kind',
            name: (b['name'] ?? label).toString(),
          ));
        }
        if (left > 1e-9) {
          packShort[label] = left;
          await StockMonthBook.noteShort(pool.key, label, left);
        }
      }

      await takePack('env', envelopeLabel, isEnvelope, 1);
      await takePack('btl', emptyBottleLabel, isEmptyBottle, syrups.toDouble());

      // Infusions (user, 2026-12-02): each infusion given takes 1 drip set and 1 cannula
      // (an injection takes a syringe instead, chosen on the dispense form). Drip sets /
      // cannulas the doctor already prescribed as their own lines are not taken twice.
      final auto = autoInfusionItems(lines, days, short: short);
      await takePack('dset', dripSetLabel, StockMath.isDripSetItem, auto.dripSets.toDouble());
      // Cannula size (2026-12-08): the dispenser may pick the size; none picked = first to expire.
      final wantSize = (cannulaSize ?? '').trim().toUpperCase();
      await takePack('cann', cannulaLabel, StockMath.isCannulaItem, auto.cannulas.toDouble(),
          first: wantSize.isEmpty ? null : (b) => cannulaSizeOf(b) == wantSize);
    }
    if (moves.isNotEmpty) {
      await StockLedger.recordAll(moves);
      // One log entry per token (LAN only, `cloud: false`: the movements themselves already
      // reach the cloud, so this does not cost Firebase writes per patient).
      final perMedicine = <String, double>{};
      for (final m in moves) {
        perMedicine[m.name] = (perMedicine[m.name] ?? 0) - m.delta;
      }
      await StockLog.record({
        'id': 'log_disp_${pool.key.replaceAll('/', '_')}_${serial.trim()}_${entryUid.trim()}',
        'action': 'dispensed',
        'serial': serial,
        'medicineName': perMedicine.keys.join(', '),
        'items': [
          for (final e in perMedicine.entries) {'name': e.key, 'quantity': e.value},
        ],
        'quantityRemoved': perMedicine.values.fold<double>(0, (a, b) => a + b),
        'pool': pool.key,
        'branchId': pool.branch,
        'cloud': false,
      });
    }
    return (moves: moves, short: short, packShort: packShort);
  }

  // ── Packaging items (stock like any other batch; taken automatically on dispense) ────

  static const String envelopeLabel = 'Medicine Envelope';
  static const String emptyBottleLabel = 'Empty Bottle';
  static const String dripSetLabel = 'Drip Set';
  static const String cannulaLabel = 'Cannula';

  static final RegExp _gauge = RegExp(r'(\d{2})\s*(?:g\b|gauge)', caseSensitive: false);
  static final RegExp _bareGauge = RegExp(r'(?<!\d)(1[4-9]|2[0-6])(?!\d)');

  /// Size of a cannula batch as written on it ("22G"), read from its strength, else its
  /// name. '' when no size is written.
  static String cannulaSizeOf(Map b) {
    final dose = (b['dose'] ?? b['strength'] ?? '').toString();
    final name = (b['name'] ?? b['formula'] ?? '').toString();
    // "22G", "22 gauge", or a bare gauge number (14–26) such as 'Cannula 20"'.
    final m = _gauge.firstMatch(dose) ?? _gauge.firstMatch(name) ?? _bareGauge.firstMatch(dose) ?? _bareGauge.firstMatch(name);
    if (m != null) return '${m.group(1)}G';
    final plain = dose.trim().toUpperCase();
    return (plain.isEmpty || plain == 'STANDARD' || plain == '-' || plain == '—') ? '' : plain;
  }

  /// Cannula sizes this pool has on the shelf now (quantity above 0), smallest number
  /// first. Batches with no size written are listed under ''.
  static List<({String size, double qty})> cannulaSizesInStock(StockPool pool) {
    final bySize = <String, double>{};
    for (final b in StockReader.batches(pool)) {
      if (!StockMath.isCannulaItem(b)) continue;
      final q = StockReader.qty(b);
      if (q <= 0) continue;
      final s = cannulaSizeOf(b);
      bySize[s] = (bySize[s] ?? 0) + q;
    }
    final out = [for (final e in bySize.entries) (size: e.key, qty: e.value)];
    out.sort((a, b) => a.size.compareTo(b.size));
    return out;
  }

  /// Drip sets and cannulas taken automatically for the infusions on [lines]: one of each per
  /// infusion given (units not short), less the ones prescribed as their own lines.
  static ({int dripSets, int cannulas}) autoInfusionItems(
    List<Map<String, dynamic>> lines,
    int days, {
    Map<int, double> short = const {},
  }) {
    var infusions = 0.0, setsPrescribed = 0.0, cannulasPrescribed = 0.0;
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      final units = line['_units'] is num ? (line['_units'] as num).toDouble() : StockMath.lineUnits(line, days);
      if (units <= 0) continue;
      if (StockMath.isDripSetItem(line)) {
        setsPrescribed += units;
      } else if (StockMath.isCannulaItem(line)) {
        cannulasPrescribed += units;
      } else if (StockMath.isInfusion(line['type']?.toString(), (line['name'] ?? line['formula'])?.toString())) {
        final given = units - (short[i] ?? 0);
        if (given > 0) infusions += given;
      }
    }
    int left(double prescribed) {
      final v = (infusions - prescribed).ceil();
      return v < 0 ? 0 : v;
    }

    return (dripSets: left(setsPrescribed), cannulas: left(cannulasPrescribed));
  }

  static String _packName(Map b) => (b['name'] ?? b['formula'] ?? '').toString().toLowerCase();

  static bool isEnvelope(Map b) {
    final n = _packName(b);
    return n.contains('envelope') || n.contains('lifafa');
  }

  static bool isEmptyBottle(Map b) {
    final n = _packName(b);
    return n.contains('bottle') && n.contains('empty');
  }

  static bool isPackaging(Map b) => isEnvelope(b) || isEmptyBottle(b);
}
