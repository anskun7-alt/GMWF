// lib/services/patient_lookup.dart
//
// Finds the stored patient record behind a token, and everyone on one family CNIC
// (user, 2026-12-16: the doctor saw "this patient's record is not on this PC" although it was).
//
// Why: a record is kept under its KEY, and the key is not always the patient's id. A patient on
// a placeholder CNIC (00000-…) is kept as `unknown_xxxx` while the tokens carry the id
// `0000000000000`; a look by key alone finds nothing. Order here:
//   1. the key, in every spelling (as before);
//   2. the record that carries this id in its own `patientId` / `id`;
//   3. the person with the token's name on the token's family CNIC.
// When several records fit, the one with the token's name is taken, else none (never a guess).
//
// Only Hive KEYS are kept in memory (per box change); values are always read live.

import 'dart:async';

import 'package:hive/hive.dart';

import 'family_name_rules.dart';
import 'family_spouse.dart';
import 'local_storage_service.dart';
import 'patient_record_rules.dart';
import 'token_patient_rules.dart';

class PatientLookup {
  PatientLookup._();

  static Box? _box;
  static StreamSubscription? _watch;
  static bool _dirty = true;
  static int _len = -1;
  static int _generation = 0;
  static Map<String, List<dynamic>> _byId = const {};
  static Map<String, List<dynamic>> _byFamily = const {};

  /// Goes up each time the patients changed (for callers that keep a worked-out result).
  static int get generation {
    _ensure();
    return _generation;
  }

  static String _idKey(Object? id) {
    final s = (id ?? '').toString().trim().toLowerCase();
    if (!s.contains('_child_')) return s.replaceAll(RegExp(r'[-\s]'), '');
    final i = s.indexOf('_child_');
    return '${s.substring(0, i).replaceAll(RegExp(r'[-\s]'), '')}${s.substring(i)}';
  }

  static void _ensure() {
    if (!Hive.isBoxOpen(LocalStorageService.patientsBox)) {
      _byId = const {};
      _byFamily = const {};
      return;
    }
    final box = Hive.box(LocalStorageService.patientsBox);
    if (!identical(box, _box)) {
      _watch?.cancel();
      _box = box;
      _dirty = true;
      _watch = box.watch().listen((_) => _dirty = true);
    }
    if (!_dirty && box.length == _len) return;
    final byId = <String, List<dynamic>>{};
    final byFamily = <String, List<dynamic>>{};
    for (final key in box.keys) {
      final p = box.get(key);
      if (p is! Map) continue;
      for (final id in {_idKey(p['patientId']), _idKey(p['id'])}) {
        if (id.isNotEmpty) (byId[id] ??= []).add(key);
      }
      final fam = FamilySpouse.familyOf(p, key);
      if (fam.isNotEmpty) (byFamily[fam] ??= []).add(key);
    }
    _byId = byId;
    _byFamily = byFamily;
    _len = box.length;
    _dirty = false;
    _generation++;
  }

  static Map<String, dynamic>? _read(dynamic key) {
    final v = Hive.box(LocalStorageService.patientsBox).get(key);
    return v is Map ? v.map((k, x) => MapEntry(k.toString(), x)) : null;
  }

  /// The box key and record of the person [token] (a token, prescription or patient map) is for,
  /// or null. `same: false` = a record was found by the id, but it is another person.
  static ({dynamic key, Map<String, dynamic> record, bool same})? forToken(Map? token) {
    if (token == null || !Hive.isBoxOpen(LocalStorageService.patientsBox)) return null;
    final id = (token['patientId'] ?? '').toString().trim();
    ({dynamic key, Map<String, dynamic> record, bool same})? other;

    if (id.isNotEmpty) {
      for (final k in PatientRecordRules.idVariants(id)) {
        final r = _read(k);
        if (r == null) continue;
        if (TokenPatientRules.recordIsTokenPerson(r, token)) return (key: k, record: r, same: true);
        other ??= (key: k, record: r, same: false);
      }
    }
    _ensure();
    final tokenName = FamilyNameRules.nameKey(TokenPatientRules.tokenName(token));
    final named = tokenName.isNotEmpty;

    ({dynamic key, Map<String, dynamic> record, bool same})? pick(List<dynamic>? keys, {bool exactName = false}) {
      final hits = [
        for (final k in keys ?? const [])
          if (_read(k) case final Map<String, dynamic> r)
            if (exactName
                ? FamilyNameRules.nameKey(FamilyNameRules.nameOf(r)) == tokenName
                : TokenPatientRules.recordIsTokenPerson(r, token))
              (key: k, record: r, same: true),
      ];
      // A nameless record "fits" every token: a named one is the better answer.
      if (hits.length > 1) hits.removeWhere((h) => FamilyNameRules.nameOf(h.record).isEmpty);
      return hits.length == 1 || (hits.length > 1 && named) ? hits.first : null;
    }

    if (id.isNotEmpty) {
      final hit = pick(_byId[_idKey(id)]);
      if (hit != null) return hit;
    }
    final fam = FamilySpouse.familyOf(token, id);
    if (named && fam.isNotEmpty) {
      final hit = pick(_byFamily[fam], exactName: true);
      if (hit != null) return hit;
    }
    return other;
  }

  /// Every live record on the family CNIC [cnic] (13 digits), each with its box key as
  /// `patientId` when it has none of its own.
  static List<Map<String, dynamic>> family(String cnic) {
    _ensure();
    return [
      for (final k in _byFamily[cnic] ?? const [])
        if (_read(k) case final Map<String, dynamic> r)
          if (!PatientRecordRules.isGone((r['patientId'] ?? k).toString(), r))
            {...r, if ((r['patientId'] ?? '').toString().trim().isEmpty) 'patientId': k.toString()},
    ];
  }
}
