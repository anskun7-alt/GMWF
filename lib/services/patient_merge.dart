// Patients stored twice, patient clean-up and the CNIC conversion (DATA_MERGE_PLAN Steps B.1,
// B.2 and C, user 2026-12-05: "merge the duplicates first so no data is lost", "CNIC stored
// WITH dashes", clean-up rule = gender AND (CNIC or guardian CNIC)).
//
// DRY RUN FIRST: [PatientMerge.plan] only reads. The real run ([PatientMerge.run], once per PC
// behind the `patient_merge_v1` flag via [PatientMerge.runOnce]) is written and tested on temp
// Hive, but NOTHING in the app calls it yet: the user must see the dry-run numbers first.
//
// Nothing is erased:
// * every copy that is folded into the kept record is first written to `local_patients_merged`
//   (with `mergedInto`), then its key is removed from the patients box;
// * the kept record (dashed-CNIC key, newest value of each field, blanks filled from the
//   other copies) is uploaded; the cloud documents under the other spellings / token numbers
//   are MARKED `mergedInto` (`mark_patient_merged`), never `delete_patient` — the shared
//   deleted list holds every spelling, so a delete would hide the merged patient everywhere;
// * tokens and prescriptions are not rewritten (they already match with dashes stripped);
// * the clean-up uses the normal delete that keeps the medical history, after a copy of the
//   record went to `local_patients_merged` (`removedBy: patient_cleanup_v1`).

import 'package:gmwf/utils/quiet_log.dart';
import 'package:hive/hive.dart';

import 'local_storage_service.dart';
import 'patient_record_rules.dart';

class PatientMergeGroup {
  PatientMergeGroup({
    required this.identity,
    required this.keepKey,
    required this.keys,
    required this.merged,
    required this.categoryFixed,
  });

  /// `a:<13 digits>` (adult) or `c:<guardian digits>:<name key>` (child).
  final String identity;
  final String keepKey;

  /// Every key holding this patient (kept key included when it exists already).
  final List<String> keys;
  final Map<String, dynamic> merged;

  /// The merged category came from another copy or a token state was dropped.
  final bool categoryFixed;

  List<String> get moveKeys => [for (final k in keys) if (k != keepKey) k];
  bool get keepKeyIsNew => !keys.contains(keepKey);

  /// Shape of the keys, digits as 9 (counts only): e.g. "99999-9999999-9 + 9999999999999".
  String get shape {
    String mask(String s) => s.replaceAll(RegExp(r'\d'), '9').replaceAll(RegExp(r'[A-Za-z]+'), 'A');
    String one(String k) => k.contains('_child_') ? '${mask(k.split('_child_').first)}_child_*' : mask(k);

    return (keys.map(one).toList()..sort()).join(' + ');
  }
}

class PatientMergePlan {
  PatientMergePlan({
    required this.records,
    required this.groups,
    required this.identities,
    required this.skippedDeleted,
    required this.serialOrphans,
    required this.otherKeys,
    required this.singleCategoryFixes,
    required this.cnicConversions,
    required this.cleanup,
  });

  final int records;
  final int identities;
  final List<PatientMergeGroup> groups;

  /// Groups left alone because one copy is deleted (decided by hand).
  final int skippedDeleted;

  /// Records keyed by a token number with no CNIC / guardian identity (left alone).
  final int serialOrphans;

  /// Records whose key is neither a CNIC, a child id nor a token number (left alone).
  final int otherKeys;

  /// Single records whose category holds a token state (dropped on the real run).
  final int singleCategoryFixes;

  /// Records (after the merge) with a CNIC field still stored without dashes.
  final int cnicConversions;

  /// Clean-up (after the merge): keys of patients that fail the rule, with the reason counts.
  final PatientCleanupPlan cleanup;

