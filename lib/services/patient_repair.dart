// lib/services/patient_repair.dart
//
// One-time patient repair (`patient_repair_v1`), run once on every PC after the
// 2026-11-30 patient data fixes. Those fixes stop NEW damage; this repairs what is
// already stored on this PC. Nothing is ever deleted.
//
//  1. Child shown with the father's name: a child record (`<cnic>_child_<name>`) whose
//     stored names all equal the guardian's name gets its own name back from its key.
//  2. Age missing: a patient with no age (or 0) but a date of birth gets the age again.
//  3. Lost siblings: children whose records were overwritten (all Urdu-named children of
//     one guardian shared one key) or deleted by the old search clean-up are rebuilt from
//     their tokens / prescriptions on this PC. They are marked `recoveredBy` for review.
//  4. Child tokens carrying the father's id: today's tokens and local prescriptions of a
//     child that point at the guardian's plain CNIC are pointed at the child again.
//
// Repaired and recovered patients are uploaded through the normal patient path, and each
// change is written to the patient audit log. A summary is kept in `app_flags`.

import 'package:gmwf/utils/quiet_log.dart';
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'family_name_rules.dart';
import 'firestore_service.dart';
import 'local_storage_service.dart';
import 'patient_record_rules.dart';

typedef PatientUploader = Future<void> Function(
    String branchId, String patientId, Map<String, dynamic> data);

class PatientRepair {
  PatientRepair._();

  static const String flagKey = 'patient_repair_v1';
  static const String reportKey = 'patient_repair_v1_report';
  static bool _running = false;

  /// Runs once per PC. Safe to call on every start. Never throws.
  /// [uploader] is replaced in tests; by default the normal patient upload is used.
  static Future<Map<String, int>> runIfNeeded({
    String? branchId,
    PatientUploader? uploader,
    bool force = false,
  }) async {
    final stats = <String, int>{};
    if (_running) return stats;
    _running = true;
    try {
      final flags = await LocalStorageService.ensureBoxOpen('app_flags');
      if (!force && flags.get(flagKey) != null) return stats;
      final result = await run(branchId: branchId, uploader: uploader);
      stats.addAll(result.stats);
      await flags.put(flagKey, DateTime.now().toIso8601String());
      await flags.put(reportKey, {
        'at': DateTime.now().toIso8601String(),
        'stats': result.stats,
        'recovered': result.recovered,
        'renamed': result.renamed,
      });
      debugPrint('[PatientRepair] done: ${result.stats}');
    } catch (e, st) {
      debugPrint('[PatientRepair] failed (will retry next start): $e\n$st');
    } finally {
      _running = false;
    }
    return stats;
  }

  // ── helpers ────────────────────────────────────────────────────────────────

  static String _digits(dynamic v) => (v ?? '').toString().replaceAll(RegExp(r'\D'), '');

  static String _dash(String d) =>
      '${d.substring(0, 5)}-${d.substring(5, 12)}-${d.substring(12)}';

  static bool _validCnic(String d) => d.length == 13 && !RegExp(r'^0+$').hasMatch(d);

  static String _norm(dynamic v) => LocalStorageService.normalizeNameKey((v ?? '').toString());

  static String _nameOf(Map m) {
    for (final k in const ['patientName', 'name', 'fullName']) {
      final s = (m[k] ?? '').toString().trim();
      if (_usableName(s)) return s;
    }
    return '';
  }

  static bool _usableName(String s) {
    final lower = s.trim().toLowerCase();
    if (lower.isEmpty || lower == '0' || lower == '-' || lower == 'null' || lower == 'n/a') return false;
    if (lower == 'unknown' || lower == 'unknown patient' || lower == 'patient') return false;
    if (lower.startsWith('patient (') || lower.startsWith('token')) return false;
    return LocalStorageService.normalizeNameKey(s).length >= 2;
  }

  static int _ageOf(Map m) {
    for (final v in [m['age'], m['patientAge'], m['vitals'] is Map ? (m['vitals'] as Map)['age'] : null]) {
      final n = v is num ? v.toInt() : int.tryParse(v?.toString() ?? '');
      if (n != null && n > 0) return n;
    }
    return 0;
  }

