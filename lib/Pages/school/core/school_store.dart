// lib/pages/school/core/school_store.dart
//
// The single write/read path for School records (School ERP plan §3.1).
//
// Write: stamp lastModified + updatedBy → merge into the local Hive copy →
// enqueue the upload → return. The screen never waits for the network; the
// upload queue (SyncService) sends it when online. Before this, every School
// save except students awaited a REST write with a 20–30 s timeout, so offline
// dialogs froze, and grade saves froze once per student.
//
// Read: tolerant of branch aliases. Records written before School had one
// branch rule (or by the biometric service under the raw device branch, e.g.
// "grt") are still found when the screen asks for "gujrat".
//
// Hive key scheme is unchanged so existing data keeps working:
//   students  <branch>__std__<id>      teachers  <branch>__tch__<id>
//   day logs  <branch>__log__<date>    staff log <branch>__tchlog__<date>
//   others    <branch>__<id>

import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart' show Timestamp;
import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';

import '../../../services/local_storage_service.dart';
import '../../../services/sync_service.dart';
import 'school_branch_id.dart';
import 'school_ids.dart';
import 'school_merge.dart';

/// Where one kind of School record lives.
class SchoolCollection {
  /// Firestore collection under `branches/{branch}/`.
  final String name;

  /// Hive box name.
  final String box;

  /// Key infix after `<branch>__` (e.g. `std__`). Empty for plain `<branch>__<id>`.
  final String infix;

  /// Day documents (`{date, entries}`) merge per entry instead of per record.
  final bool isDayLog;

  /// Queue item type (`save_school_*`). Every collection has its own (2026-12-09):
  /// without one the queue guessed the type from the path and fee configs /
  /// payments / sheets / calendar / events all became "unknown", sharing queue
  /// keys by id. `save_school_student` has a dedicated uploader; the rest use the
  /// generic collection writer.
  final String? queueType;

  /// The collection stored in Firestore as [name] (`school_fee_payments` …).
  static SchoolCollection? byName(String name) {
    for (final c in all) {
      if (c.name == name) return c;
    }
    return null;
  }

  const SchoolCollection({
    required this.name,
    required this.box,
    this.infix = '',
    this.isDayLog = false,
    this.queueType,
  });

  static const students = SchoolCollection(
    name: 'school_students',
    box: LocalStorageService.schoolStudentsBox,
    infix: 'std__',
    queueType: 'save_school_student',
  );
  static const teachers = SchoolCollection(
    name: 'school_teachers',
    box: LocalStorageService.schoolTeachersBox,
    infix: 'tch__',
    queueType: 'save_school_teacher',
  );
  static const books = SchoolCollection(name: 'school_books', box: LocalStorageService.schoolBooksBox, queueType: 'save_school_book');
  static const bookLoans = SchoolCollection(name: 'school_book_loans', box: LocalStorageService.schoolBookLoansBox, queueType: 'save_school_book_loan');

  /// Library members: outsider records, plus per-student/teacher overrides
  /// (blocked, loan limit, notes). Shares the loans box under `mem__`.
  static const libraryMembers = SchoolCollection(
    name: 'school_library_members',
    box: LocalStorageService.schoolBookLoansBox,
    infix: 'mem__',
    queueType: 'save_school_library_member',
  );

  /// Library settings (one record, id `default`). Shares the loans box under `cfg__`.
  static const librarySettings = SchoolCollection(
    name: 'school_library_settings',
    box: LocalStorageService.schoolBookLoansBox,
    infix: 'cfg__',
    queueType: 'save_school_library_settings',
  );
  static const attendance = SchoolCollection(
    name: 'school_attendance',
    box: LocalStorageService.schoolLogsBox,
    infix: 'log__',
    isDayLog: true,
    queueType: 'save_school_attendance',
  );
  static const teacherAttendance = SchoolCollection(
    name: 'school_teacher_attendance',
    box: LocalStorageService.schoolLogsBox,
    infix: 'tchlog__',
    isDayLog: true,
    queueType: 'save_school_teacher_attendance',
  );
  /// School calendar (Phase 3): `settings`, holidays `hol-<yyyy-MM-dd>`, PTM
  /// `ptm-<yyyy-MM>`, month state `month-<yyyy-MM>`. Shares the logs box under `cal__`.
  static const calendar = SchoolCollection(
    name: 'school_calendar',
    box: LocalStorageService.schoolLogsBox,
    infix: 'cal__',
    queueType: 'save_school_calendar',
  );