  Map<String, Object> counts() {
    final shapes = <String, int>{};
    for (final g in groups) {
      shapes[g.shape] = (shapes[g.shape] ?? 0) + 1;
    }
    return {
      'patient records': records,
      'patients (identities)': identities,
      'patients stored under 2+ keys': groups.length,
      'keys that move to local_patients_merged': groups.fold<int>(0, (s, g) => s + g.moveKeys.length),
      'kept dashed keys that do not exist yet': groups.where((g) => g.keepKeyIsNew).length,
      'merged patients whose category is fixed': groups.where((g) => g.categoryFixed).length,
      'groups left alone (a copy is deleted)': skippedDeleted,
      'token-number records with no CNIC (left alone)': serialOrphans,
      'other keys (left alone)': otherKeys,
      'single records with a token state as category': singleCategoryFixes,
      'records with a CNIC still without dashes (after merge)': cnicConversions,
      'key shapes of the merged groups': shapes,
      ...cleanup.counts(),
    };
  }
}

class PatientCleanupPlan {
  PatientCleanupPlan({required this.keys, required this.noGender, required this.noIds, required this.byBranch});
  final List<String> keys;
  final int noGender;
  final int noIds;
  final Map<String, int> byBranch;

  Map<String, Object> counts() => {
        'clean-up: patients failing the rule': keys.length,
        'clean-up: no gender': noGender,
        'clean-up: no CNIC and no guardian CNIC': noIds,
        'clean-up: by branch': byBranch,
      };
}

class PatientMerge {
  PatientMerge._();

  static const String flag = 'patient_merge_v1';
  static const String cleanupFlag = 'patient_cleanup_v1';
  static const String mergedBox = 'local_patients_merged';

  static bool _blank(Object? v) {
    if (v == null) return true;
    if (v is Map) return v.isEmpty;
    if (v is List) return v.isEmpty;
    final s = v.toString().trim().toLowerCase();
    return s.isEmpty || s == 'null' || s == 'n/a' || s == 'none' || s == 'unknown' || s == '-' || s == '—';
  }

  static String _digits(Object? v) => (v ?? '').toString().replaceAll(RegExp(r'\D'), '');

  static bool _isDeleted(Map r) =>
      r['isDeleted'] == true || r['deleted'] == true || (r['status'] ?? '').toString().toLowerCase().trim() == 'deleted';

  static String _dashed(String digits13) =>
      '${digits13.substring(0, 5)}-${digits13.substring(5, 12)}-${digits13.substring(12)}';

  static bool _realCnic(String d) => d.length == 13 && !RegExp(r'^0+$').hasMatch(d) && !RegExp(r'^(\d)\1{12}$').hasMatch(d);

  /// Which patient a stored record is, or null when it cannot be told (left alone).
  static String? identityOf(String key, Map rec) {
    final k = key.trim();
    if (k.contains('_child_')) {
      final i = k.indexOf('_child_');
      final g = _digits(k.substring(0, i));
      final suffix = k.substring(i + 7).trim().toLowerCase();
      if (suffix.isEmpty) return null;
      return 'c:${g.length == 13 ? g : k.substring(0, i)}:$suffix';
    }
    if (RegExp(r'^[\d\-\s]+$').hasMatch(k)) {
      final d = _digits(k);
      return _realCnic(d) ? 'a:$d' : null;
    }
    if (PatientRecordRules.isTokenNumber(k, rec)) {
      final m = Map<String, dynamic>.from(rec.map((a, b) => MapEntry(a.toString(), b)));
      final own = _digits(m['cnic'] ?? m['patientCnic']);
      final guard = _digits(m['guardianCnic']);
      final isChild = m['isAdult'] == false || (own.isEmpty && guard.isNotEmpty);
      if (!isChild && _realCnic(own)) return 'a:$own';
      final name = (m['patientName'] ?? m['name'] ?? m['fullName'] ?? '').toString();
      final nk = LocalStorageService.normalizeNameKey(name);
      if (isChild && _realCnic(guard) && nk.isNotEmpty) return 'c:$guard:$nk';
      return 'serial';
    }
    return null;
  }

  static String keepKeyFor(String identity) {
    if (identity.startsWith('a:')) return _dashed(identity.substring(2));
    final parts = identity.substring(2).split(':');
    final g = parts.first;
    final suffix = parts.sublist(1).join(':');
    return '${RegExp(r'^\d{13}$').hasMatch(g) ? _dashed(g) : g}_child_$suffix';
  }

