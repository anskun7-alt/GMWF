// lib/services/biometric/biometric_sync.dart
//
// Two-way catch-up for biometric data (docs/BIOMETRIC_REDESIGN_PLAN_2026-12-01.md §3):
//   UP   — attendance days not in the cloud are re-queued (ZkTecoNetworkService sweep);
//          punches of unknown PINs are uploaded from the reader PC so HQ can link them;
//          the engine's outbox is drained.
//   DOWN — every PC that shows attendance pulls this month and last month for its branch
//          (at most every 3 hours), not only the day a screen happens to open.
//   ONCE — biometric_repair_v1 (once per PC, nothing deleted): devices get proper
//          branch / camp / purpose, duplicate device records are retired as "merged",
//          and attendance days of the last 60 days that are marked uploaded without proof
//          go back to pending.

import 'package:gmwf/utils/quiet_log.dart';
import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart' show SetOptions;
import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:intl/intl.dart';

import '../../models/biometric_device_config.dart';
import '../cloud/cloud_db.dart';
import '../cloud/sync_log.dart';
import '../finance_local_storage.dart';
import '../local_storage_service.dart';
import '../zkteco_network_service.dart';
import 'biometric_device_rules.dart';
import 'biometric_engine.dart';

class BiometricSyncStatus {
  final int attendancePending;
  final int unmappedWaiting;
  final int unmappedNotUploaded;
  final int outboxFiles;
  final DateTime? lastUpload;
  final DateTime? lastDownload;
  const BiometricSyncStatus({
    this.attendancePending = 0,
    this.unmappedWaiting = 0,
    this.unmappedNotUploaded = 0,
    this.outboxFiles = 0,
    this.lastUpload,
    this.lastDownload,
  });
}

class BiometricSync {
  BiometricSync._();

  static const repairFlag = 'biometric_repair_v1';
  static const _downFlag = 'biometric_down_at';
  static const _upFlag = 'biometric_up_at';
  static Timer? _timer;
  static bool _running = false;

  static Box? get _flags => Hive.isBoxOpen('app_flags') ? Hive.box('app_flags') : null;

  /// Called once at start on desktop PCs. First pass after 3 minutes, then every 30.
  static void start() {
    if (kIsWeb || _timer != null) return;
    Timer(const Duration(minutes: 3), () => runOnce());
    _timer = Timer.periodic(const Duration(minutes: 30), (_) => runOnce());
  }

  static Future<void> runOnce({bool manual = false}) async {
    if (_running) return;
    _running = true;
    try {
      await repairOnce();
      await uploadPending(manual: manual);
      await downloadRecent(force: manual);
    } catch (e) {
      debugPrint('[BiometricSync] $e');
    } finally {
      _running = false;
    }
  }

  // ── UP ───────────────────────────────────────────────────────────────────

  static Future<void> uploadPending({bool manual = false}) async {
    if (BiometricEngine.instance.isReaderPc) {
      await BiometricEngine.instance.ingestOutbox();
      await uploadUnmapped();
    }
    await ZkTecoNetworkService.syncAllRecordedAttendanceToFirestore(manual: manual);
    await _flags?.put(_upFlag, DateTime.now().toIso8601String());
  }

