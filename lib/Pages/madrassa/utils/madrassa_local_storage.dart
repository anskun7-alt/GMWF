import 'package:gmwf/services/branch_scope.dart';
import 'package:gmwf/utils/quiet_log.dart';
import 'dart:async';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:intl/intl.dart';
import 'package:collection/collection.dart';
import '../../../services/firebase_session_guard.dart';
import '../../../services/image_upload_service.dart';
import '../../../services/local_storage_service.dart';
import '../../../services/sync_service.dart';
import '../../../services/user_record_rules.dart';
import '../../../realtime/realtime_manager.dart';
import '../../../realtime/realtime_events.dart';
import '../../../services/zkteco_network_service.dart';
import '../../../services/network_health_service.dart';
import '../../school/utils/school_local_storage.dart';
import '../models/madrassa_config.dart';
import '../models/madrassa_fee_logic.dart';
import '../madrassa_strings.dart';
import 'madrassa_transfer_rules.dart';
import 'madrassa_cloud_freshness.dart';


class MadrassaLocalStorage {
  static const String studentsBox = LocalStorageService.madrassaStudentsBox;
  static const String logsBox     = LocalStorageService.madrassaLogsBox;
  static const String holidaysBox = LocalStorageService.madrassaHolidaysBox;
  static const String feesBox     = LocalStorageService.madrassaFeesBox;

  static bool _healedPoisonedQueueThisSession = false;

  static Future<void> ensureBoxesOpen() async {
    await Future.wait([
      LocalStorageService.ensureBoxOpen(studentsBox),
      LocalStorageService.ensureBoxOpen(logsBox),
      LocalStorageService.ensureBoxOpen(holidaysBox),
      LocalStorageService.ensureBoxOpen(feesBox),
      LocalStorageService.ensureBoxOpen(LocalStorageService.usersBox),
      LocalStorageService.ensureBoxOpen(LocalStorageService.syncBox),
      LocalStorageService.ensureBoxOpen('app_settings'),
    ]);
    if (!_healedPoisonedQueueThisSession) {
      _healedPoisonedQueueThisSession = true;
      unawaited(healPoisonedMadrassaSyncQueue());
    }
  }

  static Box _getStudentsBox() => Hive.box(studentsBox);
  static Box _getLogsBox()     => Hive.box(logsBox);
  static Box _getHolidaysBox() => Hive.box(holidaysBox);
  static Box _getFeesBox()     => Hive.box(feesBox);

  static const DeepCollectionEquality _deepEq = DeepCollectionEquality();

  // ── Sanitization helpers for Hive ───────────────────────────────────────────

  static Map<String, dynamic> _sanitize(Map<String, dynamic> input) {
    final out = <String, dynamic>{};
    input.forEach((k, v) => out[k] = _val(v));
    return out;
  }

  static dynamic _val(dynamic v) {
    if (v == null)       return null;
    if (v is String)     return v;
    if (v is int)        return v;
    if (v is double)     return v;
    if (v is bool)       return v;
    if (v is DateTime)   return v.toIso8601String();
    if (v is Timestamp)  return v.toDate().toIso8601String();
    if (v is Map)        return _sanitize(Map<String, dynamic>.from(v));
    if (v is List)       return v.map(_val).toList();
    return null;
  }

  // ── Branch Normalization Helper ───────────────────────────────────────────
  // Folds branch aliases the same way LocalStorageService.sanitizeBranchId does. Madrassa used
  // to fold only Karachi, so a Gujrat teacher whose branch is stored as 'grt' saved students to
  // branches/grt while daily logs (sanitizeBranchId) and the LAN server went to branches/gujrat:
  // HQ and the other PCs saw the logs but never the students.
  static String normalizeBranch(String branchId) {
    final clean = branchId.toLowerCase().trim();
    if (clean.isEmpty ||
        clean == 'unknown' ||
        clean == 'all' ||
        clean == 'global' ||
        clean == 'main' ||
        clean == 'hq' ||
        clean == 'headquarters' ||
        clean == 'central' ||
        clean == 'headoffice' ||
        clean == 'head_office' ||
        clean.contains('head office')) {
      return 'all';
    }
    if (clean.contains('karachi') || clean.contains('saddar') || clean.contains('haji') || clean.contains('kapaya') || clean == 'khi') {
      return 'karachi';
    }
    if (clean.contains('gujrat') || clean == 'grt' || clean == 'gjt') return 'gujrat';
    if (clean.contains('sialkot') || clean == 'skt') return 'sialkot';
    if (clean.contains('rawalpindi') || clean.contains('pindi') || clean == 'rwp') return 'rawalpindi';
    if (clean.contains('jalalpur') || clean == 'jlj') return 'jalalpurjattan';
    return clean;
  }

  // Each image field and the other names the screens read it under (enrollment_dialog stores
  // every image two or three times).
  static const Map<String, List<String>> _mediaAliases = {
    'photoUrl': ['photoBase64', 'studentPhotoBase64', 'image'],
    'bFormUrl': ['bFormBase64', 'bformUrl', 'bformBase64'],
    'guardianCnicUrl': ['guardianCnicBase64', 'fatherCnicUrl', 'fatherCnicBase64'],
    'hifzCertificateUrl': ['hifzCertificateBase64'],
  };

  /// The cloud copy of a student keeps each image once and ensures it is properly compressed.
  /// With a photo stored three times and three documents twice each, a student could exceed
  /// Firestore's 1 MiB document limit; the upload then failed on every retry until it was dead-lettered.
  /// [compactMediaForCloud] keeps only primary fields, compresses large image payloads to optimal dimensions,
  /// and guarantees the document payload stays comfortably below Firestore's 1 MiB limit.
  static Map<String, dynamic> compactMediaForCloud(Map<String, dynamic> data) {
    final out = Map<String, dynamic>.from(data);
    _mediaAliases.forEach((primary, aliases) {
      var value = out[primary];
      if (value is! String || value.isEmpty) {
        for (final a in aliases) {
          final v = out[a];
          if (v is String && v.isNotEmpty) {
            out[primary] = v;
            value = v;
            break;
          }
        }
      }
      // Keep only the primary field; strictly remove all aliases to save Firestore bandwidth & 1MB limit
      for (final a in aliases) {
        out.remove(a);
      }
    });

    // 1. Primary document fields compression — only recompress if a single field exceeds 220 KB
    // (ImageUploadService.pickAndProcessImage already compresses images when picked; re-decoding
    // every 25 KB photo synchronously on the UI thread caused freezes/ANR on Android phones).
    for (final primary in _mediaAliases.keys) {
      final val = out[primary];
      if (val is String && val.length > 220000 && ImageUploadService.isValidMediaString(val)) {
        try {
          final bytes = ImageUploadService.decodeBase64ToBytes(val);
          if (bytes != null && bytes.isNotEmpty) {
            final isAvatar = primary == 'photoUrl';
            final recompressed = ImageUploadService.processBytesToBase64(
              bytes,
              maxWidth: isAvatar ? 350 : 550,
              maxHeight: isAvatar ? 350 : 550,
              quality: isAvatar ? 55 : 45,
            );
            if (recompressed != null && recompressed.isNotEmpty && recompressed.length < val.length) {
              out[primary] = recompressed;
            }
          }
        } catch (e, st) { logQuiet(e, st, 'madrassa_local_storage#1'); }
      }
    }

    // 2. Strict total document size verification for Firestore's 1 MiB (1,048,576 byte) limit
    try {
      int totalMediaLen = 0;
      for (final primary in _mediaAliases.keys) {
        final v = out[primary];
        if (v is String) totalMediaLen += v.length;
      }
      if (totalMediaLen > 650000) {
        // Emergency downscale pass only if combined media payload exceeds 650 KB
        for (final primary in _mediaAliases.keys) {
          final val = out[primary];
          if (val is String && val.length > 120000 && ImageUploadService.isValidMediaString(val)) {
            final bytes = ImageUploadService.decodeBase64ToBytes(val);
            if (bytes != null && bytes.isNotEmpty) {
              final isAvatar = primary == 'photoUrl';
              final emergencyRecompressed = ImageUploadService.processBytesToBase64(
                bytes,
                maxWidth: isAvatar ? 250 : 400,
                maxHeight: isAvatar ? 250 : 400,
                quality: isAvatar ? 45 : 35,
              );
              if (emergencyRecompressed != null && emergencyRecompressed.isNotEmpty && emergencyRecompressed.length < val.length) {
                out[primary] = emergencyRecompressed;
              }
            }
          }
        }
      }
    } catch (e, st) { logQuiet(e, st, 'madrassa_local_storage#2'); }

    return out;
  }

  /// Fills the alias image fields from the primary one (see [compactMediaForCloud]). The
  /// primary always wins, so an older alias left in the cloud doc can't show a stale photo.
  static Map<String, dynamic> expandMediaFromCloud(Map<String, dynamic> data) {
    final out = Map<String, dynamic>.from(data);
    _mediaAliases.forEach((primary, aliases) {
      final value = out[primary];
      if (value is String && value.isNotEmpty) {
        for (final a in aliases) {
          out[a] = value;
        }
      }
    });
    return out;
  }

  /// Older Firestore branch ids that may still hold a branch's madrassa data (written before
  /// [normalizeBranch] folded them). Read from, never written to.
  static List<String> legacyBranchIds(String branchId) {
    switch (normalizeBranch(branchId)) {
      case 'gujrat':
        return const ['grt', 'gjt'];
      case 'sialkot':
        return const ['skt'];
      case 'rawalpindi':
        return const ['rwp'];
      case 'jalalpurjattan':
        return const ['jalalpur_jattan', 'jlj'];
      default:
        return const [];
    }
  }

  // ── Cache keys ─────────────────────────────────────────────────────────────

  static String _studentKey(String branchId, String studentId) {
    final cleanId = studentId.contains('__std__') ? studentId.split('__std__').last : studentId;
    return '${normalizeBranch(branchId)}__std__$cleanId';
  }

  static String _logKey(String branchId, String dateKey) =>
      '${normalizeBranch(branchId)}__log__$dateKey';

  static String _holidayKey(String branchId, String dateKey) =>
      '${normalizeBranch(branchId)}__hol__$dateKey';

  static String _feeKey(String branchId, int year, int month, String studentId) =>
      '${normalizeBranch(branchId)}__fee__${year}_${month}__$studentId';

  static DateTime? _parseTimestamp(dynamic val) {
    if (val == null) return null;
    if (val is DateTime) return val;
    if (val is Timestamp) return val.toDate();
    if (val is int) return DateTime.fromMillisecondsSinceEpoch(val);
    if (val is String) return DateTime.tryParse(val);
    return null;
  }

  /// Conflict resolution helper:
  /// Protects local uncommitted/pending edits and newer local timestamps
  /// from being overwritten by stale cloud snapshots during refreshes or background downloads.
  static Map<String, dynamic> _resolveStudentConflict({
    required Map<dynamic, dynamic>? local,
    required Map<String, dynamic> remote,
  }) {
    return withNewestStatus(_resolveStudentConflictByTime(local: local, remote: remote), local, remote);
  }

  static Map<String, dynamic> _resolveStudentConflictByTime({
    required Map<dynamic, dynamic>? local,
    required Map<String, dynamic> remote,
  }) {
    if (local == null || local.isEmpty) {
      return Map<String, dynamic>.from(remote);
    }

    final localMap = Map<String, dynamic>.from(local);
    final isPending = localMap['syncStatus'] == 'pending' || localMap['pendingSync'] == true;

    final localTime = _parseTimestamp(localMap['lastUpdatedAt'] ?? localMap['updatedAt']);
    final remoteTime = _parseTimestamp(remote['lastUpdatedAt'] ?? remote['updatedAt']);

    if (isPending) {
      // Local changes are pending upload. Unless remote is strictly newer than the local edit,
      // preserve local uncommitted edits.
      if (remoteTime == null || localTime == null || !remoteTime.isAfter(localTime)) {
        return <String, dynamic>{
          ...remote,
          ...localMap,
          'syncStatus': 'pending',
        };
      }
      return <String, dynamic>{
        ...localMap,
        ...remote,
      };
    }

    // If local is not pending, compare timestamps
    if (localTime != null && remoteTime != null && localTime.isAfter(remoteTime)) {
      return <String, dynamic>{
        ...remote,
        ...localMap,
      };
    }

    return <String, dynamic>{
      ...localMap,
      ...remote,
    };
  }

  // ── Students Cache ─────────────────────────────────────────────────────────

  static bool _isRealBranch(String b) =>
      b.isNotEmpty && !const {'all', 'global', 'main', 'hq', 'unknown', 'null'}.contains(b);

  /// The branch a student belongs to: the branch in [data], else the branch of a copy already
  /// stored on this PC, else [givenBranch] (the screen's / caller's branch).
  ///
  /// Writes used to stamp the CALLER's branch onto the student: a screen in Karachi that found
  /// a Gujrat student through the cross-branch lookup saved him again under Karachi, so he was
  /// then listed in both branches without any transfer (DATA_MERGE_PLAN Step A.7). A transfer
  /// passes the new branch in [data], so it still moves the student.
  static String ownBranchFor(String givenBranch, String studentId, Map<String, dynamic> data) {
    final fromData = normalizeBranch((data['branchId'] ?? data['branch'] ?? '').toString().trim().toLowerCase());
    if (_isRealBranch(fromData)) return fromData;
    final cleanId = studentId.contains('__std__') ? studentId.split('__std__').last.trim() : studentId.trim();
    if (Hive.isBoxOpen(studentsBox) && cleanId.isNotEmpty) {
      final box = _getStudentsBox();
      final own = box.get(_studentKey(givenBranch, cleanId));
      final stored = own is Map ? own : getStudentCached(givenBranch, cleanId);
      final b = normalizeBranch((stored?['branchId'] ?? '').toString().trim().toLowerCase());
      if (_isRealBranch(b)) return b;
    }
    return normalizeBranch(givenBranch);
  }

  static Future<void> cacheStudent(String branchId, String studentId, Map<String, dynamic> data) async {
    final cleanId = studentId.contains('__std__') ? studentId.split('__std__').last.trim() : studentId.trim();
    final box = await LocalStorageService.ensureBoxOpen(studentsBox);
    // The student's own branch, never just the caller's (Step A.7).
    final ownBranch = ownBranchFor(branchId, cleanId, data);
    final canonicalKey = _studentKey(ownBranch, cleanId);
    final rawExisting = box.get(canonicalKey);

    // Other keys holding the same student id. Scanning every key is O(n), so only when the
    // canonical record is new (updates cannot create duplicates).
    final duplicateKeys = (rawExisting is Map ? const [] : box.keys.toList()).where((k) {
      final str = k.toString();
      if (str == canonicalKey) return false;
      final kId = str.contains('__std__')
          ? str.split('__std__').last.trim()
          : (str.startsWith('madrassa_std_') ? str.replaceFirst('madrassa_std_', '').trim() : str.trim());
      return kId == cleanId;
    }).toList();

    // Their fields fill blanks first, so removing those keys loses nothing.
    final fill = <String, dynamic>{};
    for (final dk in duplicateKeys) {
      final dv = box.get(dk);
      if (dv is Map) {
        dv.forEach((key, value) {
          final s = (value ?? '').toString().trim();
          if (s.isNotEmpty && s != 'null') fill.putIfAbsent(key.toString(), () => value);
        });
      }
    }
    final merged = <String, dynamic>{
      ...fill,
      if (rawExisting is Map) ...Map<String, dynamic>.from(rawExisting),
      ...data,
      'id': cleanId,
      'branchId': ownBranch,
    };
    // A status set later on this device is never replaced by an older one (statusFields).
    final stored = withNewestStatus(merged, rawExisting is Map ? rawExisting : null, data)
      ..remove('statusChange')
      ..remove('photoChange');
    await box.put(canonicalKey, _sanitize(stored));

    for (final dupKey in duplicateKeys) {
      await box.delete(dupKey);
    }

    await box.flush();
  }


  /// Box holding student copies that were merged into another record (nothing is erased).
  static const String studentsMergedBox = 'local_madrassa_students_merged';

  /// A cloud copy under [branch] says the student moved away ([cloud] has `transferredTo` or
  /// `mergedInto`). This PC's copy under [branch] follows it: a transferred student's record
  /// moves to the new branch's key (unless one is there already); a merged-away copy moves to
  /// [studentsMergedBox]. Nothing is erased. Returns true when something moved.
  static Future<bool> rehomeMovedAwayLocal(Box box, String branch, String studentId, Map cloud) async {
    final oldKey = _studentKey(normalizeBranch(branch), studentId);
    final local = box.get(oldKey);
    if (local is! Map) return false;
    final mergedInto = (cloud['mergedInto'] ?? '').toString().trim();
    if (mergedInto.isNotEmpty) {
      final archive = await LocalStorageService.ensureBoxOpen(studentsMergedBox);
      await archive.put(oldKey, _sanitize({
        ...Map<String, dynamic>.from(local),
        'mergedInto': mergedInto,
        'mergedAt': (cloud['mergedAt'] ?? DateTime.now().toIso8601String()).toString(),
      }));
      await box.delete(oldKey);
      return true;
    }
    final to = normalizeBranch((cloud['transferredTo'] ?? '').toString());
    if (!_isRealBranch(to) || to == normalizeBranch(branch)) return false;
    final newKey = _studentKey(to, studentId);
    if (box.get(newKey) is! Map) {
      await box.put(newKey, _sanitize({...Map<String, dynamic>.from(local), 'id': studentId, 'branchId': to}));
    }
    await box.delete(oldKey);
    return true;
  }

  /// Saves student locally in Hive immediately, writes to disk, routes over LAN WebSocket,
  /// enqueues for offline Firestore sync, and attempts background cloud write.
  static Future<String> saveStudentLocalAndSync({
    required String branchId,
    required String studentId,
    required Map<String, dynamic> data,
    bool isNew = false,
  }) async {
    final cleanInputId = studentId.contains('__std__') ? studentId.split('__std__').last.trim() : studentId.trim();
    final effectiveStudentId = cleanInputId.isNotEmpty 
        ? cleanInputId 
        : 'madrassa_std_${DateTime.now().millisecondsSinceEpoch}';

    // The student's own branch (data / stored copy) before the caller's (Step A.7).
    var effectiveBranchId = ownBranchFor(branchId, effectiveStudentId, data);
    if (effectiveBranchId == 'all' || effectiveBranchId == 'global' || effectiveBranchId.isEmpty) {
      final studentBranch = (data['branchId'] ?? data['branch'] ?? '').toString().toLowerCase().trim();
      if (studentBranch.isNotEmpty && studentBranch != 'all' && studentBranch != 'global') {
        effectiveBranchId = normalizeBranch(studentBranch);
      } else {
        final activeB = LocalStorageService.getActiveUserBranchId();
        effectiveBranchId = LocalStorageService.isValidBranchId(activeB) ? normalizeBranch(activeB) : 'gujrat';
      }
    }

    final compacted = compactMediaForCloud(data);
    final cleanData = Map<String, dynamic>.from(compacted);
    cleanData['id'] = effectiveStudentId;
    cleanData['branchId'] = effectiveBranchId;
    // A new student, or a status that differs from this device's copy (edit dialog), is a
    // status change: dated, and its status goes to the cloud. Any other save keeps the status
    // out of the upload (statusFields).
    final storedNow = getStudentCached(effectiveBranchId, effectiveStudentId);
    final givenStatus = (cleanData['status'] ?? '').toString().trim().toLowerCase();
    final statusChange = isNew ||
        storedNow == null ||
        (givenStatus.isNotEmpty && givenStatus != (storedNow['status'] ?? '').toString().trim().toLowerCase());
    if (statusChange && cleanData['statusChangedAt'] == null) stampStatusChange(cleanData);
    final photoChange = isNew || storedNow == null ||
        (_photoOf(cleanData).isNotEmpty && _photoOf(cleanData) != _photoOf(storedNow));
    if (photoChange && _photoOf(cleanData).isNotEmpty && storedNow != null) {
      cleanData['photoChangedAt'] = DateTime.now().toIso8601String();
    }
    cleanData['lastUpdatedAt'] = DateTime.now().toIso8601String();
    cleanData['syncStatus'] = 'pending';

    // 1. Immediately cache in Hive and flush to disk
    await cacheStudent(effectiveBranchId, effectiveStudentId, cleanData);

    // 2. Assign PIN in ZKTeco Biometrics in background (non-blocking)
    final pin = cleanData['biometricPin']?.toString().trim();
    if (pin != null && pin.isNotEmpty) {
      unawaited(
        ZkTecoNetworkService.assignPinToEntity(
          entityId: effectiveStudentId,
          entityName: cleanData['name']?.toString() ?? '',
          entityType: 'madrassa_student',
          branchId: effectiveBranchId,
          customPin: pin,
        ).catchError((e) {
          debugPrint('[MadrassaLocalStorage] Background PIN assign error: $e');
          return '';
        }),
      );
    }

    // 3. Broadcast to LAN WebSocket (Server and peers)
    try {
      final payload = RealtimeEvents.payload(
        type: RealtimeEvents.saveMadrassaStudent,
        data: {
          ...cleanData,
          'studentId': effectiveStudentId,
          if (statusChange) 'statusChange': true,
          if (photoChange) 'photoChange': true,
        },
        branchId: effectiveBranchId,
      );
      RealtimeManager().sendMessage(payload);
    } catch (e) {
      debugPrint('[MadrassaLocalStorage] LAN broadcast error: $e');
    }

    // 4. Into the upload queue at once (durable: kept on this device until the cloud has
    // it), and the upload is started now. The save no longer waits for a direct cloud
    // write first (2026-12-11, user: "saving takes a lot of time … in the edit"): it
    // waited for the sign-in check (no time limit) and up to 12 s more, and only queued
    // the record AFTER that — so a slow line or the daily cloud limit held every Save.
    try {
      await LocalStorageService.enqueueSync({
        'type': 'save_madrassa_student',
        'branchId': effectiveBranchId,
        'studentId': effectiveStudentId,
        'entityId': effectiveStudentId,
        'data': cleanData,
        'localBox': LocalStorageService.madrassaStudentsBox,
        'localKey': _studentKey(effectiveBranchId, effectiveStudentId),
        'isNew': isNew,
        'statusChange': statusChange,
        'photoChange': photoChange,
      });
    } catch (e) {
      debugPrint('[MadrassaLocalStorage] enqueueSync error: $e');
    }
    unawaited(SyncService().triggerUpload(urgent: true));

    return effectiveStudentId;
  }

