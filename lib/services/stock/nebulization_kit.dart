// lib/services/stock/nebulization_kit.dart
//
// Nebulization as one prescribable item (user, 2026-12-02).
//
// The dispensar stocks the MATERIALS, each with type "Nebulization", counted in DOSES:
//   • Ventolin (salbutamol), in doses of 0.5 ml (proforma 702);
//   • Normal saline for nebulization, in doses of 1 ml (proforma 703).
// The dispensar works out the number of doses (a 20 ml Ventolin bottle = 40) and enters that.
// The doctor prescribes "Nebulization" (a quantity: how many). One nebulization takes one
// dose of each, earliest expiry first.
//
// Example: 40 Ventolin doses + 100 saline doses = min(40, 100) = 40 nebulizations available.

import 'expiry_rules.dart';
import 'stock_pool.dart';
import 'stock_reader.dart';

class NebulizationKit {
  NebulizationKit._();

  /// The id a prescription line carries (instead of a batch id).
  static const String id = 'kit_nebulization';
  static const String name = 'Nebulization';
  static const String type = 'Nebulization';

  /// ml of each material used for ONE nebulization.
  static const double ventolinMlPerUse = 0.5;
  static const double salineMlPerUse = 1.0;

  static String _s(Object? v) => (v ?? '').toString().toLowerCase();

  /// A prescription line for the kit.
  static bool isKitLine(Map line) {
    final inv = (line['inventoryId'] ?? line['medicineId'] ?? '').toString().trim();
    if (inv == id) return true;
    return line['kit'] == 'nebulization';
  }

  /// A stock batch that is a nebulization material (type "Nebulization").
  static bool isMaterial(Map b) => _s(b['type'] ?? b['dosageForm'] ?? b['form']).contains('nebul');

  static String _text(Map b) => '${_s(b['name'])} ${_s(b['formula'])} ${_s(b['brand'])}';

  static bool isVentolin(Map b) =>
      isMaterial(b) && RegExp(r'(ventolin|salbutamol|albuterol|asthalin)').hasMatch(_text(b));

  static bool isSaline(Map b) =>
      isMaterial(b) && RegExp(r'(saline|sodium\s*chloride|nacl|\bn/?s\b)').hasMatch(_text(b));

  /// ml in one stock unit of [b]. Stock is counted in DOSES (user, 2026-12-02): the dispensar
  /// works out how many 0.5 ml Ventolin doses and 1 ml saline doses there are and enters
  /// that number, so one unit is always exactly one nebulization's share. The app does no
  /// bottle arithmetic.
  static double bottleMl(Map b) => isSaline(b) ? salineMlPerUse : ventolinMlPerUse;

  /// Usable (not expired) batches of one material, earliest expiry first.
  static List<Map<String, dynamic>> _batches(StockPool pool, bool Function(Map) match) {
    final list = StockReader.batches(pool).where((b) => match(b) && !isBatchExpired(b)).toList();
    StockReader.sortFefo(list);
    return list;
  }

  static double _ml(List<Map<String, dynamic>> batches) {
    var ml = 0.0;
    for (final b in batches) {
      final q = StockReader.qty(b);
      if (q > 0) ml += q * bottleMl(b);
    }
    return ml;
  }

  /// Nebulizations the shelf can give now (no reservations taken off).
  static int onShelf(StockPool pool) {
    final v = _ml(_batches(pool, isVentolin)) / ventolinMlPerUse;
    final s = _ml(_batches(pool, isSaline)) / salineMlPerUse;
    final n = (v < s ? v : s);
    return n <= 0 ? 0 : (n + 1e-9).floor();
  }

  /// True when this pool stocks any nebulization material at all (else the doctor does not
  /// see the item).
  static bool stocked(StockPool pool) => StockReader.batches(pool).any((b) => isVentolin(b) || isSaline(b));

  /// Why no nebulization can be given now (shown to the doctor instead of a bare 0), or null
  /// when at least one can. Both materials must be stocked with type "Nebulization".
  static String? missing(StockPool pool) {
    final v = _ml(_batches(pool, isVentolin)), s = _ml(_batches(pool, isSaline));
    if (v >= ventolinMlPerUse && s >= salineMlPerUse) return null;
    if (v < ventolinMlPerUse && s < salineMlPerUse) return 'No Ventolin or saline (type Nebulization) in stock';
    return v < ventolinMlPerUse
        ? 'No Ventolin (type Nebulization) in stock'
        : 'No saline (type Nebulization) in stock';
  }

