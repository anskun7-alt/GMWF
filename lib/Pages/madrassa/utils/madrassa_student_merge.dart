// Madrassa duplicates and branch leaks (DATA_MERGE_PLAN Step B.3, tenth madrassa exception,
// user 2026-12-05: "the same student listed twice" and "Gujrat students showing in Karachi").
//
// DRY RUN FIRST: [MadrassaStudentMerge.plan] only reads. The real runs ([fixLeak],
// [mergeStudents]) are written and tested on temp Hive, but nothing in the app calls them:
// the user sees the dry-run numbers first, and a merge is always approved per pair (siblings
// share a guardian, so a same-name + same-guardian match is a PROPOSAL, never automatic).
//
// Nothing is erased: a removed key / moved day entry / moved fee record is first copied to
// `local_madrassa_students_merged`; cloud documents are MARKED (`mergedInto` /
// `transferredTo`), never deleted.

import 'package:hive/hive.dart';

import '../../../services/local_storage_service.dart';
import 'madrassa_local_storage.dart';

/// Same student id under keys of two or more branches.
class MadrassaLeakCase {
  MadrassaLeakCase({required this.id, required this.keys, required this.keepBranch, required this.daysByBranch});
  final String id;
  final List<String> keys;
  final String keepBranch;
  final Map<String, int> daysByBranch;

  /// Keys of the other branches (removed here, cloud copy marked).
  List<String> get otherKeys => [for (final k in keys) if (!k.startsWith('${keepBranch}__std__')) k];
}

/// Two or more ids in one branch with the same name AND the same guardian name.
class MadrassaDuplicateCase {
  MadrassaDuplicateCase({
    required this.branch,
    required this.ids,
    required this.keepId,
    required this.daysById,
    required this.statusById,
    required this.sharedDays,
    required this.feeRecordsById,
  });
  final String branch;
  final List<String> ids;
  final String keepId;
  final Map<String, int> daysById;
  final Map<String, String> statusById;

  /// Days on which both ids have an entry (the entry with more marks would be kept).
  final int sharedDays;
  final Map<String, int> feeRecordsById;

  List<String> get otherIds => [for (final i in ids) if (i != keepId) i];
}

class MadrassaStudentMergePlan {
  MadrassaStudentMergePlan({
    required this.studentRecords,
    required this.distinctIds,
    required this.leaks,
    required this.duplicates,
    required this.configRecords,
    required this.configUnderOtherBranch,
  });
  final int studentRecords;
  final int distinctIds;
  final List<MadrassaLeakCase> leaks;
  final List<MadrassaDuplicateCase> duplicates;
  final int configRecords;
  final int configUnderOtherBranch;

  /// Counts only (no names, no ids) — safe to print or write into a doc.
  Map<String, Object> counts() => {
        'student records': studentRecords,
        'distinct ids': distinctIds,
        'branch-leak ids (same id in 2+ branches)': leaks.length,
        'branch-leak keys to remove here': leaks.fold<int>(0, (s, l) => s + l.otherKeys.length),
        'branch-leak keys whose branch has 0 log days': leaks.fold<int>(
            0, (s, l) => s + l.otherKeys.where((k) => (l.daysByBranch[k.split('__std__').first] ?? 0) == 0).length),
        'proposed duplicate groups (same name + guardian, one branch)': duplicates.length,
        'ids in proposed groups': duplicates.fold<int>(0, (s, d) => s + d.ids.length),
        'groups where 2+ ids have log days': duplicates.where((d) => d.daysById.values.where((n) => n > 0).length > 1).length,
        'day entries that would move to the kept id': duplicates.fold<int>(
            0, (s, d) => s + d.otherIds.fold<int>(0, (a, i) => a + (d.daysById[i] ?? 0))),
        'same day in both copies (entry with more marks kept)': duplicates.fold<int>(0, (s, d) => s + d.sharedDays),
        'fee records that would move': duplicates.fold<int>(
            0, (s, d) => s + d.otherIds.fold<int>(0, (a, i) => a + (d.feeRecordsById[i] ?? 0))),
        'settings records in the students box': configRecords,
        'settings records under another branch key': configUnderOtherBranch,
      };
}