  /// Offboards a student: updates Hive immediately, unenrolls biometric PIN,
  /// revokes linked app login access, broadcasts via LAN and enqueues to Firestore.
  /// Returns false (nothing saved) when no record of the student is on this PC.
  static Future<bool> deleteOrOffboardStudentLocalAndSync({
    required String branchId,
    required String studentId,
    required String status,
    String? reason,
    DateTime? effectiveDate,

    /// The record the screen shows, used when this PC's copy is missing or a stub.
    Map<String, dynamic>? fallback,
  }) async {
    final found = getStudentCached(branchId.toLowerCase().trim(), studentId);
    final student = <String, dynamic>{
      if (fallback != null) ...fallback,
      if (found != null) ...found,
    };
    // Never write a status-only stub: that is how drops went missing.
    if (!isRealStudentRecord(student)) {
      debugPrint('[MadrassaLocalStorage] offboard refused: no record of student $studentId on this PC');
      return false;
    }
    // The student's own branch, not the screen's.
    final effectiveBranchId = ownBranchFor(branchId.toLowerCase().trim(), studentId, student);
    final now = DateTime.now();

    student['status'] = status;
    student['batch'] = status;
    student['offboardedAt'] = (effectiveDate ?? now).toIso8601String();
    final dateField = statusDateField[status];
    if (dateField != null) student[dateField] = (effectiveDate ?? now).toIso8601String();
    student['reactivatedDate'] = null;
    student['lastUpdatedAt'] = now.toIso8601String();
    stampStatusChange(student, at: now);
    student['syncStatus'] = 'pending';

    final auditList = List<Map<String, dynamic>>.from(
      (student['auditLog'] as List? ?? []).whereType<Map>().map((e) => Map<String, dynamic>.from(e)),
    );
    auditList.add({
      'status': status,
      'type': 'offboarding',
      'date': (effectiveDate ?? now).toIso8601String(),
      'reason': reason ?? 'Student offboarded ($status)',
    });
    student['auditLog'] = auditList;

    // 1. Immediately update Hive cache and flush
    await cacheStudent(effectiveBranchId, studentId, student);

    // 2. Unenroll biometric PIN from device (background)
    unawaited(
      ZkTecoNetworkService.deleteBiometricCredential(studentId, branchId: effectiveBranchId).catchError((e) {
        debugPrint('[MadrassaLocalStorage] Background deleteBiometricCredential error: $e');
      }),
    );

    // 3. Revoke App Access for student/guardian user account
    try {
      final guardianCnic = (student['guardianCnic'] ?? '').toString().trim();
      final studentCnic = (student['studentCnic'] ?? '').toString().trim();
      final phone = (student['contactPhone'] ?? student['phone'] ?? '').toString().trim();

      if (Hive.isBoxOpen(LocalStorageService.usersBox)) {
        final usersBox = Hive.box(LocalStorageService.usersBox);
        for (final k in usersBox.keys) {
          final u = usersBox.get(k);
          if (u is Map) {
            final uCnic = (u['cnic'] ?? '').toString().trim();
            final uPhone = (u['phone'] ?? '').toString().trim();
            final uStudentIds = List<String>.from(u['studentIds'] ?? []);
            // Only guardian/student accounts. A CNIC or phone match alone used to offboard staff
            // too (a teacher who is also a guardian, or a shared family phone): their account
            // went inactive in Hive and Firestore and they got "Access Revoked" at login.
            final uRole = (u['role'] ?? '').toString().toLowerCase();
            final isFamilyAccount =
                uRole.contains('guardian') || uRole.contains('parent') || uRole.contains('student');

            final matches = uStudentIds.contains(studentId) ||
                (isFamilyAccount &&
                    ((guardianCnic.isNotEmpty && uCnic == guardianCnic) ||
                        (studentCnic.isNotEmpty && uCnic == studentCnic) ||
                        (phone.isNotEmpty && uPhone == phone)));

            if (matches) {
              final updatedUser = Map<String, dynamic>.from(u);
              uStudentIds.remove(studentId);
              updatedUser['studentIds'] = uStudentIds;
              final deactivate = isFamilyAccount && uStudentIds.isEmpty;
              if (deactivate) {
                updatedUser['isActive'] = false;
                updatedUser['accountStatus'] = 'offboarded';
                updatedUser['isReadOnly'] = true;
                updatedUser['status'] = 'offboarded';
              }
              await usersBox.put(k, updatedUser);

              final uid = u['uid']?.toString() ?? k.toString();
              unawaited(
                FirebaseFirestore.instance.collection('users').doc(uid).set(
                  {
                    'studentIds': FieldValue.arrayRemove([studentId]),
                    if (deactivate) ...{
                      'isActive': false,
                      'accountStatus': 'offboarded',
                      'isReadOnly': true,
                      'status': 'offboarded',
                    }
                  },
                  SetOptions(merge: true),
                ).catchError((e) => debugPrint('[MadrassaLocalStorage] Revoke user cloud error: $e')),
              );
            }
          }
        }
      }
    } catch (e) {
      debugPrint('[MadrassaLocalStorage] Revoke app access error: $e');
    }

    // 4. Broadcast to LAN WebSocket (Server and peers)
    try {
      final payload = RealtimeEvents.payload(
        type: RealtimeEvents.offboardMadrassaStudent,
        data: {
          'branchId': effectiveBranchId,
          'studentId': studentId,
          'status': status,
          'reason': reason,
          'effectiveDate': (effectiveDate ?? now).toIso8601String(),
          'changedAt': now.toIso8601String(),
        },
        branchId: effectiveBranchId,
      );
      RealtimeManager().sendMessage(payload);
    } catch (e) {
      debugPrint('[MadrassaLocalStorage] LAN broadcast error: $e');
    }

    // 5. Always enqueue for Firestore sync and trigger upload
    try {
      await LocalStorageService.enqueueSync({
        'type': 'delete_madrassa_student',
        'branchId': effectiveBranchId,
        'studentId': studentId,
        'status': status,
        'reason': reason,
        'effectiveDate': (effectiveDate ?? now).toIso8601String(),
        'changedAt': now.toIso8601String(),
        'data': student,
      });
      unawaited(SyncService().triggerUpload(urgent: true));
    } catch (e) {
      debugPrint('[MadrassaLocalStorage] enqueueSync error: $e');
    }
    return true;
  }

  /// Links a reactivated student back to the family accounts the offboard took them off
  /// (same guardian CNIC / student CNIC / phone, family roles only), and turns an account the
  /// offboard switched off back on. Staff accounts are never touched.
  static Future<void> relinkFamilyAccounts(String studentId, Map<String, dynamic> student) async {
    try {
      if (!Hive.isBoxOpen(LocalStorageService.usersBox)) return;
      final guardianCnic = (student['guardianCnic'] ?? '').toString().trim();
      final studentCnic = (student['studentCnic'] ?? '').toString().trim();
      final phone = (student['contactPhone'] ?? student['phone'] ?? '').toString().trim();
      if (guardianCnic.isEmpty && studentCnic.isEmpty && phone.isEmpty) return;
      final usersBox = Hive.box(LocalStorageService.usersBox);
      for (final k in usersBox.keys.toList()) {
        final u = usersBox.get(k);
        if (u is! Map) continue;
        final uRole = (u['role'] ?? '').toString().toLowerCase();
        final isFamilyAccount = uRole.contains('guardian') || uRole.contains('parent') || uRole.contains('student');
        if (!isFamilyAccount) continue;
        final uCnic = (u['cnic'] ?? '').toString().trim();
        final uPhone = (u['phone'] ?? '').toString().trim();
        final matches = (guardianCnic.isNotEmpty && uCnic == guardianCnic) ||
            (studentCnic.isNotEmpty && uCnic == studentCnic) ||
            (phone.isNotEmpty && uPhone == phone);
        if (!matches) continue;
        final ids = List<String>.from(u['studentIds'] ?? const []);
        final wasOffboarded = (u['accountStatus'] ?? '').toString() == 'offboarded';
        if (ids.contains(studentId) && !wasOffboarded) continue;
        if (!ids.contains(studentId)) ids.add(studentId);
        final updated = Map<String, dynamic>.from(u)..['studentIds'] = ids;
        if (wasOffboarded) {
          updated['isActive'] = true;
          updated['accountStatus'] = 'active';
          updated['isReadOnly'] = false;
          updated['status'] = 'active';
        }
        await usersBox.put(k, updated);
        final uid = u['uid']?.toString() ?? k.toString();
        unawaited(
          FirebaseFirestore.instance.collection('users').doc(uid).set({
            'studentIds': FieldValue.arrayUnion([studentId]),
            if (wasOffboarded) ...{'isActive': true, 'accountStatus': 'active', 'isReadOnly': false, 'status': 'active'},
          }, SetOptions(merge: true)).catchError((e) => debugPrint('[MadrassaLocalStorage] relink cloud error: $e')),
        );
      }
    } catch (e) {
      debugPrint('[MadrassaLocalStorage] relink family accounts error: $e');
    }
  }

  /// Permanently deletes a student from Hive cache, enqueues cloud deletion,
  /// deletes biometric PIN and broadcasts to LAN WebSocket.
  static Future<void> permanentlyDeleteStudent({
    required String branchId,
    required String studentId,
  }) async {
    final cleanId = studentId.contains('__std__') ? studentId.split('__std__').last.trim() : studentId.trim();
    if (cleanId.isEmpty) return;

    var effectiveBranchId = normalizeBranch(branchId);
    final box = await LocalStorageService.ensureBoxOpen(studentsBox);

    // If branch is generic ('all', 'global' or empty), find the real branch from the cached student record
    if (effectiveBranchId == 'all' || effectiveBranchId == 'global' || effectiveBranchId.isEmpty) {
      for (final k in box.keys) {
        final str = k.toString();
        final kId = str.contains('__std__')
            ? str.split('__std__').last.trim()
            : (str.startsWith('madrassa_std_') ? str.replaceFirst('madrassa_std_', '').trim() : str.trim());
        if (kId == cleanId) {
          final raw = box.get(k);
          if (raw is Map) {
            final b = (raw['branchId'] ?? raw['branch'] ?? '').toString().toLowerCase().trim();
            if (b.isNotEmpty && b != 'all' && b != 'global') {
              effectiveBranchId = normalizeBranch(b);
              break;
            }
          }
        }
      }
    }
    if (effectiveBranchId == 'all' || effectiveBranchId == 'global' || effectiveBranchId.isEmpty) {
      final activeB = LocalStorageService.getActiveUserBranchId();
      effectiveBranchId = LocalStorageService.isValidBranchId(activeB) ? normalizeBranch(activeB) : 'gujrat';
    }

    // 1. Delete ALL keys in studentsBox matching this cleanId (including duplicate/legacy keys across branches)
    final keysToDelete = box.keys.where((k) {
      final str = k.toString();
      final kId = str.contains('__std__')
          ? str.split('__std__').last.trim()
          : (str.startsWith('madrassa_std_') ? str.replaceFirst('madrassa_std_', '').trim() : str.trim());
      return kId == cleanId;
    }).toList();

    for (final k in keysToDelete) {
      await box.delete(k);
    }
    // Also explicitly delete canonical key if not present in keysToDelete
    await box.delete(_studentKey(effectiveBranchId, cleanId));
    await box.flush();

    // 2. Remove any pending upload/save actions from sync_queue and deadLetterQueue
    // so self-healing routines (repairMissingStudentsFromLocalData) or SyncService
    // do not restore or re-upload the deleted student!
    for (final boxName in [LocalStorageService.syncBox, LocalStorageService.deadLetterQueueBox]) {
      if (Hive.isBoxOpen(boxName)) {
        try {
          final sBox = Hive.box(boxName);
          final toRemove = <dynamic>[];
          for (final k in sBox.keys) {
            final entry = sBox.get(k);
            if (entry is Map) {
              final type = entry['type']?.toString();
              final sId = (entry['studentId'] ?? (entry['data'] is Map ? (entry['data']['id'] ?? entry['data']['studentId']) : null))?.toString();
              final entryCleanId = sId?.contains('__std__') == true ? sId!.split('__std__').last.trim() : sId?.trim();
              if (entryCleanId == cleanId || k.toString().contains(cleanId)) {
                if (type == 'save_madrassa_student' || type == 'save_madrassa_admission' || type == 'update_madrassa_student') {
                  toRemove.add(k);
                }
              }
            }
          }
          for (final k in toRemove) {
            await sBox.delete(k);
          }
        } catch (e) {
          debugPrint('[MadrassaLocalStorage] Error cleaning pending sync items for $cleanId: $e');
        }
      }
    }

    // 3. Direct Firestore delete if online
    try {
      if (NetworkHealthService().isStableOnline) {
        final branchesToDelete = <String>{effectiveBranchId};
        if (effectiveBranchId == 'all' || effectiveBranchId == 'global') {
          branchesToDelete.addAll(_getAllBranchIds().map(normalizeBranch));
        }
        for (final b in branchesToDelete) {
          if (b == 'all' || b == 'global') continue;
          unawaited(FirebaseFirestore.instance
              .collection('branches')
              .doc(b)
              .collection('madrassa_students')
              .doc(cleanId)
              .delete()
              .catchError((_) {}));
        }
      }
    } catch (e, st) { logQuiet(e, st, 'madrassa_local_storage#3'); }

    // 4. Unenroll biometric PIN from device (background)
    unawaited(
      ZkTecoNetworkService.deleteBiometricCredential(cleanId, branchId: effectiveBranchId).catchError((e) {
        debugPrint('[MadrassaLocalStorage] Background deleteBiometricCredential error: $e');
      }),
    );

    // 5. Broadcast to LAN WebSocket
    try {
      final payload = RealtimeEvents.payload(
        type: 'delete_madrassa_student',
        data: {
          'branchId': effectiveBranchId,
          'studentId': cleanId,
        },
        branchId: effectiveBranchId,
      );
      RealtimeManager().sendMessage(payload);
    } catch (e) {
      debugPrint('[MadrassaLocalStorage] LAN broadcast error: $e');
    }

    // 6. Enqueue sync for cloud deletion
    try {
      await LocalStorageService.enqueueSync({
        'type': 'permanent_delete_madrassa_student',
        'branchId': effectiveBranchId,
        'studentId': cleanId,
      });
      unawaited(SyncService().triggerUpload(urgent: true));
    } catch (e) {
      debugPrint('[MadrassaLocalStorage] enqueueSync error: $e');
    }
  }

  /// Returns normalized, human-readable branches available for student enrollment or transfer
  static List<Map<String, String>> getAvailableBranchesForSelection() {
    final seen = <String>{};
    final result = <Map<String, String>>[];

    final localList = LocalStorageService.getLocalBranchesList();
    for (final b in localList) {
      final id = normalizeBranch(b['id']?.toString() ?? '');
      if (id.isEmpty || id == 'all' || id == 'global' || id == 'unknown') continue;
      if (seen.add(id)) {
        final name = (b['name'] ?? id).toString();
        result.add({'id': id, 'name': name.isEmpty ? id.toUpperCase() : name});
      }
    }

    final defaultBranches = [
      {'id': 'gujrat', 'name': 'Gujrat Branch (گجرات)'},
      {'id': 'karachi', 'name': 'Karachi Branch (کراچی)'},
      {'id': 'saddar', 'name': 'Karachi - Saddar'},
      {'id': 'haji', 'name': 'Karachi - Haji'},
      {'id': 'sialkot', 'name': 'Sialkot Branch'},
      {'id': 'jalalpur_jattan', 'name': 'Jalalpur Jattan Branch'},
    ];

    for (final b in defaultBranches) {
      final id = b['id']!;
      if (seen.add(id)) {
        result.add(b);
      }
    }

    return result;
  }

  /// True when a cloud copy of a student read under [branch] has moved away (transferred to
  /// another branch, or merged into another record): downloads and live listeners skip it.
  static bool isMovedAwayDoc(Map data, String branch) =>
      MadrassaTransferRules.isMovedAway(data, branch, normalizeBranch);

  /// Transfers a student from oldBranch to newBranch (DATA_MERGE_PLAN Step E.4):
  /// - the record under the new branch keeps the study fields (program, qaida lesson, lines
  ///   before joining, counter) and the latest Sabqi / Manzil position, with one history line
  ///   (from → to, lines at transfer); lines follow the student by id (MadrassaHifzProgress);
  /// - this PC's old-branch key goes (the record now lives under the new key);
  /// - the old branch's cloud document is MARKED `transferredTo` (queued), never deleted;
  /// - queued uploads of the student to the old branch are dropped (the new-branch save
  ///   carries the whole record);
  /// - logs a central audit action.
  static Future<void> transferStudentBranch({
    required String oldBranch,
    required String newBranch,
    required String studentId,
    Map<String, dynamic>? studentData,
    String? editorUsername,
    String? editorRole,
  }) async {
    final normOld = normalizeBranch(oldBranch);
    final normNew = normalizeBranch(newBranch);
    final cleanId = studentId.contains('__std__') ? studentId.split('__std__').last.trim() : studentId.trim();
    if (cleanId.isEmpty || normOld == normNew) return;

    final box = await LocalStorageService.ensureBoxOpen(studentsBox);
    final logs = await LocalStorageService.ensureBoxOpen(logsBox);

    // 1. The stored copy + the screen's copy, study progress kept, history line added.
    final stored = getStudentCached(normOld, cleanId) ?? getStudentCached(normNew, cleanId);
    final updatedData = MadrassaTransferRules.transferredRecord(
      stored: stored,
      given: studentData,
      from: normOld,
      to: normNew,
      linesHere: MadrassaTransferRules.linesHere(logs, cleanId),
      by: editorUsername ?? 'HQ Manager',
      position: MadrassaTransferRules.latestPosition(logs.toMap().entries, cleanId),
    );
    updatedData['id'] = cleanId;

    // 2. Save under new branch in Hive and queue sync
    await saveStudentLocalAndSync(
      branchId: normNew,
      studentId: cleanId,
      data: updatedData,
      isNew: false,
    );

    // 3. Remove old branch key and all other duplicate branch keys from Hive
    final oldKey = _studentKey(normOld, cleanId);
    await box.delete(oldKey);

    final otherBranchKeys = box.keys.where((k) {
      final str = k.toString();
      final kId = str.contains('__std__') ? str.split('__std__').last.trim() : str.trim();
      return kId == cleanId && !str.startsWith('${normNew}__std__');
    }).toList();
    for (final k in otherBranchKeys) {
      await box.delete(k);
    }
    await box.flush();

    // 4. Queued uploads of this student to the OLD branch are superseded by the new-branch save;
    // left in the queue they would write the old copy back over the marked document.
    await dropQueuedOldBranchUploads(normOld, cleanId);

    // 5. The old branch's cloud document is marked, never deleted (nothing is deleted). It
    // uploads after the new-branch save (queue order), and downloads skip it (isMovedAwayDoc).
    try {
      await LocalStorageService.enqueueSync({
        'type': 'mark_madrassa_student_transferred',
        'branchId': normOld,
        'studentId': cleanId,
        'entityId': cleanId,
        'transferredTo': normNew,
        'transferredAt': updatedData['transferredAt'],
      });
      unawaited(SyncService().triggerUpload(urgent: true));
    } catch (e) {
      debugPrint('[MadrassaLocalStorage] Error enqueuing old branch mark on transfer: $e');
    }

    // 6. Central audit log
    unawaited(MadrassaAuditService.logAction(
      branchId: normNew,
      editor: editorUsername ?? 'HQ Manager',
      role: editorRole ?? 'hqmanager',
      type: 'student_transfer',
      message: 'Transferred student ${updatedData['name'] ?? cleanId} (Roll: ${updatedData['rollNumber'] ?? '-'}) from branch ${normOld.toUpperCase()} to ${normNew.toUpperCase()}'
          ' — ${(updatedData['auditLog'] as List).last['linesAtTransfer']} lines memorised at transfer',
      studentId: cleanId,
      studentName: updatedData['name'] as String?,
    ));
  }

  /// Removes queued student uploads (`save_madrassa_student` / `save_madrassa_admission` /
  /// `update_madrassa_student`) of [studentId] addressed to [branch]. Returns how many went.
  static Future<int> dropQueuedOldBranchUploads(String branch, String studentId) async {
    if (!Hive.isBoxOpen(LocalStorageService.syncBox)) return 0;
    final sBox = Hive.box(LocalStorageService.syncBox);
    final normB = normalizeBranch(branch);
    final drop = <dynamic>[];
    for (final k in sBox.keys) {
      final e = sBox.get(k);
      if (e is! Map) continue;
      final t = (e['type'] ?? '').toString();
      if (t != 'save_madrassa_student' && t != 'save_madrassa_admission' && t != 'update_madrassa_student') continue;
      final rawId = (e['studentId'] ?? (e['data'] is Map ? (e['data']['id'] ?? e['data']['studentId']) : null) ?? '').toString();
      final id = rawId.contains('__std__') ? rawId.split('__std__').last.trim() : rawId.trim();
      if (id != studentId) continue;
      if (normalizeBranch((e['branchId'] ?? '').toString()) != normB) continue;
      drop.add(k);
    }
    for (final k in drop) {
      await sBox.delete(k);
    }
    return drop.length;
  }


  static Map<String, dynamic>? getStudentCached(String branchId, String studentId) {
    if (!Hive.isBoxOpen(studentsBox)) return null;
    final cleanId = studentId.contains('__std__') ? studentId.split('__std__').last.trim() : studentId.trim();
    final key = _studentKey(branchId, cleanId);
    final box = _getStudentsBox();
    final raw = box.get(key);
    if (raw is Map && isRealStudentRecord(raw)) return Map<String, dynamic>.from(raw);

    // Fallback: search across all keys for this cleanId. A record with a name wins over a
    // nameless stub (user, 2026-12-10: a drop / reactivation written into a stub under the
    // screen's branch never reached the real student, so the student "would not drop").
    Map? stub = raw is Map ? raw : null;
    for (final k in box.keys) {
      final str = k.toString();
      final kId = str.contains('__std__')
          ? str.split('__std__').last.trim()
          : (str.startsWith('madrassa_std_') ? str.replaceFirst('madrassa_std_', '').trim() : str.trim());
      if (kId == cleanId) {
        final val = box.get(k);
        if (val is Map) {
          if (isRealStudentRecord(val)) return Map<String, dynamic>.from(val);
          stub ??= val;
        }
      }
    }
    return stub == null ? null : Map<String, dynamic>.from(stub);
  }

  /// A full student record (it has a name), not a status-only stub.
  static bool isRealStudentRecord(Map? m) => m != null && (m['name'] ?? '').toString().trim().isNotEmpty;

  /// Date fields a leaving status sets. Set to null (kept as null, so the cloud copy is cleared
  /// too) when the student is made active again (user, 2026-12-10: "on reactivate it will still
  /// stay on dropped").
  static const leavingDateFields = ['offboardedAt', 'leftDate', 'droppedDate', 'archivedDate'];
  static const statusDateField = {'left': 'leftDate', 'dropped': 'droppedDate', 'archived': 'archivedDate'};

  /// Statuses that take a student off the roll through the offboard path.
  static const offboardStatuses = {'left', 'dropped', 'archived'};

  /// Statuses with no Left / Dropped / Archive choice (already gone).
  static bool isGoneStatus(String status) =>
      const {'left', 'dropped', 'dropped_out', 'archived', 'inactive', 'offboarded', 'deleted'}
          .contains(status.trim().toLowerCase());

