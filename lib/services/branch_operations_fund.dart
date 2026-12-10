// lib/services/branch_operations_fund.dart
//
// Monthly money HQ gives each branch for its operations (user, 2026-12-09:
// "they will be shown the monthly money assigned to them for the operations
// by the HQ").
//
// * Only HQ roles (HQ Manager, Chairman, CEO) set it. Branch staff only read
//   their own branch's figure.
// * An amount is set FROM a month and stays the same in later months until HQ
//   changes it, so HQ does not have to enter it every month.
// * Kept on this PC in `app_settings` → `branch_ops_funds_v1` and in ONE cloud
//   document `app_config/branch_operations_funds` (`funds.<branch>.<yyyy-MM>`).
//   Per branch and month the newest change wins. A change made offline stays
//   marked and is sent on the next refresh.
// * The cloud copy is read at most once per 30 minutes per PC (free quota).
//
// "Used this month" for a branch is worked out from that branch's own ledger
// entries ([BranchMonthSpending]); nothing here is posted to the ledger.

import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';

import '../utils/quiet_log.dart';
import 'branch_scope.dart';
import 'cloud/cloud_db.dart';
import 'cloud/lan_firestore_gate.dart';
import 'request_cloud_feed.dart';

/// One amount HQ set for a branch, valid from [fromMonth] on.
class BranchFund {
  final String branch;
  final String fromMonth; // yyyy-MM
  final int amount; // whole rupees
  final String setBy;
  final String setAt; // ISO UTC
  final String note;

  const BranchFund({
    required this.branch,
    required this.fromMonth,
    required this.amount,
    required this.setBy,
    required this.setAt,
    this.note = '',
  });

  Map<String, dynamic> toMap() => {
        'amount': amount,
        'setBy': setBy,
        'setAt': setAt,
        if (note.isNotEmpty) 'note': note,
      };

  static BranchFund? fromMap(String branch, String month, Object? raw) {
    if (raw is! Map) return null;
    final a = raw['amount'];
    final amount = a is num ? a.round() : int.tryParse('$a');
    if (amount == null) return null;
    return BranchFund(
      branch: branch,
      fromMonth: month,
      amount: amount,
      setBy: (raw['setBy'] ?? '').toString(),
      setAt: (raw['setAt'] ?? '').toString(),
      note: (raw['note'] ?? '').toString(),
    );
  }
}

abstract final class BranchOperationsFund {
  static const String boxName = 'app_settings';
  static const String key = 'branch_ops_funds_v1';
  static const String pendingKey = 'branch_ops_funds_v1_pending';
  static const String cloudPath = 'app_config/branch_operations_funds';

  /// Tests: no cloud.
  @visibleForTesting
  static bool offlineForTests = false;

  /// Bumped after every change on this PC or from the cloud.
  static final ValueNotifier<int> revision = ValueNotifier<int>(0);

  static DateTime? _lastRead;
  static bool _busy = false;

  static String branchKey(String? branch) => RequestCloudFeed.canonicalBranch(branch);

  static String monthKey(DateTime d) => '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}';

  /// Whether [role] may set amounts.
  static bool canSet(String? role) => BranchScope.canAccessOtherBranches(role);

  // ── Local store ──────────────────────────────────────────────────────────

  static Map<String, Map<String, Map<String, dynamic>>> _read() {
    final out = <String, Map<String, Map<String, dynamic>>>{};
    if (!Hive.isBoxOpen(boxName)) return out;
    final raw = Hive.box(boxName).get(key);
    if (raw is! Map) return out;
    raw.forEach((b, months) {
      if (months is! Map) return;
      final m = <String, Map<String, dynamic>>{};
      months.forEach((month, v) {
        if (v is Map) m[month.toString()] = Map<String, dynamic>.from(v);
      });
      out[b.toString()] = m;
    });
    return out;
  }

  static Future<void> _write(Map<String, Map<String, Map<String, dynamic>>> all) async {
    if (!Hive.isBoxOpen(boxName)) await Hive.openBox(boxName);
    await Hive.box(boxName).put(key, all);
  }

  /// Every amount set for [branch], oldest month first.
  static List<BranchFund> historyFor(String branch) {
    final b = branchKey(branch);
    final months = _read()[b] ?? const {};
    final list = months.entries
        .map((e) => BranchFund.fromMap(b, e.key, e.value))
        .whereType<BranchFund>()
        .toList()
      ..sort((x, y) => x.fromMonth.compareTo(y.fromMonth));
    return list;
  }

  /// The amount for [branch] in [month] (yyyy-MM): the one set for that month,
  /// else the latest one set for an earlier month. Null when HQ set none yet.
  static BranchFund? forMonth(String branch, String month) {
    BranchFund? best;
    for (final f in historyFor(branch)) {
      if (f.fromMonth.compareTo(month) <= 0) best = f;
    }
    return best;
  }

