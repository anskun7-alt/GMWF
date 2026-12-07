// lib/services/token_duplicate_merge.dart
//
// Merges EXACT copies of one token (user, 2026-12-05: "if we have double entered previously
// and they have same prescription and everything, fix exactly those records").
//
// Measured on a Gujrat PC (2026-12-05): 457 token numbers were stored more than once
// (3,171 copies), mostly Sep–Oct 2026, under keys like
// "gujrat-011026-GRT-002-COLLISION-COLL-1792749564951" — re-sends saved as new "collisions".
// One token was stored 13 times. 1,015 extra copies (146 tokens) are exact copies.
//
// A copy is merged only when, under one branch + token number, it belongs to the same person
// and NOTHING that matters differs:
//  - same name (a copy with a blank name joins the person whose copy has its entryUid, or the
//    only person of that number);
//  - same medicines (or none in every copy), same CNIC, same patient id;
//  - same dispense status, or "not yet" in some copies and "dispensed" in others (the same
//    visit saved before and after dispensing; user 2026-12-05) — the kept copy then takes the
//    dispensed state and uploads again.
// Anything else (another CNIC, other medicines, cancelled / reversed vs dispensed, two
// different people under one old-format number) is left exactly as it is.
//
// Nothing is deleted: each extra copy is written to [mergedBox] (same key, plus mergedInto /
// mergedAt / mergedBy), flushed, and only then removed from the token box. The kept copy only
// gains fields it did not have (never overwritten; ids and upload flags never copied).
// Runs on every start (old copies can come back from a desk's re-send backlog); a run with
// nothing to merge changes nothing. The last run with merges is kept in app_flags.

import 'package:flutter/foundation.dart';

import 'local_storage_service.dart';

class TokenMergePlan {
  const TokenMergePlan(this.keep, this.extras, {this.besideMain = false});
  final dynamic keep;
  final List<dynamic> extras;

  /// True for [TokenDuplicateMerge.planCopiesBesideMain]: "-COLLISION-" copies of the main token.
  final bool besideMain;
}

class TokenDuplicateMerge {
  TokenDuplicateMerge._();

  static const String mergedBox = 'local_entries_merged';
  static const String reportKey = 'token_duplicate_merge_v1_report';
  static const String repairId = 'token_duplicate_merge_v1';
  static bool _running = false;

  /// Fields never copied from an extra copy into the kept one (identity and upload state).
  static const Set<String> _neverCopy = {
    'entryUid', 'hasCollision', 'collisionDetectedAt', 'id', 'key', 'serial', 'branchId',
    'synced', 'syncStatus', 'pendingSync', 'cloudSyncedAt', 'syncedAt', 'lanPushedAt',
    'lanPushSig', 'prescriptionSynced', 'dispenseSynced', 'syncRepairedBy',
    'mergedInto', 'mergedAt', 'mergedBy',
  };

  /// Dispense states meaning "not dispensed yet".
  static const Set<String> _notYet = {'pending', 'null', 'waiting', 'not dispensed', 'not_dispensed'};

  static bool isDispensed(Map v) => _norm(v['dispenseStatus']) == 'dispensed';

  static String _norm(Object? v) =>
      (v ?? '').toString().toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim();

  static String _name(Map v) {
    final n = _norm(v['patientName'] ?? v['name'] ?? v['fullName']);
    return (n == 'null' || n == 'unknown' || n == 'unknown patient') ? '' : n;
  }

  static String medicinesOf(Map v) {
    final rx = v['prescription'] is Map ? v['prescription'] as Map : const {};
    final list = v['medicines'] ?? v['prescriptions'] ?? rx['medicines'] ?? rx['prescriptions'];
    if (list is! List) return '';
    final items = [
      for (final m in list)
        if (m is Map)
          '${_norm(m['name'] ?? m['medicineName'])}|${_norm(m['dose'])}|${_norm(m['quantity'] ?? m['qty'])}'
              '|${_norm(m['timing'] ?? m['frequency'])}|${_norm(m['days'])}'
        else
          _norm(m),
    ]..sort();
    return items.join(';');
  }