class MadrassaStudentMerge {
  MadrassaStudentMerge._();

  static const String archiveBox = MadrassaLocalStorage.studentsMergedBox;

  static String _norm(Object? v) => (v ?? '').toString().toLowerCase().replaceAll(RegExp(r'[^a-z0-9؀-ۿ]'), '');

  static String _idOfKey(String k) => k.contains('__std__') ? k.split('__std__').last.trim() : k.trim();

  static bool _isConfigKey(String k) => k.contains('__config__') || k.contains('config__current');

  static bool _blank(Object? v) {
    if (v == null) return true;
    final s = v.toString().trim();
    return s.isEmpty || s == 'null' || s == '-' || s == '0' || s == 'false';
  }

  /// Marks in one day entry (non-blank fields other than edit stamps).
  static int marksOf(Map e) => e.entries
      .where((x) => !const {'lastEditedBy', 'lastEditedAt', 'timestamp'}.contains(x.key.toString()) && !_blank(x.value))
      .length;

  /// Day count per student id per branch, from daily-log keys `<branch>__log__<date>`.
  static Map<String, Map<String, int>> _daysByIdAndBranch(Iterable<MapEntry<dynamic, dynamic>> logs) {
    final out = <String, Map<String, int>>{};
    for (final d in logs) {
      final v = d.value;
      if (v is! Map) continue;
      final branch = MadrassaLocalStorage.normalizeBranch(d.key.toString().split('__').first);
      v.forEach((sid, e) {
        if (e is! Map) return;
        final m = out.putIfAbsent(sid.toString(), () => <String, int>{});
        m[branch] = (m[branch] ?? 0) + 1;
      });
    }
    return out;
  }

