// lib/services/stock/stock_cloud.dart
//
// Cloud side of the stock book.
//
// Upload: movements are grouped per medicine batch and applied in ONE Firestore transaction
// per batch. The stock document remembers the ids of the last [StockLedger.baseOpsCap]
// movements it contains (`lastOps`) and a revision counter (`rev`). The transaction skips
// every movement already in `lastOps`, so a movement sent twice — by the desk and again by
// the LAN server, after a lost acknowledgement, from a replay — still counts once.
//
// Download: reads only the pool's own collection and hands each document to the ledger
// as a confirmed base (quantity + rev + lastOps). The ledger adds the movements the cloud
// does not have yet. No timestamps are compared and nothing is floored.

import 'package:gmwf/utils/quiet_log.dart';
import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';

import '../cloud/cloud_db.dart';
import '../cloud/cloud_usage_meter.dart';
import '../cloud/sync_log.dart';
import '../local_storage_service.dart';
import '../quota_service.dart';
import 'stock_base_log.dart';
import 'stock_ledger.dart';
import 'stock_movement.dart';
import 'stock_pool.dart';
import 'stock_shelf_count.dart';
import 'stock_wipe_service.dart';

class StockCloud {
  StockCloud._();

  static const Duration _timeout = Duration(seconds: 30);
  static bool _uploading = false;
  static bool get isUploading => _uploading;

  static String wipeMetaDocId(StockPool pool) => 'wipe_${pool.collection}';
  static String wipeMetaPath(StockPool pool) =>
      'branches/${pool.cloudBranch}/inventory_meta/${wipeMetaDocId(pool)}';

  static DocumentReference<Map<String, dynamic>> wipeMetaRef(StockPool pool) =>
      FirebaseFirestore.instance
          .collection('branches')
          .doc(pool.cloudBranch)
          .collection('inventory_meta')
          .doc(wipeMetaDocId(pool));

  static DocumentReference<Map<String, dynamic>> docRef(StockPool pool, String medicineId) =>
      FirebaseFirestore.instance
          .collection('branches')
          .doc(pool.cloudBranch)
          .collection(pool.collection)
          .doc(medicineId);

  /// The pure part of the upload transaction: given the cloud document as it is and the
  /// movements to add, returns the fields to write (null = nothing new).
  @visibleForTesting
  static Map<String, dynamic>? mergeIntoDoc(Map<String, dynamic>? current, List<StockMovement> moves,
      {Map<String, dynamic>? details}) {
    final cur = current ?? const <String, dynamic>{};
    final lastOps = (cur['lastOps'] is List ? (cur['lastOps'] as List) : const []).map((e) => e.toString()).toList();
    final known = lastOps.toSet();
    final fresh = <StockMovement>[];
    for (final m in moves) {
      if (known.add(m.opId)) fresh.add(m);
    }
    if (fresh.isEmpty) return null;
    final q = cur['quantity'];
    final rawBase = q is num ? q.toDouble() : double.tryParse(q?.toString() ?? '') ?? 0.0;
    var running = rawBase < 0 ? 0.0 : rawBase;
    fresh.sort((a, b) {
      final c = a.at.compareTo(b.at);
      return c != 0 ? c : a.opId.compareTo(b.opId);
    });
    for (final m in fresh) {
      running += m.delta;
      if (running < 0) running = 0.0;
    }
    final r = cur['rev'];
    final rev = (r is num ? r.toInt() : int.tryParse(r?.toString() ?? '') ?? 0) + 1;
    final ops = [...lastOps, ...fresh.map((m) => m.opId)];
    final capped = ops.length > StockLedger.baseOpsCap ? ops.sublist(ops.length - StockLedger.baseOpsCap) : ops;
    final out = <String, dynamic>{
      'quantity': double.parse((running < 0 ? 0.0 : running).toStringAsFixed(4)),
      'rev': rev,
      'lastOps': capped,
      '_applied': fresh.map((m) => m.opId).toList(), // stripped before writing
    };
    if (current == null && details != null) {
      final d = Map<String, dynamic>.from(details)
        ..removeWhere((k, _) => const {
              'base', 'rev', 'baseOps', 'quantity', 'quantityRaw', 'stock', 'lastOps', 'updatedAt', 'lastUpdated', 'deleted',
            }.contains(k));
      out.addAll(d);
    }
    return out;
  }

