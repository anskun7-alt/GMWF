// lib/services/stock/stock_reader.dart
//
// The ONLY way screens read stock. Doctor panel, prescription edit, templates, dispensar
// table, Update Stock, ledger and the dispense itself all call this, so they all count the
// same records the same way:
//   • strictly one pool (branch, or branch + camp) — no "fall back to the whole branch";
//   • batches of the same medicine (name/formula + form + strength) are ADDED together;
//   • FEFO: earliest expiry first, expired batches last;
//   • available = on shelf − reserved (today's saved prescriptions not yet dispensed).

import 'package:hive_flutter/hive_flutter.dart';

import '../../pages/dispensary/dispensar/patient_form_helper.dart';
import '../../utils/perf_trace.dart';
import '../camp_session_service.dart';
import '../local_storage_service.dart';
import '../master_proforma_service.dart';
import 'expiry_rules.dart';
import 'nebulization_kit.dart';
import 'stock_ledger.dart';
import 'stock_pool.dart';
import '../../utils/quiet_log.dart';

/// Units a prescription line takes from the shelf. Used by the dispense AND by the doctor's
/// reservation, so what the doctor holds back is exactly what the dispensar will take.
class StockMath {
  StockMath._();

  static bool isSyrup(String? type, String? name) {
    final t = (type ?? '').toLowerCase();
    final n = (name ?? '').toLowerCase();
    return t.contains('syrup') || t.contains('syp') || t.contains('susp') || n.contains('syrup') || n.contains('syp');
  }

  static bool isInjectable(String? type, String? name) {
    final t = (type ?? '').toLowerCase().trim();
    if (t.contains('syringe') || t.contains('nebulization')) return true;
    return PatientFormHelper.isInjectablePrescription(t, name ?? '');
  }

  /// An infusion / drip (IV fluid bag), as opposed to an injection (user, 2026-12-02: they
  /// are separate at dispense — an injection takes a syringe, an infusion a drip set and a
  /// cannula). Drip sets, cannulas and nebulization materials are not infusions.
  static bool isInfusion(String? type, String? name) {
    final t = (type ?? '').toLowerCase().trim();
    final n = (name ?? '').toLowerCase().trim();
    if (t.contains('set') || t.contains('cannula') || t.contains('nebul') || t.contains('syringe') || t.contains('needle')) {
      return false;
    }
    if (t.contains('infusion') || t.contains('drip') || t == 'inf' || t == 'inf.') return true;
    if (t.isNotEmpty) return false; // Injection, Tablet, … : the type decides
    if (n.contains('drip set') || n.contains('cannula')) return false;
    return n.contains('infusion') || RegExp(r'(^|[^a-z])drip([^a-z]|$)').hasMatch(n) ||
        PatientFormHelper.infusionNamePattern.hasMatch(n);
  }

  /// An injection that needs a syringe: injectable, but not an infusion.
  static bool isInjectionNotInfusion(String? type, String? name) =>
      isInjectable(type, name) &&
      !isInfusion(type, name) &&
      !(type ?? '').toLowerCase().contains('nebul') &&
      !(type ?? '').toLowerCase().contains('syringe');

  static bool isDripSetItem(Map b) {
    final t = (b['type'] ?? b['dosageForm'] ?? '').toString().toLowerCase();
    final n = (b['name'] ?? b['formula'] ?? '').toString().toLowerCase();
    return t.contains('drip set') || RegExp(r'(drip\s*set|i\.?v\.?\s*set|infusion\s*set|giving\s*set)').hasMatch(n);
  }

  static bool isCannulaItem(Map b) {
    final t = (b['type'] ?? b['dosageForm'] ?? '').toString().toLowerCase();
    final n = (b['name'] ?? b['formula'] ?? '').toString().toLowerCase();
    return t.contains('cannula') || n.contains('cannula') || n.contains('branula') || n.contains('venflon');
  }

  /// One-time quantity items: injections, drips, consumables ("Others" such as alcohol
  /// swabs), first aid (plasters), dressings, topicals. Never multiplied by the days.
  static bool isQuantityOnly(String? type, String? name) => PatientFormHelper.isQuantityOnlyItem(type, name);