  static Set<String> _values(Iterable<Map> copies, String Function(Map) f) =>
      {for (final c in copies) f(c)}..remove('');

  /// Which copies merge into which. Pure; [entries] is key → stored token.
  static List<TokenMergePlan> plan(Map<dynamic, Map> entries) {
    final groups = <String, List<MapEntry<dynamic, Map>>>{};
    entries.forEach((k, v) {
      final serial = (v['serial'] ?? '').toString().toUpperCase().trim();
      if (serial.isEmpty) return;
      final branch = (v['branchId'] ?? '').toString().toLowerCase().trim();
      (groups['$branch|$serial'] ??= []).add(MapEntry(k, v));
    });

    final out = <TokenMergePlan>[];
    for (final g in groups.entries) {
      if (g.value.length < 2) continue;
      final branch = g.key.split('|').first;
      final serial = g.key.substring(branch.length + 1);

      // People under this number; blank-name copies join by entryUid, or the only person.
      final people = <String, List<MapEntry<dynamic, Map>>>{};
      final blanks = <MapEntry<dynamic, Map>>[];
      for (final e in g.value) {
        final n = _name(e.value);
        if (n.isEmpty) {
          blanks.add(e);
        } else {
          (people[n] ??= []).add(e);
        }
      }
      for (final b in blanks) {
        final uid = (b.value['entryUid'] ?? '').toString();
        String? home;
        if (uid.isNotEmpty) {
          for (final p in people.entries) {
            if (p.value.any((e) => (e.value['entryUid'] ?? '').toString() == uid)) {
              home = p.key;
              break;
            }
          }
        }
        if (home == null && people.length == 1) home = people.keys.first;
        if (home != null) people[home]!.add(b); // a blank copy with no home stays as it is
      }

      for (final p in people.values) {
        if (p.length < 2) continue;
        final copies = p.map((e) => e.value);
        if (_values(copies, medicinesOf).length > 1) continue;
        // Dispense: all the same, or "not yet" in some copies and "dispensed" in others (the
        // same visit saved before and after dispensing; user 2026-12-05). Any other status
        // difference (cancelled, reversed, partial…) is left alone.
        final done = _values(copies, (c) => _norm(c['dispenseStatus']))..removeAll(_notYet);
        if (done.length > 1 || (done.isNotEmpty && done.single != 'dispensed')) {
          if (_values(copies, (c) => _norm(c['dispenseStatus'])).length > 1) continue;
        }
        if (_values(copies, (c) => _norm(c['patientCnic'] ?? c['cnic'])).length > 1) continue;
        if (_values(copies, (c) => _norm(c['patientId'])).length > 1) continue;
        final keep = _pickKeep(p, branch, serial);
        out.add(TokenMergePlan(keep.key, [for (final e in p) if (!identical(e, keep)) e.key]));
      }
    }
    return out;
  }

  static String _digits(Object? v) => (v ?? '').toString().replaceAll(RegExp(r'[^0-9]'), '');

  /// Whether a "-COLLISION-" [copy] is the same visit as the [main] token it sits beside
  /// (user, 2026-12-07, after a dry run: 432 of 1,271 copies on one PC). Same name (or blank
  /// in one), same medicines (or none in one), the same CNIC digits (or none in one), and no
  /// clash in the dispense state. The patient id and time fields may differ: they are what
  /// the re-sends changed. A different name is never merged here; a different CNIC only
  /// when the name and the medicines are written in both and equal (see below).
  static bool sameVisitAsMain(Map copy, Map main) {
    final xn = _name(copy), pn = _name(main);
    if (xn.isNotEmpty && pn.isNotEmpty && xn != pn) return false;
    final xm = medicinesOf(copy), pm = medicinesOf(main);
    if (xm.isNotEmpty && pm.isNotEmpty && xm != pm) return false;
    final xd = _norm(copy['dispenseStatus']), pd = _norm(main['dispenseStatus']);
    bool notYet(String s) => s.isEmpty || _notYet.contains(s);
    if (xd != pd && !notYet(xd) && !notYet(pd)) return false;
    final xc = _digits(copy['patientCnic'] ?? copy['cnic']), pc = _digits(main['patientCnic'] ?? main['cnic']);
    if (xc.isNotEmpty && pc.isNotEmpty && xc != pc) {
      // Another CNIC (user, 2026-12-07: "also move the 744 with different cnic"): the same
      // visit with its CNIC corrected. Only with proof on both sides: the name AND the
      // medicines are written in both and equal. A blank name or no medicines in one of
      // them could be another patient, so that copy stays.
      return xn.isNotEmpty && pn.isNotEmpty && xm.isNotEmpty && pm.isNotEmpty;
    }
    return true;
  }