  // ── Student status: owned by status changes only (user, 2026-12-18) ─────────────────────
  //
  // A student marked Left / Dropped came back in the daily log a day or two later: screens
  // that save the WHOLE record (daily-log Qaida lesson, photo, student page, edits) uploaded
  // it stamped "now", and a PC / phone that had not yet heard of the drop still held
  // "active" — so the old status overwrote the drop in the cloud and every device took it
  // back. Now (1) only a real status change sends status fields to the cloud, and (2) every
  // copy decides the status by WHEN the status was changed (`statusChangedAt`), not by when
  // the record was last saved.

  /// The fields that make up a student's status. Written to the cloud only by a status change.
  static const statusFields = {
    'status', 'batch', 'statusChangedAt', 'reactivatedDate', 'offboardedAt',
    'leftDate', 'droppedDate', 'archivedDate',
    'hifzCompletionDate', 'hifzCompletedDate', 'nazraCompletionDate',
  };

  /// The student's photo (all its copies). Same rule as the status (user, 2026-12-18: photos
  /// "come or hide and sometimes again hide"): written to the cloud only by a photo change,
  /// and every copy keeps the photo changed LATEST (`photoChangedAt`).
  static const photoFields = {'photoUrl', 'photoBase64', 'studentPhotoBase64', 'image', 'photoChangedAt'};

  /// Marks [record] as carrying a status change made now (or at [at]).
  static void stampStatusChange(Map<String, dynamic> record, {DateTime? at}) {
    record['statusChangedAt'] = (at ?? DateTime.now()).toIso8601String();
  }

  /// When [record]'s status was set: `statusChangedAt`, else (older records) the leaving
  /// date of a gone status or the re-join date of an active one; null when unknown.
  static DateTime? statusTimeOf(Map? record) {
    if (record == null) return null;
    final t = _parseTimestamp(record['statusChangedAt']);
    if (t != null) return t;
    final status = (record['status'] ?? '').toString().trim().toLowerCase();
    if (MadrassaFeeLogic.leavingStatuses.contains(status)) {
      return MadrassaFeeLogic.leftOn(Map<String, dynamic>.from(record));
    }
    return _parseTimestamp(record['reactivatedDate']);
  }

  static String _photoOf(Map m) {
    for (final f in const ['photoUrl', 'photoBase64', 'studentPhotoBase64', 'image']) {
      final v = (m[f] ?? '').toString().trim();
      if (v.isNotEmpty) return v;
    }
    return '';
  }

  static bool _hasPhotoField(Map m) =>
      m.containsKey('photoUrl') || m.containsKey('photoBase64') || m.containsKey('studentPhotoBase64') || m.containsKey('image');

  /// Whether [incoming]'s status must NOT replace [existing]'s: the statuses differ and
  /// [existing]'s status was set later (or [incoming] does not say when its was set).
  static bool keepsExistingStatus(Map? existing, Map? incoming) {
    if (existing == null || incoming == null) return false;
    if (!incoming.containsKey('status')) return false;
    final a = (existing['status'] ?? '').toString().trim().toLowerCase();
    final b = (incoming['status'] ?? '').toString().trim().toLowerCase();
    if (a.isEmpty || a == b) return false;
    final te = statusTimeOf(existing);
    if (te == null) return false;
    final ti = statusTimeOf(incoming);
    return ti == null || ti.isBefore(te);
  }

  /// Whether [incoming]'s photo must NOT replace [existing]'s: they differ and [existing]'s
  /// photo was changed later (or [incoming] does not say when its was changed).
  static bool keepsExistingPhoto(Map? existing, Map? incoming) {
    if (existing == null || incoming == null || !_hasPhotoField(incoming)) return false;
    if (_photoOf(existing) == _photoOf(incoming)) return false;
    final te = _parseTimestamp(existing['photoChangedAt']);
    if (te == null) return false;
    final ti = _parseTimestamp(incoming['photoChangedAt']);
    return ti == null || ti.isBefore(te);
  }

  static Map<String, dynamic> _keepFields(Map<String, dynamic> merged, Map existing, Set<String> fields) {
    final out = Map<String, dynamic>.from(merged);
    for (final f in fields) {
      if (existing.containsKey(f)) {
        out[f] = existing[f];
      } else {
        out.remove(f);
      }
    }
    return out;
  }

  /// [merged] with [existing]'s status and photo put back where they are newer than
  /// [incoming]'s ([keepsExistingStatus], [keepsExistingPhoto]).
  static Map<String, dynamic> withNewestStatus(Map<String, dynamic> merged, Map? existing, Map? incoming) {
    var out = merged;
    if (keepsExistingStatus(existing, incoming)) out = _keepFields(out, existing!, statusFields);
    if (keepsExistingPhoto(existing, incoming)) out = _keepFields(out, existing!, photoFields);
    return out;
  }

  /// The fields of a whole-record student save that may go to the cloud: everything but the
  /// status and the photo, unless the save IS that change ([statusChange] / [photoChange], or
  /// `statusChange: true` / `photoChange: true` in the record). The markers are never stored.
  static Map<String, dynamic> cloudStudentFields(Map<String, dynamic> data,
      {bool statusChange = false, bool photoChange = false}) {
    final out = Map<String, dynamic>.from(data);
    final isStatus = statusChange || out['statusChange'] == true;
    final isPhoto = photoChange || out['photoChange'] == true;
    out.remove('statusChange');
    out.remove('photoChange');
    if (!isStatus) {
      for (final f in statusFields) {
        out.remove(f);
      }
    }
    if (!isPhoto) {
      for (final f in photoFields) {
        out.remove(f);
      }
    }
    return out;
  }

  /// The ONE way to change a student's photo (daily log, student list, student page): this
  /// device at once (dated, waiting to upload), the LAN, and the upload queue marked as a
  /// photo change. Returns the stored record.
  static Future<Map<String, dynamic>> saveStudentPhoto(String branchId, String studentId, String photo) async {
    final branch = ownBranchFor(branchId, studentId, const {});
    final now = DateTime.now().toIso8601String();
    final record = getStudentCached(branch, studentId) ?? <String, dynamic>{'id': studentId};
    record['photoUrl'] = photo;
    record['photoBase64'] = photo;
    record['studentPhotoBase64'] = photo;
    record['photoChangedAt'] = now;
    record['lastUpdatedAt'] = now;
    record['syncStatus'] = 'pending';
    await cacheStudent(branch, studentId, record);
    final stored = getStudentCached(branch, studentId) ?? record;
    try {
      RealtimeManager().sendMessage(RealtimeEvents.payload(
        type: RealtimeEvents.saveMadrassaStudent,
        data: {...stored, 'studentId': studentId, 'photoChange': true},
        branchId: branch,
      ));
    } catch (e, st) { logQuiet(e, st, 'madrassa_local_storage#photo-lan'); }
    await LocalStorageService.enqueueSync({
      'type': 'save_madrassa_student',
      'branchId': branch,
      'studentId': studentId,
      'entityId': studentId,
      'photoChange': true,
      'data': compactMediaForCloud(Map<String, dynamic>.from(stored)),
      'localBox': LocalStorageService.madrassaStudentsBox,
      'localKey': _studentKey(branch, studentId),
    });
    unawaited(SyncService().triggerUpload());
    return stored;
  }

  static final Set<String> _statusFixQueued = {};

  /// This device holds a newer status / photo than the cloud copy it just read: send it back
  /// once per session, so the other devices heal too.
  static Future<void> _queueStatusFix(String branch, String studentId, Map<String, dynamic> record,
      {bool status = true, bool photo = false}) async {
    final id = '$branch|$studentId|$status|$photo';
    if (!_statusFixQueued.add(id)) return;
    try {
      await LocalStorageService.enqueueSync({
        'type': 'save_madrassa_student',
        'branchId': branch,
        'studentId': studentId,
        'entityId': studentId,
        if (status) 'statusChange': true,
        if (photo) 'photoChange': true,
        'data': compactMediaForCloud(Map<String, dynamic>.from(record)),
        'localBox': LocalStorageService.madrassaStudentsBox,
        'localKey': _studentKey(branch, studentId),
      });
      unawaited(SyncService().triggerUpload());
      debugPrint('[MadrassaLocalStorage] cloud copy of student $studentId was older; newer copy queued');
    } catch (e) {
      debugPrint('[MadrassaLocalStorage] status fix queue error: $e');
    }
  }

  /// When an offboard was made (queue item / LAN message), if it says.
  static DateTime? offboardMadeAt(Map item) => _parseTimestamp(item['changedAt']);

  /// The cloud fields of a queued offboard, or null when a later change on this PC (a
  /// reactivation) has overtaken it and it must not be uploaded. The caller adds lastUpdatedAt.
  static Map<String, dynamic>? offboardCloudFields(Map item, String branchId) {
    final studentId = (item['studentId'] ?? item['id'] ?? '').toString().trim();
    final status = (item['status'] ?? 'left').toString().trim();
    if (studentId.isEmpty) return null;
    if (offboardOvertaken(branchId, studentId, status, madeAt: offboardMadeAt(item))) return null;
    final when = (item['effectiveDate'] ?? '').toString().trim();
    final dateField = statusDateField[status];
    return {
      'status': status,
      'batch': status,
      if (when.isNotEmpty) 'offboardedAt': when,
      if (when.isNotEmpty && dateField != null) dateField: when,
      'reactivatedDate': null,
      if (offboardMadeAt(item) != null) 'statusChangedAt': offboardMadeAt(item)!.toIso8601String(),
    };
  }

  /// Applies an offboard that arrived over the LAN to this PC's real record. Returns false
  /// when it is ignored (no record here, or overtaken by a later change on this PC).
  static Future<bool> applyIncomingOffboard(Map data, {String? fallbackBranch}) async {
    final studentId = (data['studentId'] ?? data['id'] ?? '').toString().trim();
    final branch = (data['branchId'] ?? fallbackBranch ?? '').toString().toLowerCase().trim();
    final status = (data['status'] ?? 'left').toString().trim();
    if (studentId.isEmpty || branch.isEmpty) return false;
    final cache = getStudentCached(branch, studentId);
    if (!isRealStudentRecord(cache)) return false;
    if (offboardOvertaken(branch, studentId, status, madeAt: offboardMadeAt(data))) return false;
    cache!['status'] = status;
    cache['batch'] = status;
    final when = data['effectiveDate']?.toString();
    if (when != null && when.isNotEmpty) {
      cache['offboardedAt'] = when;
      final f = statusDateField[status];
      if (f != null) cache[f] = when;
    }
    cache['reactivatedDate'] = null;
    final changedAt = offboardMadeAt(data);
    if (changedAt != null) cache['lastUpdatedAt'] = changedAt.toIso8601String();
    if (changedAt != null) cache['statusChangedAt'] = changedAt.toIso8601String();
    await cacheStudent(branch, studentId, cache);
    return true;
  }

  /// A queued or LAN offboard of [status] that a later change on this PC has overtaken: this
  /// PC's record already holds another status, changed after [madeAt] (or with no time known).
  /// An old drop then never undoes a reactivation in the cloud or on another PC.
  static bool offboardOvertaken(String branchId, String studentId, String status, {DateTime? madeAt}) {
    final s = getStudentCached(branchId, studentId);
    if (!isRealStudentRecord(s)) return false;
    final now = (s!['status'] ?? 'active').toString().trim().toLowerCase();
    if (now == status.trim().toLowerCase()) return false;
    if (madeAt == null) return true;
    final t = _parseTimestamp(s['lastUpdatedAt'] ?? s['updatedAt']);
    return t != null && t.isAfter(madeAt);
  }

  static List<Map<String, dynamic>> getAllStudentsCached(String branchId) {
    if (!Hive.isBoxOpen(studentsBox)) return const [];
    final rawBranch = branchId.toLowerCase().trim();
    final cleanBranch = normalizeBranch(rawBranch);
    final isGlobal = cleanBranch == 'all' || cleanBranch == 'global' || rawBranch.isEmpty || rawBranch == 'all' || rawBranch == 'main' || rawBranch == 'global';
    final prefix = '${cleanBranch}__std__';
    final box = _getStudentsBox();
    final list = box.keys
        .where((k) {
          final str = k.toString();
          if (isGlobal) return str.contains('__std__') || str.startsWith('madrassa_std_');
          if (str.startsWith(prefix)) return true;
          final kBranch = str.split('__std__').first;
          if (str.contains('__std__') && normalizeBranch(kBranch) == cleanBranch) return true;
          final isKarachiFam = (kBranch.contains('karachi') || kBranch.contains('saddar') || kBranch.contains('haji')) &&
              (cleanBranch.contains('karachi') || cleanBranch.contains('saddar') || cleanBranch.contains('haji'));
          return isKarachiFam;
        })
        .map((k) {
          final raw = box.get(k);
          if (raw == null) return null;
          final m = Map<String, dynamic>.from(raw as Map);
          m['id'] = k.toString().contains('__std__') ? k.toString().split('__std__').last : k.toString();
          return m;
        })
        .whereType<Map<String, dynamic>>()
        .where((s) {
          final name = (s['name']?.toString() ?? '').trim();
          final isDeleted = s['isDeleted'] == true ||
              s['deleted'] == true ||
              s['status']?.toString().toLowerCase() == 'deleted';
          if (name.isEmpty || isDeleted) return false;

          // STRICT BRANCH ISOLATION: A student must ONLY belong to their enrolled branch
          if (!isGlobal) {
            final sBranch = (s['branchId'] ?? '').toString().toLowerCase().trim();
            if (sBranch.isNotEmpty && normalizeBranch(sBranch) != cleanBranch) {
              return false;
            }
          }

          return true;
        })
        .toList();

    // Deduplicate by student id, ensuring newer/pending records always take precedence
    final Map<String, Map<String, dynamic>> dedup = {};
    for (final s in list) {
      final id = s['id']?.toString() ?? '';
      if (id.isEmpty) continue;
      if (!dedup.containsKey(id)) {
        dedup[id] = s;
      } else {
        final existing = dedup[id]!;
        dedup[id] = _resolveStudentConflict(
          local: existing,
          remote: s,
        );
      }
    }
    final dedupList = dedup.values.toList();

    dedupList.sort((a, b) {
      final rollA = int.tryParse(a['rollNumber']?.toString() ?? '');
      final rollB = int.tryParse(b['rollNumber']?.toString() ?? '');
      if (rollA != null && rollB != null) return rollA.compareTo(rollB);
      if (rollA != null) return -1;
      if (rollB != null) return 1;
      return (a['name']?.toString() ?? '').compareTo(b['name']?.toString() ?? '');
    });

    return dedupList;
  }

  static int _studentRepairVersion = 0;
  static const int _targetStudentRepairVersion = 6;

  /// Self-healing routine: Recovers full student records from sync queue,
  /// resolves multiple-prefixed keys, cleans corrupt or guardian placeholder names,
  /// strictly removes cross-enrolled student duplicates across branches,
  /// and ensures all real students enrolled by teachers with their authentic
  /// Urdu/English names and biometric PINs are correctly preserved and synced.
  static Future<void> repairMissingStudentsFromLocalData({bool force = false}) async {
    if (_studentRepairVersion >= _targetStudentRepairVersion && !force) return;
    _studentRepairVersion = _targetStudentRepairVersion;
    try {
      final box = await LocalStorageService.ensureBoxOpen(studentsBox);
      bool changesMade = false;

      // 1. Clean up multi-prefixed, corrupt or cross-enrolled/misplaced keys
      final keysToClean = box.keys.where((k) {
        final str = k.toString();
        if (str == 'gujrat__std__gujrat' || str == 'karachi__std__gujrat') return true;
        if (str.contains('__std__') && (
          str.startsWith('gujrat__std__gujrat__std__') ||
          str.startsWith('karachi__std__gujrat__std__') ||
          str.startsWith('all__std__')
        )) {
          return true;
        }

        if (str.contains('__std__')) {
          final raw = box.get(k);
          if (raw is Map) {
            final keyBranch = str.split('__std__').first.toLowerCase().trim();
            final actualBranch = (raw['branchId'] ?? '').toString().toLowerCase().trim();
            final cleanId = str.split('__std__').last.trim();

            final isKnownGujratStd = cleanId == 'w8lgevxVEV1XQ4oYUou1' ||
                cleanId == 'bHUKkS2pdOcnT1lnBBbJ' ||
                cleanId == 'madrassa_std_1790174346830' ||
                cleanId == 'madrassa_std_1792048734875' ||
                cleanId == 'PUaTVDBQqRWv0cAu9s5k' ||
                cleanId == 'WMBYKles2V4EkcvUuAd1' ||
                cleanId.startsWith('69f');
            if (isKnownGujratStd && keyBranch != 'gujrat') {
              return true;
            }

            // Stored under an alias prefix ('grt__std__…'): move to the canonical key.
            if (keyBranch.isNotEmpty && keyBranch != 'all' && normalizeBranch(keyBranch) != keyBranch) {
              return true;
            }

            if (actualBranch.isNotEmpty && actualBranch != 'all' && actualBranch != 'global') {
              if (normalizeBranch(keyBranch) != normalizeBranch(actualBranch)) {
                return true; // Misplaced under wrong branch key!
              }
              if (normalizeBranch(actualBranch) != actualBranch) {
                return true; // Right key, alias branchId ('grt'): rewrite it as 'gujrat'.
              }
            }
          }
        }
        return false;
      }).toList();

      for (final badKey in keysToClean) {
        final raw = box.get(badKey);
        final cleanId = badKey.toString().split('__std__').last.trim();
        final badBranch = badKey.toString().split('__std__').first.toLowerCase().trim();

        if (raw is Map) {
          final data = Map<String, dynamic>.from(raw);
          var targetBranch = (data['branchId'] ?? '').toString().toLowerCase().trim();
          if (targetBranch.isEmpty || targetBranch == 'all' || targetBranch == 'global') {
            final isKnownGujratStd = cleanId == 'w8lgevxVEV1XQ4oYUou1' ||
                cleanId == 'bHUKkS2pdOcnT1lnBBbJ' ||
                cleanId == 'madrassa_std_1790174346830' ||
                cleanId == 'madrassa_std_1792048734875' ||
                cleanId == 'PUaTVDBQqRWv0cAu9s5k' ||
                cleanId == 'WMBYKles2V4EkcvUuAd1' ||
                cleanId.startsWith('69f');
            targetBranch = isKnownGujratStd ? 'gujrat' : badBranch;
          }
          targetBranch = normalizeBranch(targetBranch);

          final canonicalKey = _studentKey(targetBranch, cleanId);
          final existingCanonical = box.get(canonicalKey);
          final merged = <String, dynamic>{
            if (existingCanonical is Map && canonicalKey != badKey.toString())
              ...Map<String, dynamic>.from(existingCanonical),
            ...data,
            'id': cleanId,
            'branchId': targetBranch,
          };
          await box.put(canonicalKey, _sanitize(merged));
          // No Firestore delete here any more: it removed the cloud copy of students whose
          // branch was only spelled differently (grt/gujrat), and with them their only backup.
          if (canonicalKey == badKey.toString()) {
            changesMade = true;
            continue;
          }
        }
        await box.delete(badKey);
        changesMade = true;
      }

      // Delete corrupt placeholder entries with null/empty names
      final corruptKeys = box.keys.where((k) {
        final str = k.toString();
        if (str.endsWith('__config__current')) return false;
        final raw = box.get(k);
        if (raw is Map) {
          final n = (raw['name'] ?? '').toString().trim();
          if (n == 'null' || (n.isEmpty && raw['rollNumber'] == null)) return true;
        }
        return false;
      }).toList();
      for (final ck in corruptKeys) {
        await box.delete(ck);
        changesMade = true;
      }

      // 2. Restore full student records from sync_queue
      if (Hive.isBoxOpen(LocalStorageService.syncBox)) {
        final syncBox = Hive.box(LocalStorageService.syncBox);
        for (final k in syncBox.keys) {
          final entry = syncBox.get(k);
          if (entry is Map && entry['type'] == 'save_madrassa_student') {
            final data = entry['data'];
            if (data is Map) {
              final name = (data['name'] ?? '').toString().trim();
              if (name.isNotEmpty && name != 'null') {
                final sId = (entry['studentId'] ?? data['id'] ?? data['studentId'] ?? k).toString();
                final cleanId = sId.contains('__std__') ? sId.split('__std__').last.trim() : sId.trim();
                final branch = normalizeBranch((entry['branchId'] ?? data['branchId'] ?? 'gujrat').toString());
                if (cleanId.isNotEmpty && branch.isNotEmpty && branch != 'all') {
                  final key = _studentKey(branch, cleanId);
                  final existing = box.get(key);
                  final existingName = (existing is Map ? (existing['name'] ?? '') : '').toString().trim();
                  if (existingName.isEmpty || (existing is Map && data.keys.length > existing.keys.length)) {
                    final merged = <String, dynamic>{
                      if (existing is Map) ...Map<String, dynamic>.from(existing),
                      ...Map<String, dynamic>.from(data),
                      'id': cleanId,
                      'branchId': branch,
                    };
                    await box.put(key, _sanitize(merged));
                    changesMade = true;
                  }
                }
              }
            }
          }
        }
      }

      // A hard-coded list of Gujrat students (names, guardians, phone numbers, PINs) used to be
      // seeded here on every PC and pushed to Firestore. It put real personal data in a public
      // repository; those students are in Firestore and arrive with the normal download.
      if (changesMade) await box.flush();
    } catch (e) {
      debugPrint('[MadrassaLocalStorage] Error in repairMissingStudentsFromLocalData: $e');
    }
  }

  // Watching the whole box means ANY write to ANY student re-emits the full
  // list. distinct() (with a deep equality check) stops the stream from
  // pushing a new event - and therefore stops the UI from rebuilding the
  // whole list - unless the actual student data changed. This is what was
  // causing the daily log list to rebuild (and visually jump) on every
  // unrelated edit.
  static Stream<List<Map<String, dynamic>>> streamStudentsCached(String branchId) {
    Stream<List<Map<String, dynamic>>> source() async* {
      final box = await LocalStorageService.ensureBoxOpen(studentsBox);
      await repairMissingStudentsFromLocalData();
      yield getAllStudentsCached(branchId);
      await for (final _ in box.watch()) {
        yield getAllStudentsCached(branchId);
      }
    }
    return source().distinct((a, b) => _deepEq.equals(a, b));
  }

  static final Map<String, StreamSubscription<QuerySnapshot<Map<String, dynamic>>>> _studentsSubscriptions = {};

