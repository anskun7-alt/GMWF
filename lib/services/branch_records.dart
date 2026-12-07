// lib/services/branch_records.dart
//
// A branch record lives under ONE key of the branches box: `branch:<lowercase id>`.
//
// Before 2026-12-07 a record was kept under three keys (`branch:<id>`, `<id>` and
// `branch_<id>`) and different screens wrote different ones, so the copies drifted
// apart (contacts under one key, offboarding under another, a short {id, name} record
// over a full one).
//
// Now:
//   • every reader uses [get] / [all]; every writer uses [update] (or
//     `BranchDeskSettings` for dated desk settings and cloud merges, which writes
//     through [write] here);
//   • a write always joins whatever copies exist, saves the result under the one key
//     and MOVES the other copies to the box `local_branches_merged` (nothing is erased);
//   • [migrate] does the same for every branch once per PC
//     (`app_flags` → `branch_records_one_key_v1`);
//   • until that has run, [get] / [all] join the old copies when reading, so nothing is
//     lost and no list shows a branch twice.
//
// Joining rule (unchanged from `BranchDeskSettings`): the `branch:<id>` copy has the
// last word, fields only another copy holds are kept (at every level of nested maps),
// and a stub ({id, name} only) just fills blanks.

import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart' show Timestamp;
import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'local_storage_service.dart';

/// What a [BranchRecords.write] did.
class BranchRecordWrite {
  const BranchRecordWrite({required this.before, required this.after, required this.changed});

  /// The joined record before the write (null: nothing was stored).
  final Map<String, dynamic>? before;

  /// The record now stored under the one key (null: nothing stored, nothing written).
  final Map<String, dynamic>? after;

  /// Whether the stored record's content changed.
  final bool changed;
}

class BranchRecords {
  BranchRecords._();

  /// `app_flags` key of the one-time move to one key per branch.
  static const String flagKey = 'branch_records_one_key_v1';
  static const String flagsBox = 'app_flags';

  /// Where the old copies (`<id>`, `branch_<id>`, odd keys) are kept after the move:
  /// key = the old key, value = the old record + `movedAt` + `movedFromKey`.
  static const String backupBox = 'local_branches_merged';

  /// Marks a record that holds only a branch's id and name.
  static const String stubMark = 'isStub';

  /// Reads start the move in the background when they meet an old copy. Tests that
  /// look at the old keys themselves can switch it off.
  @visibleForTesting
  static bool lazyMigration = true;

  // ── Ids and keys ───────────────────────────────────────────────────────────

  /// The same folding the desks always used for the record key: lower case, trimmed.
  static String clean(String branchId) => branchId.toLowerCase().trim();

  static bool _isReal(String b) => b.isNotEmpty && b != 'all' && b != 'global';

  /// The one key a branch record is stored under.
  static String keyOf(String branchId) => 'branch:${clean(branchId)}';

  static Box? get _box =>
      Hive.isBoxOpen(LocalStorageService.branchesBox) ? Hive.box(LocalStorageService.branchesBox) : null;

  static String _valueId(Map v) => clean((v['id'] ?? v['branchId'] ?? '').toString());

  /// The branch a stored entry belongs to: the key says it (`branch:<id>`,
  /// `branch_<id>`, `<id>`); a record kept under some other plain key belongs to the
  /// id written inside it (the old lookup found those by scanning for the id).
  static String _idOf(dynamic key, Map value) {
    if (key is String) {
      if (key.startsWith('branch:') || key.startsWith('branch_')) return clean(key.substring(7));
      final vid = _valueId(value);
      final kid = clean(key);
      return vid.isNotEmpty && vid != kid ? vid : kid;
    }
    return _valueId(value);
  }

  /// Keys holding a copy of branch [b]: the usual three; when none of them holds one,
  /// any entry that belongs to the branch.
  static List<dynamic> _copyKeys(Box box, String b) {
    final keys = <dynamic>[];
    for (final k in ['branch:$b', b, 'branch_$b']) {
      final v = box.get(k);
      if (v is Map && _idOf(k, v) == b) keys.add(k);
    }
    if (keys.isNotEmpty) return keys;
    for (final k in box.keys) {
      final v = box.get(k);
      if (v is Map && _idOf(k, v) == b) keys.add(k);
    }
    return keys;
  }

  /// Every branch in the box with the keys holding a copy of it (box order).
  static Map<String, List<dynamic>> _groups(Box box) {
    final out = <String, List<dynamic>>{};
    for (final k in box.keys) {
      final v = box.get(k);
      if (v is! Map) continue;
      final b = _idOf(k, v);
      if (b.isEmpty) continue;
      (out[b] ??= <dynamic>[]).add(k);
    }
    return out;
  }

  // ── Joining copies ─────────────────────────────────────────────────────────

  /// Plain copy (Hive-safe: maps with text keys, lists, text / numbers / booleans).
  static Object? plain(Object? v) {
    if (v is Map) return {for (final e in v.entries) e.key.toString(): plain(e.value)};
    if (v is List) return [for (final x in v) plain(x)];
    if (v is Timestamp) return v.toDate().toUtc().toIso8601String();
    if (v is DateTime) return v.toUtc().toIso8601String();
    if (v == null || v is String || v is num || v is bool) return v;
    return v.toString();
  }