  /// Unknown-PIN punches → branches/{branch}/biometric_unmapped_punches/{key}. Marked with
  /// cloudSyncedAt once written; they stay on this PC until the PIN is linked.
  static Future<int> uploadUnmapped() async {
    if (!Hive.isBoxOpen(LocalStorageService.unmappedPunchesBox)) return 0;
    final box = Hive.box(LocalStorageService.unmappedPunchesBox);
    var sent = 0;
    final batchByBranch = <String, List<MapEntry<dynamic, Map>>>{};
    for (final k in box.keys) {
      final v = box.get(k);
      if (v is! Map || LocalStorageService.hasCloudUploadProof(v)) continue;
      final branch = _branchOfPunch(v);
      if (branch.isEmpty) continue;
      (batchByBranch[branch] ??= []).add(MapEntry(k, v));
    }
    for (final e in batchByBranch.entries) {
      for (var i = 0; i < e.value.length; i += 200) {
        final chunk = e.value.skip(i).take(200).toList();
        try {
          final batch = CloudDb.instance.batch();
          for (final item in chunk) {
            final doc = CloudDb.instance
                .collection('branches')
                .doc(e.key)
                .collection('biometric_unmapped_punches')
                .doc(item.key.toString().replaceAll('/', '_'));
            batch.set(doc, {
              'pin': item.value['pin'],
              'timestamp': item.value['timestamp'],
              'deviceIp': item.value['deviceIp'],
              'deviceSn': item.value['deviceSn'],
              'deviceName': item.value['deviceName'],
              'branchId': e.key,
              'source': item.value['source'],
              'uploadedAt': DateTime.now().toIso8601String(),
            }, SetOptions(merge: true));
          }
          await batch.commit();
          // Marked only after the cloud confirmed the batch.
          for (final item in chunk) {
            await box.put(item.key, Map<String, dynamic>.from(item.value)..['cloudSyncedAt'] = DateTime.now().toIso8601String());
          }
          sent += chunk.length;
        } catch (err) {
          debugPrint('[BiometricSync] unmapped upload stopped: $err');
          return sent;
        }
      }
    }
    if (sent > 0) SyncLog.write('🖐️ Biometric: $sent punch(es) of unknown PINs uploaded for linking');
    return sent;
  }

  static String _branchOfPunch(Map v) {
    final raw = (v['deviceBranchId'] ?? '').toString();
    final fromDevice = ZkTecoNetworkService.getDeviceByIpOrSn((v['deviceIp'] ?? '').toString(), (v['deviceSn'] ?? '').toString());
    if (fromDevice != null) return BiometricDeviceRules.placeOf(fromDevice).branchId;
    return BiometricDeviceRules.placeOf(BiometricDeviceConfig(deviceId: '', deviceName: '', ipAddress: '', branchId: raw)).branchId;
  }

  // ── DOWN ─────────────────────────────────────────────────────────────────

  static Future<void> downloadRecent({bool force = false}) async {
    if (!LocalStorageService.roleUsesBox(LocalStorageService.attendanceBox)) return;
    final last = DateTime.tryParse((_flags?.get(_downFlag) ?? '').toString());
    if (!force && last != null && DateTime.now().difference(last) < const Duration(hours: 3)) return;
    final branch = BiometricEngine.instance.readerBranch;
    if (branch.isEmpty) return;
    final now = DateTime.now();
    final months = {
      DateFormat('yyyy-MM').format(now),
      DateFormat('yyyy-MM').format(DateTime(now.year, now.month - 1, 1)),
    };
    for (final m in months) {
      await FinanceLocalStorage.downloadAttendance(branch, force: true, monthKey: m);
    }
    await _flags?.put(_downFlag, DateTime.now().toIso8601String());
  }

  // ── ONCE ─────────────────────────────────────────────────────────────────