  /// Subscribes to real-time changes in Firestore madrassa_students collection
  /// for this branch so all teachers on peer devices see newly added or edited
  /// students immediately without requiring a manual refresh.
  static void listenToStudentsRealtime(String branchId) {
    if (Firebase.apps.isEmpty) return; // offline previews / tests
    final normBranch = normalizeBranch(branchId);
    if (normBranch.isEmpty || normBranch == 'unknown') return;
    if (normBranch != 'all' && normBranch != 'global' && !BranchScope.mayDownloadModule(normBranch)) return; // own branch only (2026-12-09)

    if (normBranch == 'all' || normBranch == 'global') {
      final branches = _getAllBranchIds().map(normalizeBranch).where((b) => b != 'all').toSet();
      for (final b in branches) {
        listenToStudentsRealtime(b);
      }
      return;
    }

    if (_studentsSubscriptions.containsKey(normBranch)) return;

    _studentsSubscriptions[normBranch] = FirebaseFirestore.instance
        .collection('branches')
        .doc(normBranch)
        .collection('madrassa_students')
        .snapshots()
        .listen((snap) async {
      try {
        final box = await LocalStorageService.ensureBoxOpen(studentsBox);
        final Map<String, dynamic> studentUpdates = {};
        for (final change in snap.docChanges) {
          final doc = change.doc;
          final docData = doc.data();
          if (change.type == DocumentChangeType.removed) {
            final key = _studentKey(normBranch, doc.id);
            await box.delete(key);
            continue;
          }
          if (docData == null) continue;
          // Transferred / merged away: this branch's copy moves to where the student is now.
          if (isMovedAwayDoc(docData, normBranch)) {
            await rehomeMovedAwayLocal(box, normBranch, doc.id, docData);
            continue;
          }
          final data = expandMediaFromCloud(docData);
          final rawDocBranch = (data['branchId'] ?? data['branch'] ?? '').toString().trim();
          final docBranch = rawDocBranch.isNotEmpty ? normalizeBranch(rawDocBranch) : normBranch;
          // A document naming another branch is cached under that branch only.
          final targetBranch = docBranch == 'all' ? normBranch : docBranch;
          final key = _studentKey(targetBranch, doc.id);
          final rawExisting = box.get(key);
          final merged = _resolveStudentConflict(
            local: rawExisting is Map ? rawExisting : null,
            remote: {...data, 'branchId': targetBranch},
          );
          studentUpdates[key] = _sanitize(merged);
          if (rawExisting is Map && (keepsExistingStatus(rawExisting, data) || keepsExistingPhoto(rawExisting, data))) {
            unawaited(_queueStatusFix(targetBranch, doc.id, Map<String, dynamic>.from(merged),
                status: keepsExistingStatus(rawExisting, data), photo: keepsExistingPhoto(rawExisting, data)));
          }
        }
        if (studentUpdates.isNotEmpty) {
          await box.putAll(studentUpdates);
          await box.flush();
        }
      } catch (e) {
        debugPrint('[MadrassaLocalStorage] Error in realtime students sync ($normBranch): $e');
      }
    }, onError: (e) {
      debugPrint('[MadrassaLocalStorage] Error on students snapshot listener ($normBranch): $e');
      _studentsSubscriptions.remove(normBranch);
      Timer(const Duration(seconds: 30), () => listenToStudentsRealtime(normBranch));
    });
  }

  // One listener per branch|date, a few at a time.
  static final Map<String, StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>> _logSubscriptions = {};
  static const int _maxLogListeners = 16;

  /// Subscribes to real-time changes in Firestore madrassa_daily_logs document
  /// for this branch and date so that when one teacher saves attendance or sabq,
  /// all other teachers on peer computers receive it immediately without a page reload.
  static void listenToLogsRealtime(String branchId, String dateKey) {
    if (Firebase.apps.isEmpty) return; // offline previews / tests
    final normBranch = normalizeBranch(branchId);
    if (normBranch.isEmpty || normBranch == 'unknown') return;
    if (normBranch != 'all' && normBranch != 'global' && !BranchScope.mayDownloadModule(normBranch)) return; // own branch only (2026-12-09)

    if (normBranch == 'all' || normBranch == 'global') {
      final branches = _getAllBranchIds().map(normalizeBranch).where((b) => b != 'all').toSet();
      for (final b in branches) {
        listenToLogsRealtime(b, dateKey);
      }
      return;
    }

    final subKey = '$normBranch|$dateKey';
    if (_logSubscriptions.containsKey(subKey)) return;
    while (_logSubscriptions.length >= _maxLogListeners) {
      final today = DateFormat('yyyy-MM-dd').format(DateTime.now());
      // Drop the oldest listener that isn't today's.
      final victim = _logSubscriptions.keys.firstWhere((k) => !k.endsWith('|$today'),
          orElse: () => _logSubscriptions.keys.first);
      _logSubscriptions.remove(victim)?.cancel();
    }

    _logSubscriptions[subKey] = FirebaseFirestore.instance
        .collection('branches')
        .doc(normBranch)
        .collection('madrassa_daily_logs')
        .doc(dateKey)
        .snapshots()
        .listen((snap) async {
      try {
        if (!snap.metadata.isFromCache) MadrassaCloudFreshness.recordSuccess(normBranch);
        if (!snap.exists || snap.data() == null) return;
        final cloudData = snap.data()!;
        final box = await LocalStorageService.ensureBoxOpen(logsBox);
        await _loadPendingFields();
        final key = _logKey(normBranch, dateKey);
        final toHeal = <MapEntry<String, Map<String, dynamic>>>[];
        final merged = _mergeRemoteLog(box.get(key), cloudData, toHeal: toHeal, logKey: key);
        await box.put(key, _sanitize(merged));
        await box.flush();
        _healLeaveDecisions(normBranch, dateKey, toHeal);
      } catch (e) {
        debugPrint('[MadrassaLocalStorage] Error in realtime daily logs sync: $e');
      }
    }, onError: (e) {
      debugPrint('[MadrassaLocalStorage] Error on daily logs snapshot listener: $e');
      MadrassaCloudFreshness.recordFailure(normBranch, e);
      _logSubscriptions.remove(subKey);
      Timer(const Duration(seconds: 30), () => listenToLogsRealtime(normBranch, dateKey));
    });
  }

  static List<String> _getAllBranchIds() {
    // Own branch only (user, 2026-12-09): 'all' means every branch for HQ accounts only.
    final home = BranchScope.homeBranch();
    if (home != null && !BranchScope.canAccessOtherBranches() && !BranchScope.isGuardianAccount()) {
      return [normalizeBranch(home)];
    }
    const defaultCoreBranches = ['gujrat', 'karachi', 'saddar', 'haji', 'sialkot', 'rawalpindi', 'jalalpurjattan'];
    final list = LocalStorageService.getLocalBranchesList();
    final ids = list
        .map((b) => normalizeBranch(b['id']?.toString() ?? ''))
        .where((s) => s.isNotEmpty && s != 'all' && s != 'global' && s != 'unknown')
        .toSet();
    ids.addAll(defaultCoreBranches);
    return ids.toList();
  }

  /// Scans syncBox and deadLetterQueueBox for any oversized or stuck Madrassa or School student records,
  /// purges corrupt/nameless phantom stubs, compacts media payloads on valid records,
  /// resets their retry state, unparks them, and moves them back to the active queue.
  static Future<int> healPoisonedMadrassaSyncQueue() async {
    int healed = 0;
    try {
      bool isCorruptStudentAction(Map act) {
        final data = act['data'] is Map ? act['data'] as Map : null;
        final sid = (act['studentId'] ?? data?['studentId'] ?? data?['id'] ?? act['entityId'] ?? act['docId'])?.toString().trim();
        final name = (data?['name'] ?? data?['studentName'])?.toString().trim();
        if (sid == null || sid.isEmpty) return true;
        if (sid.contains('config__current') || sid.contains('__config__')) return true;
        if (sid.contains('__std__') && sid.split('__std__').length > 2) return true;
        if (name == null || name.isEmpty) return true;
        return false;
      }

      bool isStudentAction(Map act) {
        final t = (act['type'] ?? '').toString();
        final c = (act['collection'] ?? '').toString();
        return t == 'save_madrassa_student' ||
            t == 'save_madrassa_admission' ||
            t == 'save_school_student' ||
            t == 'save_school_admission' ||
            c.contains('madrassa_students') ||
            c.contains('school_students');
      }

      if (Hive.isBoxOpen(LocalStorageService.deadLetterQueueBox)) {
        final dlq = Hive.box(LocalStorageService.deadLetterQueueBox);
        final syncBox = Hive.isBoxOpen(LocalStorageService.syncBox)
            ? Hive.box(LocalStorageService.syncBox)
            : await LocalStorageService.openBoxSafe(LocalStorageService.syncBox);

        for (final k in dlq.keys.toList()) {
          await Future<void>.delayed(Duration.zero);
          final val = dlq.get(k);
          if (val is Map && isStudentAction(val)) {
            final act = Map<String, dynamic>.from(val);
            if (isCorruptStudentAction(act)) {
              await dlq.delete(k);
              continue;
            }
            if (act['data'] is Map) {
              final isSchool = (act['type'] == 'save_school_student') ||
                  (act['collection']?.toString().contains('school_students') == true);
              if (isSchool) {
                act['data'] = SchoolLocalStorage.compactMediaForCloud(Map<String, dynamic>.from(act['data'] as Map));
                act['type'] = 'save_school_student';
              } else {
                act['data'] = compactMediaForCloud(Map<String, dynamic>.from(act['data'] as Map));
                act['type'] = 'save_madrassa_student';
              }
            }
            act['attempts'] = 0;
            act.remove('lastError');
            act.remove('nextRetryAt');
            act.remove('parked');
            act.remove('autoRevivals');
            await syncBox.put(k, act);
            await dlq.delete(k);
            healed++;
          }
        }
      }

      if (Hive.isBoxOpen(LocalStorageService.syncBox)) {
        final syncBox = Hive.box(LocalStorageService.syncBox);
        for (final k in syncBox.keys.toList()) {
          final val = syncBox.get(k);
          if (val is Map && isStudentAction(val)) {
            await Future<void>.delayed(Duration.zero);
            final act = Map<String, dynamic>.from(val);
            if (isCorruptStudentAction(act)) {
              await syncBox.delete(k);
              continue;
            }
            if (act['data'] is Map) {
              final isSchool = (act['type'] == 'save_school_student') ||
                  (act['collection']?.toString().contains('school_students') == true);
              if (isSchool) {
                act['data'] = SchoolLocalStorage.compactMediaForCloud(Map<String, dynamic>.from(act['data'] as Map));
                act['type'] = 'save_school_student';
              } else {
                act['data'] = compactMediaForCloud(Map<String, dynamic>.from(act['data'] as Map));
                act['type'] = 'save_madrassa_student';
              }
              if ((act['attempts'] as int? ?? 0) > 0 || act['parked'] == true || act['nextRetryAt'] != null) {
                act['attempts'] = 0;
                act.remove('parked');
                act.remove('autoRevivals');
                act.remove('nextRetryAt');
                act.remove('lastError');
                await syncBox.put(k, act);
                healed++;
              }
            }
          }
        }
      }
      if (healed > 0) {
        unawaited(SyncService().triggerUpload(urgent: true));
      }
    } catch (e) {
      debugPrint('[MadrassaLocalStorage] healPoisonedMadrassaSyncQueue notice: $e');
    }
    return healed;
  }

  /// Student saves still waiting in this PC's upload queue (including ones parked as failed).
  static int pendingStudentUploads() {
    var n = 0;
    for (final boxName in [LocalStorageService.syncBox, LocalStorageService.deadLetterQueueBox]) {
      if (!Hive.isBoxOpen(boxName)) continue;
      for (final v in Hive.box(boxName).values) {
        if (v is Map && (v['type'] == 'save_madrassa_student' || v['type'] == 'save_madrassa_admission')) n++;
      }
    }
    return n;
  }

  static final Map<String, Future<bool>> _inFlightStudentDownloads = {};

  /// Downloads a branch's students into Hive. Returns false when the cloud could not be read.
  static Future<bool> downloadStudents(String branchId, {bool force = false}) async {
    final normBranch = normalizeBranch(branchId);
    if (normBranch.isEmpty || normBranch == 'unknown') return false;
    if (normBranch != 'all' && normBranch != 'global' && !BranchScope.mayDownloadModule(normBranch)) return false; // own branch only (2026-12-09)

    final inFlight = _inFlightStudentDownloads[normBranch];
    if (inFlight != null && !force) return inFlight;

    final future = _doDownloadStudents(normBranch, force: force);
    _inFlightStudentDownloads[normBranch] = future;
    try {
      return await future;
    } finally {
      if (identical(_inFlightStudentDownloads[normBranch], future)) {
        _inFlightStudentDownloads.remove(normBranch);
      }
    }
  }

  static Future<bool> _doDownloadStudents(String normBranch, {bool force = false}) async {
    try {
      // Ensure local records are healed and cross-enrolled duplicates cleaned across branches
      await repairMissingStudentsFromLocalData(force: force);
      if (force || !_healedPoisonedQueueThisSession) {
        _healedPoisonedQueueThisSession = true;
        await healPoisonedMadrassaSyncQueue();
      }

      if (normBranch == 'all' || normBranch == 'global') {
        final branches = _getAllBranchIds().map(normalizeBranch).where((b) => b != 'all').toSet();
        final results = await Future.wait(branches.map((b) => downloadStudents(b, force: force)));
        return results.every((ok) => ok);
      }

      // Read budget: the live listener (listenToStudentsRealtime) already keeps this
      // PC's copy current, so the full re-read runs at most every 6 hours (or on a
      // manual sync, or when this PC has no students for the branch yet).
      if (!force && !_fetchDue('students|$normBranch', const Duration(hours: 6))) {
        final prefix = '${normBranch}__std__';
        final hasLocal = Hive.isBoxOpen(studentsBox) && Hive.box(studentsBox).keys.any((k) => k.toString().startsWith(prefix));
        if (hasLocal) return true;
      }

      // 4 s was too short for a cold Windows Firestore client or a slow mobile link; the
      // download silently gave up and the screen still said "Sync completed".
      final timeout = Duration(seconds: force ? 30 : 15);
      Future<QuerySnapshot<Map<String, dynamic>>?> fetch(String b) async {
        try {
          return await FirebaseFirestore.instance
              .collection('branches')
              .doc(b)
              .collection('madrassa_students')
              .get()
              .timeout(timeout, onTimeout: () => throw TimeoutException('downloadStudents timeout'));
        } catch (e) {
          debugPrint('[MadrassaLocalStorage] Error fetching students from branches/$b: $e');
          return null;
        }
      }

      final snap = await fetch(normBranch);
      if (snap == null) return false;
      final legacy = <String, QuerySnapshot<Map<String, dynamic>>>{};
      for (final b in legacyBranchIds(normBranch)) {
        final s = await fetch(b);
        if (s != null && s.docs.isNotEmpty) legacy[b] = s;
      }

      final box = await LocalStorageService.ensureBoxOpen(studentsBox);
      final Map<String, dynamic> studentUpdates = {};

      // Cloud documents are only read here. Documents whose branchId names another branch used
      // to be deleted from this branch's collection; with branch aliases (grt vs gujrat) that
      // deleted real students. They are now just cached under the branch they name.
      final movedAway = <String, Map<String, dynamic>>{};
      void cacheDoc(String id, Map<String, dynamic> data) {
        // Transferred / merged away (Step E.4 / B.3): never cached under this branch again.
        if (isMovedAwayDoc(data, normBranch)) {
          movedAway[id] = data;
          return;
        }
        final rawDocBranch = (data['branchId'] ?? data['branch'] ?? '').toString().trim();
        final docBranch = rawDocBranch.isNotEmpty ? normalizeBranch(rawDocBranch) : normBranch;
        final targetBranch = docBranch == 'all' ? normBranch : docBranch;
        final key = _studentKey(targetBranch, id);
        final rawExisting = studentUpdates[key] ?? box.get(key);
        final merged = _resolveStudentConflict(
          local: rawExisting is Map ? rawExisting : null,
          remote: {...expandMediaFromCloud(data), 'branchId': targetBranch},
        );
        studentUpdates[key] = _sanitize(merged);
        if (rawExisting is Map && (keepsExistingStatus(rawExisting, data) || keepsExistingPhoto(rawExisting, data))) {
          unawaited(_queueStatusFix(targetBranch, id, Map<String, dynamic>.from(merged),
              status: keepsExistingStatus(rawExisting, data), photo: keepsExistingPhoto(rawExisting, data)));
        }
      }

      // Ids with a full record in the canonical folder. A status-only stub (an offboard written
      // to the canonical path while the student itself sat under the alias) doesn't count.
      final canonicalIds = <String>{};
      final canonicalStubs = <String, Map<String, dynamic>>{};
      for (final doc in snap.docs) {
        if ((doc.data()['name'] ?? '').toString().trim().isNotEmpty) {
          canonicalIds.add(doc.id);
        } else {
          canonicalStubs[doc.id] = doc.data();
        }
        cacheDoc(doc.id, doc.data());
      }

      // Students saved under an old alias (branches/grt) before normalizeBranch folded it:
      // cache them and upload them once to the canonical branch, so HQ and web see them.
      var migrated = 0;
      for (final entry in legacy.entries) {
        for (final doc in entry.value.docs) {
          if (canonicalIds.contains(doc.id)) continue;
          // A newer status stub (e.g. offboarded) in the canonical folder wins over the old copy.
          final full = {...doc.data(), ...?canonicalStubs[doc.id]};
          if (isMovedAwayDoc(full, normBranch)) continue;
          cacheDoc(doc.id, full);
          canonicalIds.add(doc.id);
          final data = Map<String, dynamic>.from(_sanitize({...full, 'id': doc.id, 'branchId': normBranch}));
          await LocalStorageService.enqueueSync({
            'type': 'save_madrassa_student',
            'branchId': normBranch,
            'studentId': doc.id,
            'entityId': doc.id,
            'data': data,
            'localBox': LocalStorageService.madrassaStudentsBox,
            'localKey': _studentKey(normBranch, doc.id),
          });
          migrated++;
        }
      }

      if (studentUpdates.isNotEmpty) {
        await box.putAll(studentUpdates);
        await box.flush();
      }
      for (final e in movedAway.entries) {
        await rehomeMovedAwayLocal(box, normBranch, e.key, e.value);
      }
      if (migrated > 0) unawaited(SyncService().triggerUpload(urgent: true));
      _markFetched('students|$normBranch');
      debugPrint('[MadrassaLocalStorage] Downloaded ${snap.docs.length} madrassa students for $normBranch'
          '${migrated > 0 ? ' (+$migrated from ${legacy.keys.join('/')}, queued to $normBranch)' : ''}');
      return true;
    } catch (e) {
      debugPrint('[MadrassaLocalStorage] Error in downloadStudents: $e');
      return false;
    }
  }

  static List<Map<String, dynamic>> getStudentsForGuardian(String branchId, List<String> studentIds) {
    if (!Hive.isBoxOpen(studentsBox)) return const [];
    final List<Map<String, dynamic>> result = [];
    for (final id in studentIds) {
      final data = getStudentCached(branchId, id);
      if (data != null) {
        final m = Map<String, dynamic>.from(data);
        m['id'] = id;
        result.add(m);
      }
    }
    return result;
  }

  static Future<void> downloadStudentsForGuardian(String branchId, List<String> studentIds) async {
    if (studentIds.isEmpty) return;
    try {
      final normBranch = normalizeBranch(branchId);
      final box = await LocalStorageService.ensureBoxOpen(studentsBox);
      final Map<String, dynamic> updates = {};
      for (final id in studentIds) {
        DocumentSnapshot<Map<String, dynamic>>? doc;
        try {
          doc = await FirebaseFirestore.instance
              .collection('branches')
              .doc(normBranch)
              .collection('madrassa_students')
              .doc(id)
              .get()
              .timeout(const Duration(seconds: 4));
        } catch (e, st) { logQuiet(e, st, 'madrassa_local_storage#4'); }

        // Fallback: check alternate branch (e.g. karachi if gujrat, or gujrat if karachi)
        if (doc == null || !doc.exists) {
          final candidateBranches = normBranch == 'gujrat' 
              ? const ['karachi', 'saddar', 'jalalpurjattan']
              : const ['gujrat', 'saddar', 'jalalpurjattan'];
          for (final altBranch in candidateBranches) {
            try {
              final altDoc = await FirebaseFirestore.instance
                  .collection('branches')
                  .doc(altBranch)
                  .collection('madrassa_students')
                  .doc(id)
                  .get()
                  .timeout(const Duration(seconds: 3));
              if (altDoc.exists && altDoc.data() != null) {
                doc = altDoc;
                break;
              }
            } catch (e, st) { logQuiet(e, st, 'madrassa_local_storage#5'); }
          }
        }

        // Transferred away: read the copy in the branch the student moved to.
        final movedTo = (doc?.data()?['transferredTo'] ?? '').toString().trim();
        if (doc != null && doc.exists && movedTo.isNotEmpty && normalizeBranch(movedTo) != normBranch) {
          try {
            final moved = await FirebaseFirestore.instance
                .collection('branches')
                .doc(normalizeBranch(movedTo))
                .collection('madrassa_students')
                .doc(id)
                .get()
                .timeout(const Duration(seconds: 4));
            doc = moved.exists ? moved : null;
          } catch (_) {
            doc = null;
          }
        }
        if (doc != null && doc.exists && doc.data() != null && (doc.data()!['mergedInto'] ?? '').toString().trim().isNotEmpty) {
          doc = null;
        }

        if (doc != null && doc.exists && doc.data() != null) {
          final data = doc.data()!;
          final effectiveStudentBranch = (data['branchId'] ?? normBranch).toString().toLowerCase().trim();
          final key = _studentKey(effectiveStudentBranch, doc.id);
          final rawExisting = box.get(key);
          final merged = _resolveStudentConflict(
            local: rawExisting is Map ? rawExisting : null,
            remote: data,
          );
          updates[key] = _sanitize(merged);
          // Also cache under query branch key if different to ensure fast retrieval
          if (effectiveStudentBranch != normBranch) {
            final altKey = _studentKey(normBranch, doc.id);
            updates[altKey] = _sanitize(merged);
          }
        }
      }
      if (updates.isNotEmpty) {
        await box.putAll(updates);
        await box.flush();
      }
      debugPrint('[MadrassaLocalStorage] Downloaded ${updates.length} scoped guardian students.');
    } catch (e) {
      debugPrint('[MadrassaLocalStorage] Error downloading scoped guardian students: $e');
    }
  }

  // ── Daily Logs Cache ───────────────────────────────────────────────────────