  /// What is on the shelf of each material, for the doctor's item and the inventory bar:
  /// bottles and ml of Ventolin and saline, how many nebulizations that gives, and one line
  /// of text ("Ventolin 1 bottle (20 ml) · Saline none in stock").
  static ({double ventolinBottles, double ventolinMl, double salineBottles, double salineMl, int count, String line})
      summary(StockPool pool) {
    double bottles(List<Map<String, dynamic>> l) =>
        l.fold(0.0, (s, b) => s + (StockReader.qty(b) > 0 ? StockReader.qty(b) : 0));
    final v = _batches(pool, isVentolin), s = _batches(pool, isSaline);
    final vb = bottles(v), sb = bottles(s), vMl = _ml(v), sMl = _ml(s);
    String part(String label, double b, double per) => b <= 0
        ? '$label none in stock'
        : '$label ${_fmt(double.parse(b.toStringAsFixed(2)))} × ${_fmt(per)} ml';
    return (
      ventolinBottles: vb,
      ventolinMl: vMl,
      salineBottles: sb,
      salineMl: sMl,
      count: onShelf(pool),
      line: '${part('Ventolin', vb, ventolinMlPerUse)} · ${part('Saline', sb, salineMlPerUse)}',
    );
  }

  /// The kit as one stock group, so every stock check (doctor, edit dialog, dispensar) works
  /// with it like any medicine. Its single "batch" is not a real record: never write to it.
  static StockGroup? group(StockPool pool, {String? excludeSerial, bool withReserved = true}) {
    if (!stocked(pool)) return null;
    final shelf = onShelf(pool).toDouble();
    final reserved =
        withReserved ? (StockReader.reservedByMedicine(pool, excludeSerial: excludeSerial)[id] ?? 0.0) : 0.0;
    // Under the name the doctor sees what is on the shelf of each material.
    // (A display field only: 'formula' is saved on the prescription and stays as it is.)
    final r = row(pool, shelf)..['kitStock'] = summary(pool).line;
    final why = missing(pool);
    if (why != null) r['kitMissing'] = why;
    return StockGroup(
      key: 'kit|nebulization',
      pool: pool.key,
      batches: [r],
      onShelf: shelf,
      reserved: reserved,
    );
  }

  /// The row screens show / prescription lines link to.
  static Map<String, dynamic> row(StockPool pool, num quantity) => {
        'id': id,
        'medicineId': id,
        'name': name,
        'formula': 'Ventolin ${_fmt(ventolinMlPerUse)} ml + Saline ${_fmt(salineMlPerUse)} ml',
        'type': type,
        'dose': '',
        'quantity': quantity,
        'kit': 'nebulization',
        'pool': pool.key,
      };

  static String _fmt(double v) => v == v.roundToDouble() ? v.toInt().toString() : v.toString();

  /// Plans the materials for [count] nebulizations: batch → bottles to take (a fraction).
  /// [takenHere] (batch id → bottles already taken in this dispense) is respected.
  /// Returns the plan and how many nebulizations it fully covers.
  static ({Map<String, double> bottles, Map<String, Map<String, dynamic>> batches, int covered}) plan(
    StockPool pool,
    int count, {
    Map<String, double> takenHere = const {},
  }) {
    final bottles = <String, double>{};
    final byId = <String, Map<String, dynamic>>{};
    double takeMl(bool Function(Map) match, double needMl) {
      var left = needMl;
      for (final b in _batches(pool, match)) {
        if (left <= 1e-9) break;
        final bid = (b['medicineId'] ?? b['id']).toString();
        final per = bottleMl(b);
        final haveMl = (StockReader.qty(b) - (takenHere[bid] ?? 0)) * per;
        if (haveMl <= 1e-9) continue;
        final ml = left <= haveMl ? left : haveMl;
        bottles[bid] = (bottles[bid] ?? 0) + double.parse((ml / per).toStringAsFixed(6));
        byId[bid] = b;
        left -= ml;
      }
      return needMl - (left < 0 ? 0 : left);
    }

    if (count <= 0) return (bottles: bottles, batches: byId, covered: 0);
    final vMl = takeMl(isVentolin, count * ventolinMlPerUse);
    final sMl = takeMl(isSaline, count * salineMlPerUse);
    final v = vMl / ventolinMlPerUse, s = sMl / salineMlPerUse;
    final covered = ((v < s ? v : s) + 1e-9).floor();
    return (bottles: bottles, batches: byId, covered: covered);
  }
}
