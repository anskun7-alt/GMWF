// lib/services/stock/stock_day_book.dart
//
// Day-wise dispensing for Report › Medicine ledger › Day-wise (user, 2026-12-10).
//
//   • Every dispense is a stock movement with ref "<token serial>|L<line>" (a medicine line)
//     or "<serial>|env|btl|dset|cann" (packaging / infusion items taken with it).
//   • The movement list (`stock_moves_v1`) is pruned after 21 days, so the dispense movements
//     are also KEPT here (user, 2026-12-10: "keep day totals"): lazy box `stock_day_book_v1`,
//     key "<pool>|yyyy-MM-dd" → {opId: movement map}. Filled from StockLedger._apply (once
//     per applied movement); keyed by opId, so a movement is never counted twice (a replay,
//     the one-time backfill and the live hook can overlap safely). Never pruned. Per PC, like
//     the month book: a PC only has the dispenses it received.
//   • One-time backfill from the movements still on this PC (`stock_day_book_backfill_v1`);
//     days before that (`stock_day_book_since`) have no day detail — the screen says so.
//   • The patient of a dispense comes from the token on this PC (`getLocalEntry`). The token's
//     own name wins over the record its id points to (TokenPatientRules.recordFor). A child's
//     token carries the guardian's CNIC; it is shown as the guardian's CNIC.

import 'package:gmwf/utils/quiet_log.dart';
import 'package:hive_flutter/hive_flutter.dart';

import '../family_name_rules.dart';
import '../local_storage_service.dart';
import '../patient_record_rules.dart';
import '../token_patient_rules.dart';
import 'days_given.dart';
import 'stock_base_log.dart';
import 'stock_ledger.dart';
import 'stock_month_book.dart';
import 'stock_movement.dart';

/// Figures of one day.
class StockDaySummary {
  final DateTime day;

  /// Different tokens (patients) that got medicine.
  final Set<String> tokens = {};

  /// Medicine lines given (one token × one prescribed line).
  final Set<String> lines = {};

  /// Different medicines given.
  final Set<String> medicines = {};

  /// Medicine units taken off the shelf (packaging not included).
  double units = 0;

  /// Packaging / infusion items taken with the dispenses (envelopes, bottles, drip sets…).
  double packUnits = 0;

  StockDaySummary(this.day);

  int get patients => tokens.length;
}

/// One medicine (or packaging item) given on one token.
class StockDayLine {
  final String name;
  double units;
  final bool packaging;
  StockDayLine(this.name, this.units, {this.packaging = false});
}

/// Everything given on one token on one day.
class StockDayDispense {
  final String serial;
  final String pool;
  DateTime at;
  String by;
  final Map<String, StockDayLine> _lines = {};

  StockDayDispense({required this.serial, required this.pool, required this.at, this.by = ''});

  List<StockDayLine> get lines {
    final l = _lines.values.toList()
      ..sort((a, b) {
        if (a.packaging != b.packaging) return a.packaging ? 1 : -1;
        return a.name.toLowerCase().compareTo(b.name.toLowerCase());
      });
    return l;
  }

  List<StockDayLine> get medicines => lines.where((l) => !l.packaging).toList();

  double get units => _lines.values.where((l) => !l.packaging).fold(0.0, (s, l) => s + l.units);
}

/// Who a token was for, as far as this PC knows.
class StockDayPatient {
  final String name;

  /// Dashed CNIC (own CNIC for an adult, the guardian's for a child); '' when none known.
  final String cnic;

  /// true = child, false = adult, null = not known (token not on this PC).
  final bool? isChild;

  /// False when the token is not on this PC.
  final bool found;

  /// Days of medicine given, in words ("2 days (doctor wrote 1: …)"); '' when not known.
  final String days;

  const StockDayPatient({required this.name, required this.cnic, required this.isChild, required this.found, this.days = ''});

  String get kindLabel => isChild == null ? 'Not known' : (isChild! ? 'Child' : 'Adult');