  /// Units per day (oral) or for the whole line (one-time items):
  ///  • one-time items: the prescribed quantity;
  ///  • syrups: 1 bottle per day of the course (user rule 2026-11-21: 2 days = 2 bottles —
  ///    it used to be "1 bottle whatever the days", which the dispense screen contradicted);
  ///  • other oral medicines: the sum of the timing slots ("1+0+1" = 2) or the stored
  ///    per-day quantity.
  static int perDay(Map line) {
    final type = line['type']?.toString();
    final name = (line['name'] ?? line['formula'])?.toString();
    final raw = line['quantity'] ?? line['qty'] ?? 1;
    final stored = raw is num ? raw.toInt() : (int.tryParse(raw.toString()) ?? 1);
    if (isQuantityOnly(type, name)) return stored > 0 ? stored : 1;
    if (isSyrup(type, name)) return 1;
    final timing = (line['timing'] ?? '').toString().trim();
    if (timing.isNotEmpty) {
      final t = PatientFormHelper.totalPerDay(timing);
      if (t > 0) return t;
    }
    return stored > 0 ? stored : 1;
  }

  /// Units for the whole prescription line. THE one rule: the doctor's reservation and
  /// stock check, the dispensar's stock check, labels and the dispense all call this.
  static double lineUnits(Map line, int days) {
    final type = line['type']?.toString();
    final name = (line['name'] ?? line['formula'])?.toString();
    final p = perDay(line).toDouble();
    if (isQuantityOnly(type, name)) return p;
    return p * (days < 1 ? 1 : days);
  }
}

/// One medicine as a screen shows it: all batches of it in the pool added together.
class StockGroup {
  final String key; // name|type|dose
  final String pool;
  final List<Map<String, dynamic>> batches; // FEFO order
  /// Usable units (expired batches left out).
  final double onShelf;
  final double reserved;

  /// Units still in expired batches (not usable; shown so nobody thinks they vanished).
  final double expiredOnShelf;

  StockGroup({
    required this.key,
    required this.pool,
    required this.batches,
    required this.onShelf,
    required this.reserved,
    this.expiredOnShelf = 0,
  });

  double get available => (onShelf - reserved) < 0 ? 0 : onShelf - reserved;
  bool get inStock => available > 0;
  List<String> get batchIds => [for (final b in batches) (b['medicineId'] ?? b['id']).toString()];

  /// First batch that still has stock (else the first batch): its id is what a
  /// prescription line links to.
  Map<String, dynamic> get primary => batches.firstWhere(
        (b) => StockReader.qty(b) > 0 && !isBatchExpired(b),
        orElse: () => batches.first,
      );
}

class StockReader {
  StockReader._();

  static double qty(Map b) {
    final q = b['quantity'];
    return q is num ? q.toDouble() : double.tryParse(q?.toString() ?? '') ?? 0.0;
  }

  static String _clean(Object? v) => MasterProformaService.cleanBrandToFormula((v ?? '').toString())
      .toLowerCase()
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  // "Standard" is not a dose (removed 2026-12-02): it groups with no dose.
  static String _cleanDose(Object? v) {
    final d = (v ?? '').toString().toLowerCase().replaceAll(RegExp(r'\s+'), '');
    return d == 'standard' ? '' : d;
  }

  static String _type(Map b) => (b['type'] ?? b['dosageForm'] ?? b['form'] ?? '').toString().toLowerCase().trim();

  /// Grouping key: the same medicine in the same form and strength.
  static String groupKey(Map b) {
    final isCustom = b['isCustomized'] == true || b['userEdited'] == true;
    final rawName = (b['name'] ?? b['formula'] ?? '').toString();
    final name = isCustom ? rawName.toLowerCase().trim() : _clean(rawName);
    return '$name|${_type(b)}|${_cleanDose(b['dose'] ?? b['dosage'])}';
  }

  /// One spelling per form: "tab" = tablet, "syp" = syrup, "syr" = syringe, …
  static String canonicalForm(Object? v) {
    final t = (v ?? '').toString().toLowerCase().replaceAll(RegExp(r'[^a-z]'), '');
    if (t.isEmpty) return '';
    if (t.startsWith('tab')) return 'tablet';
    if (t.startsWith('cap')) return 'capsule';
    if (t == 'syp' || t.startsWith('syrup')) return 'syrup';
    if (t == 'syr' || t.startsWith('syring')) return 'syringe';
    if (t.startsWith('inj')) return 'injection';
    if (t.startsWith('inf') || t.startsWith('drip')) return 'infusion';
    if (t.startsWith('susp')) return 'suspension';
    if (t.startsWith('drop')) return 'drops';
    return t;
  }