  /// "-COLLISION-" copies that are the same visit as the main token stored under the key in
  /// front of "-COLLISION-". Copies named in [skip] (already planned) are left out. Pure.
  static List<TokenMergePlan> planCopiesBesideMain(Map<dynamic, Map> entries, {Set<dynamic> skip = const {}}) {
    final byMain = <dynamic, List<dynamic>>{};
    for (final e in entries.entries) {
      if (skip.contains(e.key)) continue;
      final ks = e.key.toString();
      final i = ks.indexOf('-COLLISION-');
      if (i < 0) continue;
      final mainKey = ks.substring(0, i);
      final main = entries[mainKey];
      if (main == null || skip.contains(mainKey)) continue;
      if (!sameVisitAsMain(e.value, main)) continue;
      (byMain[mainKey] ??= []).add(e.key);
    }
    return [for (final m in byMain.entries) TokenMergePlan(m.key, m.value, besideMain: true)];
  }

  /// Canonical key first, then a copy with upload proof, then the fullest, then the oldest.
  static MapEntry<dynamic, Map> _pickKeep(List<MapEntry<dynamic, Map>> copies, String branch, String serial) {
    final canonical = '$branch-$serial'.toLowerCase();
    int score(MapEntry<dynamic, Map> e) {
      var s = 0;
      if (e.key.toString().toLowerCase() == canonical) s += 1000;
      if (LocalStorageService.hasCloudUploadProof(e.value)) s += 100;
      if (!e.key.toString().toUpperCase().contains('COLLISION')) s += 10;
      return s;
    }

    final sorted = [...copies]..sort((a, b) {
        final d = score(b).compareTo(score(a));
        if (d != 0) return d;
        final f = b.value.length.compareTo(a.value.length);
        if (f != 0) return f;
        return (a.value['createdAt'] ?? '').toString().compareTo((b.value['createdAt'] ?? '').toString());
      });
    return sorted.first;
  }

  /// The kept copy plus every field it lacks from the extras (never overwrites).
  @visibleForTesting
  static Map<String, dynamic> fillBlanks(Map keep, Iterable<Map> extras, {bool honourExtraPending = true}) {
    final out = Map<String, dynamic>.from(keep);
    for (final x in extras) {
      x.forEach((k, v) {
        final key = k.toString();
        if (_neverCopy.contains(key) || v == null) return;
        if (!out.containsKey(key) || LocalStorageService.isPlaceholderValue(out[key])) out[key] = v;
      });
    }
    // The same visit saved before and after dispensing: the kept copy takes the dispensed
    // state (dispense fields, and "completed" over a not-finished status) and uploads again so
    // the cloud gets it too.
    var dispenseTaken = false;
    if (!isDispensed(out)) {
      Map? doneCopy;
      for (final x in extras) {
        if (isDispensed(x)) {
          doneCopy = x;
          break;
        }
      }
      if (doneCopy != null) {
        doneCopy.forEach((k, v) {
          final key = k.toString();
          if (v == null || key == 'dispenseSynced') return;
          if (key.startsWith('dispens') || key == 'deductedBatches' || key == 'stockMoves') out[key] = v;
        });
        final st = _norm(out['status']);
        if (st.isEmpty || st == 'pending' || st == 'waiting' || st == 'in_progress') {
          out['status'] = doneCopy['status'] ?? 'completed';
        }
        out['mergedDispenseFrom'] = repairId;
        dispenseTaken = true;
      }
    }
    if (dispenseTaken) {
      out['pendingSync'] = true;
      out['synced'] = false;
      out['syncStatus'] = 'pending';
      out.remove('lanPushedAt');
    }

    // An unsent extra on a PC whose kept copy never reached the cloud: the kept one uploads.
    final extraPending = extras.any((x) => x['pendingSync'] == true || x['syncStatus'] == 'pending');
    // Not for collision copies beside the main token: their "not uploaded" mark is a left-over
    // of the re-sends, and honouring it would upload downloaded tokens again.
    if (honourExtraPending && extraPending && !LocalStorageService.hasCloudUploadProof(out)) {
      out['pendingSync'] = true;
      out['synced'] = false;
      out['syncStatus'] = 'pending';
    }
    return out;
  }

