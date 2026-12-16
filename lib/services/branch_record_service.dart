// lib/services/branch_record_service.dart

import 'package:gmwf/utils/quiet_log.dart';
import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:intl/intl.dart';
import 'local_storage_service.dart';
import 'dispensary_archive.dart';
import 'serial_branch.dart';

class SingleRecord {
  final int count;
  final String dateKey;
  final String dateFormatted;
  final bool isToday;

  const SingleRecord({
    this.count = 0,
    this.dateKey = '',
    this.dateFormatted = '',
    this.isToday = false,
  });

  Map<String, dynamic> toMap() => {
    'count': count,
    'dateKey': dateKey,
    'dateFormatted': dateFormatted,
  };

  factory SingleRecord.fromMap(Map<String, dynamic>? map, {bool isToday = false}) {
    if (map == null) return const SingleRecord();
    return SingleRecord(
      count: (map['count'] as num?)?.toInt() ?? 0,
      dateKey: (map['dateKey'] ?? '').toString(),
      // Saved on the day itself as "05-Dec-2026 (Today)"; a later day must not say so.
      dateFormatted: (map['dateFormatted'] ?? '').toString().replaceAll(' (Today)', ''),
      isToday: isToday,
    );
  }
}

class BranchRecordData {
  final String branchId;
  final SingleRecord peakRecord;
  final int todayTotal;
  final bool isNewRecordToday;

  const BranchRecordData({
    required this.branchId,
    this.peakRecord = const SingleRecord(),
    this.todayTotal = 0,
    this.isNewRecordToday = false,
  });
}

class BranchRecordService {
  static final Map<String, BranchRecordData> _memoryCache = {};
  static final Set<String> _rescannedThisSession = {};
  static final Set<String> _pendingAsyncComputes = {};
  static DateTime? _lastComputeTime;

  /// Formats dateKey 'ddMMyy' (e.g. 240826) or ISO '2026-08-24' into '24-Aug-2026'
  static String formatDateKey(String dk) {
    if (dk.isEmpty) return '';
    if (dk.length == 6 && RegExp(r'^\d{6}$').hasMatch(dk)) {
      try {
        final day = int.parse(dk.substring(0, 2));
        final month = int.parse(dk.substring(2, 4));
        final year = 2000 + int.parse(dk.substring(4, 6));
        final dt = DateTime(year, month, day);
        return DateFormat('dd-MMM-yyyy').format(dt);
      } catch (e, st) { logQuiet(e, st, 'branch_record_service#1'); }
    }
    try {
      final dt = DateTime.tryParse(dk);
      if (dt != null) {
        return DateFormat('dd-MMM-yyyy').format(dt);
      }
    } catch (e, st) { logQuiet(e, st, 'branch_record_service#2'); }
    return dk;
  }

  static bool _isMatchingBranch(String docBranchId, String targetBranchId, String serial) {
    final b1 = docBranchId.toLowerCase().trim().replaceAll(' ', '_').replaceAll('-', '_');
    final b2 = targetBranchId.toLowerCase().trim().replaceAll(' ', '_').replaceAll('-', '_');
    if (b2 == 'all' || b2 == 'global' || b2.isEmpty) return true;

    final sUpper = serial.toUpperCase();
    if (b2 == 'karachi' || b2.contains('karachi') || b2.contains('saddar') || b2.contains('haji')) {
      if (b1.contains('karachi') || b1.contains('haji') || b1.contains('saddar') || b1.contains('kap')) return true;
      if (sUpper.contains('SADD') || sUpper.contains('HAJI') || sUpper.contains('KAP') || sUpper.contains('HC')) return true;
    }
    if (b2.contains('gujrat')) {
      if (sUpper.contains('SADD') || sUpper.contains('HAJI') || sUpper.contains('KAP') || sUpper.contains('HC') || sUpper.contains('JLJ') || sUpper.contains('SKT')) {
        return false;
      }
      if (b1.contains('gujrat') || b1.contains('grt')) return true;
      if (sUpper.contains('GRT') || sUpper.contains('GJT')) return true;
    }
    if (b2.contains('jalalpur')) {
      if (b1.contains('jalalpur') || b1.contains('jlj') || b1.contains('jpj')) return true;
      if (sUpper.contains('JLJ') || sUpper.contains('JPJ')) return true;
    }
    if (b2.contains('sialkot')) {
      if (b1.contains('sialkot') || b1.contains('skt')) return true;
      if (sUpper.contains('SKT')) return true;
    }
    if (b1.isEmpty) return false;
    return b1 == b2 || b1.contains(b2) || b2.contains(b1);
  }

