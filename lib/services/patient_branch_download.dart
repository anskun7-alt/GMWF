// A branch's whole patient list on a PC that is not that branch's own (HQ), 2026-12-22.
//
// Reported: an HQ Manager searched Patients › Gujrat for a CNIC that reception has used for
// months and got "No patients found". The Patients screen never downloaded a whole branch:
// the first time it took the first 100 records, afterwards only records changed since its
// last fetch. A patient registered earlier and not edited since never arrived (this PC held
// 278 of Gujrat's 5,207).
//
// Now:
//   • the whole list comes once per PC and branch, in pages by record id; it remembers where
//     it stopped, so closing the screen or losing the internet only pauses it;
//   • after that only changed records are fetched (with a day of overlap, because the change
//     time is text written by different PCs' clocks);
//   • a full CNIC that is not on this PC is looked up online directly (two small reads), so
//     the person searched for shows without waiting for the whole list.
//
// Records are stored through LocalStorageService.saveAllLocalPatients, the same path as
// every other patient download: deleted and merged copies are handled there, and a newer or
// unsent copy on this PC is never replaced.
import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:hive/hive.dart';

import 'package:gmwf/services/branch_scope.dart';
import 'package:gmwf/services/local_storage_service.dart';
import 'package:gmwf/utils/cnic_parser_util.dart';
import 'package:gmwf/utils/quiet_log.dart';

/// One page of a branch's patients: records with id after [afterId], in id order.
typedef PatientPageFetch = Future<List<Map<String, dynamic>>> Function(String branchId, String? afterId, int limit);

/// Records of a branch changed after [sinceText].
typedef PatientChangesFetch = Future<List<Map<String, dynamic>>> Function(String branchId, String sinceText, int limit);

/// One record by its id, or null.
typedef PatientDocFetch = Future<Map<String, dynamic>?> Function(String branchId, String id);

class PatientDownloadProgress {
  const PatientDownloadProgress({required this.branchId, required this.stored, required this.done, this.failed = false});
  final String branchId;

  /// Records taken from the cloud so far for this branch (all sessions).
  final int stored;
  final bool done;

  /// The last page could not be read (no internet, daily read limit): it goes on next time.
  final bool failed;
}

class PatientBranchDownload {
  PatientBranchDownload._();

  static const int pageSize = 400;
  static const String _flags = 'app_flags';

  /// What is running now, for the screen's "still downloading" line. Key = branch id.
  static final ValueNotifier<Map<String, PatientDownloadProgress>> progress =
      ValueNotifier<Map<String, PatientDownloadProgress>>(const {});

  static final Set<String> _running = <String>{};

  // Tests put their own readers here.
  @visibleForTesting
  static PatientPageFetch? pageFetchForTests;
  @visibleForTesting
  static PatientChangesFetch? changesFetchForTests;
  @visibleForTesting
  static PatientDocFetch? docFetchForTests;

  static String _b(String branchId) => branchId.toLowerCase().trim();
  static String _doneKey(String b) => 'patients_full_download_v1|$b';
  static String _cursorKey(String b) => 'patients_full_cursor_v1|$b';
  static String _countKey(String b) => 'patients_full_count_v1|$b';
  static String _sinceKey(String b) => 'patients_changes_since_v1|$b';

  static Box? get _box => Hive.isBoxOpen(_flags) ? Hive.box(_flags) : null;

  /// The whole list of [branchId] has been taken on this PC.
  static bool isComplete(String branchId) => (_box?.get(_doneKey(_b(branchId))) ?? '').toString().isNotEmpty;

  static int storedSoFar(String branchId) {
    final v = _box?.get(_countKey(_b(branchId)));
    return v is int ? v : 0;
  }

  static void _tell(PatientDownloadProgress p) {
    progress.value = {...progress.value, p.branchId: p};
  }