  static Map<String, dynamic>? getLogCached(String branchId, String dateKey) {
    if (!Hive.isBoxOpen(logsBox)) return null;
    final box = _getLogsBox();
    final normBranch = normalizeBranch(branchId);
    final isGlobal = normBranch == 'all' || normBranch == 'global' || normBranch == 'main';

    final merged = <String, dynamic>{};
    bool foundAny = false;

    if (isGlobal) {
      for (final k in box.keys) {
        final keyStr = k.toString();
        if (keyStr.endsWith('__log__$dateKey') || keyStr.endsWith('_$dateKey') || keyStr == dateKey) {
          final raw = box.get(k);
          if (raw is Map) {
            foundAny = true;
            merged.addAll(Map<String, dynamic>.from(raw));
          }
        }
      }
      return foundAny ? merged : null;
    }

    // 1. Primary normalized key (e.g. karachi__log__2026-10-07)
    final primaryKey = _logKey(normBranch, dateKey);
    final primaryRaw = box.get(primaryKey);
    if (primaryRaw is Map) {
      foundAny = true;
      merged.addAll(Map<String, dynamic>.from(primaryRaw));
    }

    // 2. Also merge matching family aliases & 'all' keys for this date so all teachers share logs
    for (final k in box.keys) {
      final keyStr = k.toString();
      if (!keyStr.endsWith('__log__$dateKey')) continue;
      if (keyStr == primaryKey) continue;
      final kPrefix = keyStr.split('__log__').first;
      final isFamily = normalizeBranch(kPrefix) == normBranch || kPrefix == 'all';
      if (isFamily) {
        final raw = box.get(k);
        if (raw is Map) {
          foundAny = true;
          // Primary takes precedence, only fill in missing keys
          for (final entry in raw.entries) {
            if (!merged.containsKey(entry.key.toString())) {
              merged[entry.key.toString()] = entry.value;
            }
          }
        }
      }
    }
    return foundAny ? merged : null;
  }

  static int getPresentStudentsCount(String branchId, String dateKey) {
    final log = getLogCached(branchId, dateKey);
    if (log == null || log.isEmpty) return 0;
    int present = 0;
    for (final val in log.values) {
      if (val is Map) {
        final att = (val['attendance'] ?? val['status'])?.toString().toLowerCase().trim();
        if (att == 'present' || att == 'p') {
          present++;
        }
      }
    }
    return present;
  }

  static int getPresentTeachersCount(String branchId, String dateKey) {
    if (!Hive.isBoxOpen(logsBox)) return 0;
    final b = branchId.toLowerCase().trim();
    final isAll = b == 'all' || b == 'global' || b.isEmpty;
    final normBranch = normalizeBranch(b);
    final box = _getLogsBox();
    int count = 0;
    final countedTeacherIds = <String>{};

    if (isAll) {
      final suffix = '__madrassa_tchlog__$dateKey';
      for (final k in box.keys) {
        if (k.toString().endsWith(suffix)) {
          final raw = box.get(k);
          if (raw is Map && raw['entries'] is Map) {
            (raw['entries'] as Map).forEach((tid, v) {
              final idStr = tid.toString();
              if (countedTeacherIds.contains(idStr)) return;
              if (v is Map) {
                final status = (v['status'] ?? v['attendance'])?.toString().toLowerCase().trim();
                if (status == 'present' || status == 'p') {
                  countedTeacherIds.add(idStr);
                  count++;
                }
              }
            });
          }
        }
      }
      return count;
    }

    final primaryKey = _teacherAttendanceKey(normBranch, dateKey);
    final rawPrimary = box.get(primaryKey);
    if (rawPrimary is Map && rawPrimary['entries'] is Map) {
      (rawPrimary['entries'] as Map).forEach((tid, v) {
        final idStr = tid.toString();
        if (countedTeacherIds.contains(idStr)) return;
        if (v is Map) {
          final status = (v['status'] ?? v['attendance'])?.toString().toLowerCase().trim();
          if (status == 'present' || status == 'p') {
            countedTeacherIds.add(idStr);
            count++;
          }
        }
      });
    }

    final suffix = '__madrassa_tchlog__$dateKey';
    for (final k in box.keys) {
      final keyStr = k.toString();
      if (!keyStr.endsWith(suffix) || keyStr == primaryKey) continue;
      final kPrefix = keyStr.split('__madrassa_tchlog__').first;
      if (normalizeBranch(kPrefix) == normBranch || kPrefix == 'all') {
        final raw = box.get(k);
        if (raw is Map && raw['entries'] is Map) {
          (raw['entries'] as Map).forEach((tid, v) {
            final idStr = tid.toString();
            if (countedTeacherIds.contains(idStr)) return;
            if (v is Map) {
              final status = (v['status'] ?? v['attendance'])?.toString().toLowerCase().trim();
              if (status == 'present' || status == 'p') {
                countedTeacherIds.add(idStr);
                count++;
              }
            }
          });
        }
      }
    }
    return count;
  }

  static Map<String, dynamic>? getDailyLogCached(String branchId, String dateKey) =>
      getLogCached(branchId, dateKey);

  /// Stores a fee record received from another PC (LAN), as it is. The PC that took the
  /// payment uploads it; re-saving it here re-queued and re-broadcast it on every peer and,
  /// on a peer without the record, replaced the payment method with 'Cash' and blanked the
  /// receipt. An older copy never replaces a newer one.
  static Future<void> cacheFeePayment(String branchId, Map<String, dynamic> data) async {
    final studentId = (data['studentId'] ?? '').toString().trim();
    final year = (data['year'] as num?)?.toInt();
    final month = (data['month'] as num?)?.toInt();
    if (studentId.isEmpty || year == null || month == null) return;
    final key = _feeKey(branchId.toLowerCase().trim(), year, month, studentId);
    final box = await LocalStorageService.ensureBoxOpen(feesBox);
    final existing = box.get(key);
    if (existing is Map) {
      final mine = _parseTimestamp(existing['lastUpdatedAt'] ?? existing['markedAt']);
      final theirs = _parseTimestamp(data['lastUpdatedAt'] ?? data['markedAt']);
      if (mine != null && theirs != null && theirs.isBefore(mine)) return;
    }
    await box.put(key, _sanitize({
      if (existing is Map) ...Map<String, dynamic>.from(existing),
      ...data,
    }));
    await box.flush();
  }

  /// Merges a day log that came from the cloud or a LAN peer into the local
  /// copy. The sender's sync flags (often `pendingSync:true`, since they are
  /// stored inside the day map and uploaded with it) must not be adopted, or
  /// every PC's backfill re-uploads the day on every sweep. The day is
  /// already in the cloud (or its originator uploads it), so it is marked
  /// synced here — unless this PC has its own unsynced edits for that day.
  // ── Unsent fields per day ──────────────────────────────────────────────────
  // Which fields of which student this PC changed and has not uploaded yet
  // (log key → student id → field names). While a day is unsent, a copy that
  // arrives from a LAN peer or the cloud still updates every OTHER field.
  // Before this, the whole local entry won: an older Sabak/Sabqi/Manzil on
  // this PC hid what another PC had just entered, and was later uploaded over it.
  static const String _pendingFieldsBox = 'madrassa_log_pending_fields';
  static final Map<String, Map<String, Set<String>>> _pendingFields = {};
  static bool _pendingFieldsLoaded = false;

  static Future<void> _loadPendingFields() async {
    if (_pendingFieldsLoaded) return;
    _pendingFieldsLoaded = true;
    try {
      final box = await LocalStorageService.ensureBoxOpen(_pendingFieldsBox);
      for (final k in box.keys) {
        final raw = box.get(k);
        if (raw is! Map) continue;
        _pendingFields[k.toString()] = {
          for (final e in raw.entries)
            if (e.value is List) e.key.toString(): {for (final f in e.value as List) f.toString()},
        };
      }
    } catch (e) {
      debugPrint('[MadrassaLocalStorage] pending fields load note: $e');
    }
  }

  static Future<void> _savePendingFields(String logKey) async {
    try {
      final box = await LocalStorageService.ensureBoxOpen(_pendingFieldsBox);
      final day = _pendingFields[logKey];
      if (day == null || day.isEmpty) {
        await box.delete(logKey);
      } else {
        await box.put(logKey, {for (final e in day.entries) e.key: e.value.toList()});
      }
    } catch (e) {
      debugPrint('[MadrassaLocalStorage] pending fields save note: $e');
    }
  }

  @visibleForTesting
  static void setPendingFieldsForTest(String logKey, Map<String, Set<String>>? fields) {
    _pendingFieldsLoaded = true;
    if (fields == null) {
      _pendingFields.remove(logKey);
    } else {
      _pendingFields[logKey] = fields;
    }
  }

  static Map<String, dynamic> _mergeRemoteLog(
    dynamic local,
    Map<String, dynamic> remote, {
    List<MapEntry<String, Map<String, dynamic>>>? toHeal,
    String? logKey,
  }) {
    final localMap = local is Map ? Map<String, dynamic>.from(local) : <String, dynamic>{};
    final localPending = localMap['pendingSync'] == true || localMap['syncStatus'] == 'pending';
    final dayPending = logKey == null ? null : _pendingFields[logKey];
    if (!localPending && dayPending != null) {
      // Everything this PC had for the day is uploaded: forget the old marks.
      _pendingFields.remove(logKey);
      unawaited(_savePendingFields(logKey!));
    }
    final merged = <String, dynamic>{...localMap, ...remote};
    // Per student, not whole entries blindly: a remote copy used to replace the student's
    // entry even while this PC's own edit was unsent, and a guardian's copy of a leave
    // request undid the teacher's decision (the request came back as "approve or deny").
    for (final e in remote.entries) {
      final l = localMap[e.key];
      if (e.value is! Map || l is! Map) continue;
      final kept = _mergeStudentEntry(
        Map<String, dynamic>.from(l),
        Map<String, dynamic>.from(e.value as Map),
        localPending: localPending,
        pendingFields: localPending && dayPending != null ? dayPending[e.key] : null,
      );
      merged[e.key] = kept.entry;
      if (kept.reupload) {
        toHeal?.add(MapEntry(e.key, kept.entry));
      }
    }
    const flags = ['syncStatus', 'pendingSync', 'synced', 'lastSyncedAt'];
    if (localPending) {
      for (final f in flags) {
        if (localMap.containsKey(f)) {
          merged[f] = localMap[f];
        } else {
          merged.remove(f);
        }
      }
    } else {
      // Keep lastSyncedAt at or past the newest peer edit timestamp so a PC with a
      // slightly slower clock does not mistake downloaded peer edits for unsent local edits
      // and re-upload the whole day on the next backfill sweep.
      DateTime syncedAt = DateTime.now().toUtc();
      for (final v in merged.values) {
        if (v is Map) {
          final t = _when(v['lastEditedAt']);
          if (t != null && t.isAfter(syncedAt)) syncedAt = t;
        }
      }
      merged['syncStatus'] = 'synced';
      merged['pendingSync'] = false;
      merged['synced'] = true;
      merged['lastSyncedAt'] = syncedAt.toIso8601String();
    }
    return merged;
  }

  static const _decidedLeave = {'approved', 'denied', 'declined', 'cancelled'};
  static const _leaveDecisionFields = [
    'attendance', 'leaveStatus', 'isParentRequested', 'leaveDecidedAt', 'leaveDecidedBy',
    'leaveDecidedFor', 'isLate', 'timing', 'arrivalTime', 'uniform',
  ];

  static DateTime? _when(dynamic v) {
    if (v == null) return null;
    if (v is DateTime) return v.toUtc();
    if (v is num) return DateTime.fromMillisecondsSinceEpoch(v.toInt(), isUtc: true);
    if (v is String) return DateTime.tryParse(v)?.toUtc();
    if (v is Map && v['_seconds'] is num) {
      return DateTime.fromMillisecondsSinceEpoch((v['_seconds'] as num).toInt() * 1000, isUtc: true);
    }
    try {
      final d = (v as dynamic).toDate();
      if (d is DateTime) return d.toUtc();
    } catch (e, st) { logQuiet(e, st, 'madrassa_local_storage#6'); }
    final parsed = DateTime.tryParse(v.toString());
    return parsed?.toUtc();
  }

  static String _normLeaveStatus(dynamic v) => (v ?? '').toString().toLowerCase().trim();

  /// A guardian's leave request still waiting (as the guardian's copy says).
  static bool _isPendingRequest(Map m) {
    final status = _normLeaveStatus(m['leaveStatus']);
    if (_decidedLeave.contains(status)) return false;
    return (m['isParentRequested'] == true || m['attendance'] == 'leave_requested') &&
        (status.isEmpty || status == 'pending');
  }

  /// Whether the teacher's decision in [decided] answers the request in [request]:
  /// 1. Exact/same-clock match against `leaveDecidedFor` (or `leaveRequestedAt`) — immune
  ///    to clock skew between a guardian's phone and a teacher's PC.
  /// 2. Legacy guardian copies without `leaveRequestedAt` (where Firestore `timestamp` may
  ///    be a late serverTimestamp on reconnect): same non-empty `leaveReason`, or `timestamp <= decidedAt`.
  /// 3. Fallback when `decided` lacks `leaveDecidedFor`: `requestedAt <= decidedAt`, or same
  ///    non-empty `leaveReason` within a 30-minute clock-skew window.
  static bool _decisionCoversRequest(Map decided, Map request) {
    final reqAtRaw = request['leaveRequestedAt'];
    final decidedForRaw = decided['leaveDecidedFor'] ?? decided['leaveRequestedAt'];
    final reasonA = (decided['leaveReason'] ?? '').toString().trim();
    final reasonB = (request['leaveReason'] ?? '').toString().trim();
    final sameReason = reasonA.isNotEmpty && reasonA == reasonB;

    if (reqAtRaw != null && decidedForRaw != null) {
      final reqStr = reqAtRaw.toString().trim();
      final decForStr = decidedForRaw.toString().trim();
      if (reqStr.isNotEmpty && reqStr == decForStr) return true;
      final reqDt = _when(reqAtRaw);
      final decForDt = _when(decidedForRaw);
      if (reqDt != null && decForDt != null) return !reqDt.isAfter(decForDt);
    }

    final decidedAt = _when(decided['leaveDecidedAt'] ?? decided['lastEditedAt']);
    if (reqAtRaw == null) {
      // Legacy guardian record (no leaveRequestedAt; Firestore timestamp may reflect late sync).
      if (sameReason) return true;
      final reqTs = _when(request['timestamp']);
      if (decidedAt != null && reqTs != null) return !reqTs.isAfter(decidedAt);
      return false;
    }

    final reqDt = _when(reqAtRaw);
    if (decidedAt != null && reqDt != null) {
      if (!reqDt.isAfter(decidedAt)) return true;
      if (sameReason && reqDt.difference(decidedAt) <= const Duration(minutes: 30)) {
        return true;
      }
      return false;
    }
    return sameReason;
  }

  // ── Leave audit trail (user, 2026-12-03) ─────────────────────────────────
  // Every leave request and every approve / decline is kept on the day's
  // student entry as `leaveHistory` (who, role, when, what), so a teacher can
  // see whom they allowed and whom they declined, even after a later change.
  // The list only grows; copies from other PCs are joined, never replaced.

  static String _leaveHistoryId(Map e) => '${e['action']}|${e['by']}|${e['at']}';

  /// Both lists joined, each entry once, oldest first.
  static List<Map<String, dynamic>> joinLeaveHistory(dynamic a, dynamic b) {
    final seen = <String>{};
    final out = <Map<String, dynamic>>[];
    for (final src in [a, b]) {
      if (src is! List) continue;
      for (final e in src) {
        if (e is! Map) continue;
        final m = Map<String, dynamic>.from(e);
        if (seen.add(_leaveHistoryId(m))) out.add(m);
      }
    }
    out.sort((x, y) => (x['at'] ?? '').toString().compareTo((y['at'] ?? '').toString()));
    return out;
  }

  /// The history entry this save adds, or null when nothing about the leave changed.
  static Map<String, dynamic>? leaveHistoryEntryFor(
    Map<String, dynamic> existing,
    Map<String, dynamic> incoming, {
    required String editorName,
    required String editorRole,
    required String nowIso,
  }) {
    if (!incoming.containsKey('leaveStatus') && incoming['attendance'] != 'leave_requested') return null;
    final before = _normLeaveStatus(existing['leaveStatus']);
    final after = _normLeaveStatus(incoming['leaveStatus']);
    if (_decidedLeave.contains(after)) {
      // Same decision re-sent (heal, LAN echo): not a new event.
      if (before == after) return null;
      return {
        'action': after == 'declined' ? 'denied' : after,
        'by': (incoming['leaveDecidedBy'] ?? editorName).toString(),
        'role': editorRole,
        'at': (incoming['leaveDecidedAt'] ?? nowIso).toString(),
        if (before.isNotEmpty) 'from': before,
      };
    }
    final requested = after == 'pending' &&
        (incoming['isParentRequested'] == true || incoming['attendance'] == 'leave_requested');
    if (requested && before != 'pending') {
      final reason = (incoming['leaveReason'] ?? '').toString().trim();
      return {
        'action': 'requested',
        'by': editorName,
        'role': editorRole,
        'at': (incoming['leaveRequestedAt'] ?? nowIso).toString(),
        if (reason.isNotEmpty) 'reason': reason,
      };
    }
    return null;
  }

  /// One student's entry: this PC's copy [local] against an incoming copy [remote].
  /// The leave history of both copies is always kept.
  static ({Map<String, dynamic> entry, bool reupload}) _mergeStudentEntry(
      Map<String, dynamic> local, Map<String, dynamic> remote,
      {required bool localPending, Set<String>? pendingFields}) {
    final r = _mergeStudentEntryCore(local, remote, localPending: localPending, pendingFields: pendingFields);
    if (local['leaveHistory'] is List || remote['leaveHistory'] is List) {
      r.entry['leaveHistory'] = joinLeaveHistory(local['leaveHistory'], remote['leaveHistory']);
    }
    return r;
  }

  static ({Map<String, dynamic> entry, bool reupload}) _mergeStudentEntryCore(
      Map<String, dynamic> local, Map<String, dynamic> remote,
      {required bool localPending, Set<String>? pendingFields}) {
    final localStatus = _normLeaveStatus(local['leaveStatus']);
    final remoteStatus = _normLeaveStatus(remote['leaveStatus']);

    // 1a. A decided leave (approved, denied, declined, or cancelled by marking present)
    //     is never undone by a late guardian copy of the same pending request.
    if (_decidedLeave.contains(localStatus) &&
        _isPendingRequest(remote) &&
        _decisionCoversRequest(local, remote)) {
      final kept = <String, dynamic>{...local, ...remote};
      for (final f in _leaveDecisionFields) {
        if (local.containsKey(f)) {
          kept[f] = local[f];
        } else {
          kept.remove(f);
        }
      }
      // The cloud holds the stale request: send the decision again so it is fixed there
      // (and on the guardian's phone).
      return (entry: kept, reupload: true);
    }

    // 1b. Symmetric: a remote teacher decision (approve/deny/cancel) always wins over a
    //     stale local pending request — even if the guardian's phone still has localPending
    //     (e.g. from an unsent reply or offline leave write). Non-leave unsent local fields
    //     (such as parentReplyText) are preserved.
    if (_decidedLeave.contains(remoteStatus) &&
        _isPendingRequest(local) &&
        _decisionCoversRequest(remote, local)) {
      final kept = localPending
          ? <String, dynamic>{...remote, ...local}
          : <String, dynamic>{...local, ...remote};
      for (final f in _leaveDecisionFields) {
        if (remote.containsKey(f)) {
          kept[f] = remote[f];
        } else {
          kept.remove(f);
        }
      }
      return (entry: kept, reupload: false);
    }

    // 2. This PC's unsent edit that is newer than the incoming copy wins on its fields,
    //    while keeping any untouched fields from the remote copy.
    if (localPending && pendingFields != null && pendingFields.isNotEmpty) {
      // Known unsent fields: only those stay local; the rest take the incoming copy
      // (e.g. a Sabqi entered on another PC while this PC marked attendance).
      final kept = <String, dynamic>{...local, ...remote};
      for (final f in pendingFields) {
        if (local.containsKey(f)) {
          kept[f] = local[f];
        } else {
          kept.remove(f);
        }
      }
      return (entry: kept, reupload: false);
    }
    if (localPending) {
      final lt = _when(local['lastEditedAt']);
      final rt = _when(remote['lastEditedAt']);
      if (lt != null && (rt == null || lt.isAfter(rt))) {
        return (entry: <String, dynamic>{...remote, ...local}, reupload: false);
      }
    }

    // 3. Default: apply incoming fields over local so partial LAN deltas (e.g. a parent
    //    reply only) never wipe unrelated local fields (attendance, sabakLines, etc.).
    return (entry: <String, dynamic>{...local, ...remote}, reupload: false);
  }

  static final Map<String, DateTime> _healedAt = {};

  @visibleForTesting
  static void resetHealedForTests() => _healedAt.clear();

  @visibleForTesting
  static Map<String, dynamic> mergeRemoteLogForTest(
    dynamic local,
    Map<String, dynamic> remote, {
    List<String>? healedStudents,
    String? logKey,
  }) {
    final toHeal = <MapEntry<String, Map<String, dynamic>>>[];
    final merged = _mergeRemoteLog(local, remote, toHeal: toHeal, logKey: logKey);
    healedStudents?.addAll(toHeal.map((e) => e.key));
    return merged;
  }

  /// Re-sends a teacher's leave decision that a late guardian copy overwrote in the cloud.
  /// Called AFTER the merged log has been written to Hive so the re-send cannot race with
  /// the caller's Hive put.
  static void _healLeaveDecisions(
    String branchId,
    String dateKey,
    List<MapEntry<String, Map<String, dynamic>>> toHeal,
  ) {
    if (toHeal.isEmpty) return;
    final now = DateTime.now();
    for (final item in toHeal) {
      final studentId = item.key;
      final entry = item.value;
      final mark = '$branchId|$dateKey|$studentId|${entry['leaveStatus']}|${entry['attendance']}';
      final prev = _healedAt[mark];
      if (prev != null && now.difference(prev) < const Duration(seconds: 30)) continue;
      _healedAt[mark] = now;
      final payload = <String, dynamic>{
        for (final f in _leaveDecisionFields)
          if (entry.containsKey(f)) f: entry[f],
      };
      unawaited(Future<void>(() async {
        try {
          await saveLogRecordLocal(
            branchId: branchId,
            dateKey: dateKey,
            logData: {studentId: payload},
            editorName: (entry['leaveDecidedBy'] ?? entry['lastEditedBy'] ?? 'Teacher').toString(),
            editorRole: 'teacher',
          );
        } catch (e) {
          debugPrint('[MadrassaLocalStorage] leave decision re-send failed: $e');
        }
      }));
    }
  }

  static Future<void> cacheDailyLog(String branchId, String dateKey, Map<String, dynamic> data) async {
    final normBranch = normalizeBranch(branchId);
    final key = _logKey(normBranch, dateKey);
    final box = await LocalStorageService.ensureBoxOpen(logsBox);
    await _loadPendingFields();
    final toHeal = <MapEntry<String, Map<String, dynamic>>>[];
    final merged = _mergeRemoteLog(box.get(key), data, toHeal: toHeal, logKey: key);
    await box.put(key, _sanitize(merged));
    await box.flush();
    _healLeaveDecisions(normBranch, dateKey, toHeal);
  }