  /// Guardian CNIC digits of a token / prescription that belongs to a child, or ''.
  static String _childGuardianOf(Map m) {
    final pid = (m['patientId'] ?? '').toString();
    final guard = _digits(m['guardianCnic'] ?? m['guardian_cnic']);
    final isChild = m['isAdult'] == false || pid.contains('_child_') || guard.isNotEmpty;
    if (!isChild) return '';
    if (_validCnic(guard)) return guard;
    if (pid.contains('_child_')) {
      final g = _digits(pid.split('_child_').first);
      if (_validCnic(g)) return g;
    }
    if (m['isAdult'] == false) {
      final c = _digits(m['patientCnic'] ?? m['cnic']);
      if (_validCnic(c)) return c;
    }
    return '';
  }

  static String _stampOf(Map m) =>
      (m['createdAt'] ?? m['timestamp'] ?? m['updatedAt'] ?? m['dateKey'] ?? '').toString();

  // ── the repair ─────────────────────────────────────────────────────────────

  static Future<({Map<String, int> stats, List<Map<String, dynamic>> recovered, List<Map<String, dynamic>> renamed})>
      run({String? branchId, PatientUploader? uploader}) async {
    final stats = <String, int>{
      'childNamesFixed': 0,
      'agesFixed': 0,
      'siblingsRecovered': 0,
      'childTokensRepointed': 0,
      'childPrescriptionsRepointed': 0,
    };
    final recovered = <Map<String, dynamic>>[];
    final renamed = <Map<String, dynamic>>[];
    final upload = uploader ??
        (String b, String id, Map<String, dynamic> d) =>
            FirestoreService().savePatient(branchId: b, patientId: id, patientData: d);

    final pBox = await LocalStorageService.ensureBoxOpen(LocalStorageService.patientsBox);
    final eBox = await LocalStorageService.ensureBoxOpen(LocalStorageService.entriesBox);
    final rxBox = await LocalStorageService.ensureBoxOpen(LocalStorageService.prescriptionsBox);
    final now = DateTime.now().toIso8601String();

    // Adults by CNIC, and the children each guardian already has (normalized names).
    final adultName = <String, String>{};
    final adultBranch = <String, String>{};
    final childrenOf = <String, Set<String>>{};
    for (final raw in pBox.values) {
      if (raw is! Map) continue;
      final p = Map<String, dynamic>.from(raw.map((k, v) => MapEntry(k.toString(), v)));
      if (LocalStorageService.isChildPatientRecord(p)) {
        final g = _childGuardianOf({...p, 'isAdult': false});
        if (g.isEmpty) continue;
        final set = childrenOf.putIfAbsent(g, () => <String>{});
        final n = _norm(_nameOf(p));
        if (n.isNotEmpty) set.add(n);
        final pid = (p['patientId'] ?? '').toString();
        if (pid.contains('_child_')) {
          final s = _norm(pid.split('_child_').sublist(1).join('_child_'));
          if (s.isNotEmpty) set.add(s);
        }
      } else {
        final c = _digits(p['cnic'] ?? p['patientCnic']);
        if (!_validCnic(c)) continue;
        final n = LocalStorageService.resolveCanonicalPatientName(p);
        if (n.isNotEmpty) adultName[c] = n;
        final b = (p['branchId'] ?? '').toString().trim();
        if (b.isNotEmpty) adultBranch[c] = b;
      }
    }

    bool inBranch(Map m) {
      if (branchId == null || branchId.isEmpty || branchId == 'all') return true;
      final b = (m['branchId'] ?? '').toString().trim();
      return b.isEmpty ||
          LocalStorageService.sanitizeBranchId(b) == LocalStorageService.sanitizeBranchId(branchId);
    }

    Future<void> saveAndUpload(Map<String, dynamic> p, String action, String reason) async {
      final key = p['patientId'].toString();
      await pBox.put(key, p);
      final b = (p['branchId'] ?? branchId ?? '').toString();
      try {
        await LocalStorageService.recordPatientAuditLog(
          branchId: b,
          action: action,
          patientId: key,
          patientName: _nameOf(p),
          patientCnic: (p['guardianCnic'] ?? p['cnic'])?.toString(),
          performedBy: 'system',
          performedByRole: 'system',
          reason: reason,
        );
      } catch (e, st) { logQuiet(e, st, 'patient_repair#1'); }
      if (b.isNotEmpty) {
        try {
          await upload(b, key, Map<String, dynamic>.from(p));
        } catch (e) {
          debugPrint('[PatientRepair] upload of $key failed (stays local, normal sync retries): $e');
        }
      }
    }

    // 1 + 2. Child names and missing ages on existing records.
    for (final k in pBox.keys.toList()) {
      final raw = pBox.get(k);
      if (raw is! Map) continue;
      final p = Map<String, dynamic>.from(raw.map((kk, v) => MapEntry(kk.toString(), v)));
      if (!inBranch(p)) continue;
      var changed = false;
      final reasons = <String>[];

      final pid = (p['patientId'] ?? k).toString();
      if (pid.contains('_child_') && LocalStorageService.isChildPatientRecord(p)) {
        final rawSuffix = pid.split('_child_').sublist(1).join('_child_').trim();
        final suffix = _norm(rawSuffix);
        final g = _childGuardianOf({...p, 'patientId': pid, 'isAdult': false});
        final guardName = (p['guardianName'] ?? '').toString().trim().isNotEmpty
            ? p['guardianName'].toString().trim()
            : (adultName[g] ?? '');
        final gNorm = _norm(guardName);
        final stored = [p['name'], p['patientName'], p['fullName']]
            .map((v) => (v ?? '').toString().trim())
            .where(_usableName)
            .toList();
        final allAreGuardian = gNorm.isNotEmpty && stored.isNotEmpty && stored.every((s) => _norm(s) == gNorm);
        if (allAreGuardian && suffix.isNotEmpty && suffix != 'child' && suffix != 'unnamed' && suffix != gNorm) {
          final s = rawSuffix.replaceAll('_', ' ').trim();
          final fixed = s[0].toUpperCase() + s.substring(1);
          renamed.add({'patientId': pid, 'from': stored.first, 'to': fixed});
          p['name'] = fixed;
          p['patientName'] = fixed;
          p['fullName'] = fixed;
          // The correct name becomes the latest deliberate name, so a stale wrong copy
          // from the cloud or another PC cannot win over it.
          p['nameEditedAt'] = now;
          if ((p['guardianName'] ?? '').toString().trim().isEmpty && guardName.isNotEmpty) {
            p['guardianName'] = guardName;
          }
          stats['childNamesFixed'] = stats['childNamesFixed']! + 1;
          changed = true;
          reasons.add('child had the guardian\'s name; restored "$fixed" from the record key');
        }
      }

      if (_ageOf(p) <= 0) {
        final dob = p['dob'] ?? p['dateOfBirth'];
        if (dob != null) {
          final a = LocalStorageService.calculateAgeFromDob(dob);
          if (a > 0) {
            p['age'] = a;
            p['patientAge'] = a;
            stats['agesFixed'] = stats['agesFixed']! + 1;
            changed = true;
            reasons.add('age restored from date of birth');
          }
        }
      }

      if (changed) {
        p['updatedAt'] = now;
        p['patientId'] = pid;
        await saveAndUpload(p, 'REPAIR', reasons.join('; '));
      }
    }

    // 3. Lost siblings, rebuilt from tokens and prescriptions (latest visit wins).
    final candidates = <String, Map<String, dynamic>>{}; // '<g>|<norm>' -> latest record
    void consider(dynamic raw) {
      if (raw is! Map) return;
      final m = Map<String, dynamic>.from(raw.map((k, v) => MapEntry(k.toString(), v)));
      if (!inBranch(m)) return;
      final g = _childGuardianOf(m);
      if (g.isEmpty) return;
      final name = _nameOf(m);
      if (!_usableName(name)) return;
      final n = _norm(name);
      // The father's / guardian's own name on a child token is the old mix-up, not a child.
      final gn = _norm(adultName[g] ?? '');
      final tokenGuardian = _norm(m['guardianName']);
      if (n == gn || n == tokenGuardian) return;
      if (childrenOf[g]?.contains(n) ?? false) return;
      final key = '$g|$n';
      final prev = candidates[key];
      if (prev == null || _stampOf(m).compareTo(_stampOf(prev)) > 0) candidates[key] = m;
    }
    for (final v in eBox.values) {
      consider(v);
    }
    for (final v in rxBox.values) {
      consider(v);
    }

    for (final entry in candidates.entries) {
      final g = entry.key.split('|').first;
      final m = entry.value;
      final name = _nameOf(m);
      final key = '${_dash(g)}_child_${_norm(name)}';
      if (pBox.containsKey(key)) continue;
      // A child deleted on purpose keeps its tokens; it must not be rebuilt from them.
      if (PatientRecordRules.isDeleted(key)) continue;
      // A child is only rebuilt into a family whose adult is on this PC (user, 2026-12-07: a
      // child never exists without an adult; this repair rebuilt ~270 children with no adult
      // on one PC from their tokens). And never a second person with the same name
      // in the family.
      if (!adultName.containsKey(g)) continue;
      if (FamilyNameRules.findClash(name: name, familyCnic: g, patients: pBox.values, selfId: key) != null) continue;
      final age = _ageOf(m);
      final dob = m['dob'] ?? m['dateOfBirth'] ?? m['patientDob'];
      final gender = (m['gender'] ?? m['patientGender'] ??
              (m['vitals'] is Map ? (m['vitals'] as Map)['gender'] : null))
          ?.toString();
      final branch = (m['branchId'] ?? adultBranch[g] ?? branchId ?? '').toString();
      final child = <String, dynamic>{
        'patientId': key,
        'branchId': branch,
        'name': name,
        'patientName': name,
        'fullName': name,
        'isAdult': false,
        'cnic': null,
        'guardianCnic': _dash(g),
        if ((adultName[g] ?? '').isNotEmpty) 'guardianName': adultName[g],
        if (age > 0) 'age': age,
        if (age > 0) 'patientAge': age,
        if (dob != null) 'dob': dob,
        if (gender != null && gender.isNotEmpty && gender != 'Unknown') 'gender': gender,
        if ((m['bloodGroup'] ?? '').toString().trim().isNotEmpty) 'bloodGroup': m['bloodGroup'],
        if ((m['phone'] ?? '').toString().trim().isNotEmpty) 'phone': m['phone'],
        // The visit's `status` is the token state (completed, waiting …), not a category.
        if (PatientRecordRules.isPatientCategory(m['status'])) 'status': m['status'].toString(),
        'createdAt': _stampOf(m).isNotEmpty ? _stampOf(m) : now,
        'updatedAt': now,
        'recoveredBy': flagKey,
        'recoveredAt': now,
        'recoveredFrom': (m['serial'] ?? m['id'] ?? '').toString(),
      };
      await saveAndUpload(child, 'RECOVER',
          'child record was missing (overwritten or removed); rebuilt from visit ${child['recoveredFrom']}');
      childrenOf.putIfAbsent(g, () => <String>{}).add(_norm(name));
      recovered.add({'patientId': key, 'name': name, 'guardianCnic': _dash(g), 'age': age});
      stats['siblingsRecovered'] = stats['siblingsRecovered']! + 1;
    }

    // 4. Child tokens / prescriptions that point at the guardian's plain CNIC.
    Future<int> repoint(Box box) async {
      var count = 0;
      for (final k in box.keys.toList()) {
        final raw = box.get(k);
        if (raw is! Map) continue;
        final m = Map<String, dynamic>.from(raw.map((kk, v) => MapEntry(kk.toString(), v)));
        if (!inBranch(m)) continue;
        final pid = (m['patientId'] ?? '').toString();
        if (pid.isEmpty || pid.contains('_child_')) continue;
        final g = _childGuardianOf(m);
        if (g.isEmpty || _digits(pid) != g) continue;
        final name = _nameOf(m);
        if (!_usableName(name)) continue;
        final n = _norm(name);
        if (n == _norm(adultName[g] ?? '')) continue; // the father's own token after all
        final childKey = '${_dash(g)}_child_$n';
        if (!pBox.containsKey(childKey)) continue; // only point at a child that exists
        m['patientId'] = childKey;
        m['isAdult'] = false;
        await box.put(k, m);
        count++;
      }
      return count;
    }

    stats['childTokensRepointed'] = await repoint(eBox);
    stats['childPrescriptionsRepointed'] = await repoint(rxBox);

    await pBox.flush();
    return (stats: stats, recovered: recovered, renamed: renamed);
  }
}