  /// True unless the line's form or strength is known AND differs from the group's.
  static bool lineFitsGroup(Map line, StockGroup g) {
    final parts = g.key.split('|');
    if (parts.length < 3) return true;
    final lf = canonicalForm(line['type'] ?? line['dosageForm'] ?? line['form']);
    final gf = canonicalForm(parts[parts.length - 2]);
    if (lf.isNotEmpty && gf.isNotEmpty && lf != gf) return false;
    final ld = _cleanDose(line['dose']);
    final gd = parts.last;
    if (ld.isNotEmpty && gd.isNotEmpty && ld != gd) return false;
    return true;
  }

  /// Lines whose prescribed form / strength is not what the batch they point at holds.
  /// The dispenser is warned; [StockActions.dispense] then takes only an exact match.
  static List<int> mismatchedLines(StockPool pool, List<Map> lines, {List<StockGroup>? within}) {
    final all = within ?? groups(pool);
    final out = <int>[];
    for (var i = 0; i < lines.length; i++) {
      final id = (lines[i]['inventoryId'] ?? lines[i]['medicineId'] ?? '').toString().trim();
      if (id.isEmpty) continue;
      for (final g in all) {
        if (g.batchIds.contains(id)) {
          if (!lineFitsGroup(lines[i], g)) out.add(i);
          break;
        }
      }
    }
    return out;
  }

  /// False for lines that never take stock: bought outside / out of stock when prescribed,
  /// and custom lines typed by the doctor (no inventory id and no catalogue code).
  static bool lineTakesStock(Map line) {
    bool yes(Object? v) => v == true || v?.toString().toLowerCase() == 'true';
    if (yes(line['isExternal']) || yes(line['outOfStock']) || yes(line['buyOutside']) || yes(line['isCustom'])) {
      return false;
    }
    String s(Object? v) {
      final t = (v ?? '').toString().trim().toLowerCase();
      return (t == 'null' || t == 'undefined' || t == '0') ? '' : t;
    }
    final hasId = s(line['inventoryId'] ?? line['medicineId']).isNotEmpty;
    final hasCode = s(line['code'] ?? line['itemCode']).isNotEmpty || s(line['barcode'] ?? line['rollNo']).isNotEmpty;
    return hasId || hasCode;
  }

  static bool hasUsableName(Map b) {
    final n = (b['name'] ?? b['formula'] ?? '').toString().trim().toLowerCase();
    return n.isNotEmpty && n != 'null' && n != 'unknown';
  }

  /// True when [b] belongs to the official Master Proforma catalogue (carries or resolves
  /// to an official 3-digit proforma barcode and is not a custom non-proforma entry).
  static bool isProformaBatch(Map<String, dynamic> b, {Set<String>? officialBarcodes}) {
    try {
      return MasterProformaService.resolveOfficialBarcodeForStockItem(
            b,
            officialBarcodes: officialBarcodes,
          ) !=
          null;
    } catch (_) {
      return false;
    }
  }

  /// Batches of one pool (named, not deleted, and—for live views—valid proforma stock).
  ///
  /// A batch that carries a Master Proforma CODE is read with that catalogue entry's name,
  /// form, dose and barcode. Before, only the Inventory screen corrected batches: one saved
  /// with the wrong form (e.g. the 2 cc paracetamol injection, code MED-PARA-INJ, saved as
  /// "Infusion 100 ml") showed as an Injection in Inventory and as an Infusion on the doctor's
  /// panel, and the two spellings were two separate medicines there, so a dispense lowered one
  /// and the other kept showing the old quantity. Matching is by code only, never by name.
  /// [includeDeleted]: reports also read deleted batches, so the units they held and their
  /// history stay in the figures (stock audit, 2026-12-11).
  static List<Map<String, dynamic>> batches(StockPool pool, {bool includeDeleted = false}) {
    final out = <Map<String, dynamic>>[];
    Set<String>? officialBarcodes;
    if (!includeDeleted) {
      try {
        officialBarcodes = MasterProformaService.getOfficialBarcodes();
      } catch (e, st) {
        logQuiet(e, st, 'stock_reader#proforma');
      }
    }
    for (final b in StockLedger.items(pool: pool.key, includeDeleted: includeDeleted)) {
      if (!hasUsableName(b)) continue;
      if (b['isCustomized'] != true && b['userEdited'] != true) {
        try {
          MasterProformaService.alignStockItemByCode(b);
        } catch (_) {
          // Shown as stored.
        }
      }
      if (!includeDeleted && !isProformaBatch(b, officialBarcodes: officialBarcodes)) {
        continue;
      }
      out.add(b);
    }
    return out;
  }

