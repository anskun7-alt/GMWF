// lib/services/stock/inventory_entry_checks.dart
//
// Checks that keep wrong and double stock entries visible (user, 2026-12-03). Display and
// warnings only: nothing here changes a quantity, a batch or a movement.
//
//   • one key per medicine (name + form + strength) and one per expiry MONTH, so "500 mg" /
//     "500mg" and "06-2029" / "2029-06-01" are the same thing on the screen;
//   • the inventory order: by name, and the same medicine always together;
//   • marks for rows that need a look (entered twice, empty batch);
//   • "this was already added a moment ago" before stock is added again.

import 'expiry_format.dart';
import 'expiry_rules.dart';

class InventoryEntryChecks {
  InventoryEntryChecks._();

  static String _squash(Object? v) => (v ?? '').toString().toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim();

  /// "500 mg" and "500mg" are one strength; "Standard" / "—" are no strength.
  static String doseKey(Object? v) {
    final d = (v ?? '').toString().toLowerCase().replaceAll(RegExp(r'\s+'), '');
    return (d == 'standard' || d == '—' || d == '-') ? '' : d;
  }

  /// The same medicine in the same form and strength.
  static String medicineKey(Map row) => '${_squash(row['name'])}|${_squash(row['type'])}|${doseKey(row['dose'])}';

  /// "yyyy-MM" of an expiry written in any of the stored ways, or the trimmed text when it
  /// cannot be read (so two unreadable but identical texts still match), or '' for none.
  static String expiryMonthKey(Object? raw) {
    final s = (raw ?? '').toString().trim();
    if (s.isEmpty || s == 'null') return '';
    final m = parseExpiryMonth(s);
    if (m == null) return s.toLowerCase();
    return '${m.year.toString().padLeft(4, '0')}-${m.month.toString().padLeft(2, '0')}';
  }

  static num _qty(Map row) {
    final q = row['quantity'];
    return q is num ? q : num.tryParse(q?.toString() ?? '') ?? 0;
  }

  /// Order of the inventory list. Ties always fall back to name → form → strength → expiry,
  /// so batches of one medicine sit together whatever column is sorted.
  static int compareRows(Map a, Map b, String field, {bool ascending = true}) {
    int byName() => _squash(a['name']).compareTo(_squash(b['name']));
    int byExpiry() => expiryMonthKey(a['expiryDate']).compareTo(expiryMonthKey(b['expiryDate']));
    final first = switch (field) {
      'name' => byName(),
      'formula' => _squash(a['formula']).compareTo(_squash(b['formula'])),
      'dose' => doseKey(a['dose']).compareTo(doseKey(b['dose'])),
      'quantity' => _qty(a).compareTo(_qty(b)),
      'price' => ((a['price'] as num?) ?? 0).compareTo((b['price'] as num?) ?? 0),
      'expiry' => _expirySort(a).compareTo(_expirySort(b)),
      _ => 0,
    };
    if (first != 0) return ascending ? first : -first;
    // Tie-breakers are always ascending: the group order stays the same in both directions.
    for (final c in [
      byName,
      () => _squash(a['type']).compareTo(_squash(b['type'])),
      () => doseKey(a['dose']).compareTo(doseKey(b['dose'])),
      byExpiry,
      () => (a['batchKey'] ?? '').toString().compareTo((b['batchKey'] ?? '').toString()),
    ]) {
      final r = c();
      if (r != 0) return r;
    }
    return 0;
  }

  /// No expiry sorts last.
  static String _expirySort(Map row) {
    final k = expiryMonthKey(row['expiryDate']);
    return k.isEmpty ? '9999-99' : k;
  }

  /// Marks rows that need a look, in place:
  ///   `_batchCount`  rows of this same medicine in the list (in the same place);
  ///   `_emptyBatch`  this row holds 0 while another batch of the medicine has stock;
  ///   `_twice`       two or more stock records with the same medicine AND expiry month are
  ///                  behind this one row (it was entered as a new batch more than once).
  /// [merged] = the "merge by formula" view, where one row is many batches on purpose.
  static void markRows(List<Map<String, dynamic>> rows, {bool merged = false}) {
    final byMed = <String, List<Map<String, dynamic>>>{};
    for (final r in rows) {
      final scope = '${r['pool'] ?? ''}|${_squash(r['campId'])}';
      byMed.putIfAbsent('${medicineKey(r)}|$scope', () => []).add(r);
    }
    for (final list in byMed.values) {
      final anyStock = list.any((r) => _qty(r) > 0);
      for (final r in list) {
        r['_batchCount'] = list.length;
        r['_emptyBatch'] = !merged && list.length > 1 && _qty(r) <= 0 && anyStock;
        r['_twice'] = !merged && ((r['_mergedCount'] as int?) ?? 1) > 1;
        r['_noExpiry'] = !merged && hasNoExpiry(r['expiryDate'] ?? r['expiry']);
      }
    }
  }