  // This one watches Hive for changes. Emits whenever this date's logs change.
  static Stream<Map<String, dynamic>> streamLogCached(String branchId, String dateKey) {
    final normBranch = normalizeBranch(branchId);
    final isGlobal = normBranch == 'all' || normBranch == 'global' || normBranch == 'main';

    Stream<Map<String, dynamic>> source() async* {
      final box = await LocalStorageService.ensureBoxOpen(logsBox);
      yield getLogCached(normBranch, dateKey) ?? {};
      await for (final event in box.watch()) {
        final keyStr = event.key?.toString() ?? '';
        if (isGlobal || keyStr.endsWith('__log__$dateKey') || keyStr == dateKey) {
          yield getLogCached(normBranch, dateKey) ?? {};
        }
      }
    }
    return source().distinct((a, b) => _deepEq.equals(a, b));
  }

  /// True when a student's running counter really changes ([stored] → [incoming]); 106 and
  /// "106" are the same figure.
  static bool counterChanged(Object? stored, Object? incoming) {
    int? n(Object? v) => v is num ? v.toInt() : int.tryParse((v ?? '').toString().trim());
    final a = n(stored);
    final b = n(incoming);
    if (a == null || b == null) return stored?.toString() != incoming?.toString();
    return a != b;
  }

  static Future<void> saveLogRecordLocal({
    required String branchId,
    required String dateKey,
    required Map<String, dynamic> logData,
    required String editorName,
    required String editorRole,
  }) async {
    final normBranch = normalizeBranch(branchId);
    final effectiveBranch = (normBranch == 'all' || normBranch == 'global')
        ? ((branchId.toLowerCase().contains('karachi') || branchId.toLowerCase().contains('saddar')) ? 'karachi' : 'gujrat')
        : normBranch;

    final key = _logKey(effectiveBranch, dateKey);
    final box = await LocalStorageService.ensureBoxOpen(logsBox);
    await _loadPendingFields();

    // Get current cache log or start empty
    final stored = box.get(key);
    final wasPending = stored is Map && (stored['pendingSync'] == true || stored['syncStatus'] == 'pending');
    final existing = stored ?? getLogCached(effectiveBranch, dateKey) ?? {};
    final updated = Map<String, dynamic>.from(existing);

    // Merge changes locally while building a field-level delta for LAN/cloud so an
    // unrelated edit (e.g. a guardian sending a reply while offline/stale) never
    // re-uploads stale cached leaveStatus/attendance fields and undoes a teacher's decision.
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final studentDeltas = <String, Map<String, dynamic>>{};
    final studentWrites = <Future<void>>[];
    final counterUploads = <String, String>{}; // studentId -> the student's own branch
    logData.forEach((sId, data) {
      if (data is Map) {
        final existingStudentLog = updated[sId] is Map ? Map<String, dynamic>.from(updated[sId] as Map) : <String, dynamic>{};
        final incoming = Map<String, dynamic>.from(data);
        final incomingStatus = _normLeaveStatus(incoming['leaveStatus']);
        if (_decidedLeave.contains(incomingStatus)) {
          incoming['leaveDecidedAt'] ??= nowIso;
          incoming['leaveDecidedBy'] ??= editorName;
          final existingReqAt = existingStudentLog['leaveRequestedAt'] ?? existingStudentLog['timestamp'];
          if (incoming['leaveDecidedFor'] == null && existingReqAt != null) {
            incoming['leaveDecidedFor'] = existingReqAt;
          }
        } else if (incomingStatus == 'pending' &&
            (incoming['isParentRequested'] == true || incoming['attendance'] == 'leave_requested')) {
          incoming['leaveRequestedAt'] ??= nowIso;
        }
        final historyEntry = leaveHistoryEntryFor(existingStudentLog, incoming,
            editorName: editorName, editorRole: editorRole, nowIso: nowIso);
        if (historyEntry != null) {
          incoming['leaveHistory'] = joinLeaveHistory(
              joinLeaveHistory(existingStudentLog['leaveHistory'], incoming['leaveHistory']), [historyEntry]);
          final action = historyEntry['action'];
          if (action != 'requested') {
            final studentName = (getStudentCached(effectiveBranch, sId)?['name'] ?? '').toString();
            unawaited(MadrassaAuditService.logAction(
              branchId: effectiveBranch,
              editor: editorName,
              role: editorRole,
              type: action == 'approved' ? 'leave_approved' : 'leave_$action',
              message: 'Leave ${action == 'approved' ? 'approved' : action} for ${studentName.isEmpty ? sId : studentName} on $dateKey',
              studentId: sId.toString(),
              studentName: studentName.isEmpty ? null : studentName,
            ));
          }
        }
        incoming['lastEditedBy'] = editorName;
        incoming['lastEditedAt'] = nowIso;

        studentDeltas[sId] = _sanitize(incoming);
        updated[sId] = {
          ...existingStudentLog,
          ...incoming,
        };

        // Also update local cached student's currentLines if updated — only when the figure
        // really changed (Step E.5: never write a record that has not changed). The upload of
        // the counter goes through the queue only (below), to the student's OWN branch.
        if (data.containsKey('currentLines')) {
          final studentCache = getStudentCached(effectiveBranch, sId);
          if (studentCache != null && counterChanged(studentCache['currentLines'], data['currentLines'])) {
            studentCache['currentLines'] = data['currentLines'];
            counterUploads[sId] = ownBranchFor(effectiveBranch, sId.toString(), studentCache);
            studentWrites.add(cacheStudent(effectiveBranch, sId, studentCache));
          }
        }
      }
    });
    if (studentWrites.isNotEmpty) {
      await Future.wait(studentWrites);
    }

    // Remember exactly which fields are unsent, so a copy arriving from another
    // PC before the upload finishes only keeps these from this PC.
    if (!wasPending) _pendingFields.remove(key);
    final dayPending = _pendingFields.putIfAbsent(key, () => {});
    studentDeltas.forEach((sId, d) {
      dayPending.putIfAbsent(sId, () => <String>{}).addAll(
          d.keys.where((f) => f != 'lastEditedBy' && f != 'lastEditedAt'));
    });
    await _savePendingFields(key);

    final sanitized = _sanitize(updated);
    sanitized['syncStatus'] = 'pending';
    sanitized['pendingSync'] = true;
    sanitized['synced'] = false;
    await box.put(key, sanitized);
    await box.flush();

    // Only the fields edited now (plus the day's top-level scalar fields) go out.
    // Sending the full cached student entry carried stale cached leaveStatus/attendance
    // when a guardian sent a reply, reverting a teacher's approval/denial in Firestore.
    final delta = <String, dynamic>{
      for (final e in sanitized.entries)
        if (e.value is! Map) e.key: e.value,
      ...studentDeltas,
    };

    // Broadcast LAN event (Server and peers)
    try {
      final payload = RealtimeEvents.payload(
        type: RealtimeEvents.saveMadrassaDailyLog,
        data: {
          'branchId': effectiveBranch,
          'dateKey': dateKey,
          'logData': delta,
          'editorName': editorName,
          'editorRole': editorRole,
        },
        branchId: effectiveBranch,
      );
      RealtimeManager().sendMessage(payload);
    } catch (e) {
      debugPrint('[MadrassaLocalStorage] LAN broadcast error: $e');
    }

    // Always enqueue sync action for durable Firestore upload
    final syncEntityId = 'mlog_${effectiveBranch}_$dateKey';
    try {
      await LocalStorageService.enqueueSync({
        'type': 'save_madrassa_log',
        'entityId': syncEntityId,
        'branchId': effectiveBranch,
        'dateKey': dateKey,
        'data': delta,
        'localBox': LocalStorageService.madrassaLogsBox,
        'localKey': key,
        'forceUpload': true,
      });

      // Changed counters only, one queued upload each (the direct cloud write of the same
      // figure was removed: two writes per change, and under the SCREEN's branch it made
      // nameless stub documents for a student who lives in another branch).
      for (final entry in counterUploads.entries) {
        final sId = entry.key;
        final data = logData[sId];
        if (data is! Map) continue;
        await LocalStorageService.enqueueSync({
          'type': 'update_madrassa_student',
          'branchId': entry.value,
          'studentId': sId,
          'entityId': sId, // stable key: repeated edits coalesce instead of piling up
          'currentLines': data['currentLines'],
        });
      }
    } catch (e) {
      debugPrint('[MadrassaLocalStorage] enqueueSync error: $e');
    }

    // The save is complete here: the day is on this device and queued. The direct
    // cloud write runs in the background (user, 2026-12-03: "app or internet is slow
    // … data is not recorded"): Save used to wait for it — up to ~50 s on a bad
    // connection (sign-in check + 10 s write) — and teachers left the screen thinking
    // nothing had been saved.
    unawaited(_directUploadDay(
      key: key,
      effectiveBranch: effectiveBranch,
      dateKey: dateKey,
      delta: delta,
      studentDeltas: studentDeltas,
      logData: logData,
      sanitized: sanitized,
    ));
  }

  /// What is still unsent in a queued day upload after [uploaded] (one student's
  /// fields just written to the cloud) went out: only fields whose queued value is the
  /// one uploaded are removed. Before, the student's WHOLE queued entry was dropped
  /// when its edit time matched, so an earlier edit that had failed to upload (e.g.
  /// the uniform tick, merged into the same queue item) was lost for good, and the
  /// day was marked uploaded so the backfill never sent it either.
  static Map<String, dynamic>? remainingAfterUpload(Map<String, dynamic>? queued, Map<String, dynamic> uploaded) {
    if (queued == null) return null;
    final rest = <String, dynamic>{};
    queued.forEach((f, v) {
      if (f == 'lastEditedBy' || f == 'lastEditedAt') return;
      if (uploaded.containsKey(f) && _deepEq.equals(uploaded[f], v)) return;
      rest[f] = v;
    });
    if (rest.isEmpty) return null;
    rest['lastEditedBy'] = queued['lastEditedBy'];
    rest['lastEditedAt'] = queued['lastEditedAt'];
    return rest;
  }

  static Future<void> _directUploadDay({
    required String key,
    required String effectiveBranch,
    required String dateKey,
    required Map<String, dynamic> delta,
    required Map<String, Map<String, dynamic>> studentDeltas,
    required Map<String, dynamic> logData,
    required Map<String, dynamic> sanitized,
  }) async {
    final box = await LocalStorageService.ensureBoxOpen(logsBox);
    bool directUploaded = false;
    if (Firebase.apps.isNotEmpty) {
      try {
        final isOnline = NetworkHealthService().isStableOnline ||
            (!kIsWeb && (await Connectivity().checkConnectivity()).any((r) => r != ConnectivityResult.none));
        if (isOnline) {
          if (FirebaseAuth.instance.currentUser == null) {
            await FirebaseSessionGuard.ensureSession(reason: 'direct_write');
          }
          final cloudDelta = <String, dynamic>{
            for (final e in delta.entries)
              if (e.key != 'syncStatus' && e.key != 'pendingSync' && e.key != 'synced')
                e.key: LocalStorageService.sanitizeForCloudUpload(e.value),
            'lastModified': FieldValue.serverTimestamp(),
          };
          await FirebaseFirestore.instance
              .collection('branches')
              .doc(effectiveBranch)
              .collection('madrassa_daily_logs')
              .doc(dateKey)
              .set(cloudDelta, SetOptions(merge: true))
              .timeout(const Duration(seconds: 10));

          // The students' counters are NOT written here as well: they are queued once
          // (update_madrassa_student) — one upload path per change (Step E.5).

          directUploaded = true;

          // Remove what was just uploaded from the queued day upload — field by field,
          // so an earlier edit that failed to upload stays queued (see
          // remainingAfterUpload). Uploaded fields must leave the queue so a stale pending
          // leave request there cannot overwrite a teacher's later decision.
          Map<String, dynamic>? stillQueued;
          var queueStillHasDay = false;
          try {
            if (Hive.isBoxOpen(LocalStorageService.syncBox)) {
              final sBox = Hive.box(LocalStorageService.syncBox);
              final syncKey = 'sync_${effectiveBranch}_save_madrassa_log_$dateKey';
              final queued = sBox.get(syncKey);
              if (queued is Map && queued['data'] is Map) {
                final qData = Map<String, dynamic>.from(queued['data'] as Map);
                for (final entry in studentDeltas.entries) {
                  final qStudent = qData[entry.key];
                  if (qStudent is! Map) continue;
                  final rest = remainingAfterUpload(Map<String, dynamic>.from(qStudent), entry.value);
                  if (rest == null) {
                    qData.remove(entry.key);
                  } else {
                    qData[entry.key] = rest;
                  }
                }
                queueStillHasDay = qData.values.any((v) => v is Map);
                if (!queueStillHasDay) {
                  await sBox.delete(syncKey);
                } else {
                  stillQueued = qData;
                  final updatedQueued = Map<String, dynamic>.from(queued);
                  updatedQueued['data'] = qData;
                  await sBox.put(syncKey, _sanitize(updatedQueued));
                }
              }
            }
          } catch (e) {
            // Unknown queue state: keep the day marked unsent (the queue will send it).
            queueStillHasDay = true;
            debugPrint('[MadrassaLocalStorage] syncBox prune after direct upload note: $e');
          }

          // Unsent-field marks follow the queue: for the students just uploaded, only
          // fields still waiting in the queue stay marked.
          final uploadedDay = _pendingFields[key];
          if (uploadedDay != null) {
            for (final sId in studentDeltas.keys) {
              final still = stillQueued?[sId];
              if (still is Map) {
                uploadedDay[sId] = {
                  for (final f in still.keys)
                    if (f != 'lastEditedBy' && f != 'lastEditedAt') f.toString(),
                };
              } else {
                uploadedDay.remove(sId);
              }
            }
            if (uploadedDay.isEmpty) _pendingFields.remove(key);
            unawaited(_savePendingFields(key));
          }

          // Flip the flags on the day AS IT IS NOW. Writing back the copy taken before
          // the upload undid anything merged in meanwhile (Firestore echoes the write
          // at once, with other PCs' Sabak/Sabqi/Manzil in it), so those vanished here.
          // The day stays "not uploaded" while anything for it is still queued.
          final current = box.get(key);
          final marked = current is Map ? Map<String, dynamic>.from(current) : sanitized;
          final newerLocalEdit = (_pendingFields[key]?.isNotEmpty ?? false) || queueStillHasDay;
          if (!newerLocalEdit) {
            marked['syncStatus'] = 'synced';
            marked['pendingSync'] = false;
            marked['synced'] = true;
            marked['lastSyncedAt'] = DateTime.now().toUtc().toIso8601String();
          }
          await box.put(key, marked);
          await box.flush();
        }
      } catch (e) {
        debugPrint('[MadrassaLocalStorage] Direct daily log upload deferred to sync queue: $e');
      }
    }

    if (!directUploaded) {
      unawaited(SyncService().triggerUpload(urgent: true));
    }
  }

  // ── Cloud read budget ──────────────────────────────────────────────────────
  // When each read was last done, kept on this PC (app_flags) so an app restart
  // does not read everything again. Only READS are skipped; every write still goes
  // out at once, and live listeners keep the open day current, so nothing is lost.
  // A manual sync passes `force` and always reads.
  static String _fetchKey(String what) => 'madrassa_fetched|$what';

  static DateTime? _lastFetched(String what) {
    try {
      if (!Hive.isBoxOpen('app_flags')) return null;
      final raw = Hive.box('app_flags').get(_fetchKey(what));
      return raw is String ? DateTime.tryParse(raw) : null;
    } catch (_) {
      return null;
    }
  }

  static void _markFetched(String what) {
    try {
      if (Hive.isBoxOpen('app_flags')) {
        Hive.box('app_flags').put(_fetchKey(what), DateTime.now().toIso8601String());
      }
    } catch (e, st) { logQuiet(e, st, 'madrassa_local_storage#7'); }
  }

  static bool _fetchDue(String what, Duration every) {
    final last = _lastFetched(what);
    return last == null || DateTime.now().difference(last) >= every;
  }

  /// A month's day logs can change until the end of the NEXT month (teachers may
  /// edit the previous month). Once read after that, it never changes again.
  static bool _monthLogsDue(String normBranch, int year, int month) {
    final what = 'logs|$normBranch|$year-$month';
    final last = _lastFetched(what);
    if (last == null) return true;
    final settled = DateTime(year, month + 2, 1);
    if (!last.isBefore(settled)) return false; // read after it could last change
    return DateTime.now().difference(last) >= const Duration(minutes: 30);
  }

  /// Whether this device should read [year]-[month] of [branchId] from the cloud again.
  static bool monthLogsDue(String branchId, int year, int month) =>
      _monthLogsDue(normalizeBranch(branchId), year, month);

  /// After a month read: only an answer from the cloud itself counts as read (and as
  /// "last updated"); the phone's own copy (offline) is noted as offline.
  static void noteMonthRead(String normBranch, int year, int month, {required bool fromCache}) {
    if (fromCache) {
      MadrassaCloudFreshness.recordProblem(normBranch, MadrassaCloudProblem.offline);
      return;
    }
    MadrassaCloudFreshness.recordSuccess(normBranch);
    _markFetched('logs|$normBranch|$year-$month');
  }

  static final Map<String, Future<void>> _inFlightLogDownloads = {};

  static Future<void> downloadLogsForMonth(String branchId, int year, int month, {bool force = false}) async {
    final normBranch = normalizeBranch(branchId);
    if (normBranch.isEmpty || normBranch == 'unknown') return;
    if (normBranch != 'all' && normBranch != 'global' && !BranchScope.mayDownloadModule(normBranch)) return; // own branch only (2026-12-09)
    if (!force &&
        normBranch != 'all' &&
        normBranch != 'global' &&
        !_monthLogsDue(normBranch, year, month) &&
        getLogsForMonthCached(normBranch, year, month).isNotEmpty) {
      return; // read recently enough (or the month is closed) — use the copy here
    }

    final inflightKey = '$normBranch|$year|$month';
    final existing = _inFlightLogDownloads[inflightKey];
    if (existing != null) return existing;

    final future = _doDownloadLogsForMonth(normBranch, year, month, force: force);
    _inFlightLogDownloads[inflightKey] = future;
    try {
      await future;
    } finally {
      if (identical(_inFlightLogDownloads[inflightKey], future)) {
        _inFlightLogDownloads.remove(inflightKey);
      }
    }
  }

  static Future<void> _doDownloadLogsForMonth(String normBranch, int year, int month, {bool force = false}) async {
    try {
      if (normBranch == 'all' || normBranch == 'global') {
        final branches = _getAllBranchIds().map(normalizeBranch).where((b) => b != 'all').toSet();
        await Future.wait(branches.map((b) => downloadLogsForMonth(b, year, month, force: force)));
        return;
      }

      final startStr = DateFormat('yyyy-MM-01').format(DateTime(year, month, 1));
      final endStr = DateFormat('yyyy-MM-dd').format(DateTime(year, month + 1, 0));

      final snap = await FirebaseFirestore.instance
          .collection('branches')
          .doc(normBranch)
          .collection('madrassa_daily_logs')
          .where(FieldPath.documentId, isGreaterThanOrEqualTo: startStr)
          .where(FieldPath.documentId, isLessThanOrEqualTo: endStr)
          .get()
          // 4 s was routinely too short on Windows (cold Firestore client); logs then only
          // arrived when someone happened to reopen the screen.
          .timeout(const Duration(seconds: 15), onTimeout: () => throw TimeoutException('downloadLogsForMonth timeout'));

      // With no connection the Firestore SDK answers from the phone's own old copy without an
      // error. That answer was marked "read" — for 30 minutes, and for good once the month is
      // settled — so a guardian phone that opened the portal offline never read that month
      // from the cloud again. Such an answer is still merged (it is not older than what this
      // device has), but it never counts as a read.
      final fromCache = snap.metadata.isFromCache;

      final box = await LocalStorageService.ensureBoxOpen(logsBox);
      await _loadPendingFields();
      final Map<String, dynamic> logUpdates = {};
      final Map<String, List<MapEntry<String, Map<String, dynamic>>>> pendingHeals = {};
      for (final doc in snap.docs) {
        final key = _logKey(normBranch, doc.id);

        // Merge cloud fields preserving local updates if local is newer (LWW conflict resolution)
        final existing = box.get(key) ?? logUpdates[key];
        final toHeal = <MapEntry<String, Map<String, dynamic>>>[];
        logUpdates[key] = _sanitize(_mergeRemoteLog(existing, doc.data(), toHeal: toHeal, logKey: key));
        if (toHeal.isNotEmpty) pendingHeals[doc.id] = toHeal;
      }
      if (logUpdates.isNotEmpty) {
        await box.putAll(logUpdates);
      }
      await box.flush();
      noteMonthRead(normBranch, year, month, fromCache: fromCache);
      pendingHeals.forEach((dateKey, items) => _healLeaveDecisions(normBranch, dateKey, items));
      debugPrint('[MadrassaLocalStorage] Downloaded ${snap.docs.length} daily log documents for $normBranch ($year-$month)${fromCache ? ' (device copy only, offline)' : ''}.');
    } catch (e) {
      MadrassaCloudFreshness.recordFailure(normBranch, e);
      debugPrint('[MadrassaLocalStorage] Error downloading daily logs: $e');
    }
  }

  static List<Map<String, dynamic>> getLogsForMonthCached(String branchId, int year, int month) {
    if (!Hive.isBoxOpen(logsBox)) return const [];
    final monthStr = '$year-${month.toString().padLeft(2, '0')}';
    final normBranch = normalizeBranch(branchId);
    final isGlobal = normBranch == 'all' || normBranch == 'global' || normBranch == 'main';
    final box = _getLogsBox();

    final mapByDate = <String, Map<String, dynamic>>{};
    for (final k in box.keys) {
      final keyStr = k.toString();
      if (!keyStr.contains('__log__$monthStr-')) continue;
      final kBranch = keyStr.split('__log__').first;
      final isMatch = isGlobal || normalizeBranch(kBranch) == normBranch || kBranch == 'all';
      if (isMatch) {
        final dateKey = keyStr.split('__log__').last;
        final raw = box.get(k);
        if (raw is Map) {
          final entry = mapByDate.putIfAbsent(dateKey, () => {'id': dateKey, 'dateKey': dateKey});
          entry.addAll(Map<String, dynamic>.from(raw));
        }
      }
    }
    final list = mapByDate.values.toList();
    list.sort((a, b) => a['dateKey'].toString().compareTo(b['dateKey'].toString()));
    return list;
  }

  static List<Map<String, dynamic>> getAllLogsCached(String branchId) {
    if (!Hive.isBoxOpen(logsBox)) return const [];
    final normBranch = normalizeBranch(branchId);
    final isGlobal = normBranch == 'all' || normBranch == 'global' || normBranch == 'main';
    final box = _getLogsBox();

    final mapByDate = <String, Map<String, dynamic>>{};
    for (final k in box.keys) {
      final keyStr = k.toString();
      if (!keyStr.contains('__log__')) continue;
      final kBranch = keyStr.split('__log__').first;
      final isMatch = isGlobal || normalizeBranch(kBranch) == normBranch || kBranch == 'all';
      if (isMatch) {
        final dateKey = keyStr.split('__log__').last;
        final raw = box.get(k);
        if (raw is Map) {
          final entry = mapByDate.putIfAbsent(dateKey, () => {'id': dateKey, 'dateKey': dateKey});
          entry.addAll(Map<String, dynamic>.from(raw));
        }
      }
    }
    final list = mapByDate.values.toList();
    list.sort((a, b) => a['dateKey'].toString().compareTo(b['dateKey'].toString()));
    return list;
  }