  /// FEFO order: earliest expiry first, expired batches last, id as tie-breaker.
  static void sortFefo(List<Map<String, dynamic>> list, {DateTime? now}) {
    final n = now ?? DateTime.now();
    final today = DateTime(n.year, n.month, n.day);
    list.sort((a, b) {
      final ea = MasterProformaService.parseExpiryDate(a['expiryDate'] ?? a['expiry'], (a['id'] ?? a['medicineId'])?.toString());
      final eb = MasterProformaService.parseExpiryDate(b['expiryDate'] ?? b['expiry'], (b['id'] ?? b['medicineId'])?.toString());
      final xa = ea.isBefore(today), xb = eb.isBefore(today);
      if (xa != xb) return xa ? 1 : -1;
      final c = ea.compareTo(eb);
      if (c != 0) return c;
      return (a['id'] ?? '').toString().compareTo((b['id'] ?? '').toString());
    });
  }

  /// All medicines of a pool, batches added together, with reservations applied.
  /// [excludeSerial] leaves that token's own prescription out of "reserved" (the doctor
  /// writing it, or the dispensar dispensing it).
  ///
  /// [forPrescribing] (doctor screens): the nebulization materials are replaced by one
  /// "Nebulization" item (NebulizationKit). Inventory screens leave it false and see the
  /// real bottles.
  static List<StockGroup> groups(StockPool pool,
      {String? excludeSerial, bool withReserved = true, bool forPrescribing = false}) {
    // [PERF 2026-12-04] Same answer until a batch, the catalogue, a token / prescription /
    // movement (reservations) or the day changes. A LAN burst of ~40 stock messages woke every
    // stock screen once per message and each rebuilt this from scratch (~5 ms per pool, more
    // in debug): seconds of blocked UI per burst on the Hybrid desk.
    _watchGroupInputs();
    final movesLen = Hive.isBoxOpen(StockLedger.movesBoxName) ? Hive.box(StockLedger.movesBoxName).length : -1;
    final now = DateTime.now();
    final key = '${pool.key}|$excludeSerial|$withReserved|$forPrescribing|${now.year}-${now.month}-${now.day}';
    final proformaLen = Hive.isBoxOpen(LocalStorageService.masterProformaBox) ? Hive.box(LocalStorageService.masterProformaBox).length : -1;
    final stockLen = Hive.isBoxOpen(LocalStorageService.stockBox) ? Hive.box(LocalStorageService.stockBox).length : -1;
    // StockLedger.revision is bumped synchronously on its writes (the box watch only a turn later).
    final stamp = '$_groupInputsVersion|${StockLedger.revision}|$_resVersion|$movesLen|$stockLen|$proformaLen';
    final hit = _groupsCache[key];
    if (hit != null && hit.stamp == stamp && now.difference(hit.at) < const Duration(seconds: 30)) {
      return List.of(hit.out);
    }
    final built = PerfTrace.measure('stock: groups ${pool.key}',
        () => _groupsUncached(pool, excludeSerial: excludeSerial, withReserved: withReserved, forPrescribing: forPrescribing),
        thresholdMs: 30);
    if (_groupsCache.length > 60) _groupsCache.clear();
    _groupsCache[key] = (stamp: stamp, at: now, out: built);
    return List.of(built);
  }

  static int _groupInputsVersion = 0;
  static final Map<String, ({String stamp, DateTime at, List<StockGroup> out})> _groupsCache = {};
  static final Map<String, Box> _groupWatched = {};

  /// Clears the groups cache (tests).
  static void clearGroupsCache() => _groupsCache.clear();

  static void _watchGroupInputs() {
    for (final name in [LocalStorageService.stockBox, LocalStorageService.masterProformaBox]) {
      if (!Hive.isBoxOpen(name)) continue;
      final box = Hive.box(name);
      if (identical(_groupWatched[name], box)) continue;
      _groupWatched[name] = box;
      _groupInputsVersion++;
      box.watch().listen((_) => _groupInputsVersion++, onError: (_) {});
    }
  }