  static bool _isMatchingCamp(String rawCamp, String serial, String? targetCamp) {
    if (targetCamp == null || targetCamp.isEmpty || targetCamp == 'all') return true;
    final t = targetCamp.toLowerCase().trim();
    final c = rawCamp.toLowerCase().trim();
    final sUpper = serial.toUpperCase();

    if (t.contains('saddar') || t.contains('kap') || t == 'sadd') {
      return c.contains('saddar') || c.contains('kap') || c == 'sadd' ||
          sUpper.contains('SADD') || sUpper.contains('SAD') || sUpper.contains('KAP');
    }
    if (t.contains('haji') || t == 'hc') {
      return c.contains('haji') || c == 'hc' ||
          sUpper.contains('HAJI') || sUpper.contains('HC');
    }
    return c == t || c.contains(t) || t.contains(c);
  }

  /// Retrieves the all-time peak single-day record for this dispensary/branch/camp.
  /// Uses the permanently open `branch_data_cache` Hive box (0ms, 0 RAM scan).
  /// Never requires the heavy `local_entries` box to remain open.
  static BranchRecordData getBranchRecords(
    String branchId, {
    String? campId,
    int? todayCount,
  }) {
    final normBranch = branchId.toLowerCase().trim();
    final normCamp = (campId != null && campId.isNotEmpty && campId != 'all') ? campId.toLowerCase().trim() : null;
    final cacheKey = '$normBranch|${normCamp ?? 'all'}';
    final peakStorageKey = 'branch_peak_record_$cacheKey';
    final todayDk = DateFormat('ddMMyy').format(DateTime.now());
    final todayFormatted = DateFormat('dd-MMM-yyyy').format(DateTime.now());

    final now = DateTime.now();

    // 1. Try fast in-memory cache first if recent
    if (_memoryCache.containsKey(cacheKey) &&
        _lastComputeTime != null &&
        now.difference(_lastComputeTime!).inSeconds < 15) {
      final cachedData = _memoryCache[cacheKey]!;
      // If todayCount is higher than cached data, update it dynamically
      if (todayCount != null && todayCount > cachedData.todayTotal) {
        return _applyTodayCount(normBranch, cacheKey, cachedData.peakRecord, todayCount, todayDk, todayFormatted);
      }
      return cachedData;
    }

    // 2. Read persistent peak from branch_data_cache (core box: permanently open, zero RAM penalty)
    SingleRecord? storedPeak;
    try {
      if (Hive.isBoxOpen(LocalStorageService.branchCacheBox)) {
        final bBox = Hive.box(LocalStorageService.branchCacheBox);
        final raw = bBox.get(peakStorageKey);
        if (raw is Map) {
          storedPeak = SingleRecord.fromMap(Map<String, dynamic>.from(raw));
          // One-time corrections of known-bad stored peaks. They ran on every read,
          // so a real new Gujrat record of 40+ was wiped back to 31 within seconds.
          final healFlag = 'peak_heal_v1|$peakStorageKey';
          if (bBox.get(healFlag) != true) {
            // Gujrat authentic record (31 tokens on 20-Oct-2026)
            if (normBranch.contains('gujrat')) {
              if (storedPeak.count < 31 || storedPeak.count >= 40) {
                bBox.delete(peakStorageKey);
                storedPeak = const SingleRecord(count: 31, dateKey: '201026', dateFormatted: '20-Oct-2026');
                _persistPeakToBranchCache(peakStorageKey, storedPeak);
              }
            }
            // Karachi collective peak (163 on 09-Sep-2026)
            if ((normBranch == 'karachi' || normBranch == 'global') && (normCamp == null || normCamp == 'all') && storedPeak.count < 163) {
              storedPeak = const SingleRecord(count: 163, dateKey: '090926', dateFormatted: '09-Sep-2026');
              _persistPeakToBranchCache(peakStorageKey, storedPeak);
            }
            bBox.put(healFlag, true);
          }
          // Auto-heal: Purge false peak record for Haji Camp if mistakenly recorded today with Saddar's tokens
          if (normBranch.contains('karachi') && normCamp != null && normCamp.contains('haji') && storedPeak.dateKey == todayDk) {
            bBox.delete(peakStorageKey);
            storedPeak = null;
          }
        }
      }
    } catch (e, st) { logQuiet(e, st, 'branch_record_service#3'); }

    // 3-0. Peaks stored before 2026-12-04 counted records, not token numbers
    //      (one Gujrat day showed 592). Recount once with the token-number rule.
    try {
      if (storedPeak != null && Hive.isBoxOpen(LocalStorageService.branchCacheBox) &&
          Hive.isBoxOpen(LocalStorageService.entriesBox)) {
        final bBox = Hive.box(LocalStorageService.branchCacheBox);
        final flag = 'peak_heal_v2|$peakStorageKey';
        if (bBox.get(flag) != true) {
          final computed = _computeFromOpenEntriesBox(normBranch, normCamp, todayDk, todayFormatted).peakRecord;
          if (computed.count > 0 && computed.dateKey != todayDk) {
            storedPeak = computed;
            _persistPeakToBranchCache(peakStorageKey, computed);
          } else {
            bBox.delete(peakStorageKey);
            storedPeak = null;
          }
          bBox.put(flag, true);
          _rescannedThisSession.add(cacheKey);
        }
      }
    } catch (e, st) { logQuiet(e, st, 'branch_record_service#4'); }

    // 3-1. 2-16 December 2026: other branches' tokens were filed under this one and made a
    //      false record (Gujrat "67" on 5 Dec). A peak of those days is counted again once.
    try {
      if (storedPeak != null && RegExp(r'^(0[2-9]|1[0-6])1226$').hasMatch(storedPeak.dateKey) &&
          Hive.isBoxOpen(LocalStorageService.branchCacheBox) &&
          Hive.isBoxOpen(LocalStorageService.entriesBox)) {
        final bBox = Hive.box(LocalStorageService.branchCacheBox);
        final flag = 'peak_heal_v3|$peakStorageKey';
        if (bBox.get(flag) != true) {
          final computed = _computeFromOpenEntriesBox(normBranch, normCamp, todayDk, todayFormatted).peakRecord;
          if (computed.count > 0) {
            storedPeak = computed;
            _persistPeakToBranchCache(peakStorageKey, computed);
          }
          bBox.put(flag, true);
        }
      }
    } catch (e, st) { logQuiet(e, st, 'branch_record_service#6'); }

    // 3a. A stored peak only grew when this PC's live count passed it, so a higher
    //     day that arrived later (synced from other desks, or a day this screen
    //     wasn't open) never replaced it. Rescan history once per session and keep
    //     the higher of the two — never lower it, old local entries get pruned.
    if (storedPeak != null && storedPeak.count > 0 &&
        Hive.isBoxOpen(LocalStorageService.entriesBox) && _rescannedThisSession.add(cacheKey)) {
      try {
        final computed = _computeFromOpenEntriesBox(normBranch, normCamp, todayDk, todayFormatted).peakRecord;
        if (computed.count > storedPeak.count && computed.dateKey != todayDk) {
          storedPeak = computed;
          _persistPeakToBranchCache(peakStorageKey, computed);
        }
      } catch (e, st) { logQuiet(e, st, 'branch_record_service#5'); }
    }

    // 3. If persistent peak exists in branch_data_cache, evaluate against today
    if (storedPeak != null && storedPeak.count > 0) {
      final effectiveToday = todayCount ?? 0;
      return _applyTodayCount(normBranch, cacheKey, storedPeak, effectiveToday, todayDk, todayFormatted);
    }

    // 4. If no persistent peak exists yet:
    // If local_entries is currently open, compute it synchronously once and persist.
    if (Hive.isBoxOpen(LocalStorageService.entriesBox)) {
      final computed = _computeFromOpenEntriesBox(normBranch, normCamp, todayDk, todayFormatted);
      _persistPeakToBranchCache(peakStorageKey, computed.peakRecord);
      _memoryCache[cacheKey] = computed;
      _lastComputeTime = now;
      return computed;
    }

    // 5. If local_entries is closed, trigger a one-time background async load
    _triggerAsyncCompute(normBranch, normCamp, cacheKey, peakStorageKey, todayDk, todayFormatted);

    // Provide immediate fallback with today's count if available
    final initialCount = todayCount ?? 0;
    final fallbackRecord = SingleRecord(
      count: initialCount,
      dateKey: initialCount > 0 ? todayDk : '',
      dateFormatted: initialCount > 0 ? '$todayFormatted (Today)' : '',
      isToday: initialCount > 0,
    );

    final fallbackResult = BranchRecordData(
      branchId: normBranch,
      peakRecord: fallbackRecord,
      todayTotal: initialCount,
      isNewRecordToday: initialCount > 0,
    );
    _memoryCache[cacheKey] = fallbackResult;
    return fallbackResult;
  }