  /// Bimonthly compulsory events (Phase 5: Bazm-e-Adab, speech gala, training,
  /// field trip — report-only, no fee effect). Shares the logs box under `evt__`.
  static const events = SchoolCollection(
    name: 'school_events',
    box: LocalStorageService.schoolLogsBox,
    infix: 'evt__',
    queueType: 'save_school_event',
  );
  static const grades = SchoolCollection(name: 'school_grades', box: LocalStorageService.schoolGradesBox, queueType: 'save_school_grade');

  /// Exam marksheet / document attachments stored once per assessment (Phase 5),
  /// instead of duplicated onto every student's grade row. Shares grades box under `gatt__`.
  static const gradeAttachments = SchoolCollection(
    name: 'school_grade_attachments',
    box: LocalStorageService.schoolGradesBox,
    infix: 'gatt__',
    queueType: 'save_school_grade_attachment',
  );
  static const fees = SchoolCollection(name: 'school_fees', box: LocalStorageService.schoolFeesBox, queueType: 'save_school_fee');

  // ── Fee engine (Phase 4). All share the fees box under their own infix; the
  //    old per-month `school_fees` records above stay readable but unused.
  /// Fee settings per month (`<yyyy-MM>`); a month without one uses the latest earlier one.
  static const feeConfigs = SchoolCollection(name: 'school_fee_configs', box: LocalStorageService.schoolFeesBox, infix: 'fcfg__', queueType: 'save_school_fee_config');

  /// Frozen fee sheets, written at month close (`<yyyy-MM>_<studentId>`).
  static const feeSheets = SchoolCollection(name: 'school_fee_sheets', box: LocalStorageService.schoolFeesBox, infix: 'fsht__', queueType: 'save_school_fee_sheet');

  /// Payments and reversals. Append-only: never edited, never deleted.
  static const feePayments = SchoolCollection(name: 'school_fee_payments', box: LocalStorageService.schoolFeesBox, infix: 'fpay__', queueType: 'save_school_fee_payment');

  /// Adjustments (after close) and concessions.
  static const feeAdjustments = SchoolCollection(name: 'school_fee_adjustments', box: LocalStorageService.schoolFeesBox, infix: 'fadj__', queueType: 'save_school_fee_adjustment');
  static const homerooms = SchoolCollection(name: 'school_homerooms', box: LocalStorageService.schoolHomeroomBox, queueType: 'save_school_homeroom');
  static const auditLogs = SchoolCollection(
    name: 'school_audit_logs',
    box: LocalStorageService.schoolAuditLogsBox,
    queueType: 'save_school_audit_log',
  );

  /// Every collection the School module syncs, in pull order.
  static const all = <SchoolCollection>[
    students,
    teachers,
    books,
    bookLoans,
    libraryMembers,
    librarySettings,
    attendance,
    teacherAttendance,
    calendar,
    events,
    grades,
    gradeAttachments,
    fees,
    feeConfigs,
    feeSheets,
    feePayments,
    feeAdjustments,
    homerooms,
    auditLogs,
  ];

  /// Infixes of collections that share a box with a plain (infix-less) one.
  static const List<String> _reservedInfixes = [
    'std__',
    'tch__',
    'log__',
    'tchlog__',
    'mem__',
    'cfg__',
    'cal__',
    'evt__',
    'gatt__',
    'fcfg__',
    'fsht__',
    'fpay__',
    'fadj__',
  ];

  String key(String branchId, String id) => '${SchoolBranchId.normalize(branchId)}__$infix$id';