  static List<StockGroup> _groupsUncached(StockPool pool,
      {String? excludeSerial, bool withReserved = true, bool forPrescribing = false}) {
    if (forPrescribing) {
      final out = groups(pool, excludeSerial: excludeSerial, withReserved: withReserved)
          // Every product of type Nebulization sits inside the one item (user, 2026-12-02).
          .where((g) => !g.batches.any(NebulizationKit.isMaterial))
          .toList();
      final kit = NebulizationKit.group(pool, excludeSerial: excludeSerial, withReserved: withReserved);
      if (kit != null) out.add(kit);
      return out;
    }
    final byKey = <String, List<Map<String, dynamic>>>{};
    for (final b in batches(pool)) {
      byKey.putIfAbsent(groupKey(b), () => []).add(b);
    }
    final reservedById = withReserved
        ? followMerges(pool, reservedByMedicine(pool, excludeSerial: excludeSerial))
        : const <String, double>{};
    final out = <StockGroup>[];
    for (final e in byKey.entries) {
      final list = e.value;
      sortFefo(list);
      var shelf = 0.0, res = 0.0, expired = 0.0;
      for (final b in list) {
        // Expired batches are not usable stock: they do not count as on the shelf for the
        // doctor or the dispense (they wait in Med Inventory › Expiry to be removed).
        if (isBatchExpired(b)) {
          expired += qty(b) > 0 ? qty(b) : 0;
          continue;
        }
        shelf += qty(b);
        res += reservedById[(b['medicineId'] ?? b['id']).toString()] ?? 0;
      }
      out.add(StockGroup(
          key: e.key, pool: pool.key, batches: list, onShelf: shelf, reserved: res, expiredOnShelf: expired));
    }
    out.sort((a, b) => a.key.compareTo(b.key));
    return out;
  }

  /// Units held back for a batch that was since MERGED into another one count against the
  /// kept batch (a prescription written before the merge still names the old batch id; without
  /// this the doctor's "available" would rise by those units until the token is dispensed).
  static Map<String, double> followMerges(StockPool pool, Map<String, double> reservedById) {
    if (reservedById.isEmpty) return reservedById;
    Map<String, double>? out;
    for (final e in reservedById.entries) {
      var id = e.key;
      for (var hop = 0; hop < 5; hop++) {
        final it = StockLedger.item(pool.key, id);
        final next = (it?['mergedInto'] ?? '').toString().trim();
        if (it == null || it['deleted'] != true || next.isEmpty || next == id) break;
        id = next;
      }
      if (id == e.key) continue;
      out ??= Map<String, double>.of(reservedById);
      out.remove(e.key);
      out[id] = (out[id] ?? 0) + e.value;
    }
    return out ?? reservedById;
  }

  /// The group a prescription line belongs to: by batch id first, then by name/form/strength.
  /// Medicines of this pool, in stock, with the same name and form as [line] (any strength).
  /// Used for a custom line (no stock link, 2026-12-18): the dispenser is told what this place
  /// really has (Gujrat: a custom "CPM 5 mg" = catalogue 019, while the shelf holds 017, 4 mg).
  static List<StockGroup> inStockSameMedicine(StockPool pool, Map line, {List<StockGroup>? within}) {
    final names = {_clean(line['formula']), _clean(line['name'])}..remove('');
    if (names.isEmpty) return const [];
    final form = canonicalForm(line['type'] ?? line['dosageForm'] ?? line['form']);
    final out = <StockGroup>[];
    for (final g in within ?? groups(pool)) {
      if (!g.inStock) continue;
      final parts = g.key.split('|');
      if (parts.length < 3) continue;
      if (!names.contains(parts.first)) continue;
      final gf = canonicalForm(parts[parts.length - 2]);
      if (form.isNotEmpty && gf.isNotEmpty && gf != form) continue;
      out.add(g);
    }
    return out;
  }

