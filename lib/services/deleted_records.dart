import 'package:gmwf/utils/quiet_log.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:hive/hive.dart';

import 'cloud/cloud_db.dart';
import 'local_storage_service.dart';

/// One list of permanently deleted records per kind (employee, user, patient), shared by
/// every PC (2026-12-03).
///
/// Why: a delete used to be remembered only on the PC that did it. Every other PC still
/// had its own copy, and any later save / backfill / LAN message / biometric PIN write from
/// one of them uploaded that copy again — the record came back everywhere.
///
/// Rules:
/// * Kept on this PC in `app_settings` → `deleted_<kind>_ids` (employees keep their old key
///   `deleted_employee_ids`), and in the cloud in ONE document `app_config/deleted_<kind>s`
///   as `{ids: {<id>: <deletedAt ISO>}}` (merge writes, one per delete).
/// * The cloud mark is written by the uploader when it uploads the delete (so it rides the
///   normal sync queue / LAN server like every other change), and read once per download.
/// * Uploads, downloads and LAN messages drop a record that is on the list.
/// * A restore removes the id from both lists ([remove]).
class DeletedRecords {
  DeletedRecords._();

  static const String employee = 'employee';
  static const String user = 'user';
  static const String patient = 'patient';

  static const String _box = 'app_settings';

  static String _localKey(String kind) =>
      kind == employee ? 'deleted_employee_ids' : 'deleted_${kind}_ids';

  static String _clean(String id) => id.trim();

  /// Collection / document id of the cloud list for [kind]: `app_config/deleted_<kind>s`.
  static const String cloudCollection = 'app_config';
  static String cloudDocId(String kind) => 'deleted_${kind}s';

  /// The cloud document holding the list for [kind].
  static DocumentReference<Map<String, dynamic>> cloudDoc(String kind,
          {FirebaseFirestore? db}) =>
      (db ?? FirebaseFirestore.instance).collection(cloudCollection).doc(cloudDocId(kind));

  /// The merge-write body that marks [ids] deleted in [cloudDoc].
  static Map<String, dynamic> cloudMarkBody(Iterable<String> ids, {DateTime? at}) {
    final when = (at ?? DateTime.now()).toUtc().toIso8601String();
    return {
      'ids': {for (final id in ids.map(_clean).where((e) => e.isNotEmpty)) id: when},
      'updatedAt': when,
    };
  }

  // ── This PC ───────────────────────────────────────────────────────────────

  static Set<String> ids(String kind) {
    try {
      if (!Hive.isBoxOpen(_box)) return <String>{};
      final raw = Hive.box(_box).get(_localKey(kind));
      if (raw is List) {
        return raw.map((e) => e.toString().trim()).where((e) => e.isNotEmpty).toSet();
      }
      if (raw is Map) {
        return raw.keys.map((e) => e.toString().trim()).where((e) => e.isNotEmpty).toSet();
      }
    } catch (e, st) { logQuiet(e, st, 'deleted_records#1'); }
    return <String>{};
  }

  static bool isDeleted(String kind, String? id) {
    final clean = _clean(id ?? '');
    if (clean.isEmpty) return false;
    return ids(kind).contains(clean);
  }

  /// True when any of [candidates] (uid, username, e-mail, key…) is on the list.
  static bool anyDeleted(String kind, Iterable<String?> candidates) {
    final set = ids(kind);
    if (set.isEmpty) return false;
    for (final c in candidates) {
      final clean = _clean(c ?? '');
      if (clean.isNotEmpty && set.contains(clean)) return true;
    }
    return false;
  }

  static String _timesKey(String kind) => 'deleted_${kind}_at';

  /// When [id] was deleted (null when unknown). A record changed AFTER this time was
  /// restored on some PC and is no longer deleted.
  static DateTime? deletedAt(String kind, String? id) {
    try {
      if (!Hive.isBoxOpen(_box)) return null;
      final raw = Hive.box(_box).get(_timesKey(kind));
      if (raw is Map) return DateTime.tryParse((raw[_clean(id ?? '')] ?? '').toString())?.toUtc();
    } catch (e, st) { logQuiet(e, st, 'deleted_records#2'); }
    return null;
  }