  /// Uploads this PC's pending movements (all, or of one branch). Never throws.
  /// Returns how many movements are now in the cloud.
  /// [onlyItems]: just these batches ("pool|medicine id").
  static Future<int> uploadPending({String? branch, Set<String>? onlyItems}) async {
    if (_uploading) return 0;
    // Daily Firestore quota used up: wait for the pause to end (movements stay queued).
    if (QuotaService.isPausedForDailyReset) return 0;
    _uploading = true;
    var done = 0;
    try {
      try {
        await flushDeferred();
      } catch (e, st) { logQuiet(e, st, 'stock_cloud#1'); }
      // Wipe records that could not be written at wipe time (2026-12-12).
      try {
        await StockWipeMarkers.flush();
      } catch (e, st) { logQuiet(e, st, 'stock_cloud#wipemarker'); }
      // Shelf counts not sent yet (2026-12-14).
      try {
        await StockShelfCount.flush();
      } catch (e, st) { logQuiet(e, st, 'stock_cloud#shelfcount'); }
      final pending = StockLedger.pendingUpload(branch: branch);
      final byItem = <String, List<StockMovement>>{};
      for (final m in pending) {
        if (onlyItems != null && !onlyItems.contains(m.itemKey)) continue;
        byItem.putIfAbsent(m.itemKey, () => []).add(m);
      }
      for (final group in byItem.values) {
        if (QuotaService.isPausedForDailyReset) break;
        final first = group.first;
        final pool = StockPool.fromKey(first.pool);
        if (pool == null) continue;
        final details = StockLedger.item(first.pool, first.medicineId);
        try {
          final res = await _applyGroup(pool, first.medicineId, group, details);
          done += group.length;
          if (res == null) {
            // Orphan negative movement for a wiped/deleted batch — mark handled so it does
            // not recreate a nameless ghost doc in Firestore or Hive.
            await StockLedger.markInCloud(group.map((m) => m.opId));
            continue;
          }
          await StockLedger.markInCloud(group.map((m) => m.opId), cloudRev: res.rev);
          await StockLedger.applyBase(
            pool: pool.key,
            medicineId: first.medicineId,
            base: res.quantity,
            rev: res.rev,
            baseOps: res.lastOps,
            source: StockBaseSource.cloudUpload,
          );
        } catch (e) {
          if (QuotaService.isQuotaError(e) || e.toString().contains('429')) {
            // One sync-log line, pause, stop this pass (never a crash-log entry).
            QuotaService.pauseUntilDailyReset(reason: 'Firestore quota used up (stock upload)');
            noteCloudFailure('stock upload paused: daily quota used up (${first.itemKey})');
            break;
          }
          if (e is TimeoutException) {
            noteCloudFailure('stock upload timed out (${first.itemKey}), will retry');
            break;
          }
          debugPrint('[StockCloud] upload ${first.itemKey} failed (will retry): $e');
        }
      }
    } finally {
      _uploading = false;
    }
    return done;
  }