  /// The record id inside [rawKey] if the key belongs to this collection and
  /// (unless [branchId] is "all") to that branch. Null otherwise.
  String? idOfKey(Object? rawKey, String branchId) {
    final k = rawKey?.toString() ?? '';
    final keyBranch = SchoolBranchId.branchOfKey(k);
    if (keyBranch == null) return null;
    if (!SchoolBranchId.isAll(branchId) &&
        SchoolBranchId.normalize(keyBranch) != SchoolBranchId.normalize(branchId)) {
      return null;
    }
    final rest = k.substring(keyBranch.length + 2);
    if (infix.isEmpty) {
      // Plain boxes may share the logs box scheme; skip keys that carry a
      // known infix of another collection.
      if (_reservedInfixes.any(rest.startsWith)) return null;
      return rest.isEmpty ? null : rest;
    }
    if (!rest.startsWith(infix)) return null;
    final id = rest.substring(infix.length);
    return id.isEmpty ? null : id;
  }
}

abstract final class SchoolStore {
  // ── Box access ────────────────────────────────────────────────────────────
  static Future<Box> openBox(String name) async =>
      Hive.isBoxOpen(name) ? Hive.box(name) : await LocalStorageService.openBoxSafe(name);

  static Box? _boxIfOpen(String name) => Hive.isBoxOpen(name) ? Hive.box(name) : null;

  // ── Sanitising (Hive stores only plain values) ────────────────────────────
  static Map<String, dynamic> sanitize(Map input) {
    final out = <String, dynamic>{};
    input.forEach((k, v) => out[k.toString()] = _val(v));
    return out;
  }

  static dynamic _val(dynamic v) {
    if (v == null || v is String || v is int || v is double || v is bool) return v;
    if (v is DateTime) return v.toIso8601String();
    if (v is Timestamp) return v.toDate().toIso8601String();
    if (v is Map) return sanitize(v);
    if (v is List) return v.map(_val).toList();
    return v.toString();
  }

  // ── Read caches (caching pass 2026-12-04, L5) ─────────────────────────────
  // `get` used to walk every key of the box per record (screens call it per row) and
  // `all` re-parsed every key on every call and every box event.
  // Now: one key index (id → keys, in box key order) per collection + branch, dropped
  // on any change to that box (box.watch, a bump right after the store's own writes,
  // and the box size in the stamp). VALUES are always read live from Hive (other
  // School services write the boxes directly and Hive's change events arrive later),
  // so a read never shows an old value; `watchAll` reads once per burst.

  static final Map<String, int> _gen = {};
  static final Map<String, Box> _watchedBox = {};
  static final Map<String, StreamSubscription> _watchSubs = {};
  static final Map<String, (String, Map<String, List<dynamic>>)> _keyIndex = {};

  /// Index / list builds (tests).
  static int indexBuilds = 0;

  static String _stamp(Box box) {
    final name = box.name;
    if (!identical(_watchedBox[name], box)) {
      _watchSubs[name]?.cancel();
      _watchedBox[name] = box;
      _gen[name] = (_gen[name] ?? 0) + 1;
      _watchSubs[name] = box.watch().listen((_) => _bump(name));
    }
    return '${_gen[name]}|${box.length}';
  }

  static void _bump(String boxName) => _gen[boxName] = (_gen[boxName] ?? 0) + 1;

  static String _memoKey(SchoolCollection c, String branchId) => '${c.box}|${c.name}|$branchId';

  /// id (or "branch|id" for "all") → keys holding a copy, in box key order.
  static Map<String, List<dynamic>> _keysById(SchoolCollection c, String branchId, Box box) {
    final stamp = _stamp(box);
    final mk = _memoKey(c, branchId);
    final hit = _keyIndex[mk];
    if (hit != null && hit.$1 == stamp) return hit.$2;
    indexBuilds++;
    final isAll = SchoolBranchId.isAll(branchId);
    final out = <String, List<dynamic>>{};
    for (final k in box.keys) {
      final id = c.idOfKey(k, branchId);
      if (id == null) continue;
      // With "all", the same id in two real branches are two records.
      final group = isAll ? '${SchoolBranchId.normalize(SchoolBranchId.branchOfKey(k))}|$id' : id;
      (out[group] ??= <dynamic>[]).add(k);
    }
    _keyIndex[mk] = (stamp, out);
    return out;
  }

  // ── Reads ─────────────────────────────────────────────────────────────────