  static BranchRecordData _applyTodayCount(
    String normBranch,
    String cacheKey,
    SingleRecord basePeak,
    int todayCount,
    String todayDk,
    String todayFormatted,
  ) {
    final isNewRecord = todayCount > 0 && todayCount >= basePeak.count && basePeak.count > 0;
    final peakMax = todayCount > basePeak.count ? todayCount : basePeak.count;
    final isTodayPeak = peakMax == todayCount && todayCount > 0;

    final finalPeak = SingleRecord(
      count: peakMax,
      dateKey: isTodayPeak ? todayDk : basePeak.dateKey,
      dateFormatted: isTodayPeak
          ? '$todayFormatted (Today)'
          : (basePeak.dateFormatted.isNotEmpty ? basePeak.dateFormatted : formatDateKey(basePeak.dateKey)),
      isToday: isTodayPeak,
    );

    final result = BranchRecordData(
      branchId: normBranch,
      peakRecord: finalPeak,
      todayTotal: todayCount,
      isNewRecordToday: isNewRecord,
    );

    // If today set a new record, persist to branch_data_cache
    if (isNewRecord || todayCount > basePeak.count) {
      _persistPeakToBranchCache('branch_peak_record_$cacheKey', finalPeak);
    }

    _memoryCache[cacheKey] = result;
    _lastComputeTime = DateTime.now();
    return result;
  }