  static Future<({double quantity, int rev, List<String> lastOps})?> _applyGroup(
      StockPool pool, String medicineId, List<StockMovement> moves, Map<String, dynamic>? details) async {
    final ref = docRef(pool, medicineId);
    var wrote = false;
    final txFuture = FirebaseFirestore.instance.runTransaction((tx) async {
      wrote = false; // a retried transaction starts again
      final snap = await tx.get(ref);
      final cur = snap.exists ? snap.data() : null;
      // Never resurrect a wiped/deleted batch in Firestore from an orphan dispense movement.
      final netDelta = moves.fold<double>(0, (s, m) => s + m.delta);
      if (cur == null && details == null && netDelta <= 0) {
        return null;
      }
      final merged = mergeIntoDoc(cur, moves, details: details);
      if (merged == null) {
        final q = cur?['quantity'];
        return (
          quantity: q is num ? q.toDouble() : 0.0,
          rev: (cur?['rev'] as num?)?.toInt() ?? 0,
          lastOps: ((cur?['lastOps'] as List?) ?? const []).map((e) => e.toString()).toList(),
        );
      }
      merged.remove('_applied');
      final write = <String, dynamic>{
        ...merged,
        'updatedAt': FieldValue.serverTimestamp(),
        'lastUpdated': FieldValue.serverTimestamp(),
      };
      tx.set(ref, write, SetOptions(merge: true));
      wrote = true;
      return (
        quantity: (merged['quantity'] as num).toDouble(),
        rev: merged['rev'] as int,
        lastOps: (merged['lastOps'] as List).map((e) => e.toString()).toList(),
      );
    });
    // When the time limit ends the wait first, the transaction's own later failure (quota,
    // timeout) must not surface as an unhandled error in gmwf_crash.log.
    guardLateError(txFuture);
    final res = await txFuture.timeout(_timeout);
    // SDK transaction: not seen by CloudDb, so it is counted here (one write per batch).
    if (wrote) _countWrite(ref.path);
    return res;
  }

  static void _countWrite(String path) {
    try {
      QuotaService.recordWrites(1);
      CloudUsageMeter.recordWrites([path]);
    } catch (e, st) { logQuiet(e, st, 'stock_cloud#2'); }
  }

  /// Marks [f]'s eventual error as handled (the caller already stopped waiting for it).
  static void guardLateError(Future<Object?> f) {
    unawaited(f.then<void>((_) {}, onError: (Object _) {}));
  }

  static final Map<String, DateTime> _lastNote = {};

  /// One gmwf_sync.log line per kind of cloud failure per 10 minutes (quota and time-outs
  /// filled gmwf_crash.log with thousands of entries before, 2026-12-04).
  static void noteCloudFailure(String line) {
    final kind = line.split('(').first.trim();
    final now = DateTime.now();
    final last = _lastNote[kind];
    if (last != null && now.difference(last) < const Duration(minutes: 10)) return;
    _lastNote[kind] = now;
    try {
      SyncLog.write(line);
    } catch (e, st) { logQuiet(e, st, 'stock_cloud#3'); }
  }

  /// Writes medicine details (never quantity) for a batch, e.g. a new medicine or a name
  /// change. Never throws; returns false if it could not be written now.
  static Future<bool> saveDetails(StockPool pool, String medicineId, Map<String, dynamic> details,
      {bool fromDeferred = false}) async {
    final d = Map<String, dynamic>.from(details)
      ..removeWhere((k, _) => const {
            'base', 'rev', 'baseOps', 'quantity', 'quantityRaw', 'stock', 'lastOps', '_quantityDelta', 'updatedAt',
            'lastUpdated',
          }.contains(k));
    // A batch removed here never gets a live cloud copy from a late details write (a details
    // upload arriving after the removal re-created the document without its removed mark).
    if (StockLedger.item(pool.key, medicineId)?['deleted'] == true) d['deleted'] = true;
    // Quota pause: kept and written after the reset (2026-12-04), never dropped.
    if (QuotaService.isPausedForDailyReset) {
      await deferWrite(pool, medicineId, details: d);
      return false;
    }
    try {
      // Through CloudDb (2026-12-05): counted, and skipped when this PC already delivered
      // exactly these details (every restock with details and every LAN re-send of them
      // rewrote the document before).
      final w = CloudDb.instance
          .doc(docRef(pool, medicineId).path)
          .set({...d, 'updatedAt': FieldValue.serverTimestamp()}, SetOptions(merge: true));
      guardLateError(w);
      await w.timeout(_timeout);
      return true;
    } catch (e) {
      if (QuotaService.isQuotaError(e)) noteCloudFailure('stock details not written: daily quota used up ($medicineId)');
      debugPrint('[StockCloud] saveDetails $medicineId failed: $e');
      if (!fromDeferred) await deferWrite(pool, medicineId, details: d);
      return false;
    }
  }