  /// [from] laid over [into]: maps are joined at every level (keys only [into] has
  /// stay), anything else (lists included) is replaced.
  static Map<String, dynamic> overlay(Map into, Map from) {
    final out = <String, dynamic>{for (final e in into.entries) e.key.toString(): e.value};
    for (final e in from.entries) {
      final k = e.key.toString();
      final cur = out[k];
      out[k] = (cur is Map && e.value is Map) ? overlay(cur, e.value as Map) : e.value;
    }
    return out;
  }

  static bool same(Object? a, Object? b) => const DeepCollectionEquality().equals(a, b);

  /// A record that states nothing but the branch's id and name.
  static bool isStub(Map? record) {
    if (record == null) return false;
    if (record[stubMark] == true) return true;
    return record.keys.every((k) => k == 'id' || k == 'name');
  }

  /// The copies under [keys] joined into one, or null when there is none.
  static Map<String, dynamic>? _join(Box box, String b, List<dynamic> keys) {
    final canon = 'branch:$b';
    final order = <dynamic>[
      for (final k in keys) if (k != canon) k,
      if (keys.contains(canon)) canon,
    ];
    Map<String, dynamic>? full;
    Map<String, dynamic>? stub;
    for (final k in order) {
      final raw = box.get(k);
      if (raw is! Map) continue;
      final p = Map<String, dynamic>.from(plain(raw) as Map);
      if (isStub(raw)) {
        stub = stub == null ? p : overlay(stub, p);
      } else {
        full = full == null ? p : overlay(full, p);
      }
    }
    if (full == null) return stub;
    if (stub == null) return full;
    // A stub only fills blanks; it never has the last word over a fuller copy.
    return overlay(stub, full)..remove(stubMark);
  }

  // ── Reading ────────────────────────────────────────────────────────────────

  /// The record of a branch, or null. Do not change the returned map; use [update].
  static Map? get(String? branchId) {
    final b = clean(branchId ?? '');
    final box = _box;
    if (b.isEmpty || box == null) return null;
    final keys = _copyKeys(box, b);
    if (keys.isEmpty) return null;
    final canon = 'branch:$b';
    if (keys.length == 1 && keys.first == canon) return box.get(canon) as Map;
    _kick();
    if (keys.length == 1) return box.get(keys.first) as Map;
    return _join(box, b, keys);
  }

  /// Whether this PC holds a record of the branch.
  static bool has(String? branchId) => get(branchId) != null;

  /// A field of a branch record (null when the branch or the field is unknown).
  static Object? field(String? branchId, String name) => get(branchId)?[name];

  /// One record per branch (old copies joined, never a branch twice), in box order.
  /// Each row is a copy of the stored record, exactly as stored (a record saved without
  /// an `id` field has none here either; use [allById] for the id of the key).
  static List<Map<String, dynamic>> all() => allById().values.toList();

  /// [all] keyed by the branch id of the key (lower case).
  static Map<String, Map<String, dynamic>> allById() {
    final box = _box;
    if (box == null) return const <String, Map<String, dynamic>>{};
    final out = <String, Map<String, dynamic>>{};
    var oldSeen = false;
    for (final e in _groups(box).entries) {
      final canon = 'branch:${e.key}';
      final single = e.value.length == 1;
      if (!single || e.value.first != canon) oldSeen = true;
      final rec = single ? box.get(e.value.first) : _join(box, e.key, e.value);
      if (rec is! Map) continue;
      out[e.key] = Map<String, dynamic>.from(rec);
    }
    if (oldSeen) _kick();
    return out;
  }

  /// The ids (lower case) of every branch this PC holds a record of.
  static List<String> ids() {
    final box = _box;
    return box == null ? const <String>[] : _groups(box).keys.toList();
  }

  /// Listens to the one record of a branch.
  static ValueListenable<Box>? listenable(String branchId) => _box?.listenable(keys: [keyOf(branchId)]);

  // ── Writing ────────────────────────────────────────────────────────────────

  static Future<Box> _open(String name) async => Hive.isBoxOpen(name) ? Hive.box(name) : await Hive.openBox(name);

  /// Copies the entries under [keys] into the backup box (written to disk before the
  /// caller removes them). Returns the keys that are safely kept.
  static Future<Set<dynamic>> _backup(Box box, List<dynamic> keys) async {
    final kept = <dynamic>{};
    try {
      final bak = await _open(backupBox);
      final at = DateTime.now().toUtc().toIso8601String();
      for (final k in keys) {
        final raw = box.get(k);
        if (raw is! Map) continue;
        final rec = Map<String, dynamic>.from(plain(raw) as Map);
        var bk = k.toString();
        final prev = bak.get(bk);
        if (prev is Map) {
          final p = Map<String, dynamic>.from(plain(prev) as Map)
            ..remove('movedAt')
            ..remove('movedFromKey');
          if (same(p, rec)) {
            kept.add(k);
            continue;
          }
          bk = '$bk#$at'; // an earlier, different copy is already kept under the old key
        }
        await bak.put(bk, {...rec, 'movedAt': at, 'movedFromKey': k.toString()});
        kept.add(k);
      }
      await bak.flush();
    } catch (e) {
      debugPrint('[BranchRecords] old copies not moved yet: $e');
      return <dynamic>{};
    }
    return kept;
  }