  /// All copies of one record across branch-alias keys.
  static List<Map<String, dynamic>> _copies(SchoolCollection c, String branchId, String id) {
    final box = _boxIfOpen(c.box);
    if (box == null) return const [];
    final out = <Map<String, dynamic>>[];
    // "all" (HQ, rare) keeps the old full walk so copies come in the same key order.
    final keys = SchoolBranchId.isAll(branchId)
        ? [for (final k in box.keys) if (c.idOfKey(k, branchId) == id) k]
        : (_keysById(c, branchId, box)[id] ?? const []);
    for (final k in keys) {
      final v = box.get(k);
      if (v is Map) out.add(Map<String, dynamic>.from(v));
    }
    return out;
  }

  /// One record (newest copy if it exists under several alias keys).
  static Map<String, dynamic>? get(SchoolCollection c, String branchId, String id) {
    final box = _boxIfOpen(c.box);
    if (box == null) return null;
    final direct = box.get(c.key(branchId, id));
    final copies = _copies(c, branchId, id);
    if (copies.isEmpty) return direct is Map ? Map<String, dynamic>.from(direct) : null;
    if (c.isDayLog) return SchoolMerge.combineDayLogs(copies);
    return _newest(copies);
  }

  /// Every record of [c] for [branchId] ("all" = every branch), with `id` set,
  /// one per id (newest copy wins).
  static List<Map<String, dynamic>> all(SchoolCollection c, String branchId) {
    final box = _boxIfOpen(c.box);
    if (box == null) return const [];
    final isAll = SchoolBranchId.isAll(branchId);
    final byId = <String, List<Map<String, dynamic>>>{};
    for (final entry in _keysById(c, branchId, box).entries) {
      for (final k in entry.value) {
        final v = box.get(k);
        if (v is! Map) continue;
        final id = isAll ? entry.key.substring(entry.key.indexOf('|') + 1) : entry.key;
        (byId[entry.key] ??= []).add(Map<String, dynamic>.from(v)..['id'] ??= id);
      }
    }
    return byId.values.map((copies) {
      final rec = c.isDayLog ? SchoolMerge.combineDayLogs(copies)! : _newest(copies);
      return rec;
    }).toList();
  }

  /// Emits the list now and after each burst of box changes (one read per burst,
  /// 250 ms after the last change; a download used to rebuild it per record).
  static Stream<List<Map<String, dynamic>>> watchAll(SchoolCollection c, String branchId) {
    late StreamController<List<Map<String, dynamic>>> ctrl;
    StreamSubscription? sub;
    Timer? settle;
    ctrl = StreamController<List<Map<String, dynamic>>>(
      onListen: () async {
        final box = await openBox(c.box);
        if (ctrl.isClosed) return;
        ctrl.add(all(c, branchId));
        sub = box.watch().listen((_) {
          settle?.cancel();
          settle = Timer(const Duration(milliseconds: 250), () {
            if (!ctrl.isClosed) ctrl.add(all(c, branchId));
          });
        });
      },
      onCancel: () async {
        settle?.cancel();
        await sub?.cancel();
      },
    );
    return ctrl.stream;
  }

  static Map<String, dynamic> _newest(List<Map<String, dynamic>> copies) {
    copies.sort((a, b) {
      final ta = SchoolMerge.recordTs(a) ?? DateTime(2000);
      final tb = SchoolMerge.recordTs(b) ?? DateTime(2000);
      return tb.compareTo(ta);
    });
    return copies.first;
  }

  // ── Writes ────────────────────────────────────────────────────────────────