  /// One row per medicine (user, 2026-12-10: "display the names in stock merged only with an
  /// option to see how many batches"). [rows] are the per-expiry rows after [markRows]. Rows
  /// of the same medicine (name + form + strength) in the same place are joined into ONE row:
  ///   quantity      all batches added together;
  ///   expiryDate    the first expiry month that still has stock (else the first one);
  ///   barcode       the medicine's barcode (one medicine = one barcode, so it stays right
  ///                 when the dispenser sees barcodes instead of names);
  ///   `_rowsBehind` the per-expiry rows it stands for (the batches window opens these);
  ///   `_batchCount` how many batches; `_checkCount` how many of them need a look.
  /// A medicine with one row is passed on unchanged. Display only: nothing stored changes,
  /// and a joined row is never edited as one batch.
  static List<Map<String, dynamic>> perMedicine(List<Map<String, dynamic>> rows) {
    final groups = <String, List<Map<String, dynamic>>>{};
    for (final r in rows) {
      final scope = '${r['pool'] ?? ''}|${_squash(r['campId'])}';
      groups.putIfAbsent('${medicineKey(r)}|$scope', () => []).add(r);
    }
    final out = <Map<String, dynamic>>[];
    for (final e in groups.entries) {
      final list = e.value;
      if (list.length == 1) {
        out.add(list.first);
        continue;
      }
      list.sort((a, b) => _expirySort(a).compareTo(_expirySort(b)));
      final first = list.first;
      final stocked = list.where((r) => _qty(r) > 0).toList();
      final shownExpiry = (stocked.isNotEmpty ? stocked.first : first)['expiryDate'];
      final months = {for (final r in list) expiryMonthKey(r['expiryDate'])};
      String firstText(String key) {
        for (final r in list) {
          final v = (r[key] ?? '').toString().trim();
          if (v.isNotEmpty) return v;
        }
        return '';
      }

      num total = 0;
      var records = 0;
      final ids = <String>[];
      final pools = <String>[];
      for (final r in list) {
        total += _qty(r);
        records += (r['_mergedCount'] as int?) ?? 1;
        ids.addAll(List<String>.from(r['_docIds'] as List? ?? const []));
        pools.addAll(List<String>.from(r['_docPools'] as List? ?? const []));
      }
      out.add({
        ...first,
        'quantity': total is int ? total : total.round(),
        'expiryDate': shownExpiry,
        'hasMultipleExpiries': months.length > 1,
        'barcode': firstText('barcode'),
        'code': firstText('code'),
        'itemCode': firstText('itemCode'),
        if (firstText('packBarcode').isNotEmpty) 'packBarcode': firstText('packBarcode'),
        'batchKey': 'med|${e.key}',
        '_docIds': ids,
        '_docPools': pools,
        '_mergedCount': records,
        '_perMedicine': true,
        '_rowsBehind': list,
        '_batchCount': list.length,
        '_checkCount': list.where(needsLook).length,
        '_twice': false,
        '_emptyBatch': false,
        '_noExpiry': false,
      });
    }
    return out;
  }

  /// A batch with no readable expiry month (empty, or text that is not a date). Every batch
  /// must get one (user, 2026-12-07): add it, merge the batch into a dated one, or ask to
  /// remove it.
  static bool hasNoExpiry(Object? raw) {
    return ExpiryFormat.parseMonth(raw) == null;
  }

  static bool needsLook(Map row) =>
      row['_emptyBatch'] == true || row['_twice'] == true || row['_noExpiry'] == true;