  static Future<void> add(String kind, String id, {DateTime? at}) => addAll(kind, [id], at: at);

  static Future<void> addAll(String kind, Iterable<String> newIds, {DateTime? at, Map<String, String>? times}) async {
    final clean = newIds.map(_clean).where((e) => e.isNotEmpty).toSet();
    if (clean.isEmpty) return;
    try {
      final box = await LocalStorageService.ensureBoxOpen(_box);
      final set = ids(kind);
      final before = set.length;
      set.addAll(clean);
      final rawTimes = box.get(_timesKey(kind));
      final timesMap = rawTimes is Map ? Map<String, dynamic>.from(rawTimes) : <String, dynamic>{};
      var timesChanged = false;
      final when = (at ?? DateTime.now()).toUtc().toIso8601String();
      for (final id in clean) {
        final t = times?[id] ?? when;
        if (timesMap[id] == null || (times?[id] != null && timesMap[id] != t)) {
          timesMap[id] = t;
          timesChanged = true;
        }
      }
      if (set.length == before && !timesChanged) return;
      await box.put(_localKey(kind), set.toList());
      if (timesChanged) await box.put(_timesKey(kind), timesMap);
      await box.flush();
    } catch (e) {
      debugPrint('[DeletedRecords] add $kind failed: $e');
    }
  }

  /// Restore: takes [id] off this PC's list and (best effort) off the cloud list.
  static Future<void> remove(String kind, String id, {bool cloud = true}) async {
    final clean = _clean(id);
    if (clean.isEmpty) return;
    try {
      final box = await LocalStorageService.ensureBoxOpen(_box);
      final set = ids(kind);
      if (set.remove(clean)) {
        await box.put(_localKey(kind), set.toList());
        final rawTimes = box.get(_timesKey(kind));
        if (rawTimes is Map) {
          await box.put(_timesKey(kind), Map<String, dynamic>.from(rawTimes)..remove(clean));
        }
        await box.flush();
      }
    } catch (e, st) { logQuiet(e, st, 'deleted_records#3'); }
    if (!cloud) return;
    try {
      await cloudDoc(kind)
          .set({
            'ids': {clean: FieldValue.delete()},
          }, SetOptions(merge: true))
          .timeout(const Duration(seconds: 6));
    } catch (e) {
      debugPrint('[DeletedRecords] cloud restore of $kind $clean not confirmed: $e');
    }
  }

  // ── Cloud ─────────────────────────────────────────────────────────────────

  /// Writes the cloud mark for [ids]. Called by the uploaders when they upload a delete
  /// (through the app's REST writer, like the uploads themselves).
  static Future<void> markInCloud(String kind, Iterable<String> ids, {CloudDb? db}) async {
    final body = cloudMarkBody(ids);
    if ((body['ids'] as Map).isEmpty) return;
    await (db ?? CloudDb.instance)
        .doc('$cloudCollection/${cloudDocId(kind)}')
        .set(body, SetOptions(merge: true));
  }

  /// Reads the cloud list once and adds it to this PC's list. Returns the full local list.
  /// Never throws: with no answer the local list is returned as is.
  static Future<Set<String>> pull(String kind, {FirebaseFirestore? db}) async {
    try {
      final snap = await cloudDoc(kind, db: db).get().timeout(const Duration(seconds: 8));
      final raw = snap.data()?['ids'];
      if (raw is Map && raw.isNotEmpty) {
        final times = <String, String>{
          for (final e in raw.entries)
            if (e.value != null) e.key.toString(): e.value.toString(),
        };
        await addAll(kind, raw.keys.map((e) => e.toString()), times: times);
      }
    } catch (e) {
      debugPrint('[DeletedRecords] could not read cloud list of $kind: $e');
    }
    return ids(kind);
  }
}