  /// Saves a School record: merges [data] over the existing local copy (like
  /// Firestore `set(merge: true)`), stamps it, stores it under the canonical
  /// key, removes stale alias-key copies, and queues the upload.
  ///
  /// Returns the stored record. Never waits for the network.
  static Future<Map<String, dynamic>> put(
    SchoolCollection c, {
    required String branchId,
    required String id,
    required Map<String, dynamic> data,
    String? updatedBy,
    bool merge = true,
    DateTime? now,
  }) async {
    final branch = SchoolBranchId.normalize(branchId);
    if (branch == SchoolBranchId.all) {
      throw StateError('School records must be saved to a branch, not "all". Pick a branch first.');
    }
    if (id.trim().isEmpty) {
      throw ArgumentError.value(id, 'id', 'School record id must not be empty');
    }
    final box = await openBox(c.box);
    final at = (now ?? DateTime.now()).toIso8601String();

    final existing = merge ? get(c, branch, id) : null;
    final clean = sanitize(data);
    // Nothing changed → no write, no upload (each upload is a billed cloud write;
    // homeroom moves, "Save" on an unchanged form and availability refreshes used
    // to upload the same record again). An unsent copy is already queued.
    if (existing != null &&
        box.containsKey(c.key(branch, id)) &&
        SchoolBranchId.normalize('${existing['branchId'] ?? branch}') == branch &&
        unchanged(existing, clean)) {
      return existing;
    }
    final record = <String, dynamic>{
      ...?existing,
      ...clean,
      'id': id,
      'branchId': branch,
      'lastModified': at,
      'syncStatus': 'pending',
      'pendingSync': true,
      if (updatedBy != null && updatedBy.isNotEmpty) 'updatedBy': updatedBy,
    };

    final key = c.key(branch, id);
    await box.put(key, record);
    _bump(box.name);
    // Day logs keep alias copies (the biometric service writes there); reads merge them.
    if (!c.isDayLog) {
      for (final k in box.keys.toList()) {
        if (k != key && c.idOfKey(k, branch) == id) await box.delete(k);
      }
      _bump(box.name);
    }

    await _enqueue(c, branch, id, record, key);
    return record;
  }

  /// Whether writing [data] over [existing] would change nothing the cloud keeps
  /// (local bookkeeping fields and the edit stamp are ignored). [put] skips only
  /// when the record already sits under its canonical key, so old alias copies
  /// are still moved.
  @visibleForTesting
  static bool unchanged(Map<String, dynamic> existing, Map<String, dynamic> data) {
    const meta = {'lastModified', 'syncStatus', 'pendingSync', 'synced', 'lastSyncedAt', 'cloudSyncedAt', 'updatedBy', 'updatedAt', 'lastUpdated'};
    for (final e in data.entries) {
      if (meta.contains(e.key)) continue;
      if (!_same(existing[e.key], e.value)) return false;
    }
    return true;
  }

  static bool _same(Object? a, Object? b) {
    if (a is Map && b is Map) {
      if (a.length != b.length) return false;
      for (final k in a.keys) {
        if (!b.containsKey(k) || !_same(a[k], b[k])) return false;
      }
      return true;
    }
    if (a is List && b is List) {
      if (a.length != b.length) return false;
      for (var i = 0; i < a.length; i++) {
        if (!_same(a[i], b[i])) return false;
      }
      return true;
    }
    return a == b || (a is num && b is num && a.toDouble() == b.toDouble());
  }

  static Future<void> _enqueue(
    SchoolCollection c,
    String branch,
    String id,
    Map<String, dynamic> record,
    String localKey,
  ) async {
    try {
      await LocalStorageService.enqueueSync({
        'action': 'set',
        if (c.queueType != null) 'type': c.queueType,
        'branchId': branch,
        'collection': 'branches/$branch/${c.name}',
        'docId': id,
        if (c == SchoolCollection.students) 'studentId': id,
        'data': record,
        'localBox': c.box,
        'localKey': localKey,
      });
      unawaited(SyncService().triggerUpload(urgent: true));
    } catch (e) {
      // The record is safe in Hive; the backfill sweep re-queues pending School records.
      debugPrint('[SchoolStore] enqueue failed for ${c.name}/$id: $e');
    }
  }

  /// Stores a record that came FROM the cloud (no stamping, no upload).
  static Future<void> putFromCloud(SchoolCollection c, String branchId, String id, Map<String, dynamic> record) async {
    final box = await openBox(c.box);
    await box.put(c.key(branchId, id), sanitize(record));
    _bump(box.name);
  }