  /// New stock may only open a NEW batch with an expiry month. A top-up into an existing
  /// batch needs no new one. Returns the note to show, or null when the add may go ahead.
  static String? newBatchExpiryError(Object? expiry, {required bool opensNewBatch}) {
    if (!opensNewBatch) return null;
    return hasNoExpiry(expiry) ? 'Choose the expiry month first. A new batch cannot be added without one.' : null;
  }

  /// The batch an "expiry only" save (expiry chosen, no quantity) may change, out of the
  /// live [batches] of one medicine in one pool: the single batch that has no expiry yet,
  /// else the only batch. Null when the app cannot tell which one is meant (several dated
  /// batches, or none) — it used to change whichever batch it met first.
  static T? expiryOnlyTarget<T extends Map>(List<T> batches) {
    final undated = batches.where((b) => hasNoExpiry(b['expiryDate'])).toList();
    if (undated.length == 1) return undated.first;
    if (batches.length == 1) return batches.first;
    return null;
  }

  /// Note for an "expiry only" row whose medicine has [batchCount] batches, [undatedCount]
  /// of them without an expiry. Null when the save can go ahead.
  static String? expiryOnlyError({required int batchCount, required int undatedCount}) {
    if (batchCount == 0) return 'No batch here yet: enter a quantity too.';
    if (undatedCount == 1 || batchCount == 1) return null;
    return 'This medicine has $batchCount batches. Enter a quantity, or correct the expiry in Med Inventory.';
  }

  /// Moves the rows for which [isNeb] is true together, to where the word "Nebulization"
  /// belongs in a list sorted by name (user: it stays under N, whatever the products inside
  /// are called). [rows] must already be sorted by name in the [ascending] direction.
  static List<Map<String, dynamic>> placeNebulization(
    List<Map<String, dynamic>> rows,
    bool Function(Map<String, dynamic>) isNeb, {
    bool ascending = true,
  }) {
    final kids = rows.where(isNeb).toList();
    if (kids.isEmpty) return rows;
    final rest = rows.where((r) => !isNeb(r)).toList();
    var at = rest.length;
    for (var i = 0; i < rest.length; i++) {
      final c = _squash(rest[i]['name']).compareTo('nebulization');
      if (ascending ? c > 0 : c < 0) {
        at = i;
        break;
      }
    }
    return [...rest.take(at), ...kids, ...rest.skip(at)];
  }

  /// A stock addition already written for the same medicine, quantity and expiry month in
  /// the same place within [within] — most likely the same delivery typed twice. [logs] are
  /// the activity-log entries of this PC (LocalStorageService.getLocalInventoryLogs).
  static Map<String, dynamic>? recentSameAdd(
    Iterable<Map<String, dynamic>> logs, {
    required String name,
    required String type,
    required String dose,
    required num qty,
    required String expiry,
    String camp = '',
    Duration within = const Duration(hours: 12),
    DateTime? now,
  }) {
    if (qty <= 0) return null;
    final n = now ?? DateTime.now();
    final wantMed = medicineKey({'name': name, 'type': type, 'dose': dose});
    final wantExp = expiryMonthKey(expiry);
    final wantCamp = _campKey(camp);
    Map<String, dynamic>? best;
    DateTime? bestAt;
    for (final e in logs) {
      final action = (e['action'] ?? '').toString().toLowerCase();
      if (!action.startsWith('add')) continue;
      final added = e['quantityAdded'];
      final q = added is num ? added : num.tryParse(added?.toString() ?? '') ?? 0;
      if (q != qty) continue;
      final med = medicineKey({
        'name': e['medicineName'] ?? e['name'],
        'type': e['medicineType'] ?? e['type'],
        'dose': e['medicineDose'] ?? e['dose'],
      });
      if (med != wantMed) continue;
      if (expiryMonthKey(e['expiryDate']) != wantExp) continue;
      if (_campKey(e['campId'] ?? e['dispensaryId']) != wantCamp) continue;
      final at = DateTime.tryParse((e['createdAt'] ?? e['timestamp'] ?? '').toString())?.toLocal();
      if (at == null || at.isAfter(n.add(const Duration(minutes: 5))) || n.difference(at) > within) continue;
      if (bestAt == null || at.isAfter(bestAt)) {
        best = e;
        bestAt = at;
      }
    }
    return best;
  }

  static String _campKey(Object? v) {
    final c = _squash(v);
    return (c == 'all' || c == 'null') ? '' : c;
  }
}