  static Future<Map<String, int>> repairOnce({bool force = false}) async {
    final flags = _flags;
    if (flags == null) return const {};
    if (!force && flags.get(repairFlag) != null) return const {};
    final report = <String, int>{'normalized': 0, 'merged': 0, 'attendanceRequeued': 0};
    try {
      if (!Hive.isBoxOpen(LocalStorageService.biometricDevicesBox)) {
        await LocalStorageService.openBoxSafe(LocalStorageService.biometricDevicesBox);
      }
      final devices = ZkTecoNetworkService.getAllDevices();

      // 1. Proper branch / camp / purpose (local; uploaded with the next change).
      for (final d in devices) {
        final n = BiometricDeviceRules.normalize(d);
        if (n.branchId != d.branchId || n.campId != d.campId || n.port != d.port || n.pollingOwner != d.pollingOwner) {
          // oldBranchId moves the cloud copy out of a camp-named branch folder.
          await ZkTecoNetworkService.saveDeviceConfig(n, oldBranchId: d.branchId);
          report['normalized'] = report['normalized']! + 1;
        }
      }

      // 2. Duplicates: keep the first, retire the others as merged (never deleted).
      final fresh = ZkTecoNetworkService.getAllDevices();
      for (final group in BiometricDeviceRules.duplicateGroups(fresh)) {
        final keep = group.first;
        for (final dup in group.skip(1)) {
          await ZkTecoNetworkService.saveDeviceConfig(dup.copyWith(
            retired: true,
            retiredReason: 'Duplicate of "${keep.deviceName}"',
            retiredAt: DateTime.now(),
            retiredBy: 'biometric_repair_v1',
            mergedInto: keep.deviceId,
            enabled: false,
          ));
          report['merged'] = report['merged']! + 1;
        }
      }

      // 3. Attendance marked uploaded without proof (last 60 days) → pending again.
      if (Hive.isBoxOpen(LocalStorageService.attendanceBox)) {
        final box = Hive.box(LocalStorageService.attendanceBox);
        final cutoff = DateFormat('yyyy-MM-dd').format(DateTime.now().subtract(const Duration(days: 60)));
        var n = 0;
        for (final k in box.keys.toList()) {
          if (++n % 300 == 0) await Future<void>.delayed(Duration.zero);
          final v = box.get(k);
          if (v is! Map) continue;
          final date = (v['date'] ?? '').toString();
          if (date.compareTo(cutoff) < 0) continue;
          final hasPunches = v['punches'] is List && (v['punches'] as List).isNotEmpty;
          if (!hasPunches || !LocalStorageService.isAttendanceUploaded(v)) continue;
          final proof = LocalStorageService.hasCloudUploadProof(v) || (v['lastSyncedAt'] ?? '').toString().isNotEmpty;
          if (proof) continue;
          await box.put(k, Map<String, dynamic>.from(v)
            ..['synced'] = false
            ..['syncStatus'] = 'pending'
            ..['syncRepairedBy'] = repairFlag);
          report['attendanceRequeued'] = report['attendanceRequeued']! + 1;
        }
      }

      await flags.put(repairFlag, DateTime.now().toIso8601String());
      await flags.put('${repairFlag}_report', report);
      SyncLog.write('🖐️ Biometric repair: ${report['normalized']} device(s) tidied, '
          '${report['merged']} duplicate(s) merged, ${report['attendanceRequeued']} attendance day(s) re-sent');
    } catch (e) {
      debugPrint('[BiometricSync] repair failed (will retry next start): $e');
    }
    return report;
  }

  // ── status for the Sync tab ──────────────────────────────────────────────

  static Future<BiometricSyncStatus> status() async {
    var attendancePending = 0, unmapped = 0, unmappedNotUp = 0;
    try {
      if (Hive.isBoxOpen(LocalStorageService.attendanceBox)) {
        final box = Hive.box(LocalStorageService.attendanceBox);
        for (final v in box.values) {
          if (v is Map && !LocalStorageService.isAttendanceUploaded(v)) attendancePending++;
        }
      }
      if (Hive.isBoxOpen(LocalStorageService.unmappedPunchesBox)) {
        for (final v in Hive.box(LocalStorageService.unmappedPunchesBox).values) {
          if (v is! Map) continue;
          unmapped++;
          if (!LocalStorageService.hasCloudUploadProof(v)) unmappedNotUp++;
        }
      }
    } catch (e, st) { logQuiet(e, st, 'biometric_sync#1'); }
    return BiometricSyncStatus(
      attendancePending: attendancePending,
      unmappedWaiting: unmapped,
      unmappedNotUploaded: unmappedNotUp,
      outboxFiles: await BiometricEngine.instance.pendingOutboxFiles(),
      lastUpload: DateTime.tryParse((_flags?.get(_upFlag) ?? '').toString()),
      lastDownload: DateTime.tryParse((_flags?.get(_downFlag) ?? '').toString()),
    );
  }
}