  /// Marks a batch deleted in the cloud (kept for history; screens hide it).
  static Future<bool> markDeleted(StockPool pool, String medicineId, {bool fromDeferred = false}) async {
    if (QuotaService.isPausedForDailyReset) {
      await deferWrite(pool, medicineId, deleted: true);
      return false;
    }
    try {
      final w = CloudDb.instance
          .doc(docRef(pool, medicineId).path)
          .set({'deleted': true, 'updatedAt': FieldValue.serverTimestamp()}, SetOptions(merge: true));
      guardLateError(w);
      await w.timeout(_timeout);
      return true;
    } catch (e) {
      debugPrint('[StockCloud] markDeleted $medicineId failed: $e');
      if (!fromDeferred) await deferWrite(pool, medicineId, deleted: true);
      return false;
    }
  }

  // ── Deferred detail / delete writes (quota pause, no answer) ────────────────
  static const String deferredKey = 'stock_cloud_deferred_v1';

  /// Keeps one pending write per batch (newer details merge over older; a delete wins).
  @visibleForTesting
  static Future<void> deferWrite(StockPool pool, String medicineId,
      {Map<String, dynamic>? details, bool deleted = false}) async {
    try {
      if (!Hive.isBoxOpen('app_settings')) return;
      final box = Hive.box('app_settings');
      final all = Map<String, dynamic>.from((box.get(deferredKey) as Map?) ?? const {});
      final k = '${pool.key}|$medicineId';
      final prev = all[k] is Map ? Map<String, dynamic>.from(all[k] as Map) : <String, dynamic>{};
      final prevDetails = prev['details'] is Map ? Map<String, dynamic>.from(prev['details'] as Map) : <String, dynamic>{};
      all[k] = {
        'pool': pool.key,
        'id': medicineId,
        'details': {...prevDetails, ...?details},
        'deleted': deleted || prev['deleted'] == true,
        // Changes on every new write, so a send that started earlier never removes it.
        'rev': _nextRev(prev['rev']),
      };
      await box.put(deferredKey, all);
    } catch (e) {
      debugPrint('[StockCloud] defer write failed: $e');
    }
  }

  static int _nextRev(Object? prev) {
    final p = prev is int ? prev : int.tryParse('${prev ?? ''}') ?? 0;
    final t = DateTime.now().microsecondsSinceEpoch;
    return t > p ? t : p + 1;
  }

  @visibleForTesting
  static Map<String, dynamic> deferredWrites() {
    if (!Hive.isBoxOpen('app_settings')) return const {};
    return Map<String, dynamic>.from((Hive.box('app_settings').get(deferredKey) as Map?) ?? const {});
  }

  /// Sends the kept writes (called at the start of every upload pass). Stops on the pause.
  static Future<void> flushDeferred() async {
    final all = deferredWrites();
    if (all.isEmpty) return;
    for (final e in all.entries) {
      if (QuotaService.isPausedForDailyReset) return;
      final v = e.value is Map ? Map<String, dynamic>.from(e.value as Map) : null;
      final pool = v == null ? null : StockPool.fromKey(v['pool'].toString());
      var ok = true;
      if (pool != null) {
        final id = v!['id'].toString();
        final details = v['details'] is Map ? Map<String, dynamic>.from(v['details'] as Map) : <String, dynamic>{};
        if (details.isNotEmpty) ok = await saveDetails(pool, id, details, fromDeferred: true);
        if (ok && v['deleted'] == true) ok = await markDeleted(pool, id, fromDeferred: true);
      }
      if (!ok) return; // try again next pass
      await removeDeferredIfUnchanged(e.key, v?['rev']);
    }
  }