  /// The one write path. Joins the copies of the branch, lets [change] work on the
  /// joined record (null when nothing is stored; return null to write nothing), saves
  /// the result under `branch:<id>` and moves the other copies to the backup box.
  static Future<BranchRecordWrite> write(
    String branchId,
    Map<String, dynamic>? Function(Map<String, dynamic>? current) change,
  ) async {
    final b = clean(branchId);
    final box = _box;
    if (b.isEmpty || box == null) return const BranchRecordWrite(before: null, after: null, changed: false);
    final canon = 'branch:$b';
    final old = [for (final k in _copyKeys(box, b)) if (k != canon) k];
    final kept = old.isEmpty ? const <dynamic>{} : await _backup(box, old);

    // From here to the put nothing waits: the record is read, changed and stored in one
    // step, so no other write can slip in between.
    final keys = _copyKeys(box, b);
    final before = _join(box, b, keys);
    final next = change(before == null ? null : Map<String, dynamic>.from(before));
    if (next == null) return BranchRecordWrite(before: before, after: before, changed: false);
    final stored = box.get(canon);
    final changed = !(stored is Map && same(plain(stored), next));
    final waits = <Future<void>>[];
    if (changed) waits.add(box.put(canon, next));
    final gone = [for (final k in keys) if (k != canon && kept.contains(k)) k];
    if (gone.isNotEmpty) waits.add(box.deleteAll(gone));
    await Future.wait(waits);
    return BranchRecordWrite(before: before, after: next, changed: changed);
  }

  /// Merges [fields] into the record of a branch (nested maps are joined, lists and
  /// plain values replaced; nothing else in the record changes). Creates the record
  /// when the branch is unknown. [full]: the caller holds the whole record, so a
  /// "stub" mark is taken off.
  static Future<Map<String, dynamic>?> update(String branchId, Map fields, {bool full = false}) async {
    final b = clean(branchId);
    if (!_isReal(b)) return null;
    final incoming = Map<String, dynamic>.from(plain(fields) as Map);
    final res = await write(b, (current) {
      final out = overlay(current ?? <String, dynamic>{'id': branchId.trim()}, incoming);
      out['id'] ??= branchId.trim();
      if (full) out.remove(stubMark);
      return out;
    });
    return res.after;
  }

  // ── One-time move to one key ───────────────────────────────────────────────

  static Future<Map<String, int>>? _running;
  static int _lazyFailures = 0;

  static void _kick() {
    if (!lazyMigration || _running != null || _lazyFailures >= 3) return;
    unawaited(migrate(force: true).then((r) {
      if ((r['moved'] ?? 0) == 0) _lazyFailures++; // nothing could be moved: do not retry for ever
    }));
  }

  /// Once per PC (and again whenever a read meets an old copy): every branch's copies
  /// are joined into `branch:<id>` and the other copies moved to [backupBox]. Safe to
  /// run twice or to be cut short: the backup is on disk before a copy is removed, and
  /// a second run finds nothing left to do.
  static Future<Map<String, int>> migrate({bool force = false}) {
    final running = _running;
    if (running != null) return running;
    final run = _migrate(force: force).whenComplete(() => _running = null);
    _running = run;
    return run;
  }

  static Future<Map<String, int>> _migrate({required bool force}) async {
    try {
      final box = _box;
      if (box == null) return const <String, int>{};
      final flags = await _open(flagsBox);
      if (!force && flags.get(flagKey) != null) return const <String, int>{};
      var branches = 0, moved = 0;
      for (final e in _groups(box).entries.toList()) {
        final canon = 'branch:${e.key}';
        final old = e.value.where((k) => k != canon).length;
        if (old == 0) continue;
        await write(e.key, (current) => current);
        final left = _copyKeys(box, e.key).where((k) => k != canon).length;
        branches++;
        moved += old - left;
      }
      if (moved > 0) await box.flush();
      final stats = {'branches': branches, 'moved': moved};
      if (flags.get(flagKey) == null || moved > 0) {
        await flags.put(flagKey, {'at': DateTime.now().toUtc().toIso8601String(), ...stats});
      }
      if (moved > 0) debugPrint('[BranchRecords] one key per branch: $stats');
      return stats;
    } catch (e, st) {
      debugPrint('[BranchRecords] move to one key failed (will retry next start): $e\n$st');
      return const <String, int>{};
    }
  }

  @visibleForTesting
  static void resetForTest() {
    _running = null;
    _lazyFailures = 0;
    lazyMigration = true;
  }
}