  /// HQ sets [amount] for [branch] from [fromMonth] on.
  static Future<void> set({
    required String branch,
    required String fromMonth,
    required int amount,
    required String by,
    String note = '',
  }) async {
    final b = branchKey(branch);
    if (b.isEmpty || b == 'all' || b == 'global') throw ArgumentError('Pick one branch');
    if (amount < 0) throw ArgumentError('Amount cannot be below 0');
    final all = _read();
    final fund = BranchFund(
      branch: b,
      fromMonth: fromMonth,
      amount: amount,
      setBy: by,
      setAt: DateTime.now().toUtc().toIso8601String(),
      note: note.trim(),
    );
    (all[b] ??= {})[fromMonth] = fund.toMap();
    await _write(all);
    await _markPending('$b|$fromMonth');
    revision.value++;
    unawaited(_upload());
  }

  /// Joins a cloud copy into this PC's copy: per branch and month the newest
  /// `setAt` wins. Returns whether anything changed here.
  static Future<bool> applyRemote(Map<String, dynamic> funds) async {
    final all = _read();
    var changed = false;
    funds.forEach((b, months) {
      if (months is! Map) return;
      final bk = branchKey(b);
      months.forEach((month, v) {
        if (v is! Map) return;
        final incoming = Map<String, dynamic>.from(v);
        final mine = all[bk]?[month.toString()];
        final newer = mine == null ||
            (incoming['setAt'] ?? '').toString().compareTo((mine['setAt'] ?? '').toString()) > 0;
        if (newer && BranchFund.fromMap(bk, month.toString(), incoming) != null) {
          (all[bk] ??= {})[month.toString()] = incoming;
          changed = true;
        }
      });
    });
    if (changed) {
      await _write(all);
      revision.value++;
    }
    return changed;
  }

  // ── Cloud ────────────────────────────────────────────────────────────────

  static List<String> _pending() {
    if (!Hive.isBoxOpen(boxName)) return const [];
    return ((Hive.box(boxName).get(pendingKey) as List?) ?? const []).map((e) => e.toString()).toList();
  }

  static Future<void> _markPending(String k) async {
    if (!Hive.isBoxOpen(boxName)) return;
    final now = {..._pending(), k}.toList();
    await Hive.box(boxName).put(pendingKey, now);
  }

  /// Number of changes made here and not uploaded yet.
  static int pendingCount() => _pending().length;

  /// Reads the cloud copy (at most once per 30 min unless [force]) and sends
  /// changes made here. Never throws.
  static Future<void> refresh({bool force = false}) async {
    if (offlineForTests || _busy) return;
    if (!force && _lastRead != null && DateTime.now().difference(_lastRead!) < const Duration(minutes: 30)) {
      if (_pending().isNotEmpty) unawaited(_upload());
      return;
    }
    _busy = true;
    try {
      if (!LanFirestoreGate.isLanDesk) {
        final snap = await CloudDb.instance
            .doc(cloudPath)
            .get(const GetOptions(source: Source.server))
            .timeout(const Duration(seconds: 8));
        final funds = snap.data()?['funds'];
        if (funds is Map) await applyRemote(Map<String, dynamic>.from(funds));
        _lastRead = DateTime.now();
      }
    } catch (e, st) {
      logQuiet(e, st, 'branch_operations_fund#refresh');
    } finally {
      _busy = false;
    }
    if (_pending().isNotEmpty) unawaited(_upload());
  }

  static bool _uploading = false;

  static Future<void> _upload() async {
    if (offlineForTests || _uploading) return;
    final pending = _pending();
    if (pending.isEmpty) return;
    _uploading = true;
    try {
      final all = _read();
      final funds = <String, Map<String, dynamic>>{};
      for (final p in pending) {
        final parts = p.split('|');
        if (parts.length != 2) continue;
        final v = all[parts[0]]?[parts[1]];
        if (v != null) (funds[parts[0]] ??= {})[parts[1]] = v;
      }
      // Nested maps with merge: only these branch / month entries change
      // (dotted field names would become literal top-level fields).
      final payload = {'funds': funds, 'updatedAt': DateTime.now().toUtc().toIso8601String()};
      var sent = false;
      if (LanFirestoreGate.isLanDesk) {
        sent = LanFirestoreGate.relayWrite(cloudPath, payload);
      } else {
        await CloudDb.instance.doc(cloudPath).set(payload, SetOptions(merge: true)).timeout(const Duration(seconds: 15));
        sent = true;
      }
      if (sent && Hive.isBoxOpen(boxName)) {
        final left = _pending().toSet()..removeAll(pending);
        await Hive.box(boxName).put(pendingKey, left.toList());
      }
    } catch (e, st) {
      logQuiet(e, st, 'branch_operations_fund#upload');
    } finally {
      _uploading = false;
    }
  }
}