  static DateTime _stamp(Map r) {
    for (final f in const ['updatedAt', 'lastUpdatedAt', 'createdAt', 'registeredAt', 'timestamp']) {
      final v = r[f];
      DateTime? t;
      if (v is DateTime) t = v;
      if (v is String) t = DateTime.tryParse(v);
      if (t == null && v != null) {
        try {
          t = (v as dynamic).toDate() as DateTime?;
        } catch (e, st) { logQuiet(e, st, 'patient_merge#1'); }
      }
      if (t != null) return t.toUtc();
    }
    return DateTime.utc(2000);
  }

  /// The kept record: copies oldest → newest, a newer non-blank value wins, blanks never
  /// overwrite. Category = a real category (newest first) else none; ids = [keepKey]; CNICs
  /// with dashes. Returns the record and whether the category was fixed.
  static (Map<String, dynamic>, bool) mergeCopies(List<MapEntry<String, Map>> copies, String keepKey, {DateTime? now}) {
    final sorted = [...copies]..sort((a, b) {
        final c = _stamp(a.value).compareTo(_stamp(b.value));
        if (c != 0) return c;
        // Same time: the dashed key (written by saves) wins.
        return (a.key == keepKey ? 1 : 0) - (b.key == keepKey ? 1 : 0);
      });
    final out = <String, dynamic>{};
    for (final c in sorted) {
      c.value.forEach((k, v) {
        if (!_blank(v)) out[k.toString()] = v;
      });
    }
    // Category: newest real category of any copy.
    final cats = [
      for (final c in sorted.reversed)
        if (PatientRecordRules.isPatientCategory(c.value['status'])) c.value['status'].toString(),
    ];
    final before = out['status'];
    var categoryFixed = false;
    if (cats.isNotEmpty) {
      out['status'] = cats.first;
      categoryFixed = before?.toString() != cats.first;
    } else if (before != null) {
      out.remove('status');
      out['statusWasTokenState'] = before;
      categoryFixed = true;
    }
    final name = [out['name'], out['patientName'], out['fullName']].firstWhere((v) => !_blank(v), orElse: () => null);
    if (name != null) {
      out['name'] = name;
      out['patientName'] = name;
      out['fullName'] = name;
    }
    final isChild = keepKey.contains('_child_');
    out['isAdult'] = !isChild;
    if (isChild) {
      final g = _digits(keepKey.split('_child_').first);
      if (g.length == 13) out['guardianCnic'] = _dashed(g);
    } else {
      out['cnic'] = keepKey;
      if (out.containsKey('patientCnic')) out['patientCnic'] = keepKey;
    }
    final at = (now ?? DateTime.now()).toUtc().toIso8601String();
    out
      ..['patientId'] = keepKey
      ..['id'] = keepKey
      ..['mergedFrom'] = [for (final c in copies) if (c.key != keepKey) c.key]
      ..['mergedAt'] = at
      ..['updatedAt'] = at
      ..['pendingSync'] = true
      ..['syncStatus'] = 'pending'
      ..['synced'] = false;
    return (out, categoryFixed);
  }

  /// Clean-up rule (user, 2026-12-05): a patient needs a gender AND (CNIC or guardian CNIC);
  /// phone / blood group / age are optional. A child key's guardian part counts as the
  /// guardian CNIC.
  static ({bool gender, bool ids}) cleanupCheck(String key, Map rec) {
    final gender = !_blank(rec['gender']) || !_blank(rec['patientGender']);
    final childGuard = key.contains('_child_') ? _digits(key.split('_child_').first) : '';
    final ids = _realCnic(_digits(rec['cnic'])) ||
        _realCnic(_digits(rec['patientCnic'])) ||
        _realCnic(_digits(rec['guardianCnic'])) ||
        _realCnic(childGuard);
    return (gender: gender, ids: ids);
  }

  static bool _plainCnic(Object? v) {
    final s = (v ?? '').toString().trim();
    return s.isNotEmpty && PatientRecordRules.dashedCnic(s) != s;
  }