  static StockGroup? groupForLine(StockPool pool, Map line, {String? excludeSerial, List<StockGroup>? within}) {
    // Nebulization is a kit of materials (Ventolin + saline), not one batch.
    if (NebulizationKit.isKitLine(line)) {
      for (final g in within ?? const <StockGroup>[]) {
        if (g.key == 'kit|nebulization') return g;
      }
      return NebulizationKit.group(pool, excludeSerial: excludeSerial);
    }
    final all = within ?? groups(pool, excludeSerial: excludeSerial);
    final id = (line['inventoryId'] ?? line['medicineId'] ?? '').toString().trim();
    if (id.isNotEmpty) {
      for (final g in all) {
        // The batch the line points at is used only when its form AND strength are the
        // prescribed ones (2026-12-04): a stale id (repeat prescription, edited line) must not
        // silently give another strength. Otherwise the exact name|form|strength match below.
        if (g.batchIds.contains(id) && lineFitsGroup(line, g)) return g;
      }
    }
    final key = groupKey({
      'name': line['formula'] ?? line['name'],
      'type': line['type'],
      'dose': line['dose'] ?? line['dosage'],
    });
    final key2 = groupKey({'name': line['name'], 'type': line['type'], 'dose': line['dose'] ?? line['dosage']});
    for (final g in all) {
      if (g.key == key || g.key == key2) return g;
    }
    return null;
  }

  /// Splits [units] over the group's batches, FEFO, never taking more than a batch holds.
  /// Returns batchId → units taken; the sum may be less than [units] when stock is short.
  static Map<String, double> planTake(StockGroup g, double units) {
    final out = <String, double>{};
    var left = units;
    for (final b in g.batches) {
      if (left <= 0) break;
      if (isBatchExpired(b)) continue; // never take from an expired batch
      final have = qty(b);
      if (have <= 0) continue;
      final take = left <= have ? left : have;
      out[(b['medicineId'] ?? b['id']).toString()] = take;
      left -= take;
    }
    return out;
  }

  // ── Reservations ─────────────────────────────────────────────────────────────

  /// Units held back per batch id by today's saved, not yet dispensed prescriptions in this
  /// pool. A reservation ends when the token is dispensed, completed or cancelled, and at
  /// the end of the day.
  // [PERF] Result cache. The answer only changes when a token, a prescription or a stock
  // movement changes, but it was recomputed (two whole-history scans) on every stock tick
  // of every desk — the doctor screen froze each time someone dispensed.
  static int _resVersion = 0;
  static final Map<String, ({int version, int moves, Map<String, double> out})> _resCache = {};
  static final Map<String, Box> _resWatched = {};

  static void _watchForReserved(Box box) {
    if (identical(_resWatched[box.name], box)) return;
    _resWatched[box.name] = box;
    _resVersion++;
    box.watch().listen((_) => _resVersion++, onError: (_) {});
  }

  /// True when [serialRaw] carries a date and it is not [today] (so the record cannot matter
  /// for today's reservations). Serials without a date are kept (checked by createdAt later).
  static bool _otherDay(String serialRaw, String today) {
    if (today.isEmpty || serialRaw.contains(today)) return false;
    // Any other non-empty serial resolves to a different day (see _isToday).
    return serialRaw.trim().isNotEmpty;
  }