  /// Removes a kept write after it was sent, but only if no newer change arrived while it was
  /// being sent (its rev is still the one the send started with).
  @visibleForTesting
  static Future<void> removeDeferredIfUnchanged(String key, Object? sentRev) async {
    final now = deferredWrites();
    final cur = now[key];
    final curRev = cur is Map ? cur['rev'] : null;
    if (cur != null && '${curRev ?? ''}' != '${sentRev ?? ''}') return;
    now.remove(key);
    await Hive.box('app_settings').put(deferredKey, now);
  }

  static String _syncKey(StockPool p) => 'stock_v2_${p.key.replaceAll('/', '_')}';

  /// Checks the cloud wipe marker for [pool] and purges local state if a newer master wipe
  /// happened on the server. Returns true if a new wipe was applied.
  static Future<bool> checkAndApplyCloudWipe(StockPool pool) async {
    try {
      final snap = await wipeMetaRef(pool)
          .get(const GetOptions(source: Source.server))
          .timeout(const Duration(seconds: 10));
      if (!snap.exists) return false;
      final wid = (snap.data()?['wipeId'] ?? '').toString().trim();
      if (wid.isEmpty || StockLedger.poolWipeId(pool.key) == wid) return false;
      // Ordered: purges only for a wipe newer than the one held here.
      final res = await StockLedger.applyOrderedWipe(pool.key, wid,
          wipedAtMs: snap.data()?['wipedAtMs'], source: 'cloud wipe marker (download)');
      return res.decision == StockWipeDecision.purge;
    } catch (_) {
      return false;
    }
  }

  /// Reads the pool's collection (only what changed since the last read, unless [full]) and
  /// gives every document to the ledger. Never throws. Returns the number of documents read.
  static Future<int> download(StockPool pool, {bool full = false}) async {
    try {
      final wiped = await checkAndApplyCloudWipe(pool);
      Query<Map<String, dynamic>> q =
          FirebaseFirestore.instance.collection('branches').doc(pool.cloudBranch).collection(pool.collection);
      final last = (full || wiped) ? null : LocalStorageService.getLastSyncedServerTimestamp(_syncKey(pool));
      final since = last == null ? null : DateTime.tryParse(last);
      if (since != null) q = q.where('updatedAt', isGreaterThan: Timestamp.fromDate(since));
      final snap = await q
          .get((full || wiped) ? const GetOptions(source: Source.server) : null)
          .timeout(const Duration(seconds: 45));
      Timestamp? maxTs;
      for (final doc in snap.docs) {
        await applyCloudDoc(pool, doc.id, doc.data());
        final ts = doc.data()['updatedAt'];
        if (ts is Timestamp && (maxTs == null || ts.compareTo(maxTs) > 0)) maxTs = ts;
      }
      if (maxTs != null) {
        await LocalStorageService.setLastSyncedServerTimestamp(
            _syncKey(pool), maxTs.toDate().toUtc().toIso8601String());
      } else if (wiped && snap.docs.isEmpty) {
        await LocalStorageService.setLastSyncedServerTimestamp(
            _syncKey(pool), DateTime.now().toUtc().toIso8601String());
      }
      return snap.docs.length;
    } catch (e) {
      debugPrint('[StockCloud] download ${pool.key} failed: $e');
      return 0;
    }
  }

  /// A wipe deletes every cloud stock document of the pool, so a live document last changed
  /// well before the wipe is a leftover the delete missed (or an old PC put back). Taking it in
  /// brought wiped stock back on one desk only: Haji Camp reception held ~30 such batches that
  /// the server and the doctor did not have (2026-12-24). One day of slack for PC clocks.
  /// A document with no change time is never judged by this rule.
  @visibleForTesting
  static bool isPreWipeLeftover({required int? docUpdatedAtMs, required int? wipedAtMs}) {
    if (docUpdatedAtMs == null || wipedAtMs == null || wipedAtMs <= 0) return false;
    return docUpdatedAtMs < wipedAtMs - const Duration(days: 1).inMilliseconds;
  }

  static final Set<String> _leftoverNoted = {};