  /// "CNIC" or "Guardian's CNIC".
  String get cnicLabel => isChild == true ? "Guardian's CNIC" : 'CNIC';

  static const StockDayPatient unknown = StockDayPatient(name: '', cnic: '', isChild: null, found: false);
}

class StockDayBook {
  StockDayBook._();

  static const String boxName = 'stock_day_book_v1';
  static const String _backfillFlag = 'stock_day_book_backfill_v1';
  static const String _sinceFlag = 'stock_day_book_since';

  static String dayKey(String pool, DateTime day) {
    final d = _day(day);
    return '${pool.toLowerCase()}|${d.year.toString().padLeft(4, '0')}-'
        '${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  }

  static Future<LazyBox> _open() async =>
      Hive.isBoxOpen(boxName) ? Hive.lazyBox(boxName) : await Hive.openLazyBox(boxName);

  /// Keeps the movements among [moves] (by day, by opId). Never throws.
  /// Dispenses were kept from the start; additions, corrections, counts and returns are kept
  /// too since 2026-12-10 (Stock sheet: opening / added / given / corrected / closing per day).
  /// Live movements older than the kept list may be replays of ones counted and pruned before
  /// the day book existed; like the month book, they are left out (backfill takes them all).
  static Future<void> record(List<StockMovement> moves, {bool backfill = false}) async {
    if (moves.isEmpty) return;
    try {
      final oldest = DateTime.now().subtract(StockLedger.keepMoves);
      final byKey = <String, List<StockMovement>>{};
      for (final m in moves) {
        if (m.delta == 0) continue;
        if (m.kind == StockMoveKind.dispense && m.delta >= 0) continue;
        if (!backfill && m.at.isBefore(oldest)) continue;
        byKey.putIfAbsent(dayKey(m.pool, m.at), () => []).add(m);
      }
      if (byKey.isEmpty) return;
      final box = await _open();
      for (final e in byKey.entries) {
        final raw = await box.get(e.key);
        final rec = raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{};
        var changed = false;
        for (final m in e.value) {
          if (rec.containsKey(m.opId)) continue;
          rec[m.opId] = {
            'opId': m.opId,
            'pool': m.pool,
            'medicineId': m.medicineId,
            'delta': m.delta,
            'kind': m.kind.name,
            'at': m.at.toIso8601String(),
            'by': m.by,
            'ref': m.ref,
            'name': m.name,
          };
          changed = true;
        }
        if (changed) await box.put(e.key, rec);
      }
    } catch (e, st) {
      logQuiet(e, st, 'stock_day_book#record');
    }
  }

  /// Once per PC: keeps the dispense movements this PC still has; notes from which day on
  /// the day book is complete (the movement list reaches 21 days back).
  static bool _backfillChecked = false;

  /// Second one-time backfill: the additions / corrections still on this PC (the first one
  /// kept dispenses only). Its day is where the Stock sheet's figures become complete.
  static const String _allBackfillFlag = 'stock_day_book_all_backfill_v1';
  static const String _allSinceFlag = 'stock_day_book_all_since';

  static Future<void> backfillOnce() async {
    if (_backfillChecked) return;
    _backfillChecked = true;
    try {
      final flags = await LocalStorageService.ensureBoxOpen('app_flags');
      final dispDone = flags.containsKey(_backfillFlag);
      final allDone = flags.containsKey(_allBackfillFlag);
      if (dispDone && allDone) return;
      await StockLedger.ensureOpen();
      final moves = <StockMovement>[
        for (final v in Hive.box(StockLedger.movesBoxName).values)
          if (StockMovement.fromMap(v) case final m?) m,
      ];
      // record() is keyed by opId, so dispenses already kept are not added again.
      await record(moves, backfill: true);
      final since = _day(DateTime.now()).subtract(StockLedger.keepMoves);
      if (!dispDone) {
        await flags.put(_sinceFlag, since.toIso8601String());
        await flags.put(_backfillFlag, DateTime.now().toIso8601String());
      }
      if (!allDone) {
        await flags.put(_allSinceFlag, since.toIso8601String());
        await flags.put(_allBackfillFlag, DateTime.now().toIso8601String());
      }
    } catch (e, st) {
      logQuiet(e, st, 'stock_day_book#backfill');
    }
  }

  /// The first day from which every stock change (not only dispensing) is kept on this PC.
  static DateTime firstFullDay({DateTime? now}) {
    try {
      if (Hive.isBoxOpen('app_flags')) {
        final s = DateTime.tryParse((Hive.box('app_flags').get(_allSinceFlag) ?? '').toString());
        if (s != null) return _day(s);
      }
    } catch (e, st) {
      logQuiet(e, st, 'stock_day_book#allSince');
    }
    return _day(now ?? DateTime.now()).subtract(StockLedger.keepMoves);
  }

  /// Every kept movement of [pools] from [from] (a day) up to now: the day book plus the
  /// movement list (same opId = one).
  static Future<List<StockMovement>> loadSince(DateTime from, Set<String> pools, {DateTime? now}) async {
    final out = <String, StockMovement>{};
    final wanted = pools.map((p) => p.toLowerCase()).toSet();
    final start = _day(from);
    final today = _day(now ?? DateTime.now());
    try {
      final box = await _open();
      for (final p in wanted) {
        for (var d = start; !d.isAfter(today); d = DateTime(d.year, d.month, d.day + 1)) {
          final raw = await box.get(dayKey(p, d));
          if (raw is! Map) continue;
          for (final v in raw.values) {
            final m = StockMovement.fromMap(v);
            if (m != null) out[m.opId] = m;
          }
        }
      }
    } catch (e, st) {
      logQuiet(e, st, 'stock_day_book#loadSince');
    }
    for (final v in _movesOnPc()) {
      final m = StockMovement.fromMap(v);
      if (m == null || !wanted.contains(m.pool) || m.at.isBefore(start)) continue;
      out.putIfAbsent(m.opId, () => m);
    }
    // Figure changes with no movement (StockBaseLog), so report balances add up. Reports only.
    for (final m in await StockBaseLog.movements(pools: wanted, from: start)) {
      out.putIfAbsent(m.opId, () => m);
    }
    return out.values.toList();
  }

  /// The first day with full day detail on this PC: 21 days before the day book started
  /// here (the movement list it was filled from). Before the backfill: 21 days ago.
  static DateTime firstDetailedDay({DateTime? now}) {
    try {
      if (Hive.isBoxOpen('app_flags')) {
        final s = DateTime.tryParse((Hive.box('app_flags').get(_sinceFlag) ?? '').toString());
        if (s != null) return _day(s);
      }
    } catch (e, st) {
      logQuiet(e, st, 'stock_day_book#since');
    }
    final n = now ?? DateTime.now();
    return _day(n).subtract(StockLedger.keepMoves);
  }

  /// The movements of [month] for [pools], every kind (dispenses, additions, corrections): kept
  /// ones from the day book plus any still only in the movement list (same opId = one). Readers
  /// pick the kinds they need.
  static Future<List<Map>> loadMonth(DateTime month, Set<String> pools) async {
    final out = <String, Map>{};
    try {
      final box = await _open();
      final days = DateTime(month.year, month.month + 1, 0).day;
      for (final p in pools) {
        for (var d = 1; d <= days; d++) {
          final raw = await box.get(dayKey(p, DateTime(month.year, month.month, d)));
          if (raw is! Map) continue;
          for (final v in raw.values) {
            if (v is Map && v['opId'] != null) out[v['opId'].toString()] = v;
          }
        }
      }
    } catch (e, st) {
      logQuiet(e, st, 'stock_day_book#load');
    }
    final wanted = pools.map((p) => p.toLowerCase()).toSet();
    for (final v in _movesOnPc()) {
      if (v is! Map) continue;
      final at = DateTime.tryParse((v['at'] ?? '').toString());
      if (at == null) continue;
      final d = _day(at);
      if (d.year != month.year || d.month != month.month) continue;
      if (!wanted.contains((v['pool'] ?? '').toString().toLowerCase())) continue;
      final id = (v['opId'] ?? '').toString();
      if (id.isNotEmpty) out.putIfAbsent(id, () => v);
    }
    // Figure changes with no movement (StockBaseLog). Reports only.
    final first = DateTime(month.year, month.month);
    final next = DateTime(month.year, month.month + 1);
    for (final v in await StockBaseLog.moveMaps(pools: wanted, from: first)) {
      final at = DateTime.tryParse(v['at'].toString());
      if (at == null || !at.toLocal().isBefore(next)) continue;
      out.putIfAbsent(v['opId'].toString(), () => v);
    }
    return out.values.toList();
  }

  static DateTime _day(DateTime at) {
    final l = at.toLocal();
    return DateTime(l.year, l.month, l.day);
  }

  /// `serial|L3` → (serial, true); `serial|env` → (serial, false); no serial → null.
  static ({String serial, bool medicine})? parseRef(String ref) {
    final r = ref.trim();
    if (r.isEmpty || r.startsWith(StockMonthBook.mergeRefPrefix)) return null;
    final i = r.indexOf('|');
    if (i <= 0) return null;
    final serial = r.substring(0, i).trim();
    final tail = r.substring(i + 1).trim();
    if (serial.isEmpty) return null;
    return (serial: serial, medicine: RegExp(r'^L\d+$', caseSensitive: false).hasMatch(tail));
  }

  /// The dispense movements on this PC for [pools] (all when null), as raw maps.
  static Iterable<StockMovement> _dispenses(Iterable<dynamic> raw, Set<String>? pools) sync* {
    final wanted = pools?.map((p) => p.toLowerCase()).toSet();
    for (final v in raw) {
      if (v is! Map || v['kind'] != StockMoveKind.dispense.name) continue;
      final m = StockMovement.fromMap(v);
      if (m == null || m.delta >= 0) continue;
      if (wanted != null && !wanted.contains(m.pool)) continue;
      yield m;
    }
  }

  static Iterable<dynamic> _movesOnPc() =>
      Hive.isBoxOpen(StockLedger.movesBoxName) ? Hive.box(StockLedger.movesBoxName).values : const [];

  /// Day → figures for the month of [month]. [onlyMedicineIds] limits it to one medicine's batches.
  /// [moves] is for tests; the PC's movement box otherwise.
  static Map<int, StockDaySummary> monthDays({
    required DateTime month,
    Set<String>? pools,
    Set<String>? onlyMedicineIds,
    String Function(StockMovement m)? nameOf,
    Iterable<dynamic>? moves,
  }) {
    final out = <int, StockDaySummary>{};
    for (final m in _dispenses(moves ?? _movesOnPc(), pools)) {
      final d = _day(m.at);
      if (d.year != month.year || d.month != month.month) continue;
      if (onlyMedicineIds != null && !onlyMedicineIds.contains(m.medicineId)) continue;
      final ref = parseRef(m.ref);
      final s = out.putIfAbsent(d.day, () => StockDaySummary(d));
      final units = -m.delta;
      if (ref == null) {
        // A dispense with no token (old / hand-made): counted as medicine, no patient.
        s.units += units;
        s.medicines.add(_name(m, nameOf).toLowerCase());
        continue;
      }
      final serialKey = '${m.pool}|${ref.serial.toLowerCase()}';
      if (ref.medicine) {
        s.units += units;
        s.tokens.add(serialKey);
        s.lines.add('$serialKey|${m.ref.toLowerCase()}');
        s.medicines.add(_name(m, nameOf).toLowerCase());
      } else {
        s.packUnits += units;
      }
    }
    return out;
  }

  /// Every stock change of [month] that is NOT giving to a patient: added, returned, counted,
  /// corrected. Moves between two batches (merge) change no total and are left out. Oldest first.
  /// [onlyMedicineIds] limits it to one medicine's batches.
  static List<StockMovement> monthChanges({
    required DateTime month,
    Set<String>? pools,
    Set<String>? onlyMedicineIds,
    Iterable<dynamic>? moves,
  }) {
    final wanted = pools?.map((p) => p.toLowerCase()).toSet();
    final seen = <String>{};
    final out = <StockMovement>[];
    for (final v in moves ?? _movesOnPc()) {
      if (v is! Map || v['kind'] == StockMoveKind.dispense.name) continue;
      final m = StockMovement.fromMap(v);
      if (m == null || m.kind == StockMoveKind.dispense || m.delta == 0) continue;
      if (!seen.add(m.opId)) continue;
      if (wanted != null && !wanted.contains(m.pool)) continue;
      if (onlyMedicineIds != null && !onlyMedicineIds.contains(m.medicineId)) continue;
      if (StockMonthBook.isMergeMove(m)) continue;
      final d = _day(m.at);
      if (d.year != month.year || d.month != month.month) continue;
      out.add(m);
    }
    out.sort((a, b) {
      final t = a.at.compareTo(b.at);
      return t != 0 ? t : a.opId.compareTo(b.opId);
    });
    return out;
  }

  static String _name(StockMovement m, String Function(StockMovement m)? nameOf) {
    final n = nameOf?.call(m) ?? m.name;
    return n.trim().isEmpty ? 'Unknown medicine' : n.trim();
  }

  /// Everything given on [day], one entry per token, newest first.
  static List<StockDayDispense> dayDispenses({
    required DateTime day,
    Set<String>? pools,
    Set<String>? onlyMedicineIds,
    String Function(StockMovement m)? nameOf,
    Iterable<dynamic>? moves,
  }) {
    final want = DateTime(day.year, day.month, day.day);
    final byToken = <String, StockDayDispense>{};
    for (final m in _dispenses(moves ?? _movesOnPc(), pools)) {
      if (_day(m.at) != want) continue;
      final ref = parseRef(m.ref);
      // With a medicine filter: only that medicine's lines (packaging is left out).
      if (onlyMedicineIds != null && !onlyMedicineIds.contains(m.medicineId)) continue;
      final serial = ref?.serial ?? '';
      final key = '${m.pool}|${serial.toLowerCase()}';
      final d = byToken.putIfAbsent(key, () => StockDayDispense(serial: serial, pool: m.pool, at: m.at, by: m.by));
      if (m.at.isBefore(d.at)) d.at = m.at;
      if (d.by.isEmpty) d.by = m.by;
      final packaging = ref != null && !ref.medicine;
      final name = _name(m, nameOf);
      final lineKey = '${packaging ? 'p' : 'm'}|${name.toLowerCase()}';
      final line = d._lines.putIfAbsent(lineKey, () => StockDayLine(name, 0, packaging: packaging));
      line.units += -m.delta;
    }
    final list = byToken.values.toList()..sort((a, b) => b.at.compareTo(a.at));
    return list;
  }

  /// Who [serial] was for. [token] / [record] are for tests; read from this PC otherwise.
  static StockDayPatient patientFor(
    String serial, {
    required String branch,
    Map? token,
    Map? record,
    bool lookUp = true,
  }) {
    if (serial.trim().isEmpty) return StockDayPatient.unknown;
    Map? t = token;
    if (t == null && lookUp) {
      try {
        t = LocalStorageService.getLocalEntry(branch, serial);
      } catch (e, st) {
        logQuiet(e, st, 'stock_day_book#1');
        t = null;
      }
    }
    if (t == null) return StockDayPatient.unknown;
    final tok = Map<String, dynamic>.from(t);
    final pid = (tok['patientId'] ?? '').toString().trim();
    Map? rec = record;
    if (rec == null && lookUp && pid.isNotEmpty) {
      try {
        rec = LocalStorageService.getLocalPatient(pid);
      } catch (e, st) {
        logQuiet(e, st, 'stock_day_book#2');
        rec = null;
      }
    }
    final person = TokenPatientRules.recordFor(rec, tok);

    bool isChild;
    if (person != null) {
      isChild = FamilyNameRules.isChild(person);
    } else if (tok['isAdult'] is bool) {
      isChild = tok['isAdult'] == false;
    } else {
      isChild = LocalStorageService.isChildPatientRecord(tok);
    }

    String cnic;
    if (isChild) {
      // A child's token carries the guardian's CNIC.
      final src = person ?? tok;
      cnic = FamilyNameRules.familyCnicOf(src, pid);
      if (cnic.isEmpty) cnic = FamilyNameRules.familyCnicOf(tok, pid);
      if (cnic.isEmpty) cnic = _digits(tok['guardianCnic'] ?? tok['cnic'] ?? tok['patientCnic']);
    } else {
      cnic = _digits((person ?? const {})['cnic'] ?? (person ?? const {})['patientCnic']);
      if (cnic.length != 13) cnic = _digits(tok['cnic'] ?? tok['patientCnic']);
      if (cnic.length != 13) cnic = FamilyNameRules.familyCnicOf(person ?? tok, pid);
    }
    if (cnic.length != 13 || RegExp(r'^0+$').hasMatch(cnic)) cnic = '';

    var name = TokenPatientRules.tokenName(tok);
    if (name.isEmpty && person != null) name = LocalStorageService.resolveCanonicalPatientName(person);

    return StockDayPatient(
      name: name,
      cnic: cnic.isEmpty ? '' : PatientRecordRules.dashedCnic(cnic),
      isChild: isChild,
      found: true,
      days: DaysGiven.describe(tok),
    );
  }

  static String _digits(Object? v) => (v ?? '').toString().replaceAll(RegExp(r'\D'), '');
}

/// How complete this PC's dispense records are, day by day (user, 2026-12-11: "is any day
/// missing"). A desk PC that did not dispense a token only holds its record when the LAN
/// passed the movement on; the token itself still says it was dispensed. Compare the two.
class StockDayCoverage {
  StockDayCoverage._();