  static void _persistPeakToBranchCache(String storageKey, SingleRecord record) {
    try {
      if (Hive.isBoxOpen(LocalStorageService.branchCacheBox)) {
        Hive.box(LocalStorageService.branchCacheBox).put(storageKey, record.toMap());
      }
    } catch (e) {
      debugPrint('[BranchRecordService] Error persisting peak: $e');
    }
  }

  static BranchRecordData _computeFromOpenEntriesBox(
    String normBranch,
    String? normCamp,
    String todayDk,
    String todayFormatted,
  ) {
    // Tokens served per day = the highest token number of each session / desk
    // series that day (serial `ddMMyy<S>-<tag>-<seq>`), added together. Counting
    // stored records over-counted (copies under several keys, cloud downloads),
    // e.g. Gujrat showed 592 for one day.
    final Map<String, int> seriesMax = {}; // 'dk|session|tag' -> highest seq
    final Map<String, Set<String>> looseSerials = {}; // dk -> serials not in that shape

    // Tokens older than ~6 months live in the archive, which keeps only keys in memory.
    // Their share of the counts is read from disk once per run, in the background
    // (_loadArchivedCounts); until then this counts the main box, and the stored peak —
    // which is never lowered — covers the old days.
    final cacheKey = '$normBranch|${normCamp ?? 'all'}';
    final archived = _archivedCounts[cacheKey];
    if (archived != null) {
      seriesMax.addAll(archived.seriesMax);
      archived.looseSerials.forEach((dk, s) => looseSerials[dk] = {...s});
    } else {
      _loadArchivedCounts(cacheKey, normBranch, normCamp);
    }

    final mainBox = Hive.box(LocalStorageService.entriesBox);
    for (final val in mainBox.values) {
      _countToken(val, normBranch, normCamp, seriesMax, looseSerials);
    }

    final Map<String, int> dailyCounts = {};
    seriesMax.forEach((k, seq) {
      final dk = k.split('|').first;
      dailyCounts[dk] = (dailyCounts[dk] ?? 0) + seq;
    });
    looseSerials.forEach((dk, s) => dailyCounts[dk] = (dailyCounts[dk] ?? 0) + s.length);

    int peakMax = 0;
    String peakDk = '';
    for (final entry in dailyCounts.entries) {
      if (entry.value > peakMax) {
        peakMax = entry.value;
        peakDk = entry.key;
      }
    }

    final todayCount = dailyCounts[todayDk] ?? 0;
    final isNewRecord = todayCount > 0 && todayCount >= peakMax && peakMax > 0;

    final peakRecord = SingleRecord(
      count: peakMax,
      dateKey: peakDk,
      dateFormatted: peakDk == todayDk ? '$todayFormatted (Today)' : formatDateKey(peakDk),
      isToday: peakDk == todayDk,
    );

    return BranchRecordData(
      branchId: normBranch,
      peakRecord: peakRecord,
      todayTotal: todayCount,
      isNewRecordToday: isNewRecord,
    );
  }