  /// Brings [branchId]'s patients up to date on this PC: the changes since the last time,
  /// then (until it is complete) the whole list page by page. Safe to call again and again:
  /// a second call for the same branch while one runs does nothing.
  static Future<PatientDownloadProgress> bringUpToDate(String branchId, {int maxPages = 60}) async {
    final b = _b(branchId);
    if (b.isEmpty || b == 'all' || b == 'global' || _box == null) {
      return PatientDownloadProgress(branchId: b, stored: 0, done: true);
    }
    // Own branch only below HQ (user, 2026-12-04).
    if (!BranchScope.mayDownload(b)) return PatientDownloadProgress(branchId: b, stored: 0, done: true);
    if (!_running.add(b)) {
      return progress.value[b] ?? PatientDownloadProgress(branchId: b, stored: storedSoFar(b), done: isComplete(b));
    }
    try {
      if (isComplete(b)) {
        final ok = await _takeChanges(b);
        final p = PatientDownloadProgress(branchId: b, stored: storedSoFar(b), done: true, failed: !ok);
        _tell(p);
        return p;
      }
      return await _takeWholeList(b, maxPages);
    } finally {
      _running.remove(b);
    }
  }

  static Future<PatientDownloadProgress> _takeWholeList(String b, int maxPages) async {
    final box = _box!;
    // Changes made while the pages are coming in are picked up afterwards from this moment.
    final startedAt = (box.get('${_sinceKey(b)}|start') ?? '').toString().isNotEmpty
        ? box.get('${_sinceKey(b)}|start').toString()
        : DateTime.now().toUtc().toIso8601String();
    await box.put('${_sinceKey(b)}|start', startedAt);

    var cursor = (box.get(_cursorKey(b)) ?? '').toString();
    var stored = storedSoFar(b);
    _tell(PatientDownloadProgress(branchId: b, stored: stored, done: false));
    for (var page = 0; page < maxPages; page++) {
      List<Map<String, dynamic>> docs;
      try {
        docs = await (pageFetchForTests ?? _fetchPage)(b, cursor.isEmpty ? null : cursor, pageSize);
      } catch (e, st) {
        logQuiet(e, st, 'patient_branch_download#page');
        final p = PatientDownloadProgress(branchId: b, stored: stored, done: false, failed: true);
        _tell(p);
        return p;
      }
      if (docs.isEmpty) {
        await box.put(_doneKey(b), DateTime.now().toIso8601String());
        await box.put(_sinceKey(b), _dayBefore(startedAt));
        await box.delete('${_sinceKey(b)}|start');
        final p = PatientDownloadProgress(branchId: b, stored: stored, done: true);
        _tell(p);
        return p;
      }
      await LocalStorageService.saveAllLocalPatients(docs);
      cursor = (docs.last['patientId'] ?? '').toString();
      stored += docs.length;
      await box.put(_cursorKey(b), cursor);
      await box.put(_countKey(b), stored);
      _tell(PatientDownloadProgress(branchId: b, stored: stored, done: false));
      // Let the screen draw between pages.
      await Future<void>.delayed(Duration(milliseconds: pageFetchForTests == null ? 150 : 1));
      if (docs.length < pageSize) {
        // A short page is the last one.
        await box.put(_doneKey(b), DateTime.now().toIso8601String());
        await box.put(_sinceKey(b), _dayBefore(startedAt));
        await box.delete('${_sinceKey(b)}|start');
        final p = PatientDownloadProgress(branchId: b, stored: stored, done: true);
        _tell(p);
        return p;
      }
    }
    final p = PatientDownloadProgress(branchId: b, stored: stored, done: false);
    _tell(p);
    return p;
  }

  /// Records changed since the last look. Returns false when the cloud could not be read.
  static Future<bool> _takeChanges(String b) async {
    final box = _box!;
    final since = (box.get(_sinceKey(b)) ?? '').toString();
    if (since.isEmpty) return true;
    final lookStarted = DateTime.now().toUtc().toIso8601String();
    try {
      final docs = await (changesFetchForTests ?? _fetchChanges)(b, since, 1000);
      if (docs.isNotEmpty) await LocalStorageService.saveAllLocalPatients(docs);
      // A full page may hide more: the next look starts from the newest one taken.
      var next = _dayBefore(lookStarted);
      if (docs.length >= 1000) {
        var newest = since;
        for (final d in docs) {
          final t = (d['updatedAt'] ?? '').toString();
          if (t.compareTo(newest) > 0) newest = t;
        }
        next = newest;
      }
      await box.put(_sinceKey(b), next);
      return true;
    } catch (e, st) {
      logQuiet(e, st, 'patient_branch_download#changes');
      return false;
    }
  }

