import 'dart:async';

import 'package:gmwf/utils/quiet_log.dart';
import 'package:gmwf/services/branch_records.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';
import 'package:rxdart/rxdart.dart';
import 'package:hive/hive.dart';

import 'branch_scope.dart';
import 'camp_session_service.dart';
import 'cloud/lan_firestore_gate.dart';
import 'local_storage_service.dart';
import 'dispensary_archive.dart';
import 'finance_local_storage.dart';
import 'firestore_rest_service.dart';
import 'home_dashboard_service.dart' show CloudDayCounts, cloudDayCountsTtl, cloudDayCountsWerePartial, fetchCloudDayCountsCached;
import 'token_day_money.dart';
import 'serial_branch.dart';
import '../realtime/realtime_manager.dart';

List<String> _dateStrings(DateTime start, DateTime end) {
  final df   = DateFormat('ddMMyy');
  final days = <String>[];
  for (var d = start; d.isBefore(end); d = d.add(const Duration(days: 1))) {
    days.add(df.format(d));
  }
  return days;
}

/// Single source of truth sequence integer parser from serial string.
/// Extracts the numerical sequence number regardless of prefix or hyphen format.
int parseSequenceFromSerial(String serial) {
  final s = serial.trim();
  if (s.isEmpty) return 999999;
  final parts = s.split('-');

  // 1. If temp format: X-ddMMyy-TAG-SEQ (e.g. X-160826-HAJI-003)
  if (parts.length >= 4 && parts[0].toUpperCase() == 'X') {
    final cleanSeq = parts[3].replaceAll(RegExp(r'[^\d]'), '');
    final numVal = int.tryParse(cleanSeq);
    if (numVal != null && cleanSeq.length <= 4) return numVal;
  }

  // 2. If branch-prefixed format: branchId-ddMMyy-TAG-SEQ (e.g. jalalpur_jattan-160826-HAJI-003)
  if (parts.length >= 4) {
    final lastPart = parts.last.replaceAll(RegExp(r'[^\d]'), '');
    final numVal = int.tryParse(lastPart);
    if (numVal != null && lastPart.length <= 4) return numVal;
  }

  // 3. Standard token serial format: ddMMyy[A-Z]?-TAG-SEQ (e.g. 141026E-SADD-003 or 160826-HAJI-003)
  if (parts.length == 3 && RegExp(r'^\d{6}[A-Za-z]?$').hasMatch(parts[0])) {
    final cleanSeq = parts[2].replaceAll(RegExp(r'[^\d]'), '');
    final numVal = int.tryParse(cleanSeq);
    if (numVal != null && cleanSeq.length <= 4) return numVal;
  }

  // 4. Any token format where the LAST hyphenated part is a 1-4 digit sequence (e.g. 001 to 9999)
  if (parts.length >= 2) {
    final lastPart = parts.last.replaceAll(RegExp(r'[^\d]'), '');
    final numVal = int.tryParse(lastPart);
    if (numVal != null && lastPart.isNotEmpty && lastPart.length <= 4) return numVal;
  }

  // 5. Unhyphenated or pure numeric serials (e.g. "1", "001", "#1", "T001")
  final cleanAll = s.replaceAll(RegExp(r'[^\d]'), '');
  if (cleanAll.isNotEmpty && cleanAll.length <= 4) {
    final numVal = int.tryParse(cleanAll);
    if (numVal != null) return numVal;
  }

  // 6. Any trailing numeric sequence (e.g. "TOKEN_003" or "BRANCH_1")
  final trailingMatch = RegExp(r'(\d{1,4})$').firstMatch(s);
  if (trailingMatch != null) {
    final numVal = int.tryParse(trailingMatch.group(1)!);
    if (numVal != null) return numVal;
  }

  return 999999;
}