  /// READ ONLY: branch-leak copies and proposed duplicates.
  static MadrassaStudentMergePlan plan({
    required Iterable<MapEntry<dynamic, dynamic>> students,
    required Iterable<MapEntry<dynamic, dynamic>> logs,
    Iterable<dynamic> feeKeys = const [],
  }) {
    final days = _daysByIdAndBranch(logs);
    final keysById = <String, List<String>>{};
    final recByKey = <String, Map>{};
    var config = 0, configOther = 0, records = 0;
    for (final e in students) {
      final k = e.key.toString();
      final v = e.value;
      if (v is! Map) continue;
      if (_isConfigKey(k)) {
        config++;
        final keyBranch = k.split('__std__').first;
        final own = k.contains('__std__') ? k.split('__std__').last.split('__config__').first : keyBranch;
        if (MadrassaLocalStorage.normalizeBranch(keyBranch) != MadrassaLocalStorage.normalizeBranch(own)) configOther++;
        continue;
      }
      if (!k.contains('__std__') && !k.startsWith('madrassa_std_')) continue;
      if ((v['name'] ?? '').toString().trim().isEmpty) continue;
      records++;
      final id = _idOfKey(k);
      keysById.putIfAbsent(id, () => []).add(k);
      recByKey[k] = v;
    }

    // Branch leaks: keep the branch that holds the logs.
    final leaks = <MadrassaLeakCase>[];
    for (final e in keysById.entries) {
      final branches = {for (final k in e.value) MadrassaLocalStorage.normalizeBranch(k.split('__std__').first)};
      if (branches.length < 2) continue;
      final perBranch = {for (final b in branches) b: days[e.key]?[b] ?? 0};
      var keep = branches.first;
      var best = -1;
      for (final b in branches) {
        final n = perBranch[b] ?? 0;
        if (n > best) {
          best = n;
          keep = b;
        }
      }
      if (best == 0) {
        // No logs anywhere: the branch the newest copy names.
        String newestBranch = keep;
        String newest = '';
        for (final k in e.value) {
          final r = recByKey[k]!;
          final t = (r['lastUpdatedAt'] ?? r['updatedAt'] ?? '').toString();
          if (t.compareTo(newest) > 0) {
            newest = t;
            final rb = MadrassaLocalStorage.normalizeBranch((r['branchId'] ?? '').toString());
            if (branches.contains(rb)) newestBranch = rb;
          }
        }
        keep = newestBranch;
      }
      leaks.add(MadrassaLeakCase(id: e.key, keys: e.value, keepBranch: keep, daysByBranch: perBranch));
    }

    // Duplicates: one record per id (the kept branch's), grouped by name + guardian per branch.
    final leakKeep = {for (final l in leaks) l.id: l.keepBranch};
    final groups = <String, List<String>>{};
    final branchOf = <String, String>{};
    final recOf = <String, Map>{};
    for (final e in keysById.entries) {
      final k = e.value.firstWhere(
          (k) => leakKeep[e.key] == null || k.startsWith('${leakKeep[e.key]}__std__'),
          orElse: () => e.value.first);
      final r = recByKey[k]!;
      final b = MadrassaLocalStorage.normalizeBranch(k.contains('__std__') ? k.split('__std__').first : (r['branchId'] ?? '').toString());
      final n = _norm(r['name']);
      final g = _norm(r['guardianName'] ?? r['fatherName']);
      if (n.isEmpty || g.isEmpty) continue;
      if (const {'deleted', 'void'}.contains((r['status'] ?? '').toString().toLowerCase())) continue;
      groups.putIfAbsent('$b|$n|$g', () => []).add(e.key);
      branchOf[e.key] = b;
      recOf[e.key] = r;
    }
    final feeCount = <String, int>{};
    for (final fk in feeKeys) {
      final s = fk.toString();
      final i = s.lastIndexOf('__');
      if (i < 0) continue;
      final id = s.substring(i + 2);
      feeCount[id] = (feeCount[id] ?? 0) + 1;
    }
    final logList = logs.toList();
    final dups = <MadrassaDuplicateCase>[];
    for (final ids in groups.values.where((l) => l.length > 1)) {
      final dayCount = {for (final i in ids) i: (days[i]?.values.fold<int>(0, (a, b) => a + b) ?? 0)};
      final status = {for (final i in ids) i: (recOf[i]!['status'] ?? 'active').toString().toLowerCase()};
      final sorted = [...ids]..sort((a, b) {
          final aa = status[a] == 'active' || status[a]!.isEmpty ? 0 : 1;
          final bb = status[b] == 'active' || status[b]!.isEmpty ? 0 : 1;
          if (aa != bb) return aa - bb;
          final d = (dayCount[b] ?? 0) - (dayCount[a] ?? 0);
          if (d != 0) return d;
          return (recOf[a]!['createdAt'] ?? '').toString().compareTo((recOf[b]!['createdAt'] ?? '').toString());
        });
      var shared = 0;
      for (final d in logList) {
        final v = d.value;
        if (v is! Map) continue;
        if (ids.where((i) => v[i] is Map).length > 1) shared++;
      }
      dups.add(MadrassaDuplicateCase(
        branch: branchOf[ids.first]!,
        ids: sorted,
        keepId: sorted.first,
        daysById: dayCount,
        statusById: status,
        sharedDays: shared,
        feeRecordsById: {for (final i in ids) i: feeCount[i] ?? 0},
      ));
    }
    return MadrassaStudentMergePlan(
      studentRecords: records,
      distinctIds: keysById.length,
      leaks: leaks,
      duplicates: dups,
      configRecords: config,
      configUnderOtherBranch: configOther,
    );
  }

  // ── Real runs (manual only; nothing calls these yet) ─────────────────────────────────────