  /// READ ONLY: what the merge, the CNIC conversion and the clean-up would do.
  static PatientMergePlan plan(Iterable<MapEntry<dynamic, dynamic>> patients, {DateTime? now}) {
    final byIdentity = <String, List<MapEntry<String, Map>>>{};
    var records = 0, serialOrphans = 0, otherKeys = 0;
    final singles = <String, Map>{};
    for (final e in patients) {
      final v = e.value;
      if (v is! Map) continue;
      records++;
      final key = e.key.toString();
      final id = identityOf(key, v);
      if (id == null) {
        otherKeys++;
        singles[key] = v;
        continue;
      }
      if (id == 'serial') {
        serialOrphans++;
        singles[key] = v;
        continue;
      }
      byIdentity.putIfAbsent(id, () => []).add(MapEntry(key, v));
    }

    final groups = <PatientMergeGroup>[];
    var skippedDeleted = 0, singleCategoryFixes = 0, cnicConversions = 0;
    final after = <String, Map>{...singles};
    for (final e in byIdentity.entries) {
      final copies = e.value;
      if (copies.length < 2) {
        final only = copies.first;
        after[only.key] = only.value;
        final st = only.value['status'];
        if (st != null && !_blank(st) && !PatientRecordRules.isPatientCategory(st) && !_isDeleted(only.value)) {
          singleCategoryFixes++;
        }
        continue;
      }
      if (copies.any((c) => _isDeleted(c.value))) {
        skippedDeleted++;
        for (final c in copies) {
          after[c.key] = c.value;
        }
        continue;
      }
      final keep = keepKeyFor(e.key);
      final (merged, catFixed) = mergeCopies(copies, keep, now: now);
      groups.add(PatientMergeGroup(
        identity: e.key,
        keepKey: keep,
        keys: [for (final c in copies) c.key],
        merged: merged,
        categoryFixed: catFixed,
      ));
      after[keep] = merged;
    }
    for (final r in after.values) {
      if (_isDeleted(r)) continue;
      if (_plainCnic(r['cnic']) || _plainCnic(r['patientCnic']) || _plainCnic(r['guardianCnic'])) cnicConversions++;
    }
    return PatientMergePlan(
      records: records,
      identities: byIdentity.length,
      groups: groups,
      skippedDeleted: skippedDeleted,
      serialOrphans: serialOrphans,
      otherKeys: otherKeys,
      singleCategoryFixes: singleCategoryFixes,
      cnicConversions: cnicConversions,
      cleanup: cleanupPlan(after.entries),
    );
  }

  /// READ ONLY: patients failing the clean-up rule (deleted ones are not counted).
  static PatientCleanupPlan cleanupPlan(Iterable<MapEntry<String, Map>> patients) {
    final keys = <String>[];
    var noGender = 0, noIds = 0;
    final byBranch = <String, int>{};
    for (final e in patients) {
      if (_isDeleted(e.value)) continue;
      final c = cleanupCheck(e.key, e.value);
      if (c.gender && c.ids) continue;
      keys.add(e.key);
      if (!c.gender) noGender++;
      if (!c.ids) noIds++;
      final b = (e.value['branchId'] ?? '(none)').toString();
      byBranch[b] = (byBranch[b] ?? 0) + 1;
    }
    return PatientCleanupPlan(keys: keys, noGender: noGender, noIds: noIds, byBranch: byBranch);
  }

  // ── Real runs (manual only; nothing calls these yet) ─────────────────────────────────────