/// Issues a serial number atomically using a Firestore Transaction on:
///   branches/{branchId}/counters/{dateKey}_{dispensaryTag}
/// Returns a Map with the assigned serial, dateKey, and entryData written.
///
/// FIX 4: Idempotency guard. If [tokenData] carries a 'localId' or
/// 'originalTempSerial' (both are stable, client-generated identifiers for
/// a single logical token), a companion collection
/// (counters/{dateKey}_{tag}/_issued/{id}) records the result the first
/// time that id is processed. Any later call with the same id — e.g. a
/// duplicate call that slipped past Fix 1's sync-queue dedup — replays the
/// stored result instead of incrementing the counter again, so the serial
/// sequence never jumps by more than 1 per real token.
Future<Map<String, dynamic>> issueAtomicSerialTransaction({
  required String branchId,
  required String dispensaryTag,
  required String queueType,
  required Map<String, dynamic> tokenData,
  DateTime? time,
}) async {
  final normBranch = branchId.toLowerCase().trim();
  final normTag = dispensaryTag.trim().toUpperCase();
  final shiftInfo = CampSessionService.resolveShiftAndDateKey(time);
  final dateKey = shiftInfo.dateKey;
  final session = shiftInfo.session;
  final sessionLetter = CampSessionService.getSessionLetter(session);

  final counterRef = FirebaseFirestore.instance
      .collection('branches')
      .doc(normBranch)
      .collection('counters')
      .doc('${dateKey}_${sessionLetter}_$normTag');

  final db = FirebaseFirestore.instance;

  // Stable idempotency id for this logical token, if the caller supplied one.
  final idempotencyId =
      (tokenData['localId'] ?? tokenData['originalTempSerial'])?.toString().trim();
  final issuedRef = (idempotencyId != null && idempotencyId.isNotEmpty)
      ? counterRef.collection('_issued').doc(idempotencyId)
      : null;

  return await db.runTransaction((transaction) async {
    // FIX 4: Replay-check BEFORE reading/incrementing the counter. All reads
    // in a Firestore transaction must happen before any writes, so this get()
    // is safe to run first regardless of whether we end up short-circuiting.
    if (issuedRef != null) {
      final issuedSnap = await transaction.get(issuedRef);
      if (issuedSnap.exists) {
        final data = issuedSnap.data();
        final storedResult = data?['result'];
        if (storedResult is Map) {
          debugPrint(
              '[serials_service] ♻️ Idempotent replay for localId/originalTempSerial="$idempotencyId" '
              '— returning previously-issued serial "${storedResult['serial']}" instead of incrementing again.');
          return Map<String, dynamic>.from(storedResult);
        }
      }
    }

    final counterSnap = await transaction.get(counterRef);
    int currentSeq = 0;
    if (counterSnap.exists) {
      currentSeq = (counterSnap.data()?['lastSeq'] as num?)?.toInt() ?? 0;
    }
    final newSeq = currentSeq + 1;
    final seqPadded = newSeq.toString().padLeft(newSeq > 999 ? 4 : 3, '0');
    final serial = '$dateKey$sessionLetter-$normTag-$seqPadded';

    transaction.set(counterRef, {
      'lastSeq': newSeq,
      'dateKey': dateKey,
      'session': session,
      'sessionLetter': sessionLetter,
      'dispensaryTag': normTag,
      'updatedAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));

    final entryData = Map<String, dynamic>.from(tokenData);
    entryData['serial'] = serial;
    entryData['dateKey'] = dateKey;
    entryData['session'] = session;
    entryData['sessionLetter'] = sessionLetter;
    entryData['queueType'] = queueType;
    entryData['branchId'] = normBranch;

    final campDocKey = CampSessionService.getCampDateDocId(
      branchId: normBranch,
      dateKey: dateKey,
      campId: entryData['campId']?.toString() ?? entryData['dispensaryId']?.toString(),
      dispensaryTag: dispensaryTag,
      serial: serial,
    );

    final tokenRef = db
        .collection('branches')
        .doc(normBranch)
        .collection('serials')
        .doc(campDocKey)
        .collection(queueType)
        .doc(serial);

    transaction.set(tokenRef, entryData, SetOptions(merge: true));

    final result = <String, dynamic>{
      'serial': serial,
      'dateKey': dateKey,
      'session': session,
      'seq': newSeq,
      'entryData': entryData,
    };

    // FIX 4: Record this id's result AFTER computing the serial, so a
    // subsequent duplicate call with the same localId/originalTempSerial
    // finds it and replays instead of re-incrementing.
    if (issuedRef != null) {
      transaction.set(issuedRef, {
        'result': result,
        'issuedAt': FieldValue.serverTimestamp(),
      });
    }

    return result;
  }).timeout(const Duration(seconds: 8));
}

bool _matchesSubDispensary(Map<String, dynamic> data, String? subFilter, [String? docId]) {
  if (subFilter == null || subFilter.isEmpty || subFilter == 'all') return true;
  return CampSessionService.matchesCamp(
    selectedCamp: subFilter,
    dispensaryId: data['dispensaryId']?.toString(),
    campId: data['campId']?.toString(),
    dispensaryTag: data['dispensaryTag']?.toString(),
    serial: (data['serial'] ?? data['tokenSerial'] ?? data['id'] ?? data['tokenNumber'] ?? docId)?.toString(),
  );
}

bool _matchesShift(Map<String, dynamic> data, String? shiftFilter) {
  if (shiftFilter == null || shiftFilter.isEmpty || shiftFilter == 'all') return true;
  final normShift = shiftFilter.toLowerCase().trim();

  // 1. Check explicit session / shift / campSession / slot field
  final session = (data['session'] ?? data['shift'] ?? data['campSession'] ?? data['slot'] ?? '').toString().toLowerCase().trim();
  if (session == 'night') {
    return normShift == 'night';
  } else if (session == 'morning') {
    return normShift == 'morning' || normShift == 'day';
  } else if (session == 'evening') {
    return normShift == 'evening' || normShift == 'day';
  }

  // 2. Fallback to timestamp/hour (converted to local timezone)
  DateTime? dt;
  final ts = data['createdAt'] ?? data['timestamp'] ?? data['time'] ?? data['dispensedAt'] ?? data['date'] ?? data['lastUpdatedAt'];
  if (ts is Timestamp) {
    dt = ts.toDate().toLocal();
  } else if (ts is DateTime) {
    dt = ts.toLocal();
  } else if (ts is String) {
    dt = DateTime.tryParse(ts)?.toLocal();
  }

  if (dt != null) {
    final hour = dt.hour;
    final isNight = (hour >= 22 || hour < 6);
    final isMorning = (hour >= 6 && hour < 14);
    final isEvening = (hour >= 14 && hour < 22);

    if (normShift == 'night') return isNight;
    if (normShift == 'morning') return isMorning;
    if (normShift == 'evening') return isEvening;
    if (normShift == 'day') return !isNight;
  }

  // If no timestamp or session, default to morning/day
  return normShift == 'morning' || normShift == 'day';
}

// ── Past days: when a figure may be kept ──────────────────────────────────────
// A past day used to be stored for good the first time it was shown, even when this PC held
// only a few of the day's tokens (4 Dec: 8 of 85 tokens stayed on screen). Now a day is kept
// on disk only once the cloud's counts agree with it ('v3|…', with the time it was checked),
// and it is checked again after [cloudDayCountsTtl]. A day that could not be checked (LAN desk,
// no internet) is counted from this PC and kept in memory until one of its tokens changes.

String _daySummaryKey(String branch, String sub, String shift, String ds) =>
    'v3|$branch|$sub|$shift|$ds|serials_summary';

/// The cloud's token counts of one branch day, or null when they could not be read in full.
Future<CloudDayCounts?> Function(String branchId, DateTime day) _cloudCounts = _readCloudCounts;

/// One token document of the cloud, and one branch day's documents ([ok] false: a read failed).
typedef CloudTokenDoc = ({String queue, String id, String camp, Map<String, dynamic> data});
typedef CloudDayRead = ({List<CloudTokenDoc> docs, bool ok});

Future<CloudDayRead> Function(
    String branchId, String ds, String? subDispensary) _cloudDocs = _readCloudDocs;

@visibleForTesting
void debugSetSerialsCloud({
  Future<CloudDayCounts?> Function(String branchId, DateTime day)? counts,
  Future<CloudDayRead> Function(
          String branchId, String ds, String? subDispensary)?
      docs,
}) {
  _cloudCounts = counts ?? _readCloudCounts;
  _cloudDocs = docs ?? _readCloudDocs;
  _localDays.clear();
  _changedDays.clear();
}

Future<CloudDayCounts?> _readCloudCounts(String branchId, DateTime day) async {
  final counts = await fetchCloudDayCountsCached(branchId, day);
  return cloudDayCountsWerePartial(branchId, day) ? null : counts;
}

bool _mayAskCloud(String branchId) {
  try {
    return !LanFirestoreGate.isLanDesk && BranchScope.mayDownload(branchId);
  } catch (e, st) {
    logQuiet(e, st, 'serials_service#14');
    return false;
  }
}

final Map<String, Map<String, int>> _localDays = {};
/// ddMMyy -> when one of its tokens last changed here.
final Map<String, DateTime> _changedDays = {};
final Map<String, (Box, StreamSubscription)> _dayWatch = {};

/// Forgets a day's figures as soon as one of its tokens changes on this PC.
void _watchDayChanges() {
  for (final name in [LocalStorageService.entriesBox, LocalStorageService.dispensaryBox]) {
    if (!Hive.isBoxOpen(name)) continue;
    final box = Hive.box(name);
    final old = _dayWatch[name];
    if (old != null && identical(old.$1, box)) continue;
    old?.$2.cancel();
    _localDays.clear();
    _dayWatch[name] = (
      box,
      box.watch().listen((e) {
        final day = RegExp(r'(?<!\d)(\d{6})(?!\d)').firstMatch(e.key.toString())?.group(1);
        if (day == null) {
          _localDays.clear();
          return;
        }
        _changedDays[day] = DateTime.now();
        _localDays.removeWhere((k, _) => k.contains('|$day|'));
      })
    );
  }
}

/// The stored figures of a checked day: (figures, still fresh).
(Map<String, int>, bool)? _storedDay(String cacheKey, String ds) {
  if (!Hive.isBoxOpen('branch_data_cache')) return null;
  final v = Hive.box('branch_data_cache').get(cacheKey);
  if (v is! Map || v['summary'] is! Map) return null;
  final summary = <String, int>{
    for (final e in (v['summary'] as Map).entries)
      if (e.value is num) e.key.toString(): (e.value as num).toInt(),
  };
  var fresh = false;
  try {
    final at = DateTime.fromMillisecondsSinceEpoch(LocalStorageService.intOf(v['at']));
    final now = DateTime.now();
    final changed = _changedDays[ds];
    fresh = (changed == null || changed.isBefore(at)) &&
        now.difference(at) < cloudDayCountsTtl(LocalStorageService.parseDdMMyy(ds), now);
  } catch (e, st) {
    logQuiet(e, st, 'serials_service#15');
  }
  return (summary, fresh);
}

Map<String, int> _larger(Map<String, int> a, Map<String, int>? b) =>
    b != null && (b['total'] ?? 0) > (a['total'] ?? 0) ? b : a;

/// [localOnly]: this PC's figures at once, without asking the cloud (shown first).
Future<Map<String, int>> _getDailySerialsSummary(String branchId, String ds, String todayKey,
    [String? subDispensary, String? shift, bool localOnly = false]) async {
  final normBranchId = branchId.toLowerCase().trim();
  final subKey = (subDispensary != null && subDispensary.isNotEmpty && subDispensary != 'all') ? subDispensary.toLowerCase().trim() : 'all';
  final shiftKey = (shift != null && shift.isNotEmpty && shift != 'all') ? shift.toLowerCase().trim() : 'all';
  final cacheKey = _daySummaryKey(normBranchId, subKey, shiftKey, ds);
  final isPast = ds != todayKey;

  final started = DateTime.now();

  // 1. A past day that was checked against the cloud lately.
  Map<String, int>? stored;
  if (isPast) {
    try {
      if (!Hive.isBoxOpen('branch_data_cache')) {
        await Hive.openBox('branch_data_cache');
      }
      _watchDayChanges();
      final s = _storedDay(cacheKey, ds);
      if (s != null && s.$2) return s.$1;
      stored = s?.$1;
      final mem = _localDays[cacheKey];
      if (mem != null && (localOnly || !_mayAskCloud(normBranchId))) return _larger(mem, stored);
    } catch (e, st) { logQuiet(e, st, 'serials_service#1'); }
  }

  // Every token of the day on this PC, before the camp / shift filters (for the check below).
  final Map<String, int> allLocalDays = {};

  // 2. LOCAL-FIRST: Count from local Hive boxes (entriesBox + dispensaryBox)
  final Map<String, Map<String, dynamic>> localTokenMap = {};
  final Set<String> zakatSerials = {};
  final Set<String> nonZakatSerials = {};
  final Set<String> gmwfSerials = {};

  void processLocalEntry(Map<String, dynamic> data, String fallbackId) {
    final status = (data['status'] ?? '').toString().toLowerCase().trim();
    final syncStatus = (data['syncStatus'] ?? '').toString().toLowerCase().trim();
    final isDeleted = data['isDeleted'] == true || status == 'deleted' || syncStatus == 'deleted' || status == 'void' || status == 'cancelled';
    if (isDeleted) return;

    final rawSerial = (data['serial'] ?? data['tokenSerial'] ?? data['id'] ?? fallbackId).toString().trim();
    if (rawSerial.isEmpty || !SerialBranch.fits(rawSerial, normBranchId)) return;

    // Canonical key without branch prefix so 'KARACHI-280926-SADD-013' and '280926-SADD-013' deduplicate
    final canonicalSerial = TokenDayMoney.serialKey(rawSerial);
    allLocalDays.putIfAbsent(canonicalSerial, () => TokenDayMoney.daysOf(data));

    if (!_matchesSubDispensary(data, subDispensary, fallbackId)) return;
    if (!_matchesShift(data, shift)) return;

    // Determine queue type
    final qt = (data['queueType'] ?? data['category'] ?? data['type'] ?? '').toString().toLowerCase().trim();
    String resolvedQueue;
    if (qt.contains('non') || qt.contains('nz') || canonicalSerial.contains('-NZ-') || canonicalSerial.contains('NZ')) {
      resolvedQueue = 'non-zakat';
    } else if (qt.contains('gmwf') || qt.contains('free') || data['isFreeToken'] == true || canonicalSerial.contains('-G-')) {
      resolvedQueue = 'gmwf';
    } else {
      resolvedQueue = 'zakat';
    }

    if (localTokenMap.containsKey(canonicalSerial)) return;
    localTokenMap[canonicalSerial] = data;

    if (resolvedQueue == 'zakat') {
      zakatSerials.add(canonicalSerial);
    } else if (resolvedQueue == 'non-zakat') {
      nonZakatSerials.add(canonicalSerial);
    } else {
      gmwfSerials.add(canonicalSerial);
    }
  }

  // Scan entriesBox
  try {
    if (Hive.isBoxOpen(LocalStorageService.entriesBox)) {
      final eBox = Hive.box(LocalStorageService.entriesBox);
      // Main box + only the archived tokens of that day (read from disk; none for a recent day).
      DateTime? dsDay;
      try {
        if (RegExp(r'^\d{6}$').hasMatch(ds)) dsDay = LocalStorageService.parseDdMMyy(ds);
      } catch (e, st) { logQuiet(e, st, 'serials_service#2'); }
      final dayRows = dsDay != null
          ? await DispensaryArchive.historyEntriesInRange(LocalStorageService.entriesBox, dsDay, dsDay)
          : await DispensaryArchive.historyEntriesAll(LocalStorageService.entriesBox);
      for (final kv in dayRows) {
        final k = kv.key;
        final val = kv.value;
        if (val is! Map) continue;
        final d = Map<String, dynamic>.from(val);
        final b = (d['branchId'] ?? '').toString().toLowerCase().trim();
        String dk = (d['dateKey'] ?? d['date'] ?? '').toString().trim();

        // Robust fallback: extract dateKey if missing or malformed
        if (dk.isEmpty || dk.length != 6) {
          final s = (d['serial'] ?? d['tokenSerial'] ?? d['id'] ?? k).toString().trim();
          final sClean = s.toLowerCase().startsWith('karachi-') ? s.substring(8) : s;
          if (sClean.contains('-')) {
            final p1 = sClean.split('-')[0].trim();
            if (p1.length == 6 && int.tryParse(p1) != null) {
              dk = p1;
            }
          }
          if (dk.isEmpty) {
            final ts = d['createdAt'] ?? d['timestamp'] ?? d['dispensedAt'] ?? d['completedAt'] ?? d['time'];
            if (ts != null) {
              DateTime? dt;
              if (ts is Timestamp) {
                dt = ts.toDate().toLocal();
              } else if (ts is DateTime) {
                dt = ts.toLocal();
              } else if (ts is String) {
                dt = DateTime.tryParse(ts)?.toLocal();
              }
              if (dt != null) {
                dk = DateFormat('ddMMyy').format(dt);
              }
            }
          }
        }

        final serialUpper = (d['serial'] ?? d['tokenSerial'] ?? d['id'] ?? k).toString().toUpperCase();
        final matchBranch = normBranchId == 'all' || normBranchId.isEmpty || b == normBranchId || b.isEmpty || b.contains(normBranchId) || (normBranchId == 'karachi' && (serialUpper.contains('SADD') || serialUpper.contains('HAJI')));
        if (matchBranch && dk == ds) {
          processLocalEntry(d, k.toString());
          if (d['dateKey'] == null || d['dateKey'] == '') {
            d['dateKey'] = dk;
            eBox.put(k, d);
          }
        }
      }
    }
  } catch (e, st) { logQuiet(e, st, 'serials_service#3'); }

  // Scan dispensaryBox
  try {
    if (Hive.isBoxOpen(LocalStorageService.dispensaryBox)) {
      final dBox = Hive.box(LocalStorageService.dispensaryBox);
      for (final k in dBox.keys.toList()) {
        final val = dBox.get(k);
        if (val is! Map) continue;
        // Another day's record: skipped before copying it (this box is read once per day shown).
        final own = val['dateKey'];
        if (own is String && own.trim().length == 6 && own.trim() != ds) continue;
        final d = Map<String, dynamic>.from(val);
        final b = (d['branchId'] ?? '').toString().toLowerCase().trim();
        String dk = (d['dateKey'] ?? d['date'] ?? '').toString().trim();

        if (dk.isEmpty || dk.length != 6) {
          final s = (d['serial'] ?? d['tokenSerial'] ?? d['id'] ?? k).toString().trim();
          final sClean = s.toLowerCase().startsWith('karachi-') ? s.substring(8) : s;
          if (sClean.contains('-')) {
            final p1 = sClean.split('-')[0].trim();
            if (p1.length == 6 && int.tryParse(p1) != null) {
              dk = p1;
            }
          }
          if (dk.isEmpty) {
            final ts = d['createdAt'] ?? d['timestamp'] ?? d['dispensedAt'] ?? d['completedAt'] ?? d['time'];
            if (ts != null) {
              DateTime? dt;
              if (ts is Timestamp) {
                dt = ts.toDate().toLocal();
              } else if (ts is DateTime) {
                dt = ts.toLocal();
              } else if (ts is String) {
                dt = DateTime.tryParse(ts)?.toLocal();
              }
              if (dt != null) {
                dk = DateFormat('ddMMyy').format(dt);
              }
            }
          }
        }

        final serialUpper = (d['serial'] ?? d['tokenSerial'] ?? d['id'] ?? k).toString().toUpperCase();
        final matchBranch = normBranchId == 'all' || normBranchId.isEmpty || b == normBranchId || b.isEmpty || b.contains(normBranchId) || (normBranchId == 'karachi' && (serialUpper.contains('SADD') || serialUpper.contains('HAJI')));
        if (matchBranch && dk == ds) {
          processLocalEntry(d, k.toString());
          if (d['dateKey'] == null || d['dateKey'] == '') {
            d['dateKey'] = dk;
            dBox.put(k, d);
          }
        }
      }
    }
  } catch (e, st) { logQuiet(e, st, 'serials_service#4'); }

  Map<String, int> build() =>
      _buildSummaryFromTokenMap(localTokenMap, zakatSerials, nonZakatSerials, gmwfSerials);

  // 3. Today: this PC's tokens, the cloud only when it holds none.
  if (!isPast && localTokenMap.isNotEmpty) return build();

  if (isPast) {
    final local = build();
    if (localOnly) {
      _localDays[cacheKey] = local;
      return _larger(local, stored);
    }
    final day = _tryDay(ds);
    final counts = day != null && _mayAskCloud(normBranchId) ? await _cloudCounts(normBranchId, day) : null;
    if (counts == null) {
      _localDays[cacheKey] = local;
      return _larger(local, stored);
    }
    var cloudTokens = 0, cloudDays = 0;
    for (final queues in counts.values) {
      for (final c in queues.values) {
        cloudTokens += c.total;
        cloudDays += c.total + c.extraDays;
      }
    }
    if (TokenDayMoney.isComplete(
      localTokens: allLocalDays.length,
      localDays: allLocalDays.values.fold(0, (a, b) => a + b),
      cloudTokens: cloudTokens,
      cloudDays: cloudDays,
    )) {
      return _keepDay(cacheKey, started, local);
    }
  }

  // 4. This PC misses tokens of the day (or holds older copies): join the cloud's.
  final read = await _cloudDocs(normBranchId, ds, subDispensary);
  for (final d in read.docs) {
    final data = d.data;
    final status = (data['status'] ?? '').toString().toLowerCase().trim();
    final syncStatus = (data['syncStatus'] ?? '').toString().toLowerCase().trim();
    if (data['isDeleted'] == true || status == 'deleted' || syncStatus == 'deleted' || status == 'void' || status == 'cancelled') continue;

    final rawSerial = (data['serial'] ?? data['tokenSerial'] ?? data['id'] ?? data['tokenNumber'] ?? d.id).toString().trim();
    if (!SerialBranch.fits(rawSerial, normBranchId)) continue;
    if (!_matchesSubDispensary(data, subDispensary, d.id)) continue;
    if (!_matchesShift(data, shift)) continue;

    final cleanNum = int.tryParse(rawSerial.replaceAll(RegExp(r'[^0-9]'), ''));
    final prefix = d.queue == 'non-zakat' ? 'NZ' : (d.queue == 'zakat' ? 'Z' : 'G');
    final facility = (data['campId'] ?? data['dispensaryId'] ?? data['dispensaryTag'] ?? d.camp).toString().toLowerCase().trim();
    final key = rawSerial.contains('-')
        ? TokenDayMoney.serialKey(rawSerial)
        : ((cleanNum != null && cleanNum > 0) ? '$facility-$prefix-${cleanNum % 1000}' : '${facility}_${d.queue}_${d.id}');

    final mine = localTokenMap[key];
    if (mine != null && !TokenDayMoney.cloudIsNewer(mine, data)) continue;
    localTokenMap[key] = data;
    zakatSerials.remove(key);
    nonZakatSerials.remove(key);
    gmwfSerials.remove(key);
    if (d.queue == 'zakat') {
      zakatSerials.add(key);
    } else if (d.queue == 'non-zakat') {
      nonZakatSerials.add(key);
    } else {
      gmwfSerials.add(key);
    }
  }

  final joined = build();
  if (!isPast) return joined;
  if (!read.ok) return _larger(joined, stored); // a read failed: shown, not kept
  return _keepDay(cacheKey, started, joined);
}

/// Whether the cloud holds tokens of a past day (ddMMyy) that this PC misses, or newer ones.
/// Null when it could not be asked.
Future<bool?> cloudDayHasMore(String branchId, String ds, {required int tokens, required int days}) async {
  final b = branchId.toLowerCase().trim();
  final day = _tryDay(ds);
  if (day == null || !_mayAskCloud(b)) return null;
  final counts = await _cloudCounts(b, day);
  if (counts == null) return null;
  var cloudTokens = 0, cloudDays = 0;
  for (final queues in counts.values) {
    for (final c in queues.values) {
      cloudTokens += c.total;
      cloudDays += c.total + c.extraDays;
    }
  }
  return !TokenDayMoney.isComplete(
      localTokens: tokens, localDays: days, cloudTokens: cloudTokens, cloudDays: cloudDays);
}

DateTime? _tryDay(String ds) {
  try {
    return LocalStorageService.parseDdMMyy(ds);
  } catch (_) {
    return null;
  }
}

Map<String, int> _keepDay(String cacheKey, DateTime checkedAt, Map<String, int> summary) {
  try {
    if (Hive.isBoxOpen('branch_data_cache')) {
      Hive.box('branch_data_cache').put(cacheKey, {
        'summary': summary,
        'at': checkedAt.millisecondsSinceEpoch,
      });
    }
  } catch (e, st) { logQuiet(e, st, 'serials_service#6'); }
  return summary;
}

Future<CloudDayRead> _readCloudDocs(
    String normBranchId, String ds, String? subDispensary) async {
  const queues = ['zakat', 'non-zakat', 'gmwf'];
  final candidateBranches = <String>{};
  if (normBranchId.isEmpty || normBranchId == 'all' || normBranchId == 'global') {
    candidateBranches.addAll(['karachi', 'gujrat', 'sialkot', 'rawalpindi', 'jalalpurjattan', 'jalalpur_jattan']);
  } else {
    final canonical = LocalStorageService.sanitizeBranchId(normBranchId, fallback: normBranchId);
    candidateBranches.addAll(CampSessionService.firestoreBranchIds(canonical));
  }
  final out = <CloudTokenDoc>[];
  var failed = false;

  Iterable<String> dayDocs(String b) =>
      CampSessionService.getAllCampDateDocIds(branchId: b, dateKey: ds, selectedCamp: subDispensary);

  final reads = <Future<void>>[];
  for (final b in candidateBranches) {
    for (final docKey in dayDocs(b)) {
      for (final q in queues) {
        reads.add(() async {
          try {
            final snap = await FirebaseFirestore.instance
                .collection('branches/$b/serials/$docKey/$q')
                .get()
                .timeout(const Duration(seconds: 12));
            // An offline Firestore answers from its empty cache: that is not a read.
            if (snap.docs.isEmpty && snap.metadata.isFromCache) failed = true;
            for (final doc in snap.docs) {
              out.add((queue: q, id: doc.id, camp: docKey, data: doc.data()));
            }
          } catch (e) {
            failed = true;
            debugPrint('[SerialsService] cloud tokens $b/$docKey/$q failed: $e');
          }
        }());
      }
    }
  }
  await Future.wait(reads);

  // The SDK found nothing: ask over REST, where an SDK without a connection cannot hide tokens.
  if (out.isEmpty) {
    for (final b in candidateBranches) {
      for (final docKey in dayDocs(b)) {
        for (final q in queues) {
          for (final data in await FirestoreRestService.instance.fetchSerials(branchId: b, campDocKey: docKey, queueType: q)) {
            final serial = (data['serial'] ?? data['id'] ?? '').toString().trim();
            if (serial.isNotEmpty) out.add((queue: (data['queueType'] ?? q).toString().toLowerCase().trim(), id: serial, camp: docKey, data: data));
          }
        }
      }
      try {
        for (final data in await FirestoreRestService.instance.fetchDispensary(branchId: b, dateKey: ds)) {
          final serial = (data['serial'] ?? data['id'] ?? '').toString().trim();
          if (serial.isNotEmpty) out.add((queue: (data['queueType'] ?? 'zakat').toString().toLowerCase().trim(), id: serial, camp: ds, data: data));
        }
      } catch (e, st) { logQuiet(e, st, 'serials_service#5'); }
    }
  }
  return (docs: out, ok: !failed);
}

Map<String, int> _buildSummaryFromTokenMap(
  Map<String, Map<String, dynamic>> tokenMap,
  Set<String> zakatSerials,
  Set<String> nonZakatSerials,
  Set<String> gmwfSerials,
) {
  int pending = 0, dispensed = 0;
  int zakatRevenue = 0, nonZakatRevenue = 0;
  int prescWaiting = 0, prescPrescribed = 0;
  int dispPending = 0, dispDispensed = 0;

  for (final entry in tokenMap.entries) {
    final data = entry.value;
    final serial = entry.key;
    final daysOfMedicine = TokenDayMoney.daysOf(data);

    if (zakatSerials.contains(serial)) {
      zakatRevenue += 20 * daysOfMedicine;
    } else if (nonZakatSerials.contains(serial)) {
      nonZakatRevenue += 100 * daysOfMedicine;
    }

    final status = (data['status'] ?? '').toString().toLowerCase().trim();
    final dispenseStatus = (data['dispenseStatus'] ?? '').toString().toLowerCase().trim();
    final hasPrescription = data['prescription'] is Map ||
        data['prescriptions'] is List ||
        data['prescriptionId'] != null;

    if (status == 'dispensed' || dispenseStatus == 'dispensed') {
      dispensed++;
      dispDispensed++;
      if (hasPrescription || status == 'dispensed') prescPrescribed++;
    } else if (status == 'completed' || status == 'prescribed' || hasPrescription) {
      prescPrescribed++;
      dispPending++;
    } else {
      pending++;
      prescWaiting++;
    }
  }

  final zakatCount = zakatSerials.length;
  final nonZakatCount = nonZakatSerials.length;
  final gmwfCount = gmwfSerials.length;

  final daySummary = {
    'v1': zakatCount,
    'v1_sub': zakatRevenue,
    'v2': nonZakatCount,
    'v2_sub': nonZakatRevenue,
    'v3': gmwfCount,
    'v3_sub': 0,
    'total': zakatCount + nonZakatCount + gmwfCount,
    'revenue': zakatRevenue + nonZakatRevenue,
    'pending': pending,
    'dispensed': dispensed,
    'presc_waiting': prescWaiting,
    'presc_prescribed': prescPrescribed,
    'disp_pending': dispPending,
    'disp_dispensed': dispDispensed,
  };

  return daySummary;
}

Stream<Map<String, int>> serialsCountStream(String branchId, DateTime start, DateTime end, {String? subDispensary, String? shift}) {
  final normalizedBranch = branchId.toLowerCase().trim();
  if (normalizedBranch == 'all' || normalizedBranch == 'global') {
    final branchMaps = FinanceLocalStorage.getAllKnownBranches([]);
    final defaults = [
      {'id': 'karachi', 'name': 'Karachi'},
      {'id': 'gujrat', 'name': 'Gujrat'},
      {'id': 'sialkot', 'name': 'Sialkot'},
      {'id': 'rawalpindi', 'name': 'Rawalpindi'},
      {'id': 'jalalpurjattan', 'name': 'Jalalpur Jattan'},
    ];
    for (final d in defaults) {
      if (!branchMaps.any((b) => (b['id'] ?? '').toString().toLowerCase() == d['id'])) {
        branchMaps.add(Map<String, dynamic>.from(d));
      }
    }
    try {
      if (Hive.isBoxOpen(LocalStorageService.branchesBox)) {
        for (final val in BranchRecords.all()) {
          {
            final id = (val['id'] ?? '').toString().trim();
            final name = (val['name'] ?? id).toString().trim();
            if (id.isNotEmpty && id.toLowerCase() != 'all' && id.toLowerCase() != 'global') {
              if (!branchMaps.any((b) => (b['id'] ?? '').toString().toLowerCase() == id.toLowerCase())) {
                branchMaps.add({'id': id, 'name': name.isNotEmpty ? name : id});
              }
            }
          }
        }
      }
    } catch (e, st) { logQuiet(e, st, 'serials_service#7'); }
    final ids = branchMaps
        .map((b) => (b['id'] ?? '').toString().toLowerCase().trim())
        .where((id) => id.isNotEmpty && id != 'all' && id != 'global')
        .toSet()
        .toList();
    if (ids.isEmpty) return Stream.value(<String, int>{});
    return Rx.combineLatestList(ids.map((id) => _serialsCountStreamForBranch(
          id,
          start,
          end,
          subDispensary: subDispensary,
          shift: shift,
        ))).map((summaries) {
      final merged = <String, int>{};
      for (final summary in summaries) {
        summary.forEach((key, value) {
          merged[key] = (merged[key] ?? 0) + value;
        });
      }
      return merged;
    });
  }
  return _serialsCountStreamForBranch(branchId, start, end, subDispensary: subDispensary, shift: shift);
}

Stream<Map<String, int>> _serialsCountStreamForBranch(String branchId, DateTime start, DateTime end, {String? subDispensary, String? shift}) {
  final normBranchId = branchId.toLowerCase().trim();
  final subKey = (subDispensary != null && subDispensary.isNotEmpty && subDispensary != 'all') ? subDispensary.toLowerCase().trim() : 'all';
  final shiftKey = (shift != null && shift.isNotEmpty && shift != 'all') ? shift.toLowerCase().trim() : 'all';
  final days = _dateStrings(start, end);
  final todayKey = DateFormat('ddMMyy').format(DateTime.now());
  
  final hasToday = days.contains(todayKey);
  final pastDays = days.where((d) => d != todayKey).toList();

  // 1. Get initial cached summary from Hive immediately (0ms)
  Map<String, int>? initialCached;
  try {
    if (Hive.isBoxOpen('branch_data_cache')) {
      final merged = <String, int>{};
      bool hasData = false;
      for (final ds in days) {
        final cached = _storedDay(_daySummaryKey(normBranchId, subKey, shiftKey, ds), ds)?.$1;
        if (cached != null) {
          hasData = true;
          cached.forEach((key, val) => merged[key] = (merged[key] ?? 0) + val);
        }
      }
      if (hasData) {
        initialCached = merged;
      }
    }
  } catch (e, st) { logQuiet(e, st, 'serials_service#8'); }

  // 2. Past days: this PC's figures at once, then the ones checked against the cloud.
  Future<Map<String, int>> past({required bool localOnly}) async {
    final merged = <String, int>{};
    void add(Map<String, int> m) => m.forEach((k, v) => merged[k] = (merged[k] ?? 0) + v);
    if (localOnly) {
      for (final ds in pastDays) {
        add(await _getDailySerialsSummary(normBranchId, ds, todayKey, subDispensary, shift, true));
      }
    } else {
      (await Future.wait(pastDays.map((ds) => _getDailySerialsSummary(normBranchId, ds, todayKey, subDispensary, shift)))).forEach(add);
    }
    return merged;
  }

  Stream<Map<String, int>> pastStream() async* {
    if (pastDays.isEmpty) {
      yield <String, int>{};
      return;
    }
    yield await past(localOnly: true);
    yield await past(localOnly: false);
  }

  if (!hasToday) {
    return pastStream().startWith(initialCached ?? const <String, int>{}).asBroadcastStream();
  }

  // 3. Pure local-first today calculation — zero Firestore snapshots:
  Map<String, int>? pastSummary;
  Future<Map<String, int>> computeCombined() async {
    final todaySummary = await _getDailySerialsSummary(normBranchId, todayKey, todayKey, subDispensary, shift);
    final merged = Map<String, int>.from(pastSummary ?? const {});
    todaySummary.forEach((key, val) {
      merged[key] = (merged[key] ?? 0) + val;
    });
    return merged;
  }

  final streams = <Stream<dynamic>>[];
  try {
    if (Hive.isBoxOpen('branch_data_cache')) {
      streams.add(Hive.box('branch_data_cache').watch());
    }
  } catch (e, st) { logQuiet(e, st, 'serials_service#9'); }
  try {
    if (Hive.isBoxOpen(LocalStorageService.entriesBox)) {
      streams.add(Hive.box(LocalStorageService.entriesBox).watch());
    }
  } catch (e, st) { logQuiet(e, st, 'serials_service#10'); }
  try {
    if (Hive.isBoxOpen(LocalStorageService.dispensaryBox)) {
      streams.add(Hive.box(LocalStorageService.dispensaryBox).watch());
    }
  } catch (e, st) { logQuiet(e, st, 'serials_service#11'); }
  try {
    streams.add(RealtimeManager().messageStream);
  } catch (e, st) { logQuiet(e, st, 'serials_service#12'); }

  Stream<Map<String, int>> liveStream = pastStream().asyncMap((p) {
    pastSummary = p;
    return computeCombined();
  });
  if (streams.isNotEmpty) {
    final trigger = Rx.merge(streams)
        .debounceTime(const Duration(milliseconds: 500))
        .where((_) => pastSummary != null) // else the past days would show as 0
        .switchMap((_) => Stream.fromFuture(computeCombined()));
    liveStream = Rx.merge([liveStream, trigger]);
  }

  liveStream = liveStream.startWith(initialCached ?? const <String, int>{});

  return liveStream.asBroadcastStream();
}

Stream<Map<String, Map<String, int>>> facilityShiftBreakdownStream(String branchId, DateTime start, DateTime end) {
  // OPTIMIZATION: Instead of launching 9 distinct streams (which spawned 27
  // concurrent Firestore listeners), we run a single unified stream for the
  // branch and compute the 9 sub-totals in memory!
  // asyncMap: archived tokens of the range (if any) are read from disk on demand.
  return serialsCountStream(branchId, start, end, subDispensary: 'all', shift: 'all').asyncMap((summary) async {
    // If the branch stream already contains the breakdown or local cached counts
    final total = summary['total'] ?? 0;

    // Compute real detailed breakdown across the requested date range
    final normBranchId = branchId.toLowerCase().trim();
    final days = _dateStrings(start, end);
    final dateSet = days.toSet();

    int sMornTotal = 0, sEveTotal = 0, sNightTotal = 0;
    int hMornTotal = 0, hEveTotal = 0, hNightTotal = 0;

    try {
      if (Hive.isBoxOpen(LocalStorageService.entriesBox)) {
        final rangeValues = dateSet.isEmpty
            ? [for (final e in await DispensaryArchive.historyEntriesAll(LocalStorageService.entriesBox)) e.value]
            : await DispensaryArchive.historyValuesInRange(LocalStorageService.entriesBox, start, end);
        for (final val in rangeValues) {
          if (val is! Map) continue;
          final b = (val['branchId'] ?? '').toString().toLowerCase().trim();
          if (normBranchId != 'all' && b.isNotEmpty && !b.contains(normBranchId) && !normBranchId.contains(b)) {
            continue;
          }
          final dk = (val['dateKey'] ?? val['date'] ?? '').toString().trim();
          if (dateSet.isNotEmpty && !dateSet.contains(dk)) continue;

          final serial = (val['serial'] ?? val['id'] ?? '').toString().toUpperCase();
          final camp = (val['campId'] ?? val['dispensaryId'] ?? val['dispensaryTag'] ?? '').toString().toLowerCase();
          final sess = (val['session'] ?? val['shift'] ?? '').toString().toLowerCase();

          final isHaji = serial.contains('-HAJI') || serial.contains('HAJI-') || camp.contains('haji');
          final isSaddar = serial.contains('-SADD') || serial.contains('SADD-') || camp.contains('saddar') || (!isHaji);

          final isEve = sess.contains('eve');
          final isNight = sess.contains('night');
          final isMorn = sess.contains('morn') || (!isEve && !isNight);

          if (isHaji) {
            if (isMorn) hMornTotal++;
            else if (isEve) hEveTotal++;
            else if (isNight) hNightTotal++;
            else hMornTotal++;
          } else if (isSaddar) {
            if (isMorn) sMornTotal++;
            else if (isEve) sEveTotal++;
            else if (isNight) sNightTotal++;
            else sMornTotal++;
          }
        }
      }
    } catch (e, st) { logQuiet(e, st, 'serials_service#13'); }

    final sTotal = sMornTotal + sEveTotal + sNightTotal;
    final hTotal = hMornTotal + hEveTotal + hNightTotal;

    final allMornTotal = sMornTotal + hMornTotal;
    final allEveTotal = sEveTotal + hEveTotal;
    final allNightTotal = sNightTotal + hNightTotal;
    final calculatedTotal = sTotal + hTotal;
    final effectiveAllTotal = calculatedTotal > 0 ? calculatedTotal : total;

    return {
      'saddar': {
        'morning': sMornTotal,
        'evening': sEveTotal,
        'night': sNightTotal,
        'day': sMornTotal + sEveTotal,
        'total': sTotal,
      },
      'haji_camp': {
        'morning': hMornTotal,
        'evening': hEveTotal,
        'night': hNightTotal,
        'day': hMornTotal + hEveTotal,
        'total': hTotal,
      },
      'all': {
        'morning': allMornTotal,
        'evening': allEveTotal,
        'night': allNightTotal,
        'day': allMornTotal + allEveTotal,
        'total': effectiveAllTotal,
      },
    };
  });
}

Future<Map<String, int>> serialsCountFuture(String branchId, DateTime start, DateTime end) async {
  final normBranchId = branchId.toLowerCase().trim();
  final days = _dateStrings(start, end);
  final todayKey = DateFormat('ddMMyy').format(DateTime.now());
  
  final daySummaries = await Future.wait(
    days.map((ds) => _getDailySerialsSummary(normBranchId, ds, todayKey)),
  );
  
  final merged = <String, int>{};
  for (final summary in daySummaries) {
    summary.forEach((key, val) {
      merged[key] = (merged[key] ?? 0) + val;
    });
  }
  return merged;
}