  /// Caching pass (user, 2026-12-04; madrassa caching allowed): it used to re-read and
  /// deep-compare the whole month on EVERY change anywhere in the logs box (other months,
  /// other branches, each entry of a month download), which froze the guardian portal.
  /// Now only changes to this month's keys count, and a burst is read once
  /// ([monthLogsSettle] after the last change). Same rows, same order as before.
  static const Duration monthLogsSettle = Duration(milliseconds: 300);

  /// True when a logs-box key belongs to [monthStr] ("2026-12").
  @visibleForTesting
  static bool isMonthLogKey(Object? key, String monthStr) =>
      key != null && key.toString().contains('__log__$monthStr-');

  static Stream<List<Map<String, dynamic>>> streamLogsForMonthCached(String branchId, int year, int month) {
    final monthStr = '$year-${month.toString().padLeft(2, '0')}';
    late StreamController<List<Map<String, dynamic>>> ctrl;
    StreamSubscription? sub;
    Timer? settle;
    ctrl = StreamController<List<Map<String, dynamic>>>(
      onListen: () async {
        final box = await LocalStorageService.ensureBoxOpen(logsBox);
        if (ctrl.isClosed) return;
        ctrl.add(getLogsForMonthCached(branchId, year, month));
        sub = box.watch().where((e) => isMonthLogKey(e.key, monthStr)).listen((_) {
          settle?.cancel();
          settle = Timer(monthLogsSettle, () {
            if (!ctrl.isClosed) ctrl.add(getLogsForMonthCached(branchId, year, month));
          });
        });
      },
      onCancel: () async {
        settle?.cancel();
        await sub?.cancel();
      },
    );
    return ctrl.stream.distinct((a, b) => _deepEq.equals(a, b));
  }


  // ── Holidays Cache ─────────────────────────────────────────────────────────

  static List<Map<String, dynamic>> getHolidaysCached(String branchId) {
    if (!Hive.isBoxOpen(holidaysBox)) return const [];
    // Keys are always written with the folded branch ([_holidayKey]).
    final prefix = '${normalizeBranch(branchId)}__hol__';
    final box = _getHolidaysBox();
    return box.keys
        .where((k) => k.toString().startsWith(prefix))
        .map((k) {
          final raw = box.get(k);
          if (raw == null) return null;
          final m = Map<String, dynamic>.from(raw as Map);
          m['id'] = k.toString().split('__hol__').last;
          return m;
        })
        .whereType<Map<String, dynamic>>()
        .toList();
  }

  static Stream<List<Map<String, dynamic>>> streamHolidaysCached(String branchId) {
    Stream<List<Map<String, dynamic>>> source() async* {
      final box = await LocalStorageService.ensureBoxOpen(holidaysBox);
      yield getHolidaysCached(branchId);
      await for (final _ in box.watch()) {
        yield getHolidaysCached(branchId);
      }
    }
    return source().distinct((a, b) => _deepEq.equals(a, b));
  }

  static Future<void> saveHolidayLocalAndSync({
    required String branchId,
    required String name,
    required DateTime date,
  }) async {
    final effectiveBranchId = branchId.toLowerCase().trim();
    final dateKey = DateFormat('yyyy-MM-dd').format(date);
    final key = _holidayKey(effectiveBranchId, dateKey);
    final box = await LocalStorageService.ensureBoxOpen(holidaysBox);
    final data = {
      'id': dateKey,
      'name': name,
      'date': date.toIso8601String(),
      'branchId': effectiveBranchId,
      'lastUpdatedAt': DateTime.now().toIso8601String(),
    };
    await box.put(key, _sanitize(data));
    await box.flush();

    // Broadcast LAN
    try {
      final payload = RealtimeEvents.payload(
        type: 'save_madrassa_holiday',
        data: data,
        branchId: effectiveBranchId,
      );
      RealtimeManager().sendMessage(payload);
    } catch (e) {
      debugPrint('[MadrassaLocalStorage] LAN broadcast error: $e');
    }

    // Always enqueue sync action
    try {
      await LocalStorageService.enqueueSync({
        'type': 'save_madrassa_holiday',
        'branchId': effectiveBranchId,
        'id': dateKey,
        'data': data,
      });
      unawaited(SyncService().triggerUpload(urgent: true));
    } catch (e) {
      debugPrint('[MadrassaLocalStorage] enqueueSync error: $e');
    }
  }

  static Future<void> deleteHolidayLocalAndSync({
    required String branchId,
    required String holidayId,
  }) async {
    final effectiveBranchId = branchId.toLowerCase().trim();
    final key = _holidayKey(effectiveBranchId, holidayId);
    final box = await LocalStorageService.ensureBoxOpen(holidaysBox);
    await box.delete(key);
    await box.flush();

    // Broadcast LAN
    try {
      final payload = RealtimeEvents.payload(
        type: 'delete_madrassa_holiday',
        data: {'id': holidayId, 'branchId': effectiveBranchId},
        branchId: effectiveBranchId,
      );
      RealtimeManager().sendMessage(payload);
    } catch (e) {
      debugPrint('[MadrassaLocalStorage] LAN broadcast error: $e');
    }

    try {
      await LocalStorageService.enqueueSync({
        'type': 'delete_madrassa_holiday',
        'branchId': effectiveBranchId,
        'id': holidayId,
      });
      unawaited(SyncService().triggerUpload(urgent: true));
    } catch (e) {
      debugPrint('[MadrassaLocalStorage] enqueueSync error: $e');
    }
  }

  static Future<void> downloadHolidays(String rawBranchId, {bool force = false}) async {
    // One branch spelling for the cloud path, the stored keys and the clean-up below
    // ([_holidayKey] always folded it). A caller passing e.g. "Gujrat" read the empty
    // `branches/Gujrat` path and then DELETED this branch's stored holidays (prefix
    // "gujrat__hol__"), so the guardian portal counted holidays as missed days.
    final branchId = normalizeBranch(rawBranchId);
    // Read budget: holidays change rarely (and LAN peers send new ones at once).
    if (!force &&
        !_fetchDue('holidays|${branchId.toLowerCase().trim()}', const Duration(hours: 6)) &&
        getHolidaysCached(branchId).isNotEmpty) {
      return;
    }
    try {
      final snap = await FirebaseFirestore.instance
          .collection('branches')
          .doc(branchId)
          .collection('madrassa_holidays')
          .get();

      final box = await LocalStorageService.ensureBoxOpen(holidaysBox);
      final prefix = '${branchId.toLowerCase().trim()}__hol__';
      
      // Clear existing cached holidays for this branch first
      final keysToDelete = box.keys.where((k) => k.toString().startsWith(prefix)).toList();
      await box.deleteAll(keysToDelete);

      final Map<String, dynamic> holidayUpdates = {};
      for (final doc in snap.docs) {
        final key = _holidayKey(branchId, doc.id);
        holidayUpdates[key] = _sanitize(doc.data());
      }
      if (holidayUpdates.isNotEmpty) {
        await box.putAll(holidayUpdates);
      }
      await box.flush();
      _markFetched('holidays|${branchId.toLowerCase().trim()}');
      debugPrint('[MadrassaLocalStorage] Downloaded and cached ${snap.docs.length} holidays.');
    } catch (e) {
      debugPrint('[MadrassaLocalStorage] Error downloading holidays: $e');
    }
  }

  static MadrassaConfig? getConfigCached(String branchId) {
    if (!Hive.isBoxOpen(studentsBox)) return null;
    final key = '${branchId.toLowerCase().trim()}__config__current';
    try {
      final raw = _getStudentsBox().get(key);
      if (raw == null || raw is! Map) return null;
      return MadrassaConfig.fromMap(raw);
    } catch (e) {
      debugPrint('[MadrassaLocalStorage] Error reading cached config: $e');
      return null;
    }
  }

  static Stream<MadrassaConfig> streamConfigCached(String branchId) {
    Stream<MadrassaConfig> source() async* {
      final box = await LocalStorageService.ensureBoxOpen(studentsBox);
      final key = '${branchId.toLowerCase().trim()}__config__current';
      final cfg = getConfigCached(branchId) ?? MadrassaConfig(id: 'current', year: DateTime.now().year, month: DateTime.now().month);
      yield cfg;
      await for (final event in box.watch(key: key)) {
        if (event.value != null && event.value is Map) {
          try {
            yield MadrassaConfig.fromMap(event.value as Map);
          } catch (e) {
            debugPrint('[MadrassaLocalStorage] Error streaming cached config: $e');
          }
        }
      }
    }
    return source();
  }

  static Future<void> downloadConfig(String branchId) async {
    try {
      final doc = await FirebaseFirestore.instance
          .collection('branches')
          .doc(branchId)
          .collection('madrassa_config')
          .doc('current')
          .get();

      if (doc.exists && doc.data() != null) {
        final box = await LocalStorageService.ensureBoxOpen(studentsBox);
        final key = '${branchId.toLowerCase().trim()}__config__current';
        await box.put(key, _sanitize(doc.data()!));
        await box.flush();
        debugPrint('[MadrassaLocalStorage] Downloaded and cached madrassa config.');
      }
    } catch (e) {
      debugPrint('[MadrassaLocalStorage] Error downloading config: $e');
    }
  }

  // ── Fee Payments Cache & HQ Manager Audit ───────────────────────────────────

  static Map<String, dynamic>? getFeePaymentCached(String branchId, int year, int month, String studentId) {
    if (!Hive.isBoxOpen(feesBox)) return null;
    final key = _feeKey(branchId, year, month, studentId);
    final box = _getFeesBox();
    final raw = box.get(key);
    if (raw == null) return null;
    return Map<String, dynamic>.from(raw as Map);
  }

  static Map<String, Map<String, dynamic>> getFeePaymentsForMonthCached(String branchId, int year, int month) {
    if (!Hive.isBoxOpen(feesBox)) return const {};
    final prefix = '${branchId.toLowerCase().trim()}__fee__${year}_${month}__';
    final box = _getFeesBox();
    final Map<String, Map<String, dynamic>> result = {};
    for (final k in box.keys) {
      if (k.toString().startsWith(prefix)) {
        final raw = box.get(k);
        if (raw is Map) {
          final sId = k.toString().split('__').last;
          result[sId] = Map<String, dynamic>.from(raw);
        }
      }
    }
    return result;
  }

  static Stream<Map<String, Map<String, dynamic>>> streamFeePaymentsForMonthCached(String branchId, int year, int month) {
    Stream<Map<String, Map<String, dynamic>>> source() async* {
      final box = await LocalStorageService.ensureBoxOpen(feesBox);
      yield getFeePaymentsForMonthCached(branchId, year, month);
      await for (final _ in box.watch()) {
        yield getFeePaymentsForMonthCached(branchId, year, month);
      }
    }
    return source().distinct((a, b) => _deepEq.equals(a, b));
  }

  static Future<void> saveFeePaymentLocalAndSync({
    required String branchId,
    required String studentId,
    required String studentName,
    required String rollNumber,
    required int year,
    required int month,
    required double amountDue,
    required double amountPaid,
    required String status, // 'paid', 'partial', or 'unpaid'
    required String markedBy,
    required String markedByRole,
    double? discount,
    double? balanceDue,
    String? paymentMethod,
    String? receiptId,
    String? note,
  }) async {
    final effectiveBranchId = branchId.toLowerCase().trim();
    final docId = '${year}_${month}_$studentId';
    final key = _feeKey(effectiveBranchId, year, month, studentId);
    final box = await LocalStorageService.ensureBoxOpen(feesBox);
    final now = DateTime.now();

    final existing = box.get(key);
    final currentRecord = existing is Map ? Map<String, dynamic>.from(existing) : <String, dynamic>{};

    final effDiscount = (discount ?? (currentRecord['discount'] as num?)?.toDouble() ?? 0.0);
    final effBalanceDue = balanceDue ??
        ((status == 'unpaid')
            ? amountDue
            : (amountDue - amountPaid - effDiscount).clamp(0.0, double.infinity));
    final resolvedStatus = (status == 'unpaid')
        ? 'unpaid'
        : (effBalanceDue <= 0.0 ? 'paid' : ((amountPaid > 0 || effDiscount > 0) ? 'partial' : 'unpaid'));

    final auditList = List<Map<String, dynamic>>.from(
      (currentRecord['auditLog'] as List? ?? []).whereType<Map>().map((e) => Map<String, dynamic>.from(e)),
    );
    auditList.add({
      'status': resolvedStatus,
      'by': markedBy,
      'role': markedByRole,
      'timestamp': now.toIso8601String(),
      'note': note ?? '',
      'amountPaid': amountPaid,
      'amountDue': amountDue,
      'discount': effDiscount,
      'balanceDue': effBalanceDue,
      'paymentMethod': paymentMethod ?? currentRecord['paymentMethod'] ?? 'Cash',
      'receiptId': receiptId ?? currentRecord['receiptId'] ?? '',
    });

    final data = <String, dynamic>{
      ...currentRecord,
      'id': docId,
      'branchId': effectiveBranchId,
      'studentId': studentId,
      'studentName': studentName,
      'rollNumber': rollNumber,
      'year': year,
      'month': month,
      'amountDue': amountDue,
      'totalFee': amountDue,
      'amountPaid': amountPaid,
      'discount': effDiscount,
      'balanceDue': effBalanceDue,
      'paymentMethod': paymentMethod ?? currentRecord['paymentMethod'] ?? 'Cash',
      'receiptId': receiptId ?? currentRecord['receiptId'] ?? '',
      'status': resolvedStatus,
      'markedBy': markedBy,
      'markedByRole': markedByRole,
      'markedAt': now.toIso8601String(),
      'note': note ?? '',
      'lastUpdatedAt': now.toIso8601String(),
      'auditLog': auditList,
    };

    final sanitized = _sanitize(data);
    await box.put(key, sanitized);
    await box.flush();

    // Broadcast LAN event (Server and peers)
    try {
      final payload = RealtimeEvents.payload(
        type: RealtimeEvents.saveMadrassaFeePayment,
        data: sanitized,
        branchId: effectiveBranchId,
      );
      RealtimeManager().sendMessage(payload);
    } catch (e) {
      debugPrint('[MadrassaLocalStorage] LAN broadcast error: $e');
    }

    // Always enqueue sync action for durable Firestore upload
    try {
      await LocalStorageService.enqueueSync({
        'type': 'save_madrassa_fee_payment',
        'branchId': effectiveBranchId,
        'id': docId,
        'studentId': studentId,
        'year': year,
        'month': month,
        'data': sanitized,
      });

      // Enqueue audit log
      await LocalStorageService.enqueueSync({
        'type': 'save_audit_log',
        'branchId': effectiveBranchId,
        'data': {
          'id': DateTime.now().millisecondsSinceEpoch.toString(),
          'collection': 'madrassa_fee_payments',
          'documentId': docId,
          'action': status == 'paid' ? 'mark_paid' : 'mark_unpaid',
          'userId': markedBy,
          'username': markedBy,
          'timestamp': now.toIso8601String(),
          'branchId': effectiveBranchId,
          'branchName': effectiveBranchId,
          'newData': sanitized,
          'reason': 'HQ/Admin fee status update: ${note ?? ""}',
        }
      });

      unawaited(SyncService().triggerUpload(urgent: true));
    } catch (e) {
      debugPrint('[MadrassaLocalStorage] enqueueSync error: $e');
    }
  }

  static Future<void> downloadFeePaymentsForMonth(String branchId, int year, int month) async {
    try {
      // The uploader writes to the normalizeBranch path; read the same one.
      final normBranch = normalizeBranch(branchId.toLowerCase().trim());
      final snap = await FirebaseFirestore.instance
          .collection('branches')
          .doc(normBranch)
          .collection('madrassa_fee_payments')
          .where('year', isEqualTo: year)
          .where('month', isEqualTo: month)
          .get()
          .timeout(const Duration(seconds: 15));

      final box = await LocalStorageService.ensureBoxOpen(feesBox);
      final Map<String, dynamic> updates = {};
      for (final doc in snap.docs) {
        final data = doc.data();
        final sId = data['studentId']?.toString() ?? doc.id.split('_').last;
        final key = _feeKey(normBranch, year, month, sId);
        // Keep a payment taken here that the cloud doesn't have yet.
        final local = box.get(key);
        if (local is Map) {
          final localAt = _parseTimestamp(local['lastUpdatedAt']);
          final cloudAt = _parseTimestamp(data['lastUpdatedAt']);
          if (localAt != null && (cloudAt == null || localAt.isAfter(cloudAt))) continue;
        }
        updates[key] = _sanitize(data);
      }
      if (updates.isNotEmpty) {
        await box.putAll(updates);
        await box.flush();
      }
      debugPrint('[MadrassaLocalStorage] Downloaded ${snap.docs.length} fee payment records for $year-$month.');
    } catch (e) {
      debugPrint('[MadrassaLocalStorage] Error downloading fee payments: $e');
    }
  }

  /// One student's saved fee payments (every month) for the guardian portal.
  ///
  /// Guardian phones never read `madrassa_fee_payments` (only the madrassa dashboard and the
  /// monthly report did), so a payment taken at the desk never reached the parent: the
  /// portal's fee card kept saying the month was unpaid (user, 2026-12-05). This reads only
  /// THIS student's records (a query on `studentId`, one read per month on record), at most
  /// every 30 minutes unless [force]. Stored with the same rule as
  /// [downloadFeePaymentsForMonth] (a newer payment taken on this device is kept).
  static Future<void> downloadFeePaymentsForStudent(String branchId, String studentId, {bool force = false}) async {
    final normBranch = normalizeBranch(branchId);
    final cleanId = studentId.contains('__std__') ? studentId.split('__std__').last.trim() : studentId.trim();
    if (!_isRealBranch(normBranch) || cleanId.isEmpty || Firebase.apps.isEmpty) return;
    final what = 'fees|$normBranch|$cleanId';
    if (!force && !_fetchDue(what, const Duration(minutes: 30))) return;
    try {
      final snap = await FirebaseFirestore.instance
          .collection('branches')
          .doc(normBranch)
          .collection('madrassa_fee_payments')
          .where('studentId', isEqualTo: cleanId)
          .get()
          .timeout(const Duration(seconds: 15));
      await applyCloudFeePayments(normBranch, [
        for (final d in snap.docs) {...d.data(), '_docId': d.id},
      ]);
      if (!snap.metadata.isFromCache) _markFetched(what);
    } catch (e) {
      debugPrint('[MadrassaLocalStorage] Error downloading fee payments for one student: $e');
    }
  }

  /// Stores fee payment documents read from the cloud (`_docId` = the document id,
  /// "year_month_studentId"). A record on this device edited later than the cloud copy
  /// is kept, exactly as [downloadFeePaymentsForMonth] does. Returns how many were stored.
  static Future<int> applyCloudFeePayments(String branchId, List<Map<String, dynamic>> docs) async {
    final normBranch = normalizeBranch(branchId);
    final box = await LocalStorageService.ensureBoxOpen(feesBox);
    final updates = <String, dynamic>{};
    for (final raw in docs) {
      final data = Map<String, dynamic>.from(raw);
      final docId = (data.remove('_docId') ?? '').toString();
      final parts = docId.split('_');
      final year = (data['year'] is num)
          ? (data['year'] as num).toInt()
          : int.tryParse('${data['year'] ?? (parts.isNotEmpty ? parts[0] : '')}');
      final month = (data['month'] is num)
          ? (data['month'] as num).toInt()
          : int.tryParse('${data['month'] ?? (parts.length > 1 ? parts[1] : '')}');
      final sId = (data['studentId'] ?? (parts.length > 2 ? parts.sublist(2).join('_') : '')).toString().trim();
      if (year == null || month == null || month < 1 || month > 12 || sId.isEmpty) continue;
      final key = _feeKey(normBranch, year, month, sId);
      final local = box.get(key);
      if (local is Map) {
        final localAt = _parseTimestamp(local['lastUpdatedAt']);
        final cloudAt = _parseTimestamp(data['lastUpdatedAt']);
        if (localAt != null && (cloudAt == null || localAt.isAfter(cloudAt))) continue;
      }
      updates[key] = _sanitize(data);
    }
    if (updates.isNotEmpty) {
      await box.putAll(updates);
      await box.flush();
    }
    return updates.length;
  }

  /// The guardian portal's copy of one student's record, read again from the cloud at most
  /// every 30 minutes (unless [force]). Before, a phone read the record once — when it first
  /// opened the portal — and then kept showing that copy (status, class, photo, programme).
  static Future<void> refreshGuardianStudent(String branchId, String studentId, {bool force = false}) async {
    final normBranch = normalizeBranch(branchId);
    if (!_isRealBranch(normBranch) || studentId.trim().isEmpty || Firebase.apps.isEmpty) return;
    final what = 'student|$normBranch|${studentId.trim()}';
    if (!force && !_fetchDue(what, const Duration(minutes: 30))) return;
    await downloadStudentsForGuardian(normBranch, [studentId.trim()]);
    _markFetched(what);
  }

  // ── Teachers Cache & Querying ──────────────────────────────────────────────

  static String _teacherAttendanceKey(String branchId, String dateKey) =>
      '${branchId.toLowerCase().trim()}__madrassa_tchlog__$dateKey';

  /// Whether a teacher should appear in attendance (the Directory still lists
  /// inactive teachers so they can be reactivated). The Edit Teacher dialog marks
  /// inactive as isActive=false / status|accountStatus='inactive'.
  static bool isTeacherActive(Map<String, dynamic> t) {
    if (t['isActive'] == false) return false;
    const inactive = {'inactive', 'offboarded', 'left', 'deleted', 'resigned', 'terminated'};
    final status = (t['status'] ?? '').toString().toLowerCase().trim();
    final account = (t['accountStatus'] ?? '').toString().toLowerCase().trim();
    return !inactive.contains(status) && !inactive.contains(account);
  }

  /// When a teacher copy was last changed (`updatedAt`, else the madrassa `lastUpdatedAt`).
  static DateTime? _teacherCopyTime(Map m) =>
      UserRecordRules.updatedAtOf(m) ??
      (m['lastUpdatedAt'] is String ? DateTime.tryParse(m['lastUpdatedAt'] as String)?.toUtc() : null);