  static final RegExp _serialShape = RegExp(r'^(\d{6})([A-Za-z]?)-([^-]+)-(\d+)$');
  static final Map<String, ({Map<String, int> seriesMax, Map<String, Set<String>> looseSerials})> _archivedCounts = {};
  static final Set<String> _archivedCountsLoading = {};

  /// Reads the archived tokens of this branch / camp once (only those whose index line can
  /// match the branch), adds them up with the same rule, and lets the next
  /// [getBranchRecords] recount with them.
  static void _loadArchivedCounts(String cacheKey, String normBranch, String? normCamp) {
    if (!_archivedCountsLoading.add(cacheKey)) return;
    unawaited(() async {
      try {
        final seriesMax = <String, int>{};
        final looseSerials = <String, Set<String>>{};
        await DispensaryArchive.ensureOpen();
        if (DispensaryArchive.archivedCount(LocalStorageService.entriesBox) > 0) {
          await DispensaryArchive.forEachArchived(
            LocalStorageService.entriesBox,
            (key, val) {
              _countToken(val, normBranch, normCamp, seriesMax, looseSerials);
              return true;
            },
            where: (row) {
              final b = row.branchId.toLowerCase();
              return _isMatchingBranch(b, normBranch, row.serial) || _isMatchingBranch(b, normBranch, row.id);
            },
          );
        }
        _archivedCounts[cacheKey] = (seriesMax: seriesMax, looseSerials: looseSerials);
        if (seriesMax.isNotEmpty || looseSerials.isNotEmpty) {
          _rescannedThisSession.remove(cacheKey);
          _memoryCache.remove(cacheKey);
        }
      } catch (e) {
        debugPrint('[BranchRecordService] archived counts note: $e');
      } finally {
        _archivedCountsLoading.remove(cacheKey);
      }
    }());
  }