  /// One cloud stock document → ledger.
  static Future<void> applyCloudDoc(StockPool pool, String id, Map<String, dynamic> data) async {
    if (data['deleted'] == true) {
      await StockLedger.markDeleted(pool.key, id);
      return;
    }
    final up = data['updatedAt'];
    if (isPreWipeLeftover(
      docUpdatedAtMs: up is Timestamp ? up.millisecondsSinceEpoch : null,
      wipedAtMs: StockLedger.poolWipedAtMs(pool.key),
    )) {
      if (_leftoverNoted.add('${pool.key}|$id')) {
        try {
          SyncLog.write('stock: cloud copy of $id (${pool.key}) is from before the wipe, not taken in');
        } catch (e, st) { logQuiet(e, st, 'stock_cloud#leftover'); }
      }
      return;
    }
    // A live cloud copy of a batch removed here that holds nothing new is an old copy whose
    // removal never reached the cloud: never take it back in; the uploading PC marks it.
    final cloudOps = ((data['lastOps'] as List?) ?? const []).map((e) => e.toString()).toList();
    if (StockLedger.isStaleCopyOfRemoved(pool.key, id, cloudOps)) {
      if (StockLedger.thisPcUploads?.call() ?? false) {
        noteCloudFailure('stock: old live copy of removed batch $id (${pool.key}) marked removed');
        unawaited(markDeleted(pool, id));
      }
      return;
    }
    final details = Map<String, dynamic>.from(data)
      ..removeWhere((k, v) => v is Timestamp || v is FieldValue);
    final q = data['quantity'];
    final rawQ = q is num ? q.toDouble() : double.tryParse(q?.toString() ?? '') ?? 0.0;
    await StockLedger.applyBase(
      pool: pool.key,
      medicineId: id,
      base: rawQ < 0 ? 0.0 : rawQ,
      rev: (data['rev'] as num?)?.toInt() ?? 0,
      baseOps: ((data['lastOps'] as List?) ?? const []).map((e) => e.toString()).toList(),
      details: details,
      source: StockBaseSource.cloudDownload,
    );
  }

  /// Weekly server check: compares this PC's confirmed figures with the cloud for [pool].
  /// Returns medicineId → (local base, cloud quantity) for every batch that differs although
  /// both are at the same revision (that should never happen; it is logged for admins).
  static Future<Map<String, (double, double)>> driftReport(StockPool pool) async {
    final out = <String, (double, double)>{};
    try {
      final snap = await FirebaseFirestore.instance
          .collection('branches')
          .doc(pool.cloudBranch)
          .collection(pool.collection)
          .get()
          .timeout(const Duration(seconds: 60));
      for (final doc in snap.docs) {
        final d = doc.data();
        if (d['deleted'] == true) continue;
        final local = StockLedger.item(pool.key, doc.id);
        final rawCloudQ = (d['quantity'] as num?)?.toDouble() ?? 0.0;
        final cloudQ = rawCloudQ < 0 ? 0.0 : rawCloudQ;
        final cloudRev = (d['rev'] as num?)?.toInt() ?? 0;
        if (local == null) {
          if (cloudQ != 0) out[doc.id] = (0.0, cloudQ);
          continue;
        }
        final localRev = (local['rev'] as num?)?.toInt() ?? 0;
        final rawLocalBase = (local['base'] as num?)?.toDouble() ?? 0.0;
        final localBase = rawLocalBase < 0 ? 0.0 : rawLocalBase;
        if (localRev == cloudRev && (localBase - cloudQ).abs() > 1e-6) out[doc.id] = (localBase, cloudQ);
        if (localRev < cloudRev) {
          // Simply behind: take the newer figure (this is normal catching up, not drift).
          await applyCloudDoc(pool, doc.id, d);
        }
      }
    } catch (e) {
      debugPrint('[StockCloud] driftReport ${pool.key} failed: $e');
    }
    return out;
  }

  /// Small helper for tests and diagnostics.
  static bool get hasMovesBox => Hive.isBoxOpen(StockLedger.movesBoxName);
}