  /// Merges exact copies in the token box. [dryRun] only counts. Never throws.
  static Future<Map<String, int>> run({bool dryRun = false}) async {
    final stats = <String, int>{'tokens': 0, 'kept': 0, 'merged': 0, 'besideMain': 0};
    if (_running) return stats;
    _running = true;
    try {
      final box = await LocalStorageService.ensureBoxOpen(LocalStorageService.entriesBox);
      final entries = <dynamic, Map>{};
      var n = 0;
      for (final k in box.keys.toList()) {
        if (++n % 300 == 0) await Future<void>.delayed(const Duration(milliseconds: 2));
        final v = box.get(k);
        if (v is Map) entries[k] = v;
      }
      stats['tokens'] = entries.length;
      final plans = plan(entries);
      // Then the collision copies that are the same visit as their main token.
      final planned = <dynamic>{for (final p in plans) ...p.extras};
      final beside = planCopiesBesideMain(entries, skip: planned);
      stats['besideMain'] = beside.fold(0, (s, p) => s + p.extras.length);
      plans.addAll(beside);
      stats['kept'] = plans.length;
      stats['merged'] = plans.fold(0, (s, p) => s + p.extras.length);
      if (dryRun || plans.isEmpty) return stats;

      final merged = await LocalStorageService.ensureBoxOpen(mergedBox);
      final nowIso = DateTime.now().toIso8601String();
      var done = 0;
      for (final p in plans) {
        if (++done % 25 == 0) await Future<void>.delayed(const Duration(milliseconds: 2));
        final extras = [for (final k in p.extras) entries[k]!];
        // 1. Copies first into the merged box (kept for good), flushed.
        for (var i = 0; i < p.extras.length; i++) {
          await merged.put(p.extras[i], {
            ...Map<String, dynamic>.from(extras[i]),
            'mergedInto': p.keep.toString(),
            'mergedAt': nowIso,
            'mergedBy': repairId,
            if (p.besideMain) 'mergedRule': 'copy_beside_main',
          });
        }
        await merged.flush();
        // 2. The kept copy gains missing fields; 3. the extras leave the token box.
        // A main token changed by an earlier plan of this run is read back from the box.
        final keepNow = box.get(p.keep);
        final keep = keepNow is Map ? keepNow : entries[p.keep]!;
        final filled = fillBlanks(keep, extras, honourExtraPending: !p.besideMain);
        if (filled.length != keep.length ||
            filled['pendingSync'] != keep['pendingSync'] ||
            filled['dispenseStatus'] != keep['dispenseStatus']) {
          await box.put(p.keep, filled);
        }
        await box.deleteAll(p.extras);
      }
      LocalStorageService.invalidateLocalEntriesCache();
      final flags = await LocalStorageService.ensureBoxOpen('app_flags');
      await flags.put(reportKey, {'at': nowIso, 'stats': stats});
      debugPrint('[TokenDuplicateMerge] $stats');
    } catch (e, st) {
      debugPrint('[TokenDuplicateMerge] failed (next start retries): $e\n$st');
    } finally {
      _running = false;
    }
    return stats;
  }
}