  /// Marks the local copies of an uploaded School record as uploaded.
  ///
  /// [colPath] is the queue item's path (`branches/<b>/<collection>`), [sent] the
  /// data that reached the cloud. A copy edited AFTER [sent] was queued (newer
  /// `lastModified`) stays pending: its own queued upload still has to go.
  /// Before (2026-12-09) only six collections were ever marked, so fee configs /
  /// payments / sheets, calendar, events, library members and audit lines stayed
  /// "pending" for good and the backfill sweep queued them again on every pass.
  /// Returns how many copies were marked.
  static Future<int> markUploaded(String colPath, String docId, Map sent, {DateTime? now}) async {
    final parts = colPath.split('/');
    if (parts.length < 3 || parts[0] != 'branches' || docId.isEmpty) return 0;
    final c = SchoolCollection.byName(parts[2]);
    if (c == null) return 0;
    final box = _boxIfOpen(c.box);
    if (box == null) return 0;
    final branch = SchoolBranchId.normalize(parts[1]);
    final sentAt = SchoolMerge.recordTs(Map<String, dynamic>.from(sent));
    final at = (now ?? DateTime.now()).toIso8601String();

    final keys = <dynamic>{
      if (!SchoolBranchId.isAll(branch)) ...?_keysById(c, branch, box)[docId],
      // Older key shapes the previous marker also looked at.
      '${branch}__$docId',
      if (c.infix.isEmpty) docId,
    };
    var marked = 0;
    for (final k in keys) {
      final v = box.get(k);
      if (v is! Map) continue;
      final rec = Map<String, dynamic>.from(v);
      final recAt = SchoolMerge.recordTs(rec);
      if (sentAt != null && recAt != null && recAt.isAfter(sentAt)) continue; // newer edit waiting
      if (rec['syncStatus'] == 'synced' && rec['pendingSync'] == false && rec['cloudSyncedAt'] != null) continue;
      await box.put(k, {
        ...rec,
        'syncStatus': 'synced',
        'pendingSync': false,
        'synced': true,
        'lastSyncedAt': at,
        'cloudSyncedAt': at,
      });
      marked++;
    }
    if (marked > 0) _bump(box.name);
    return marked;
  }

  // ── Audit ─────────────────────────────────────────────────────────────────

  /// Appends an audit entry. [before]/[after] hold only the fields that changed.
  static Future<void> audit({
    required String branchId,
    required String action,
    required String user,
    required String details,
    String? entity,
    String? entityId,
    Map<String, dynamic>? before,
    Map<String, dynamic>? after,
  }) async {
    final branch = SchoolBranchId.normalize(branchId);
    if (branch == SchoolBranchId.all) return; // nothing to attach it to
    final id = SchoolIds.auditId();
    try {
      await put(
        SchoolCollection.auditLogs,
        branchId: branch,
        id: id,
        merge: false,
        updatedBy: user,
        data: {
          'action': action,
          'user': user,
          'details': details,
          'timestamp': DateTime.now().toIso8601String(),
          if (entity != null) 'entity': entity,
          if (entityId != null) 'entityId': entityId,
          if (before != null && before.isNotEmpty) 'before': before,
          if (after != null && after.isNotEmpty) 'after': after,
        },
      );
    } catch (e) {
      debugPrint('[SchoolStore] audit failed ($action): $e');
    }
  }

  /// Fields of [after] that differ from [before], as `(before, after)` maps.
  /// Media/base64 blobs are summarised so audit entries stay small.
  static (Map<String, dynamic>, Map<String, dynamic>) diff(
    Map<String, dynamic>? before,
    Map<String, dynamic> after, {
    Set<String> ignore = const {'lastModified', 'syncStatus', 'pendingSync', 'synced', 'lastSyncedAt', 'updatedBy', 'updatedAt'},
  }) {
    final b = <String, dynamic>{};
    final a = <String, dynamic>{};
    String show(dynamic v) {
      final s = v?.toString() ?? '';
      return s.length > 200 ? '<${s.length} chars>' : s;
    }

    for (final k in {...?before?.keys, ...after.keys}) {
      if (ignore.contains(k)) continue;
      final ov = before?[k];
      final nv = after[k];
      if (ov?.toString() != nv?.toString()) {
        b[k] = show(ov);
        a[k] = show(nv);
      }
    }
    return (b, a);
  }
}