  /// Branch leak: the copies of [leak] under other branches are copied to [archive] and
  /// removed from [students]; their cloud documents are marked `transferredTo` the kept branch
  /// (queued when [queue]). Blanks of the kept record are filled from the removed copies.
  static Future<int> fixLeak({
    required Box students,
    required Box archive,
    required MadrassaLeakCase leak,
    bool queue = true,
  }) async {
    final keepKey = '${leak.keepBranch}__std__${leak.id}';
    final kept = students.get(keepKey);
    final fill = <String, dynamic>{};
    var moved = 0;
    for (final k in leak.otherKeys) {
      final v = students.get(k);
      if (v is! Map) continue;
      v.forEach((f, x) {
        if (!_blank(x)) fill.putIfAbsent(f.toString(), () => x);
      });
      await archive.put(k, {
        ...Map<String, dynamic>.from(v),
        'leakOf': keepKey,
        'archivedAt': DateTime.now().toIso8601String(),
      });
      await students.delete(k);
      moved++;
      if (queue) {
        final wrongBranch = k.split('__std__').first;
        await MadrassaLocalStorage.dropQueuedOldBranchUploads(wrongBranch, leak.id);
        await LocalStorageService.enqueueSync({
          'type': 'mark_madrassa_student_transferred',
          'branchId': wrongBranch,
          'studentId': leak.id,
          'entityId': leak.id,
          'transferredTo': leak.keepBranch,
          'transferredAt': DateTime.now().toIso8601String(),
        });
      }
    }
    if (kept is Map) {
      final merged = <String, dynamic>{...fill, ...Map<String, dynamic>.from(kept), 'branchId': leak.keepBranch};
      for (final e in fill.entries) {
        if (_blank(merged[e.key])) merged[e.key] = e.value;
      }
      await students.put(keepKey, merged);
    }
    return moved;
  }

