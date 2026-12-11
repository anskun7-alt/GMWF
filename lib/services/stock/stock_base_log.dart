// lib/services/stock/stock_base_log.dart
//
// Figure changes that have no stock entry (user, 2026-12-11: "if we already have all the
// details saved why can we not find out when what was added or edited" → "Yes, record them").
//
// A batch's figure is its BASE plus the stock movements this PC holds that the base does not
// cover yet. Movements carry who / when / why. The base does not: it is replaced, without any
// movement, when this PC accepts the cloud copy (after an upload or on a download), the LAN
// server's figure (snapshot), or the one-time stock repair. Gujrat's jumps on 2–3 Dec
// (Omeprazole 513 → 913 …) left no trace because of this.
//
// Every time such a base change moves the figure, one line is kept here (on this PC, never
// pruned): when, which batch, figure before → after, where the base came from, which PC and
// who was signed in. Nothing about the stock itself changes.
//
// Reports read these lines as pseudo-movements (kind adjust, ref `base-change|…`), so the
// medicine history, stock sheet and day-wise download show them in time order and their
// balances add up. Pseudo-movements are NEVER given to the ledger.

import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:gmwf/utils/quiet_log.dart';
import 'package:hive_flutter/hive_flutter.dart';

import '../local_storage_service.dart';
import 'stock_movement.dart';

/// Where a new base figure came from.
class StockBaseSource {
  static const String cloudUpload = 'cloud_upload';
  static const String cloudDownload = 'cloud_download';
  static const String lanServer = 'lan_server';
  static const String repair = 'repair';
  static const String unknown = 'unknown';

  /// Plain words for a report.
  static String describe(String source) => switch (source) {
    cloudUpload => 'the cloud copy (its reply after this PC uploaded)',
    cloudDownload => 'the cloud copy (downloaded)',
    lanServer => "the LAN server's figure",
    repair => 'the one-time stock repair',
    _ => 'another copy of the stock',
  };
}

class StockBaseLog {
  static const String boxName = 'stock_base_log_v1';

  /// Pseudo-movement ref prefix: `base-change|<source>|<before>|<after>`.
  static const String refPrefix = 'base-change|';

  /// Pseudo-movement id prefix.
  static const String idPrefix = 'basechg-';

  /// Lines recorded while Hive is not available (tests).
  static final List<Map<String, dynamic>> memory = [];

  static final Random _rand = Random();

  static String _pcName() {
    if (kIsWeb) return 'web';
    try {
      return Platform.localHostname;
    } catch (_) {
      return '';
    }
  }

  static String _who() {
    try {
      return LocalStorageService.getActiveUsername();
    } catch (_) {
      return '';
    }
  }

  static Future<Box?> _open() async {
    try {
      return Hive.isBoxOpen(boxName) ? Hive.box(boxName) : await Hive.openBox(boxName);
    } catch (e, st) {
      logQuiet(e, st, 'stock_base_log#open');
      return null;
    }
  }

  /// Keeps one line. Never throws; nothing is kept when the figure did not move.
  static Future<void> record({
    required String pool,
    required String medicineId,
    required String name,
    required double before,
    required double after,
    required String source,
    int? rev,
    DateTime? at,
  }) async {
    if ((after - before).abs() < 1e-9) return;
    final when = (at ?? DateTime.now()).toUtc();
    final id = '$idPrefix${when.microsecondsSinceEpoch}-${_rand.nextInt(1 << 30).toRadixString(36)}';
    final line = <String, dynamic>{
      'id': id,
      'at': when.toIso8601String(),
      'pool': pool.trim().toLowerCase(),
      'medicineId': medicineId,
      'name': name,
      'before': before,
      'after': after,
      'source': source,
      if (rev != null) 'rev': rev,
      'pc': _pcName(),
      'by': _who(),
    };
    final box = await _open();
    if (box == null) {
      memory.add(line);
      return;
    }
    try {
      await box.put(id, line);
    } catch (e, st) {
      logQuiet(e, st, 'stock_base_log#put');
    }
  }