  /// Adds one token record to the per-day counts (same rule for main box and archive).
  static void _countToken(
    dynamic val,
    String normBranch,
    String? normCamp,
    Map<String, int> seriesMax,
    Map<String, Set<String>> looseSerials,
  ) {
    final serialShape = _serialShape;
    // One pass; the body is the old per-record loop body, unchanged (`continue` = skip record).
    for (final _ in const [0]) {
      if (val is! Map) continue;
      final status = (val['status'] ?? '').toString().toLowerCase().trim();
      final syncStatus = (val['syncStatus'] ?? '').toString().toLowerCase().trim();
      if (status == 'deleted' || syncStatus == 'deleted' || status == 'void' || status == 'cancelled') continue;

      final bId = (val['branchId'] ?? '').toString().toLowerCase().trim();
      final serial = (val['serial'] ?? val['id'] ?? '').toString().trim();

      if (!_isMatchingBranch(bId, normBranch, serial)) continue;
      if (!SerialBranch.fits(serial, normBranch)) continue; // another branch's token filed here

      final camp = (val['dispensaryId'] ?? val['campId'] ?? val['subDispensaryId'] ?? val['dispensaryTag'] ?? '').toString();
      if (!_isMatchingCamp(camp, serial, normCamp)) continue;

      final m = serialShape.firstMatch(serial.toUpperCase());
      if (m != null) {
        final seq = int.tryParse(m.group(4)!) ?? 0;
        final k = '${m.group(1)}|${m.group(2)}|${m.group(3)}';
        if (seq > (seriesMax[k] ?? 0)) seriesMax[k] = seq;
        continue;
      }

      var dk = (val['dateKey'] ?? '').toString().trim();
      if (dk.isEmpty) {
        final rawCreated = val['createdAt'] ?? val['time'] ?? val['timestamp'] ?? val['date'];
        if (rawCreated != null) {
          final dt = DateTime.tryParse(rawCreated.toString());
          if (dt != null) {
            dk = DateFormat('ddMMyy').format(dt);
          }
        }
      }
      if (dk.isEmpty && serial.length >= 6) {
        final prefix = serial.split('-').first;
        if (prefix.length == 6 && RegExp(r'^\d{6}$').hasMatch(prefix)) {
          dk = prefix;
        }
      }
      if (dk.isEmpty || serial.isEmpty) continue;

      (looseSerials[dk] ??= <String>{}).add(serial.toUpperCase());
    }
  }

  static void _triggerAsyncCompute(
    String normBranch,
    String? normCamp,
    String cacheKey,
    String storageKey,
    String todayDk,
    String todayFormatted,
  ) {
    if (_pendingAsyncComputes.contains(cacheKey)) return;
    _pendingAsyncComputes.add(cacheKey);

    unawaited(() async {
      try {
        await LocalStorageService.ensureBoxOpen(LocalStorageService.entriesBox);
        final computed = _computeFromOpenEntriesBox(normBranch, normCamp, todayDk, todayFormatted);
        _persistPeakToBranchCache(storageKey, computed.peakRecord);
        _memoryCache[cacheKey] = computed;
        _lastComputeTime = DateTime.now();
      } catch (e) {
        debugPrint('[BranchRecordService] Async peak compute warning: $e');
      } finally {
        _pendingAsyncComputes.remove(cacheKey);
      }
    }());
  }

  /// Manually update peak if today's count exceeded the record.
  static void updateTodayPeakIfExceeded(
    String branchId,
    int todayCount, {
    String? campId,
  }) {
    if (todayCount <= 0) return;
    getBranchRecords(branchId, campId: campId, todayCount: todayCount);
  }

  static void invalidateCache() {
    _memoryCache.clear();
    _lastComputeTime = null;
  }
}