  /// Merge [otherId] into [keepId] (one branch, approved by the user per pair):
  /// * day entries of [otherId] move to [keepId] (same day in both: the entry with more marks
  ///   stays, leave histories joined); the old entries are copied to [archive] first;
  /// * fee records `<branch>__fee__Y_M__<otherId>` move to [keepId] (a month the kept id already
  ///   has stays as it is; the other record goes to [archive] only);
  /// * guardian accounts' `studentIds` and biometric links point at [keepId];
  /// * the [otherId] record is copied to [archive] with `mergedInto` and removed from
  ///   [students]; queued uploads of [otherId] are dropped; its cloud document is marked
  ///   `mergedInto` (queued when [queue]).
  static Future<Map<String, int>> mergeStudents({
    required Box students,
    required Box logs,
    required Box fees,
    required Box archive,
    required String branch,
    required String keepId,
    required String otherId,
    Box? users,
    Box? biometrics,
    bool queue = true,
    DateTime? now,
  }) async {
    final at = (now ?? DateTime.now()).toIso8601String();
    final b = MadrassaLocalStorage.normalizeBranch(branch);
    final counts = <String, int>{'days moved': 0, 'days joined': 0, 'fees moved': 0, 'fees kept aside': 0, 'guardians': 0, 'biometric links': 0};

    // 1. Day entries.
    for (final lk in logs.keys.toList()) {
      final day = logs.get(lk);
      if (day is! Map || day[otherId] is! Map) continue;
      final m = Map<String, dynamic>.from(day);
      final other = Map<String, dynamic>.from(m[otherId] as Map);
      await archive.put('log__${lk}__$otherId', {...other, 'mergedInto': keepId, 'mergedAt': at});
      final kept = m[keepId] is Map ? Map<String, dynamic>.from(m[keepId] as Map) : null;
      Map<String, dynamic> result;
      if (kept == null) {
        result = other;
        counts['days moved'] = counts['days moved']! + 1;
      } else {
        result = marksOf(other) > marksOf(kept) ? {...other} : {...kept};
        final h = MadrassaLocalStorage.joinLeaveHistory(kept['leaveHistory'], other['leaveHistory']);
        if (h.isNotEmpty) result['leaveHistory'] = h;
        counts['days joined'] = counts['days joined']! + 1;
      }
      m[keepId] = result;
      m.remove(otherId);
      await logs.put(lk, m);
      if (queue) {
        final dateKey = lk.toString().split('__').last;
        final logBranch = lk.toString().split('__').first;
        await LocalStorageService.enqueueSync({
          'type': 'save_madrassa_log',
          'entityId': 'mlog_${logBranch}_$dateKey',
          'branchId': logBranch,
          'dateKey': dateKey,
          'data': {keepId: result},
          'localBox': LocalStorageService.madrassaLogsBox,
          'localKey': lk,
        });
      }
    }

    // 2. Fee records.
    for (final fk in fees.keys.toList()) {
      final s = fk.toString();
      if (!s.endsWith('__$otherId')) continue;
      final v = fees.get(fk);
      if (v is! Map) continue;
      await archive.put('fee__$s', {...Map<String, dynamic>.from(v), 'mergedInto': keepId, 'mergedAt': at});
      final newKey = '${s.substring(0, s.length - otherId.length)}$keepId';
      if (fees.get(newKey) is Map) {
        counts['fees kept aside'] = counts['fees kept aside']! + 1;
      } else {
        final moved = Map<String, dynamic>.from(v);
        final oldDocId = (moved['id'] ?? '').toString();
        moved['studentId'] = keepId;
        if (oldDocId.endsWith('_$otherId')) {
          moved['id'] = '${oldDocId.substring(0, oldDocId.length - otherId.length)}$keepId';
        }
        moved['mergedFrom'] = otherId;
        await fees.put(newKey, moved);
        counts['fees moved'] = counts['fees moved']! + 1;
        if (queue) {
          await LocalStorageService.enqueueSync({
            'type': 'save_madrassa_fee_payment',
            'branchId': (moved['branchId'] ?? b).toString(),
            'id': moved['id'],
            'studentId': keepId,
            'year': moved['year'],
            'month': moved['month'],
            'data': moved,
          });
        }
      }
      await fees.delete(fk);
    }

    // 3. Guardian accounts and biometric links (field changes only).
    if (users != null) {
      for (final uk in users.keys.toList()) {
        final u = users.get(uk);
        if (u is! Map || u['studentIds'] is! List) continue;
        final ids = List<String>.from((u['studentIds'] as List).map((e) => e.toString()));
        if (!ids.contains(otherId)) continue;
        final next = <String>{for (final i in ids) i == otherId ? keepId : i}.toList();
        await users.put(uk, {...Map<String, dynamic>.from(u), 'studentIds': next});
        counts['guardians'] = counts['guardians']! + 1;
      }
    }
    if (biometrics != null) {
      for (final bk in biometrics.keys.toList()) {
        final c = biometrics.get(bk);
        if (c is! Map) continue;
        final ent = (c['entityId'] ?? c['studentId'] ?? '').toString();
        if (ent != otherId) continue;
        await biometrics.put(bk, {
          ...Map<String, dynamic>.from(c),
          if (c.containsKey('entityId')) 'entityId': keepId,
          if (c.containsKey('studentId')) 'studentId': keepId,
          'mergedFromEntityId': otherId,
        });
        counts['biometric links'] = counts['biometric links']! + 1;
      }
    }

    // 4. The merged-away record.
    for (final sk in students.keys.toList()) {
      final s = sk.toString();
      if (_idOfKey(s) != otherId) continue;
      final v = students.get(sk);
      if (v is Map) {
        await archive.put(s, {...Map<String, dynamic>.from(v), 'mergedInto': keepId, 'mergedAt': at});
      }
      await students.delete(sk);
    }
    final keptKey = '${b}__std__$keepId';
    final kept = students.get(keptKey);
    if (kept is Map) {
      final from = List<String>.from((kept['mergedFrom'] as List? ?? const []).map((e) => e.toString()));
      if (!from.contains(otherId)) from.add(otherId);
      await students.put(keptKey, {...Map<String, dynamic>.from(kept), 'mergedFrom': from, 'lastUpdatedAt': at});
    }
    if (queue) {
      await MadrassaLocalStorage.dropQueuedOldBranchUploads(b, otherId);
      await LocalStorageService.enqueueSync({
        'type': 'mark_madrassa_student_merged',
        'branchId': b,
        'studentId': otherId,
        'entityId': otherId,
        'mergedInto': keepId,
        'mergedAt': at,
      });
      final keptNow = students.get(keptKey);
      if (keptNow is Map) {
        await LocalStorageService.enqueueSync({
          'type': 'save_madrassa_student',
          'branchId': b,
          'studentId': keepId,
          'entityId': keepId,
          'data': MadrassaLocalStorage.compactMediaForCloud(Map<String, dynamic>.from(keptNow)),
          'localBox': LocalStorageService.madrassaStudentsBox,
          'localKey': keptKey,
        });
      }
    }
    return counts;
  }
}