  /// Lines of [pools] from [from] on (all pools when null), oldest first.
  static Future<List<Map<String, dynamic>>> lines({Set<String>? pools, DateTime? from}) async {
    final out = <Map<String, dynamic>>[];
    final wanted = pools?.map((p) => p.toLowerCase()).toSet();
    final box = await _open();
    final values = box == null ? memory : box.values;
    for (final v in values) {
      if (v is! Map) continue;
      final line = Map<String, dynamic>.from(v);
      if (wanted != null && !wanted.contains((line['pool'] ?? '').toString())) continue;
      final at = DateTime.tryParse((line['at'] ?? '').toString());
      if (at == null) continue;
      if (from != null && at.isBefore(from)) continue;
      out.add(line);
    }
    out.sort((a, b) => a['at'].toString().compareTo(b['at'].toString()));
    return out;
  }

  static double _n(Object? v) => v is num ? v.toDouble() : double.tryParse(v?.toString() ?? '') ?? 0;

  /// One line as a movement-shaped map for the reports (kind adjust, delta = after − before).
  static Map<String, dynamic> asMoveMap(Map line) {
    final before = _n(line['before']);
    final after = _n(line['after']);
    final pc = (line['pc'] ?? '').toString();
    final by = (line['by'] ?? '').toString();
    return {
      'opId': (line['id'] ?? '').toString(),
      'pool': (line['pool'] ?? '').toString(),
      'medicineId': (line['medicineId'] ?? '').toString(),
      'delta': after - before,
      'kind': StockMoveKind.adjust.name,
      'at': (line['at'] ?? '').toString(),
      'by': by.isEmpty ? pc : (pc.isEmpty ? by : '$by on $pc'),
      'device': pc,
      'ref': '$refPrefix${line['source'] ?? StockBaseSource.unknown}|${_fmt(before)}|${_fmt(after)}',
      'name': (line['name'] ?? '').toString(),
    };
  }

  static Future<List<Map<String, dynamic>>> moveMaps({Set<String>? pools, DateTime? from}) async =>
      (await lines(pools: pools, from: from)).map(asMoveMap).toList();

  static Future<List<StockMovement>> movements({Set<String>? pools, DateTime? from}) async {
    final out = <StockMovement>[];
    for (final m in await moveMaps(pools: pools, from: from)) {
      final mv = StockMovement.fromMap(m);
      if (mv != null) out.add(mv);
    }
    return out;
  }

  /// Same as [movements] for screens that read synchronously (batch window). When the box is
  /// not open yet it is opened for next time and nothing is returned now.
  static List<StockMovement> movementsSync({Set<String>? pools, Set<String>? medicineIds}) {
    final wanted = pools?.map((p) => p.toLowerCase()).toSet();
    Iterable<dynamic> values = memory;
    if (Hive.isBoxOpen(boxName)) {
      values = Hive.box(boxName).values;
    } else {
      unawaited(_open());
    }
    final out = <StockMovement>[];
    for (final v in values) {
      if (v is! Map) continue;
      if (wanted != null && !wanted.contains((v['pool'] ?? '').toString())) continue;
      if (medicineIds != null && !medicineIds.contains((v['medicineId'] ?? '').toString())) continue;
      final m = StockMovement.fromMap(asMoveMap(v));
      if (m != null) out.add(m);
    }
    return out;
  }

  static String _fmt(double v) =>
      v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(2);

  static bool isBaseChange(StockMovement m) => isBaseChangeRef(m.ref);
  static bool isBaseChangeRef(String ref) => ref.startsWith(refPrefix);

  /// "Figure changed with no stock entry: 513 → 913, taken from the cloud copy (…)".
  static String describeRef(String ref) {
    final parts = ref.substring(refPrefix.length).split('|');
    final source = parts.isNotEmpty ? parts[0] : StockBaseSource.unknown;
    final before = parts.length > 1 ? parts[1] : '?';
    final after = parts.length > 2 ? parts[2] : '?';
    return 'Figure changed with no stock entry: $before → $after, taken from ${StockBaseSource.describe(source)}';
  }
}