  /// One record per teacher account, built from every copy in the users box (2026-12-03).
  ///
  /// The users box keeps one account under several keys (uid, `user:<uid>`, `user:<email>`,
  /// `user:<username>`), and those copies could disagree: after Neelam was moved to Karachi,
  /// an old copy still said Gujrat. The list used to filter EACH copy by branch, so the old
  /// copy alone kept her in the Gujrat list. Now the copies are grouped first and the most
  /// recently changed copy decides the branch and the details; older copies only fill blanks.
  static List<Map<String, dynamic>> mergeTeacherCopies(Iterable<MapEntry<dynamic, Map>> entries) {
    final groups = <List<MapEntry<dynamic, Map<String, dynamic>>>>[];
    final uidTo = <String, int>{};
    final emailTo = <String, int>{};
    final nameTo = <String, int>{};
    String clean(Object? v) {
      final s = (v ?? '').toString().trim();
      return s == 'null' ? '' : s;
    }

    for (final e in entries) {
      final m = Map<String, dynamic>.from(e.value);
      final role = (m['role'] ?? '').toString().toLowerCase();
      if (!(role.contains('teacher') || role == 'qari' || role == 'nazim')) continue;
      final uid = clean(m['uid'] ?? m['id']);
      final email = clean(m['email']).toLowerCase();
      final name = clean(m['usernameLower'] ?? m['username']).toLowerCase();
      int? idx;
      if (uid.isNotEmpty) idx = uidTo[uid];
      if (idx == null && email.isNotEmpty) {
        final byMail = emailTo[email];
        // Same e-mail but another uid = another account (re-created later): kept apart.
        final otherUid = byMail != null && uid.isNotEmpty &&
            groups[byMail].any((g) {
              final gu = clean(g.value['uid'] ?? g.value['id']);
              return gu.isNotEmpty && gu != uid;
            });
        if (!otherUid) idx = byMail;
      }
      if (idx == null && uid.isEmpty && name.isNotEmpty) idx = nameTo[name];
      if (idx == null) {
        idx = groups.length;
        groups.add([]);
      }
      groups[idx].add(MapEntry(e.key, m));
      if (uid.isNotEmpty) uidTo[uid] = idx;
      if (email.isNotEmpty) emailTo.putIfAbsent(email, () => idx!);
      if (name.isNotEmpty) nameTo.putIfAbsent(name, () => idx!);
    }

    final out = <Map<String, dynamic>>[];
    for (final g in groups) {
      // Newest copy first; copies without a time come after every dated one.
      final sorted = [...g]..sort((a, b) {
          final ta = _teacherCopyTime(a.value);
          final tb = _teacherCopyTime(b.value);
          if (ta == null && tb == null) return 0;
          if (ta == null) return 1;
          if (tb == null) return -1;
          return tb.compareTo(ta);
        });
      final merged = <String, dynamic>{...sorted.first.value};
      for (final c in sorted.skip(1)) {
        c.value.forEach((key, val) {
          final cur = merged[key];
          final blank = cur == null || cur.toString().trim().isEmpty || cur == 'null';
          if (blank && val != null && val.toString().trim().isNotEmpty && val != 'null') merged[key] = val;
        });
      }
      final uid = clean(merged['uid'] ?? merged['id']);
      final id = uid.isNotEmpty ? uid : sorted.first.key.toString().replaceAll('user:', '');
      merged['id'] = id;
      merged['uid'] = id;
      out.add(merged);
    }
    return out;
  }

  /// Is this teacher (one merged record, see [mergeTeacherCopies]) in branch [branchId]?
  static bool teacherInBranch(Map<String, dynamic> t, String branchId) {
    final raw = branchId.toLowerCase().trim();
    final want = normalizeBranch(raw);
    if (raw.isEmpty || want == 'all' || want == 'global') return true;
    final own = (t['branchId'] ?? '').toString().trim();
    // A teacher with no branch at all is still listed everywhere (old records), as before.
    if (own.isEmpty || own == 'null') return true;
    return normalizeBranch(own) == want;
  }

  static List<Map<String, dynamic>> getAllTeachersCached(String branchId) {
    if (!Hive.isBoxOpen(LocalStorageService.usersBox)) return const [];
    final box = Hive.box(LocalStorageService.usersBox);

    final entries = <MapEntry<dynamic, Map>>[];
    for (final k in box.keys) {
      final raw = box.get(k);
      if (raw is Map) entries.add(MapEntry(k, raw));
    }

    final teachers = mergeTeacherCopies(entries).where((m) {
      final status = m['status']?.toString().toLowerCase();
      if (status == 'offboarded' || status == 'deleted' || m['isDeleted'] == true) return false;
      if (UserRecordRules.isDeletedRecord(m)) return false;
      return teacherInBranch(m, branchId);
    }).toList();

    teachers.sort((a, b) {
      final nameA = (a['displayName'] ?? a['username'] ?? a['name'] ?? '').toString().toLowerCase();
      final nameB = (b['displayName'] ?? b['username'] ?? b['name'] ?? '').toString().toLowerCase();
      return nameA.compareTo(nameB);
    });

    return teachers;
  }

  static Stream<List<Map<String, dynamic>>> streamTeachersCached(String branchId) {
    Stream<List<Map<String, dynamic>>> source() async* {
      await LocalStorageService.ensureBoxOpen(LocalStorageService.usersBox);
      yield getAllTeachersCached(branchId);
      final box = Hive.box(LocalStorageService.usersBox);
      await for (final _ in box.watch()) {
        yield getAllTeachersCached(branchId);
      }
    }
    return source().distinct((a, b) => _deepEq.equals(a, b));
  }

  static Future<void> downloadTeachers(String branchId, {bool force = false}) async {
    try {
      final cleanBranch = branchId.toLowerCase().trim();
      final box = await LocalStorageService.ensureBoxOpen(LocalStorageService.usersBox);
      final isGlobal = cleanBranch.isEmpty ||
          cleanBranch == 'all' ||
          cleanBranch == 'main' ||
          cleanBranch == 'global' ||
          cleanBranch == 'headquarters' ||
          cleanBranch == 'hq';

      bool isTeacherDoc(DocumentSnapshot d) {
        final data = d.data();
        if (data is! Map) return false;
        final role = (data['role'] ?? '').toString().toLowerCase();
        return role.contains('teacher') || role == 'qari' || role == 'nazim';
      }

      final docs = <DocumentSnapshot>[];

      if (isGlobal) {
        try {
          // Only teacher roles: this downloaded EVERY user (1,000+ with profile photos, ~5 MB)
          // on each open of the teachers screen — about 1,000 reads and a UI freeze while the
          // whole collection was decoded — just to keep the teachers.
          final rootSnap = await FirebaseFirestore.instance
              .collection('users')
              .where('role', whereIn: const [
                'teacher', 'Teacher', 'TEACHER',
                'qari', 'Qari', 'QARI',
                'nazim', 'Nazim', 'NAZIM',
                'madrassa_teacher', 'school_teacher', 'head_teacher',
              ])
              .get();
          docs.addAll(rootSnap.docs.where(isTeacherDoc));
        } catch (e) {
          debugPrint('[MadrassaLocalStorage] Error downloading global teachers: $e');
        }
      } else {
        // 1. Fetch from branch users subcollection
        final branchDocs = <DocumentSnapshot>[];
        try {
          final branchSnap = await FirebaseFirestore.instance
              .collection('branches')
              .doc(cleanBranch)
              .collection('users')
              .get();
          branchDocs.addAll(branchSnap.docs.where(isTeacherDoc));
        } catch (e, st) { logQuiet(e, st, 'madrassa_local_storage#8'); }

        // 2. Fetch from root users collection matching branch
        final rootIds = <String>{};
        try {
          final rootSnap = await FirebaseFirestore.instance
              .collection('users')
              .where('branchId', isEqualTo: cleanBranch)
              .get();
          for (final d in rootSnap.docs.where(isTeacherDoc)) {
            docs.add(d);
            rootIds.add(d.id);
          }
        } catch (e, st) { logQuiet(e, st, 'madrassa_local_storage#9'); }

        // 3. A copy under branches/<b>/users can be left over from before a move to another
        //    branch (Neelam, moved to Karachi, kept coming back in Gujrat). Its main record
        //    users/<uid> decides: read it for every branch copy the query above did not bring.
        final missing = <String>{};
        for (final d in branchDocs) {
          final data = d.data() as Map;
          final uid = (data['uid'] ?? data['id'] ?? d.id).toString().trim();
          if (uid.isNotEmpty && !rootIds.contains(uid)) missing.add(uid);
        }
        final ids = missing.toList();
        for (var i = 0; i < ids.length; i += 30) {
          try {
            final snap = await FirebaseFirestore.instance
                .collection('users')
                .where(FieldPath.documentId, whereIn: ids.sublist(i, (i + 30).clamp(0, ids.length)))
                .get();
            docs.addAll(snap.docs);
          } catch (e, st) { logQuiet(e, st, 'madrassa_local_storage#10'); }
        }
        docs.addAll(branchDocs);
      }

      // One copy per account: the main record wins over branch copies (see pickAccountDocs).
      // Deleted accounts are skipped, and a copy never replaces a newer or unsent copy here.
      final updates = <dynamic, dynamic>{};
      final now = DateTime.now().toIso8601String();
      for (final doc in UserRecordRules.pickAccountDocs(docs)) {
        final data = Map<String, dynamic>.from(doc.data() as Map);
        final uid = (data['uid'] ?? data['id'] ?? doc.id).toString().trim();
        if (UserRecordRules.listedDeleted(data, uid)) continue;
        if (data['isDeleted'] == true || (data['status'] ?? '').toString().toLowerCase() == 'deleted') continue;
        final u = _sanitize({'id': uid, 'uid': uid, ...data})
          ..['id'] = uid
          ..['uid'] = uid
          ..['pendingSync'] = false
          ..['cloudPushedAt'] = now;
        final email = (u['email'] ?? '').toString().toLowerCase().trim();
        final username = (u['usernameLower'] ?? u['username'] ?? '').toString().toLowerCase().trim();
        final keys = UserRecordRules.keysOf(box, uid: uid, email: email, username: username);
        if (keys.any((k) {
          final local = box.get(k);
          return local is Map && !UserRecordRules.takeIncoming(local, u);
        })) {
          continue;
        }
        // Every stored copy gets the same record, so no old copy is left behind to disagree.
        final cacheKey = email.isNotEmpty ? 'user:$email' : 'user:$uid';
        for (final k in {...keys, cacheKey}) {
          final local = box.get(k);
          updates[k] = local is Map ? {...Map<String, dynamic>.from(local), ...u} : u;
        }
      }

      if (updates.isNotEmpty) {
        await box.putAll(updates);
        await box.flush();
      }
      debugPrint('[MadrassaLocalStorage] Downloaded teachers for $cleanBranch (${updates.length} copies written)');
    } catch (e) {
      debugPrint('[MadrassaLocalStorage] Error downloading teachers: $e');
    }
  }

  static Future<void> saveTeacherProfileLocalAndSync({
    required String branchId,
    required String teacherId,
    required Map<String, dynamic> teacherData,
  }) async {
    // The teacher keeps their OWN branch. This used to write the branch of the screen the
    // edit was made from, so editing a Karachi teacher who (wrongly) showed in the Gujrat
    // list moved her to Gujrat for good (Neelam, 2026-12-03). The screen's branch is used
    // only when the record has no branch at all.
    final ownBranch = (teacherData['branchId'] ?? '').toString().toLowerCase().trim();
    final ownValid = ownBranch.isNotEmpty && ownBranch != 'null' && normalizeBranch(ownBranch) != 'all';
    final cleanBranch = ownValid ? ownBranch : branchId.toLowerCase().trim();
    final cleanData = Map<String, dynamic>.from(teacherData);
    cleanData['uid'] = cleanData['uid'] ?? teacherId;
    cleanData['id'] = cleanData['id'] ?? teacherId;
    cleanData['branchId'] = cleanBranch;
    cleanData['lastUpdatedAt'] = DateTime.now().toIso8601String();
    cleanData['syncStatus'] = 'pending';

    final email = (cleanData['email'] ?? '').toString().toLowerCase().trim();
    final cacheKey = email.isNotEmpty ? 'user:$email' : 'user:$teacherId';

    // 1. Save through the users store: dated (`updatedAt`) and kept "not uploaded yet", written
    //    under every key of the account, and queued once. It wrote only `user:<email>` before,
    //    undated, so the other copies (and any download) put the old details back.
    final box = await LocalStorageService.ensureBoxOpen(LocalStorageService.usersBox);
    final rawExisting = box.get(cacheKey);
    final toSave = <String, dynamic>{
      if (rawExisting is Map) ...Map<String, dynamic>.from(rawExisting),
      ...cleanData,
    };
    await LocalStorageService.saveUserOffline(
      uid: (cleanData['uid'] ?? teacherId).toString(),
      branchId: cleanBranch,
      userData: _sanitize(toSave),
    );
    final stored = box.get(cacheKey);
    final merged = stored is Map ? Map<String, dynamic>.from(stored) : _sanitize(toSave);

    // 2. Broadcast LAN
    try {
      final payload = RealtimeEvents.payload(
        type: 'save_user',
        data: merged,
        branchId: cleanBranch,
      );
      RealtimeManager().sendMessage(payload);
    } catch (e) {
      debugPrint('[MadrassaLocalStorage] LAN broadcast error: $e');
    }

    // 3. Upload. The save_user item was queued by saveUserOffline above (with the old branch
    //    copies to remove when the branch changed). The direct write that was here was a second
    //    write of the same document, left in the SDK's hidden queue whenever Firestore
    //    did not answer (and sent again later, costing quota twice).
    try {
      unawaited(SyncService().triggerUpload(urgent: true));
    } catch (e) {
      debugPrint('[MadrassaLocalStorage] enqueueSync error: $e');
    }
  }

  // ── Teacher Attendance Methods ─────────────────────────────────────────────

  static Map<String, dynamic>? getTeacherAttendanceCached(String branchId, String dateKey) {
    if (!Hive.isBoxOpen(logsBox)) return null;
    final key = _teacherAttendanceKey(branchId, dateKey);
    final box = _getLogsBox();
    final raw = box.get(key);
    if (raw == null || raw is! Map) return null;
    return Map<String, dynamic>.from(raw);
  }

  static Stream<Map<String, dynamic>?> streamTeacherAttendanceCached(String branchId, String dateKey) {
    Stream<Map<String, dynamic>?> source() async* {
      await LocalStorageService.ensureBoxOpen(logsBox);
      yield getTeacherAttendanceCached(branchId, dateKey);
      final box = _getLogsBox();
      final targetKey = _teacherAttendanceKey(branchId, dateKey);
      await for (final event in box.watch(key: targetKey)) {
        if (event.value == null || event.value is! Map) {
          yield null;
        } else {
          yield Map<String, dynamic>.from(event.value as Map);
        }
      }
    }
    return source().distinct((a, b) => _deepEq.equals(a, b));
  }

  /// Teacher attendance received from a LAN peer. Merged per teacher, so a
  /// peer's save doesn't wipe entries only this PC has; marked synced (the
  /// sender uploads it) unless this PC has its own unsent changes for the day.
  static Future<void> cacheTeacherAttendance(String branchId, String dateKey, Map<String, dynamic> data) async {
    final cleanBranch = branchId.toLowerCase().trim();
    final key = _teacherAttendanceKey(cleanBranch, dateKey);
    final box = await LocalStorageService.ensureBoxOpen(logsBox);
    final local = box.get(key);
    final localMap = local is Map ? Map<String, dynamic>.from(local) : <String, dynamic>{};
    final localPending = localMap['syncStatus'] == 'pending';
    final entries = <String, dynamic>{
      if (localMap['entries'] is Map) ...Map<String, dynamic>.from(localMap['entries'] as Map),
    };
    if (data['entries'] is Map) {
      (data['entries'] as Map).forEach((id, incoming) {
        final mine = entries[id.toString()];
        // A default 'present' from a PC that never saw this teacher's real status
        // must not replace it.
        final incomingIsAuto = incoming is Map && incoming['autoPresent'] == true;
        final mineIsReal = mine is Map && mine['autoPresent'] != true;
        if (incomingIsAuto && mineIsReal) return;
        entries[id.toString()] = incoming;
      });
    }
    await box.put(key, _sanitize({
      ...localMap,
      ...data,
      'entries': entries,
      'syncStatus': localPending ? 'pending' : 'synced',
    }));
    await box.flush();
  }

  /// Holiday saved (or, with [data] null, deleted) on a LAN peer.
  static Future<void> cacheHoliday(String branchId, String id, Map<String, dynamic>? data) async {
    final key = _holidayKey(branchId.toLowerCase().trim(), id);
    final box = await LocalStorageService.ensureBoxOpen(holidaysBox);
    if (data == null) {
      await box.delete(key);
    } else {
      await box.put(key, _sanitize(data));
    }
    await box.flush();
  }

  static Future<void> saveTeacherAttendanceLocalAndSync({
    required String branchId,
    required String dateKey,
    required Map<String, dynamic> entries,
    required String editorName,
  }) async {
    final cleanBranch = branchId.toLowerCase().trim();
    final nowIso = DateTime.now().toIso8601String();
    final key = _teacherAttendanceKey(cleanBranch, dateKey);

    final logData = {
      'date': dateKey,
      'dateKey': dateKey,
      'branchId': cleanBranch,
      'lastUpdated': nowIso,
      'lastModified': nowIso,
      'updatedBy': editorName,
      'syncStatus': 'pending',
      'entries': _sanitize(entries),
    };

    // 1. Immediately cache in Hive
    final box = await LocalStorageService.ensureBoxOpen(logsBox);
    await box.put(key, _sanitize(logData));
    await box.flush();

    // 2. Broadcast LAN
    try {
      final payload = RealtimeEvents.payload(
        type: RealtimeEvents.saveMadrassaTeacherAttendance,
        data: logData,
        branchId: cleanBranch,
      );
      RealtimeManager().sendMessage(payload);
    } catch (e) {
      debugPrint('[MadrassaLocalStorage] LAN broadcast error: $e');
    }

    // 3. Enqueue sync
    try {
      await LocalStorageService.enqueueSync({
        'type': 'save_madrassa_teacher_attendance',
        'branchId': cleanBranch,
        'dateKey': dateKey,
        'data': logData,
      });

      // Uploaded by the queued item above. The direct write that was here was a second
      // write of the same document, left in the SDK's hidden queue whenever Firestore
      // did not answer (and sent again later, costing quota twice).

      unawaited(SyncService().triggerUpload(urgent: true));
    } catch (e) {
      debugPrint('[MadrassaLocalStorage] enqueueSync error: $e');
    }
  }

  static Future<void> downloadTeacherAttendance(String branchId, String dateKey) async {
    try {
      final cleanBranch = branchId.toLowerCase().trim();
      final doc = await FirebaseFirestore.instance
          .collection('branches')
          .doc(cleanBranch)
          .collection('madrassa_teacher_attendance')
          .doc(dateKey)
          .get();

      if (doc.exists && doc.data() != null) {
        final box = await LocalStorageService.ensureBoxOpen(logsBox);
        final key = _teacherAttendanceKey(cleanBranch, dateKey);
        await box.put(key, _sanitize(doc.data()!));
        await box.flush();
      }
    } catch (e) {
      debugPrint('[MadrassaLocalStorage] Error downloading teacher attendance: $e');
    }
  }

  static Future<Map<String, Map<String, dynamic>>> getMonthlyTeacherAttendance({
    required String branchId,
    required int year,
    required int month,
  }) async {
    final cleanBranch = branchId.toLowerCase().trim();
    final box = await LocalStorageService.ensureBoxOpen(logsBox);
    final monthPrefix = '${year.toString().padLeft(4, '0')}-${month.toString().padLeft(2, '0')}';
    final result = <String, Map<String, dynamic>>{};

    // 1. Collect all matching cached keys in Hive
    final prefix = '${cleanBranch}__madrassa_tchlog__$monthPrefix';
    for (final key in box.keys) {
      if (key is String && key.startsWith(prefix)) {
        final dateKey = key.substring('${cleanBranch}__madrassa_tchlog__'.length);
        final raw = box.get(key);
        if (raw is Map) {
          result[dateKey] = Map<String, dynamic>.from(raw);
        }
      }
    }

    // 2. Fetch from Firestore for the whole month if online
    try {
      final startKey = '$monthPrefix-01';
      final lastDay = DateTime(year, month + 1, 0).day;
      final endKey = '$monthPrefix-${lastDay.toString().padLeft(2, '0')}';

      final snap = await FirebaseFirestore.instance
          .collection('branches')
          .doc(cleanBranch)
          .collection('madrassa_teacher_attendance')
          .where(FieldPath.documentId, isGreaterThanOrEqualTo: startKey)
          .where(FieldPath.documentId, isLessThanOrEqualTo: endKey)
          .get();

      for (final doc in snap.docs) {
        final dKey = doc.id;
        final data = doc.data();
        result[dKey] = data;
        final key = _teacherAttendanceKey(cleanBranch, dKey);
        await box.put(key, _sanitize(data));
      }
      if (snap.docs.isNotEmpty) {
        await box.flush();
      }
    } catch (e) {
      debugPrint('[MadrassaLocalStorage] getMonthlyTeacherAttendance error: $e');
    }

    return result;
  }

  /// Downloads all related Madrassa data for the specified branch (students, teachers,
  /// attendance, logs, fees, holidays, config) into local storage.
  static Future<void> downloadAllMadrassaData(String branchId, {bool force = false}) async {
    final cleanBranch = normalizeBranch(branchId);
    if (cleanBranch.isEmpty || cleanBranch == 'unknown') return;
    if (cleanBranch != 'all' && cleanBranch != 'global' && !BranchScope.mayDownloadModule(cleanBranch)) return; // own branch only

    if (cleanBranch == 'all' || cleanBranch == 'global') {
      final branches = _getAllBranchIds();
      await Future.wait(branches.map((b) => downloadAllMadrassaData(b, force: force)));
      return;
    }

    try {
      final now = DateTime.now();
      final todayKey = '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';

      await Future.wait([
        downloadStudents(cleanBranch, force: force),
        downloadTeachers(cleanBranch, force: force),
        downloadHolidays(cleanBranch, force: force),
        downloadConfig(cleanBranch),
        downloadLogsForMonth(cleanBranch, now.year, now.month, force: force),
        downloadFeePaymentsForMonth(cleanBranch, now.year, now.month),
        downloadTeacherAttendance(cleanBranch, todayKey),
      ]);

      // If early in the month (first 10 days), also ensure previous month's logs are available
      if (now.day <= 10) {
        final prevMonth = now.month == 1 ? 12 : now.month - 1;
        final prevYear = now.month == 1 ? now.year - 1 : now.year;
        await Future.wait([
          downloadLogsForMonth(cleanBranch, prevYear, prevMonth, force: force),
          downloadFeePaymentsForMonth(cleanBranch, prevYear, prevMonth),
        ]);
      }
      debugPrint('[MadrassaLocalStorage] All Madrassa data downloaded successfully for $cleanBranch');
    } catch (e) {
      debugPrint('[MadrassaLocalStorage] Error in downloadAllMadrassaData for $cleanBranch: $e');
    }
  }
}