  /// The merge + CNIC conversion + category fix on [patients]. Copies go to [merged] first.
  /// When [queue], the kept records are uploaded and the old cloud copies marked.
  static Future<Map<String, int>> run({
    required Box patients,
    required Box merged,
    bool queue = true,
    DateTime? now,
  }) async {
    final p = plan(patients.toMap().entries, now: now);
    final at = (now ?? DateTime.now()).toUtc().toIso8601String();
    var moved = 0, kept = 0, converted = 0, categories = 0;
    for (final g in p.groups) {
      for (final k in g.keys) {
        final v = patients.get(k);
        if (v is! Map) continue;
        await merged.put('${k}__$at', {
          ...Map<String, dynamic>.from(v.map((a, b) => MapEntry(a.toString(), b))),
          'mergedInto': g.keepKey,
          'mergedAt': at,
          'originalKey': k,
        });
      }
      await patients.put(g.keepKey, g.merged);
      kept++;
      for (final k in g.moveKeys) {
        await patients.delete(k);
        moved++;
      }
      if (queue) {
        final branch = (g.merged['branchId'] ?? LocalStorageService.getActiveUserBranchId()).toString();
        await LocalStorageService.enqueueSync({
          'type': 'save_patient',
          'branchId': branch,
          'patientId': g.keepKey,
          'entityId': g.keepKey,
          'data': g.merged,
        });
        for (final k in g.moveKeys) {
          await LocalStorageService.enqueueSync({
            'type': 'mark_patient_merged',
            'branchId': branch,
            'patientId': k,
            'entityId': k,
            'mergedInto': g.keepKey,
            'mergedAt': at,
          });
        }
      }
    }
    // CNIC conversion + token states out of the category, on every record that remains.
    for (final k in patients.keys.toList()) {
      final v = patients.get(k);
      if (v is! Map || _isDeleted(v)) continue;
      final r = Map<String, dynamic>.from(v.map((a, b) => MapEntry(a.toString(), b)));
      var changed = false;
      for (final f in const ['cnic', 'patientCnic', 'guardianCnic']) {
        if (_plainCnic(r[f])) {
          r[f] = PatientRecordRules.dashedCnic(r[f]);
          changed = true;
        }
      }
      if (changed) converted++;
      final st = r['status'];
      if (st != null && !_blank(st) && !PatientRecordRules.isPatientCategory(st)) {
        r['statusWasTokenState'] = st;
        r.remove('status');
        changed = true;
        categories++;
      }
      if (!changed) continue;
      r['updatedAt'] = at;
      r['pendingSync'] = true;
      r['syncStatus'] = 'pending';
      r['synced'] = false;
      await patients.put(k, r);
      if (queue) {
        await LocalStorageService.enqueueSync({
          'type': 'save_patient',
          'branchId': (r['branchId'] ?? LocalStorageService.getActiveUserBranchId()).toString(),
          'patientId': (r['patientId'] ?? k).toString(),
          'entityId': (r['patientId'] ?? k).toString(),
          'data': r,
        });
      }
    }
    await patients.flush();
    return {
      'patients merged': kept,
      'keys moved to local_patients_merged': moved,
      'records with CNIC converted': converted,
      'token states removed from category': categories,
    };
  }

  /// Once per PC behind [flag]. [approved] must be true (the user saw the dry-run numbers).
  /// NOTHING CALLS THIS YET.
  static Future<Map<String, int>?> runOnce({required bool approved}) async {
    if (!approved) return null;
    final flags = await LocalStorageService.ensureBoxOpen('app_flags');
    if (flags.get(flag) != null) return null;
    final patients = await LocalStorageService.ensureBoxOpen(LocalStorageService.patientsBox);
    final merged = await LocalStorageService.ensureBoxOpen(mergedBox);
    final report = await run(patients: patients, merged: merged);
    await flags.put(flag, DateTime.now().toIso8601String());
    await flags.put('${flag}_report', report);
    return report;
  }

  /// Clean-up (after the merge): each patient failing the rule is copied to [merged] and then
  /// removed with [delete] (default: the normal delete that keeps the medical history).
  /// NOTHING CALLS THIS YET; it needs [approved].
  static Future<int> runCleanup({
    required Box patients,
    required Box merged,
    required bool approved,
    Future<void> Function(String key, String reason)? delete,
  }) async {
    if (!approved) return 0;
    final del = delete ??
        (String key, String reason) => LocalStorageService.deletePatientRegistrationPreservingHistory(key, reason: reason);
    final plan = cleanupPlan([
      for (final e in patients.toMap().entries)
        if (e.value is Map) MapEntry(e.key.toString(), e.value as Map),
    ]);
    final at = DateTime.now().toUtc().toIso8601String();
    for (final k in plan.keys) {
      final v = patients.get(k);
      if (v is Map) {
        await merged.put('${k}__cleanup', {
          ...Map<String, dynamic>.from(v.map((a, b) => MapEntry(a.toString(), b))),
          'removedBy': cleanupFlag,
          'removedAt': at,
          'originalKey': k,
        });
      }
      await del(k, 'Clean-up: no gender or no CNIC / guardian CNIC (rule 2026-12-05)');
    }
    return plan.keys.length;
  }
}