  static Map<String, double> reservedByMedicine(StockPool pool, {String? excludeSerial}) {
    final out = <String, double>{};
    if (!Hive.isBoxOpen(LocalStorageService.prescriptionsBox)) return out;
    final prescBox = Hive.box(LocalStorageService.prescriptionsBox);
    final entries = Hive.isBoxOpen(LocalStorageService.entriesBox) ? Hive.box(LocalStorageService.entriesBox) : null;
    final today = CampSessionService.resolveShiftAndDateKey(null, pool.branch).dateKey;
    final skip = _canonSerial(excludeSerial, pool.branch);

    _watchForReserved(prescBox);
    if (entries != null) _watchForReserved(entries);
    final movesLen = Hive.isBoxOpen(StockLedger.movesBoxName) ? Hive.box(StockLedger.movesBoxName).length : -1;
    final cacheKey = '${pool.key}|$today|$skip|${entries == null}';
    final hit = _resCache[cacheKey];
    if (hit != null && hit.version == _resVersion && hit.moves == movesLen) {
      return Map<String, double>.of(hit.out);
    }
    if (_resCache.length > 40) _resCache.clear();

    final finished = <String>{};
    final tokenBySerial = <String, Map>{};
    if (entries != null) {
      for (final v in entries.values) {
        if (v is! Map) continue;
        final sRaw = (v['serial'] ?? v['id'])?.toString() ?? '';
        if (_otherDay(sRaw, today)) continue; // only today's tokens can hold stock back
        final s = _canonSerial(sRaw, pool.branch);
        if (s.isEmpty) continue;
        if (_isFinished(v)) finished.add(s);
        // The receptionist's token, to check a prescription really is this token's.
        if (v['issuedAtMs'] is num || v['createdBy'] != null) tokenBySerial.putIfAbsent(s, () => v);
      }
    }

    // The prescriptions box keeps each prescription under several keys: one copy per token,
    // the newest (a doctor's edit replaces the first save).
    final newestBySerial = <String, Map>{};
    int stamp(Map m) {
      final rev = m['revision'] ?? m['prescriptionRevision'];
      final r = rev is num ? rev.toInt() : int.tryParse(rev?.toString() ?? '') ?? 0;
      final t = DateTime.tryParse((m['updatedAt'] ?? m['completedAt'] ?? '').toString())?.millisecondsSinceEpoch ?? 0;
      return r * 10000000000000 + t;
    }
    for (final raw in prescBox.values) {
      if (raw is! Map) continue;
      final sRaw = (raw['serial'] ?? raw['id'])?.toString() ?? '';
      if (_otherDay(sRaw, today)) continue;
      final serial = _canonSerial(sRaw, pool.branch);
      if (serial.isEmpty || serial == skip) continue;
      final cur = newestBySerial[serial];
      if (cur == null || stamp(raw) > stamp(cur)) newestBySerial[serial] = raw;
    }

    // Tokens whose stock was already taken (their dispense movement is in the stock book).
    final takenSerials = {
      for (final s in StockLedger.dispensedSerials(pool.key)) _canonSerial(s, pool.branch),
    };

    for (final e in newestBySerial.entries) {
      final serial = e.key;
      final raw = e.value;
      if (_isFinished(raw) || finished.contains(serial) || takenSerials.contains(serial)) continue;
      if (!_isToday(raw, serial, today)) continue;
      // Stored under this number for an earlier token or another patient: not held back.
      final token = tokenBySerial[serial];
      if (token != null && !LocalStorageService.prescriptionFitsToken(raw, token)) continue;
      // Only prescriptions of this pool.
      final rp = StockPool.of(
        (raw['branchId'] ?? pool.branch).toString(),
        (raw['campId'] ?? raw['dispensaryId'])?.toString(),
        fallbackCamp: pool.camp,
      );
      if (rp == null || rp.key != pool.key) continue;
      final meds = raw['prescriptions'] ?? raw['medicines'];
      if (meds is! List) continue;
      final d = raw['daysOfMedicine'];
      final days = d is num ? d.toInt() : int.tryParse(d?.toString() ?? '1') ?? 1;
      for (final m in meds) {
        if (m is! Map) continue;
        if (m['isExternal'] == true || m['outOfStock'] == true) continue;
        final id = (m['inventoryId'] ?? m['medicineId'] ?? '').toString().trim();
        if (id.isEmpty) continue;
        out[id] = (out[id] ?? 0) + StockMath.lineUnits(m, days);
      }
    }
    _resCache[cacheKey] = (version: _resVersion, moves: movesLen, out: Map<String, double>.of(out));
    return out;
  }

  /// Dispensed, cancelled or reversed. Not "completed": that is the doctor finishing the
  /// prescription, which is exactly when it must be held back. Counting "completed" as
  /// finished meant no prescription was ever reserved, so the doctor's "available" was the
  /// whole shelf and two doctors could prescribe the same last units.
  static bool _isFinished(Map v) {
    final d = (v['dispenseStatus'] ?? '').toString().toLowerCase().trim();
    final s = (v['status'] ?? '').toString().toLowerCase().trim();
    const gone = {'cancelled', 'canceled', 'reversed', 'voided', 'void', 'deleted', 'refunded'};
    return d == 'dispensed' || gone.contains(d) || s == 'dispensed' || gone.contains(s) ||
        v['dispensedAt'] != null;
  }

  static bool _isToday(Map raw, String serial, String today) {
    final fromSerial = CampSessionService.getDateKeyFromSerial(serial);
    if (fromSerial.isNotEmpty) return fromSerial == today;
    final created = DateTime.tryParse((raw['createdAt'] ?? raw['timestamp'] ?? raw['date'] ?? '').toString());
    if (created == null) return false;
    final k = '${created.year}-${created.month.toString().padLeft(2, '0')}-${created.day.toString().padLeft(2, '0')}';
    return k == today;
  }

  static String _canonSerial(String? s, String branch) {
    var v = (s ?? '').trim().toLowerCase();
    if (v.startsWith('$branch-')) v = v.substring(branch.length + 1);
    return v;
  }
}