  /// Day of month → tokens of [branchId] marked dispensed on this PC that day.
  static Map<int, int> dispensedTokens({
    required DateTime month,
    required String branchId,
    required Iterable<dynamic> entries,
  }) {
    final out = <int, int>{};
    final b = branchId.toLowerCase();
    final prefix = '${month.year.toString().padLeft(4, '0')}-${month.month.toString().padLeft(2, '0')}';
    for (final v in entries) {
      if (v is! Map) continue;
      final dk = (v['dateKey'] ?? '').toString();
      if (!dk.startsWith(prefix) || dk.length < 10) continue;
      if (b.isNotEmpty && !(v['branchId'] ?? '').toString().toLowerCase().contains(b)) continue;
      final done = v['dispensedAt'] != null ||
          (v['dispenseStatus'] ?? '').toString().toLowerCase() == 'dispensed' ||
          v['dispensed'] == true;
      if (!done) continue;
      final day = int.tryParse(dk.substring(8, 10));
      if (day != null) out[day] = (out[day] ?? 0) + 1;
    }
    return out;
  }

  /// Day of month → different tokens with a dispense record (any medicine) in [moves].
  static Map<int, int> recordedTokens({
    required DateTime month,
    required Set<String> pools,
    required Iterable<dynamic> moves,
  }) {
    final sets = <int, Set<String>>{};
    for (final v in moves) {
      final m = v is StockMovement ? v : StockMovement.fromMap(v);
      if (m == null || m.kind != StockMoveKind.dispense || !pools.contains(m.pool)) continue;
      final at = m.at.toLocal();
      if (at.year != month.year || at.month != month.month) continue;
      final r = StockDayBook.parseRef(m.ref);
      if (r == null) continue;
      (sets[at.day] ??= {}).add(r.serial.toUpperCase());
    }
    return {for (final e in sets.entries) e.key: e.value.length};
  }
}