  /// One day earlier, as text. The change time on a record is text from the saving PC's own
  /// clock and time zone, so the look-back overlaps instead of trusting it to the second.
  static String _dayBefore(String isoText) {
    final t = DateTime.tryParse(isoText);
    if (t == null) return isoText;
    return t.subtract(const Duration(days: 1)).toIso8601String();
  }

  // ── A full CNIC searched for and not on this PC ────────────────────────────────────────

  /// The 13 digits of a CNIC in [text], or null when [text] is not a whole CNIC.
  static String? cnicDigits(String text) {
    final digits = CnicParserUtil.toAsciiDigits(text).replaceAll(RegExp(r'[^0-9]'), '');
    if (digits.length != 13) return null;
    // Only digits, dashes and spaces: "ali 3420107945401" is not a CNIC search.
    if (RegExp(r'[^0-9\-\s]').hasMatch(CnicParserUtil.toAsciiDigits(text))) return null;
    return digits;
  }

  static String dashed(String digits13) =>
      '${digits13.substring(0, 5)}-${digits13.substring(5, 12)}-${digits13.substring(12)}';

  /// Reads the CNIC holder's record straight from the cloud for each of [branches] and
  /// stores what it finds. Returns how many records were found. Children of that CNIC come
  /// with the whole list (their ids carry a name), not with this look-up.
  static Future<int> lookUpCnic(String cnicText, Iterable<String> branches) async {
    final digits = cnicDigits(cnicText);
    if (digits == null) return 0;
    final found = <Map<String, dynamic>>[];
    for (final raw in branches) {
      final b = _b(raw);
      if (b.isEmpty || b == 'all' || b == 'global') continue;
      if (!BranchScope.mayDownload(b)) continue;
      for (final id in [digits, dashed(digits)]) {
        try {
          final doc = await (docFetchForTests ?? _fetchDoc)(b, id);
          if (doc != null) {
            found.add(doc);
            break; // the two spellings are the same person
          }
        } catch (e, st) {
          logQuiet(e, st, 'patient_branch_download#lookup');
        }
      }
    }
    if (found.isNotEmpty) await LocalStorageService.saveAllLocalPatients(found);
    return found.length;
  }

  // ── Cloud readers ──────────────────────────────────────────────────────────────────────

  static Map<String, dynamic> _withIds(String b, String id, Map<String, dynamic> data) {
    final d = Map<String, dynamic>.from(data);
    d['patientId'] = id;
    d['branchId'] = b;
    return d;
  }

  static Future<List<Map<String, dynamic>>> _fetchPage(String b, String? afterId, int limit) async {
    Query<Map<String, dynamic>> q = FirebaseFirestore.instance
        .collection('branches')
        .doc(b)
        .collection('patients')
        .orderBy(FieldPath.documentId)
        .limit(limit);
    if (afterId != null && afterId.isNotEmpty) q = q.startAfter([afterId]);
    final snap = await q.get(const GetOptions(source: Source.server)).timeout(const Duration(seconds: 25));
    return [for (final doc in snap.docs) _withIds(b, doc.id, doc.data())];
  }

  static Future<List<Map<String, dynamic>>> _fetchChanges(String b, String sinceText, int limit) async {
    final snap = await FirebaseFirestore.instance
        .collection('branches')
        .doc(b)
        .collection('patients')
        .where('updatedAt', isGreaterThan: sinceText)
        .limit(limit)
        .get(const GetOptions(source: Source.server))
        .timeout(const Duration(seconds: 20));
    return [for (final doc in snap.docs) _withIds(b, doc.id, doc.data())];
  }

  static Future<Map<String, dynamic>?> _fetchDoc(String b, String id) async {
    final doc = await FirebaseFirestore.instance
        .collection('branches')
        .doc(b)
        .collection('patients')
        .doc(id)
        .get(const GetOptions(source: Source.server))
        .timeout(const Duration(seconds: 8));
    final data = doc.data();
    if (!doc.exists || data == null) return null;
    return _withIds(b, doc.id, data);
  }

  @visibleForTesting
  static void resetForTests() {
    _running.clear();
    progress.value = const {};
    pageFetchForTests = null;
    changesFetchForTests = null;
    docFetchForTests = null;
  }
}
