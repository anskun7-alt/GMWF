// lib/realtime/realtime_router.dart
//
// FIXES IN THIS VERSION:
//
// [P2] Non-server devices now enqueue directly to SyncService on every LAN
//      message receipt. _handleSaveEntry, _handleSavePrescription, and
//      _handleDispenseCompleted each call LocalStorageService.enqueueSync()
//      so that any device with internet connectivity uploads to Firestore
//      independently — without relying on the LAN server to relay.
//      Messages flagged with _serverPush:true are excluded to prevent the
//      server device from double-enqueuing its own catch-up pushes.
//
// [P3] _processedMessageIds is now persisted to a Hive box ('realtime_dedup_ids')
//      with a 24-hour TTL so deduplication survives app restarts.
//      Keys are stored as "<timestampMs>_<messageId>" enabling O(1) TTL
//      pruning by prefix comparison without scanning values.
//      Call RealtimeRouter.init() at app startup alongside other Hive opens.
//
// [FIX] Removed duplicate switch-case values for workflow_request /
//       workflow_decision (previously appeared both as raw string literals
//       under the request-event block AND as RealtimeEvents constants under
//       a second block, then later as a third duplicate block — this caused
//       a Dart duplicate-case compile error). Each event type now maps to
//       exactly ONE case clause in routeMessage().

import 'package:gmwf/utils/quiet_log.dart';
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:intl/intl.dart';

import '../services/local_storage_service.dart';
import '../services/patient_record_rules.dart';
import '../services/master_proforma_service.dart';
import '../services/cloud/sync_log.dart';
import '../services/prescription_token_match.dart';
import '../services/stock/proforma_branch_access.dart';
import '../services/branch_desk_settings.dart';
import '../services/pre_login_security_service.dart';
import '../services/camp_session_service.dart';
import '../services/sync_service.dart';
import '../services/finance_local_storage.dart';
import '../services/deleted_records.dart';
import '../services/user_record_rules.dart';
import '../services/donations_local_storage.dart';
import '../services/donation_box_storage.dart';
import '../models/donation_box_models.dart';
import '../services/zkteco_network_service.dart';
import '../services/stock/stock_ledger.dart';
import '../services/stock/stock_pool.dart';
import '../services/stock/stock_log.dart';
import '../services/stock/stock_sync.dart';
import '../services/stock/stock_wipe_service.dart';
import '../pages/madrassa/utils/madrassa_local_storage.dart';
import 'realtime_events.dart';
import 'realtime_manager.dart';
import 'school_lan_share.dart';
import 'lan_server.dart';
import 'lan_host_manager.dart';

class RealtimeRouter {
  // ── [P3] Fast In-memory & Hive-backed dedup store ─────────────────────────
  static const _dedupBox = 'realtime_dedup_ids';
  static final Set<String> _seenMessageIds = <String>{};

  /// Must be called once at app startup alongside other Hive.openBox() calls.
  static Future<void> init() async {
    final box = await Hive.openBox<String>(_dedupBox);
    // Open version box ONCE at startup so it's never opened per-message.
    if (!Hive.isBoxOpen('realtime_entity_versions')) {
      await Hive.openBox<int>('realtime_entity_versions');
    }
    await RealtimeManager.initOutbox();
    // Preload keys into in-memory set for O(1) instant checking
    _seenMessageIds.addAll(box.values);
    _pruneExpired();
  }

  /// Removes dedup entries older than 24 hours.
  static void _pruneExpired() {
    try {
      final box = Hive.box(_dedupBox);
      if (box.isEmpty) return;

      final cutoffMs = DateTime.now()
          .subtract(const Duration(hours: 24))
          .millisecondsSinceEpoch;

      final expired = box.keys.where((k) {
        final parts = k.toString().split('_');
        if (parts.isEmpty) return true;
        final ts = int.tryParse(parts.first);
        return ts == null || ts < cutoffMs;
      }).toList();

      if (expired.isNotEmpty) {
        for (final k in expired) {
          final id = box.get(k);
          if (id != null) _seenMessageIds.remove(id);
        }
        box.deleteAll(expired);
        if (kDebugMode) {
          vprint('RealtimeRouter: pruned ${expired.length} expired dedup entries');
        }
      }
    } catch (e) {
      if (kDebugMode) vprint('RealtimeRouter: _pruneExpired error: $e');
    }
  }

  static DateTime _lastCleanup = DateTime.now();

  // ── Main router ───────────────────────────────────────────────────────────

  /// Queues a cloud upload for a record that arrived over the LAN.
  ///
  /// The PC that created the record uploads it itself, so only the LAN server queues a
  /// copy (a backup for clients that cannot reach the internet). Every receiving PC used
  /// to queue its own copy, so each donation, food token or dispense was written to
  /// Firestore once per PC in the branch.
  static Future<void> _queueLanCopy(Map<String, dynamic> action) async {
    if (!(LanServer.isRunning || LanHostManager.isHostRunning)) return;
    // These add to the day's counters (totalTokens, servedTokens): a second upload of the
    // same batch would count it twice, so only the PC that issued them uploads them.
    if (_counterTypes.contains(action['type'])) return;
    await LocalStorageService.enqueueSync(action);
  }

  /// The boxes each event's handler reads or writes without opening them itself. Boxes a
  /// handler only touches when already open (stock on a dispense, credentials on an employee
  /// save) are left out, so the event still applies where the main box is used.
  static const Map<String, Set<String>> _eventBoxes = {
    'token_created': {LocalStorageService.entriesBox, LocalStorageService.patientsBox},
    RealtimeEvents.saveEntry: {LocalStorageService.entriesBox, LocalStorageService.patientsBox},
    RealtimeEvents.deleteEntry: {LocalStorageService.entriesBox},
    'prescription_created': {LocalStorageService.prescriptionsBox, LocalStorageService.entriesBox, LocalStorageService.medicineRestrictionsBox},
    RealtimeEvents.savePrescription: {LocalStorageService.prescriptionsBox, LocalStorageService.entriesBox, LocalStorageService.medicineRestrictionsBox},
    RealtimeEvents.deletePrescription: {LocalStorageService.prescriptionsBox},
    RealtimeEvents.savePatient: {LocalStorageService.patientsBox, LocalStorageService.entriesBox},
    RealtimeEvents.deletePatient: {LocalStorageService.patientsBox},
    'migrate_patient_key': {LocalStorageService.patientsBox, LocalStorageService.entriesBox},
    'patient_edit_approved': {LocalStorageService.patientsBox, LocalStorageService.entriesBox},
    'dispense_completed': {LocalStorageService.entriesBox},
    'inventory_stock_sync': {LocalStorageService.stockBox},
    RealtimeEvents.saveStockItem: {LocalStorageService.stockBox},
    RealtimeEvents.deleteStockItem: {LocalStorageService.stockBox},
    RealtimeEvents.saveProformaItem: {LocalStorageService.masterProformaBox},
    RealtimeEvents.proformaItemUpdated: {LocalStorageService.masterProformaBox},
    RealtimeEvents.tokenReversalApproved: {LocalStorageService.entriesBox},
    RealtimeEvents.tokenExceptionApproved: {LocalStorageService.entriesBox, LocalStorageService.tokenExceptionsBox},
    'restriction_removed': {LocalStorageService.entriesBox, LocalStorageService.tokenExceptionsBox},
    RealtimeEvents.saveBiometricLog: {LocalStorageService.attendanceBox},
    RealtimeEvents.saveEmployeeAttendance: {LocalStorageService.attendanceBox},
    RealtimeEvents.saveFacultyAttendance: {LocalStorageService.attendanceBox},
    RealtimeEvents.saveStudentAttendance: {LocalStorageService.attendanceBox},
    RealtimeEvents.saveMadrassaStudent: {LocalStorageService.madrassaStudentsBox},
    RealtimeEvents.saveMadrassaAdmission: {LocalStorageService.madrassaStudentsBox},
    RealtimeEvents.offboardMadrassaStudent: {LocalStorageService.madrassaStudentsBox},
    RealtimeEvents.deleteMadrassaStudent: {LocalStorageService.madrassaStudentsBox},
    RealtimeEvents.saveMadrassaAttendance: {LocalStorageService.madrassaLogsBox},
    RealtimeEvents.saveMadrassaDailyLog: {LocalStorageService.madrassaLogsBox},
    RealtimeEvents.saveMadrassaFeePayment: {LocalStorageService.madrassaFeesBox},
    RealtimeEvents.saveMadrassaTeacherAttendance: {LocalStorageService.madrassaLogsBox},
    'save_madrassa_holiday': {LocalStorageService.madrassaHolidaysBox},
    'delete_madrassa_holiday': {LocalStorageService.madrassaHolidaysBox},
    RealtimeEvents.saveDonationReceipt: {LocalStorageService.donationsBox},
    RealtimeEvents.saveDonor: {LocalStorageService.donationsBox},
    RealtimeEvents.saveDonationCollection: {LocalStorageService.donationsBox},
    RealtimeEvents.saveDonationBox: {DonationBoxStorage.boxesBoxName},
    RealtimeEvents.saveBoxOpening: {DonationBoxStorage.openingsBoxName},
    RealtimeEvents.saveOfficeBoyToken: {LocalStorageService.dasterkhwaanTokensBox},
    RealtimeEvents.saveKitchenServeLog: {LocalStorageService.dasterkhwaanTokensBox},
    RealtimeEvents.saveEmployee: {LocalStorageService.employeesBox},
    RealtimeEvents.deleteEmployee: {LocalStorageService.employeesBox},
  };

  static const Set<String> _counterTypes = {
    // 'save_dasterkhwan_tokens' is deduplicated via appliedBatches, so LAN server can safely upload client tokens
    'reverse_dasterkhwan_tokens',
    'serve_dasterkhwan_token',
  };

  static Future<void> routeMessage(Map<String, dynamic> message) async {
    final id = message['_messageId']?.toString();
    // A copy of a message whose first copy is still being applied (slow desk, big catch-up):
    // dropping it as a duplicate made the desk ACK it, so if the first copy then failed the
    // data was lost until the 30-minute full resync. Fail this copy instead (not ACKed): the
    // server sends it again once it is due.
    if (id != null && _dedupKeyInFlight.containsKey(id)) {
      throw StateError('message $id is still being applied');
    }
    try {
      await _routeMessageInner(message);
      if (id != null) {
        _dedupKeyInFlight.remove(id);
        _versionInFlight.remove(id);
      }
    } catch (_) {
      // The id was marked seen (in memory and in the dedup box) before the handler ran; forget
      // it so a resend of this message is applied instead of being dropped as a duplicate,
      // also after a restart.
      if (id != null) {
        _seenMessageIds.remove(id);
        final dedupKey = _dedupKeyInFlight.remove(id);
        if (dedupKey != null && Hive.isBoxOpen(_dedupBox)) {
          unawaited(Hive.box(_dedupBox).delete(dedupKey).catchError((Object _) {}));
        }
        // Same for the version recorded before the handler ran: a resend with the same version
        // was dropped as "stale" (and ACKed), so the failed update never arrived.
        final v = _versionInFlight.remove(id);
        if (v != null && Hive.isBoxOpen('realtime_entity_versions')) {
          final box = Hive.box('realtime_entity_versions');
          unawaited((v.previous == null ? box.delete(v.key) : box.put(v.key, v.previous))
              .catchError((Object _) {}));
        }
      }
      rethrow;
    }
  }

  /// Version-box entry each message changed before its handler ran (restored on failure).
  static final Map<String, ({String key, Object? previous})> _versionInFlight = {};

  /// Dedup-box key of each message being handled right now (removed on failure, see above).
  static final Map<String, String> _dedupKeyInFlight = {};

  static Future<void> _routeMessageInner(Map<String, dynamic> message) async {
    // Periodic prune — replaces the old 5-min in-memory clear
    if (DateTime.now().difference(_lastCleanup).inMinutes > 5) {
      _pruneExpired();
      _lastCleanup = DateTime.now();
    }

    // Generate a collision-resistant message ID
    final data = message['data'] as Map<String, dynamic>? ?? message;
    final isServerPush = message['_serverPush'] == true ||
        message['isCatchUp'] == true ||
        message['_isReplay'] == true ||
        message['_resent'] == true;

    final messageId = message['_messageId']?.toString() ??
        '${message['_clientId'] ?? 'client'}_'
        '${message['_timestamp'] ?? ''}_'
        '${message['event_type'] ?? ''}_'
        '${message['serial'] ?? data['serial'] ?? data['id'] ?? data['localId'] ?? ''}';

    // O(1) Instant In-memory set lookup - allow catchup / server-push replays so missed tokens are not dropped
    if (!isServerPush && _seenMessageIds.contains(messageId)) {
      if (kDebugMode) vprint('⚠️ Duplicate message ignored: $messageId');
      return;
    }

    // Record seen. Server pushes/catch-ups are never deduplicated (see above), so recording
    // them only grew this RAM-resident box by thousands of keys per hour (plus disk writes),
    // and an id seen before is already stored — don't add a second key for it.
    if (!isServerPush && _seenMessageIds.add(messageId)) {
      if (Hive.isBoxOpen(_dedupBox)) {
        final box = Hive.box(_dedupBox);
        final dedupKey = '${DateTime.now().millisecondsSinceEpoch}_$messageId';
        box.put(dedupKey, messageId);
        _dedupKeyInFlight[messageId] = dedupKey;
      }
    }

    final incomingVersion = (message['version'] is int)
        ? (message['version'] as int)
        : (int.tryParse(message['version']?.toString() ?? '') ?? (data['version'] is int ? data['version'] as int : 0));
    final entityId = data['serial']?.toString() ?? data['patientId']?.toString() ?? data['userId']?.toString() ?? '';

    // 'version' is the sender's own clock, so it is only compared for the same event type
    // from the same sender. Keyed by serial alone, a token/prescription/dispense from a PC
    // whose clock ran behind another's was silently ignored (worst offline, with no time sync).
    if (incomingVersion > 0 && entityId.isNotEmpty) {
      try {
        // Use already-open box (opened once at startup in init()) instead of
        // calling Hive.openBox on every message.
        final versionBox = Hive.isBoxOpen('realtime_entity_versions')
            ? Hive.box('realtime_entity_versions')
            : await Hive.openBox('realtime_entity_versions'); // fallback if init() was missed
        final sender = (message['_clientId'] ?? message['_socketId'] ?? '').toString();
        final versionKey = '$entityId|${message['event_type'] ?? ''}|$sender';
        final localVersion = versionBox.get(versionKey) ?? 0;
        if (incomingVersion <= localVersion) {
          if (kDebugMode) {
            vprint('🛑 Stale update ignored for $entityId: incoming version $incomingVersion <= local $localVersion');
          }
          return;
        }
        final mid = message['_messageId']?.toString();
        if (mid != null) {
          _versionInFlight[mid] = (key: versionKey, previous: versionBox.get(versionKey));
        }
        await versionBox.put(versionKey, incomingVersion);
      } catch (e) {
        if (kDebugMode) vprint('RealtimeRouter: Version check error: $e');
      }
    }

    final type = message['event_type']?.toString() ?? '';

    // ── LAN Source-Branch Validation (Pillar 5-B / Pillar 2) ──────────────────
    final incomingBranch = (message['branchId'] ?? data['branchId'] ?? '').toString().toLowerCase().trim();
    final activeBranch = LocalStorageService.getActiveBranchId();
    if (activeBranch != null &&
        activeBranch != 'all' &&
        incomingBranch.isNotEmpty &&
        incomingBranch != 'all' &&
        !CampSessionService.areBranchesMatching(incomingBranch, activeBranch)) {
      if (kDebugMode) {
        vprint('🛑 Cross-branch packet rejected: Inbound branch "$incomingBranch" != active branch "$activeBranch" (type: $type)');
      }
      return;
    }

    // A PC keeps only its role's boxes open. Open the boxes this event writes to, or skip it
    // when they belong to another module: decoding that box here would cost more than the
    // change is worth, and the change is on the LAN server and in the cloud either way.
    final eventBoxes = _eventBoxes[type];
    if (eventBoxes != null) {
      try {
        if (!await LocalStorageService.prepareBoxesForIncoming(eventBoxes)) {
          if (kDebugMode) vprint('RealtimeRouter: "$type" skipped, its boxes are not used on this PC');
          return;
        }
      } catch (e) {
        if (kDebugMode) vprint('RealtimeRouter: could not open boxes for "$type": $e');
        // A failure, not a skip: returning normally made the desk ACK the token, so the server
        // counted it as delivered and never sent it again.
        rethrow;
      }
    }

    if (kDebugMode) {
      vprint('''
════════════ REALTIME ROUTER ════════════
Type: $type
Msg ID: $messageId
Sender: ${message['_senderRole'] ?? '?'}
Branch: ${data['branchId'] ?? message['branchId'] ?? '?'}
Serial: ${data['serial'] ?? 'N/A'}
════════════════════════════════════════
''');
    }

    switch (type) {
      case 'token_created':
      case RealtimeEvents.saveEntry:
        await _handleSaveEntry(data, message);
        break;

      case RealtimeEvents.deleteEntry:
        await _handleDeleteEntry(data);
        break;

      case 'prescription_created':
      case RealtimeEvents.savePrescription:
        await _handleSavePrescription(data, message);
        break;

      case RealtimeEvents.deletePrescription:
        await _handleDeletePrescription(data);
        break;

      case RealtimeEvents.savePatient:
        await LocalStorageService.saveLocalPatient(
          data['data'] as Map<String, dynamic>? ?? data,
          isFromSync: true,
        );
        break;

      case RealtimeEvents.deletePatient:
        if (data['patientId'] != null) {
          await LocalStorageService.deleteLocalPatient(data['patientId'].toString(),
              fromSync: true, madeAt: PatientRecordRules.deleteMadeAtFromMessage(data, message));
        }
        break;

      case 'migrate_patient_key':
        final oldId = data['oldPatientId']?.toString();
        final newId = data['newPatientId']?.toString();
        final rawP = data['patient'] ?? data['data'];
        Map<String, dynamic>? pData = rawP is Map ? Map<String, dynamic>.from(rawP) : null;
        // The edit carries only the edited fields: keep the rest of the record (createdAt,
        // DOB, address, guardian, last weight…), which every PC used to lose.
        if (pData != null && oldId != null && oldId.isNotEmpty) {
          final old = LocalStorageService.getLocalPatient(oldId);
          if (old != null) pData = {...old, ...pData};
        }
        if (oldId != null && oldId.isNotEmpty && oldId != newId) {
          // A key move, not a deletion: only the local copy goes. deleteLocalPatient also
          // logged a DELETE and queued a cloud delete of the patient's real cloud record.
          await LocalStorageService.removeLocalPatientKey(oldId);
        }
        if (pData != null) {
          await LocalStorageService.saveLocalPatient(pData, isFromSync: true);
          final bId = (pData['branchId'] ?? '').toString();
          if (oldId != null && oldId.isNotEmpty) {
            await LocalStorageService.updateActiveEntriesForPatient(bId, oldId, pData);
          }
          if (newId != null && newId.isNotEmpty && newId != oldId) {
            await LocalStorageService.updateActiveEntriesForPatient(bId, newId, pData);
          }
        }
        break;

      case 'dispense_completed':
        await _handleDispenseCompleted(data, message);
        break;

      // Old full-stock push (only sent by a retired server version): totals are never taken
      // from another PC any more — stock moves only as movements (StockSync).
      case 'inventory_stock_sync':
        break;

      case 'stock_wipe':
        // Server broadcast: completely wipe this pool from local Hive, queues, and cache.
        try {
          final target = (message['_targetClientId'] ?? '').toString();
          if (target.isNotEmpty && target != (RealtimeManager().clientId ?? '')) break;
          final payload = (message['data'] is Map ? message['data'] as Map : const {});
          final poolKey = (payload['pool'] ?? message['pool'] ?? '').toString().trim().toLowerCase();
          final wipeId = (payload['wipeId'] ?? message['wipeId'] ?? '').toString().trim();
          if (poolKey.isNotEmpty) {
            // Ordered: purges only when this wipe is newer than the one held here.
            final res = await StockWipeService.applyRemoteWipe(
              poolKey,
              wipeId: wipeId.isEmpty ? null : wipeId,
              wipedAtMs: payload['wipedAtMs'],
              source: 'lan stock_wipe',
            );
            debugPrint('[RealtimeRouter] stock_wipe applied for pool $poolKey '
                '(removed ${res.itemsRemoved} items, ${res.movesRemoved} moves, ${res.queuePurged} queued, wipeId=$wipeId)');
          }
        } catch (e) {
          debugPrint('[RealtimeRouter] stock_wipe handler error: $e');
        }
        break;

      case StockSync.evMoves:
      case StockSync.evSnapshot:
      case StockSync.evDetails:
      case StockSync.evChecksum:
      case StockSync.evDriftReport:
        await StockSync.handle(type, message);
        break;

      case StockLog.evLog:
        await StockLog.handleIncoming(message);
        break;

      // School record saved on another PC of this branch (stored, never uploaded here).
      case SchoolLanShare.event:
        await SchoolLanShare.apply(message);
        break;

      case RealtimeEvents.saveEmployee:
        await _handleSaveEmployee(data, message);
        break;

      case RealtimeEvents.deleteEmployee:
        await _handleDeleteEmployee(data, message);
        break;

      case RealtimeEvents.deleteBiometricDevice:
        final devId = (data['deviceId'] ?? data['id'])?.toString();
        if (devId != null && devId.isNotEmpty) {
          await ZkTecoNetworkService.addDeletedDeviceTombstone(devId);
          if (Hive.isBoxOpen(LocalStorageService.biometricDevicesBox)) {
            final box = Hive.box(LocalStorageService.biometricDevicesBox);
            final keysToPrune = <dynamic>[];
            for (final k in box.keys) {
              if (k.toString() == devId) {
                keysToPrune.add(k);
                continue;
              }
              final val = box.get(k);
              if (val is Map && (val['deviceId']?.toString() == devId)) {
                keysToPrune.add(k);
              }
            }
            for (final k in keysToPrune) {
              await box.delete(k);
            }
          }
        }
        break;

      case RealtimeEvents.saveBiometricDevice:
        final devData = Map<String, dynamic>.from(data['data'] as Map? ?? data);
        final devId = (data['deviceId'] ?? devData['deviceId'] ?? '').toString();
        if (devId.isNotEmpty) {
          await ZkTecoNetworkService.removeDeletedDeviceTombstone(devId);
          if (Hive.isBoxOpen(LocalStorageService.biometricDevicesBox)) {
            final box = Hive.box(LocalStorageService.biometricDevicesBox);
            await box.put(devId, devData);
          }
        }
        break;

      case RealtimeEvents.saveUser:
        final userData = Map<String, dynamic>.from(data['data'] as Map? ?? data);
        final uid = (data['uid'] ?? userData['uid'] ?? userData['id'])?.toString() ?? '';
        final bId = (data['branchId'] ?? userData['branchId'] ?? '').toString();
        // All keys of the account, refused for a deleted account or an older copy (it used
        // to write only 'user:<email>', leaving stale copies under the other keys, and never
        // compared times).
        if (uid.isEmpty) break;
        final taken = await LocalStorageService.saveUserOffline(
          uid: uid,
          branchId: bId,
          userData: userData,
          fromSync: true,
        );
        if (!taken) break;
        if (!RealtimeManager().isConnected && message['_serverPush'] != true) {
          await LocalStorageService.enqueueSync({
            'type': 'save_user',
            'uid': uid,
            'branchId': bId,
            'data': userData,
          });
        }
        break;

      case RealtimeEvents.deleteUser:
        final email = (data['email'] ?? '').toString();
        final uid = (data['uid'] ?? '').toString();
        final bId = (data['branchId'] ?? '').toString();
        // Remembered as deleted here too, and every key of the account removed.
        await DeletedRecords.addAll(DeletedRecords.user,
            UserRecordRules.idsOf(uid: uid, email: email, username: data['username']));
        await UserRecordRules.removeDeletedLocally();
        if (!RealtimeManager().isConnected && message['_serverPush'] != true) {
          await LocalStorageService.enqueueSync({
            'type': 'delete_user',
            'uid': uid,
            'branchId': bId,
            'email': email,
          });
        }
        break;

      // ── INVENTORY: stock addition or new medicine registration ──────────────
      case RealtimeEvents.saveStockItem:
        await _handleSaveStockItem(data, message);
        break;

      case RealtimeEvents.deleteStockItem:
        await _handleDeleteStockItem(data);
        break;

      // ── PROFORMA CATALOG EVENTS ─────────────────────────────────────────────
      case RealtimeEvents.saveProformaItem:
      case RealtimeEvents.proformaItemUpdated:
        await _handleProformaEvent(data);
        break;

      // Which proforma medicines each branch sees (ProformaBranchAccess).
      case ProformaBranchAccess.changedEvent:
        await ProformaBranchAccess.applyRemote(data);
        break;

      // Branch settings the desks follow (dual-token switch), from the LAN server.
      case BranchDeskSettings.changedEvent:
        await BranchDeskSettings.handleLanMessage(data);
        break;

      // ── TOKEN REVERSAL APPROVED / REJECTED ─────────────────────────────────
      case RealtimeEvents.tokenReversalApproved:
        await _handleTokenReversalApproved(data);
        await _handleRequestEvent(type, data);
        break;
      case 'token_reversal_rejected':
        await _handleRequestEvent(type, data);
        break;

      // ── WORKFLOW REQUESTS & APPROVALS (edit-request approval flow) ──────────
      case RealtimeEvents.requestCreated:
      case RealtimeEvents.requestApproved:
      case RealtimeEvents.requestRejected:
        await _handleRequestEvent(type, data);
        break;

      // ── ATTENDANCE EVENTS ──────────────────────────────────────────────────
      case RealtimeEvents.saveBiometricLog:
      case RealtimeEvents.saveEmployeeAttendance:
      case RealtimeEvents.saveFacultyAttendance:
      case RealtimeEvents.saveStudentAttendance:
        await _handleAttendanceEvent(type, data);
        break;

      // ── MADRASSA & SCHOOL EVENTS ───────────────────────────────────────────
      case RealtimeEvents.saveMadrassaStudent:
      case RealtimeEvents.saveMadrassaAdmission:
      case RealtimeEvents.saveMadrassaAttendance:
      case RealtimeEvents.saveMadrassaDailyLog:
      case RealtimeEvents.offboardMadrassaStudent:
      case RealtimeEvents.deleteMadrassaStudent:
      case RealtimeEvents.saveMadrassaFee:
      case RealtimeEvents.saveMadrassaFeePayment:
      case RealtimeEvents.saveMadrassaHifzProgress:
      case RealtimeEvents.saveExamResult:
      // Teacher attendance and holidays used to fall through to `default`, so other PCs never got them.
      case RealtimeEvents.saveMadrassaTeacherAttendance:
      case 'save_madrassa_holiday':
      case 'delete_madrassa_holiday':
        await _handleMadrassaEvent(type, data);
        break;

      // ── FINANCE EVENTS ────────────────────────────────────────────────────
      case RealtimeEvents.saveExpense:
      case RealtimeEvents.deleteExpense:
      case RealtimeEvents.saveLoan:
      case RealtimeEvents.deleteLoan:
      case RealtimeEvents.saveFinanceEntry:
        await _handleFinanceEvent(type, data);
        break;

      // ── DONATION EVENTS ───────────────────────────────────────────────────
      case RealtimeEvents.saveDonationReceipt:
      case RealtimeEvents.saveDonor:
      case RealtimeEvents.saveDonationCollection:
        await _handleDonationEvent(type, data);
        break;

      case RealtimeEvents.saveDonationBox:
      case RealtimeEvents.saveBoxOpening:
        await _handleDonationBoxEvent(type, data);
        break;

      // ── EXECUTIVE GLOBAL CLOUD SYNC ────────────────────────────────────────
      case RealtimeEvents.forceSyncUpload:
      case 'force_all_users_cloud_sync':
        debugPrint('[RealtimeRouter] ☁️ Received force_sync_upload command! Sweeping & uploading local queues to Firestore...');
        // Not forced: forcing made every PC on the LAN lift its quota pause and re-download
        // users, prescriptions, inventory, donations, madrassa and school data from Firestore
        // at the same moment. The sweep still queues and uploads everything pending.
        SyncService().sweepAllPendingLocalData();
        break;

      // ── DASTERKHWAAN EVENTS ───────────────────────────────────────────────
      case RealtimeEvents.saveDasterkhwanEntry:
      case RealtimeEvents.saveDasterkhwanStock:
      case RealtimeEvents.saveOfficeBoyToken:
      case RealtimeEvents.saveKitchenServeLog:
        await _handleDasterkhwanEvent(type, data);
        break;

      // ── LIBRARY EVENTS ───────────────────────────────────────────────────
      case RealtimeEvents.saveLibraryBook:
      case RealtimeEvents.saveLibraryIssue:
      case RealtimeEvents.deleteLibraryBook:
        await _handleLibraryEvent(type, data);
        break;

      // ── FACULTY & STAFF EVENTS ────────────────────────────────────────────
      case RealtimeEvents.saveFaculty:
      case RealtimeEvents.saveStaffProfile:
        await _handleStaffEvent(type, data);
        break;

      // ── TOKEN EXCEPTION EVENTS ───────────────────────────────────────────
      case RealtimeEvents.tokenExceptionRequest:
        await _handleTokenExceptionRequest(data, message);
        break;

      case RealtimeEvents.tokenExceptionApproved:
      case 'restriction_removed':
        await _handleTokenExceptionApproved(data, message);
        break;

      // A doctor's restock alert: kept on this PC so it survives the cloud list refresh and
      // a restart (it lived in screen memory only). Not re-opened once dismissed here.
      case RealtimeEvents.restockRequest:
        {
          final id = (data['id'] ?? data['requestId'])?.toString().trim() ?? '';
          if (id.isNotEmpty && !LocalStorageService.isLocalRequestDecided(id)) {
            final b = (message['branchId'] ?? data['branchId'] ?? '').toString();
            await LocalStorageService.saveRestockRequest(b, {...data, 'id': id});
          }
        }
        break;

      // Another dispenser dismissed a restock alert.
      case LocalStorageService.restockAcknowledgedEvent:
        {
          final id = (data['id'] ?? data['requestId'])?.toString().trim() ?? '';
          if (id.isNotEmpty) {
            final b = (message['branchId'] ?? data['branchId'] ?? '').toString();
            await LocalStorageService.saveRestockRequest(b, {
              'id': id,
              'status': 'acknowledged',
              'acknowledgedAt': data['acknowledgedAt'] ?? DateTime.now().toIso8601String(),
            });
          }
        }
        break;

      // A supervisor approved a patient edit: every desk applies it (only the receptionist
      // screen did, and only while open).
      case 'patient_edit_approved':
        {
          final pid = data['patientId']?.toString().trim() ?? '';
          final raw = data['changes'] ?? data['data'] ?? data['patient'];
          if (pid.isNotEmpty && raw is Map) {
            final changes = Map<String, dynamic>.from(raw);
            final b = (data['branchId'] ?? message['branchId'] ?? '').toString();
            await LocalStorageService.updatePatientWithCnicMigration(
              oldPatientId: pid,
              updatedPatient: {
                ...changes,
                if (b.isNotEmpty) 'branchId': b,
              },
              isFromSync: true,
            );
          }
        }
        break;

      // ── GENERIC WORKFLOW EVENTS (separate tracking box from edit-requests) ──
      case RealtimeEvents.workflowRequest:
      case RealtimeEvents.workflowDecision:
        await _handleWorkflowEvent(type, data);
        break;

      // ── SUPERVISOR EVENTS ─────────────────────────────────────────────────
      case RealtimeEvents.saveSupervisorAction:
      case RealtimeEvents.approveEditRequest:
      case RealtimeEvents.rejectEditRequest:
        await _handleSupervisorEvent(type, data);
        break;

      case 'welcome':
      case 'identify_request':
      case 'identified':
      case 'ping':
      case 'pong':
      case RealtimeEvents.clientCountUpdate:
        // ignore connection handshake / housekeeping messages
        break;

      default:
        if (kDebugMode) vprint('⚠️ Unhandled realtime event: $type');
    }
  }

  // ── Handlers ──────────────────────────────────────────────────────────────

  static Future<void> _handleSaveEntry(
    Map<String, dynamic> data,
    Map<String, dynamic> fullMessage,
  ) async {
    // CRITICAL: Extract branchId correctly from EITHER location
    final branchId = (fullMessage['branchId']?.toString() ??
                     data['branchId']?.toString() ??
                     '').toLowerCase().trim();

    final serial = data['serial']?.toString().trim();

    if (branchId.isEmpty || serial == null || serial.isEmpty) {
      if (kDebugMode) {
        vprint('❌ save_entry missing branchId or serial');
        vprint('   fullMessage branchId: ${fullMessage['branchId']}');
        vprint('   data branchId: ${data['branchId']}');
        vprint('   serial: $serial');
      }
      return;
    }

    // CRITICAL: Use CONSISTENT key format across all devices
    final uniqueKey = '$branchId-$serial';

    final parts = serial.split('-');
    final cleanDateKey = (parts.isNotEmpty && parts[0].toUpperCase() == 'X')
        ? (parts.length > 1 ? parts[1] : '')
        : (parts.isNotEmpty ? parts[0] : '');

    // Build complete entry data — merge everything
    final entryData = <String, dynamic>{
      'serial':       serial,
      'branchId':     branchId,
      'queueType':    data['queueType'] ?? 'zakat',
      'patientId':    data['patientId'] ?? '',
      // No 'Unknown' placeholder: it hid the real name sent as 'name', and saveEntryLocal
      // keeps an existing name or looks the patient up when this is missing.
      if (LocalStorageService.isValidPatientNameValue(data['patientName'] ?? data['name']))
        'patientName': LocalStorageService.resolveFirstValidPatientName([
          data['patientName'],
          data['name'],
          data['fullName'],
        ]),
      if (LocalStorageService.isValidCnicValue(data['patientCnic']) ||
          LocalStorageService.isValidCnicValue(data['cnic']) ||
          LocalStorageService.isValidCnicValue(data['guardianCnic']))
        'patientCnic': LocalStorageService.resolveFirstValidCnic([
          data['patientCnic'],
          data['cnic'],
          data['guardianCnic'],
        ]),
      'guardianCnic': data['guardianCnic'],
      'createdAt':    data['createdAt'] ?? data['time'],
      'status':       data['status'] ?? 'waiting',
      'vitals':       data['vitals'] ?? {},
      'createdBy':    data['createdBy'] ?? '',
      'createdByName':data['createdByName'] ?? '',
      'dateKey':      data['dateKey'] ?? cleanDateKey,
      if (data['session'] != null) 'session': data['session'],
      if (data['shift'] != null) 'shift': data['shift'],
    };

    // Add any additional fields from data not already included
    data.forEach((key, value) {
      if (!entryData.containsKey(key) && value != null) {
        entryData[key] = value;
      }
    });

    // Received from the LAN server, so the server already has this state: SyncService must
    // not push it back (that echo kept the LAN busy while uploads were failing).
    entryData['lanPushSig'] = LocalStorageService.lanPushSignature(entryData);

    // CRITICAL: Save via LocalStorageService.saveEntryLocal to enforce terminal status protection & auto-link prescriptions
    await LocalStorageService.saveEntryLocal(branchId, serial, entryData);

    if (kDebugMode) vprint('✅ ENTRY SAVED → $uniqueKey');

    // [GAP-RECOVERY] Token N arrived: check if ANY prior token 1..(N-1) is missing on this desk.
    // If so, ask the server for catch-up immediately!
    try {
      final upperSer = serial.toUpperCase().trim();
      final lastDash = upperSer.lastIndexOf('-');
      if (lastDash > 0) {
        final prefix = upperSer.substring(0, lastDash);
        final seqStr = upperSer.substring(lastDash + 1);
        final seq = int.tryParse(seqStr);
        // Replayed / catch-up copies must not trigger another catch-up (that looped forever).
        final isReplayCopy = fullMessage['isCatchUp'] == true ||
            fullMessage['_isReplay'] == true ||
            data['isCatchUp'] == true ||
            fullMessage['_serverPush'] == true;
        if (!isReplayCopy && seq != null && seq > 1 && seq <= 999) {
          const padWidth = 3;
          bool hasGap = false;
          final from = (seq - 20) > 1 ? seq - 20 : 1;
          for (int i = from; i < seq; i++) {
            final checkSerial = '$prefix-${i.toString().padLeft(padWidth, '0')}';
            if (LocalStorageService.getLocalEntry(branchId, checkSerial) == null &&
                !LocalStorageService.isSerialReversed(branchId, checkSerial)) {
              hasGap = true;
              break;
            }
          }
          if (hasGap) {
            RealtimeManager().requestCatchUp(branchId: branchId, reason: 'sequence_gap');
          }
        }
      }
    } catch (e, st) { logQuiet(e, st, 'realtime_router#1'); }

  }

  static Future<void> _handleDeleteEntry(Map<String, dynamic> data) async {
    final branchId = data['branchId']?.toString().toLowerCase().trim();
    final serial   = data['serial']?.toString().trim();

    if (branchId == null || branchId.isEmpty ||
        serial == null || serial.isEmpty) {
      if (kDebugMode) vprint('❌ delete_entry missing branchId or serial');
      return;
    }

    final key = '$branchId-$serial';
    await Hive.box(LocalStorageService.entriesBox).delete(key);
    if (kDebugMode) vprint('✅ ENTRY DELETED → $key');
  }

  static Future<void> _handleSavePrescription(
    Map<String, dynamic> data,
    Map<String, dynamic> fullMessage,
  ) async {
    final serial   = data['serial']?.toString().trim();
    final branchId = (fullMessage['branchId']?.toString() ??
                     data['branchId']?.toString() ??
                     '').toLowerCase().trim();

    if (serial == null || serial.isEmpty) {
      if (kDebugMode) vprint('❌ save_prescription missing serial');
      return;
    }

    // CRITICAL: Save prescription to its own box IMMEDIATELY
    // Stamp lanPushSig because this record arrived from the LAN server.
    await LocalStorageService.saveLocalPrescription({
      ...data,
      'lanPushSig': LocalStorageService.lanPushSignature(data),
    });

    // NEW: Handle medicine restriction for multi-day prescriptions
    _handleMedicineRestriction(data, fullMessage);

    // CRITICAL: Also update the entry status if we have branchId
    if (branchId.isNotEmpty) {
      final box = Hive.box(LocalStorageService.entriesBox);
      final normBranch = branchId.toLowerCase().trim();
      final normSerial = serial.toLowerCase().trim();

      bool found = false;
      // [PERF] Direct key lookups. This used to lower-case and compare every key of the whole
      // token history for each prescription message; a catch-up re-sends hundreds of them and
      // froze the desk for seconds.
      var keys = _entryKeysForSerial(box, normBranch, normSerial);
      // No token with this serial here (2026-12-04): fall back to the ONE token of the same
      // patient on the same visit day, and note it in the sync log. Never more than one.
      if (keys.isEmpty) {
        final day = PrescriptionTokenMatch.visitDateOf(data);
        final pick = day.isEmpty
            ? null
            : PrescriptionTokenMatch.pick(
                data, LocalStorageService.getLocalEntries(branchId, onlyDateKeys: {day}));
        final pickSerial = (pick?['serial'] ?? pick?['id'] ?? '').toString().trim();
        if (pickSerial.isNotEmpty) {
          keys = _entryKeysForSerial(box, normBranch, pickSerial.toLowerCase());
          data = {...data, 'serial': pickSerial, 'id': data['id'] ?? pickSerial, 'rxSerialSent': serial};
          SyncLog.write('[rx] prescription $serial matched no token; attached to $pickSerial '
              '(same patient ${PrescriptionTokenMatch.patientIdOf(data)}, day $day)');
        } else {
          SyncLog.write('[rx] prescription $serial matched no token in $branchId '
              '(patient ${PrescriptionTokenMatch.patientIdOf(data)}); kept in prescriptions only');
        }
      }
      for (final k in keys) {
        {
          final entry = box.get(k);
          if (entry is Map && LocalStorageService.mayReplacePrescription(data, entry['prescription'])) {
            final updated = Map<String, dynamic>.from(entry);
            final embeddedRx = LocalStorageService.prescriptionForEmbedding(data);
            updated['status']         = 'completed';
            updated['prescription']   = embeddedRx;
            updated['prescriptionId'] = data['id'] ?? serial;
            updated['completedAt']    =
                data['completedAt'] ?? DateTime.now().toIso8601String();
            if (data['updatedAt'] != null) updated['updatedAt'] = data['updatedAt'];
            final rxMeds = embeddedRx['medicines'] ?? embeddedRx['prescriptions'] ?? data['medicines'] ?? data['prescriptions'];
            if (rxMeds is List &&
                (rxMeds.isNotEmpty ||
                    LocalStorageService.isExplicitMedicineClear(embeddedRx,
                        entry['prescription'] is Map ? entry['prescription'] as Map : null))) {
              updated['medicines'] = rxMeds;
              updated['prescriptions'] = rxMeds;
            }
            if (data['daysOfMedicine'] != null) updated['daysOfMedicine'] = data['daysOfMedicine'];
            final docName = data['doctorName'] ?? data['prescribedBy'];
            if (docName != null) {
              updated['doctorName'] = docName;
              updated['prescribedBy'] = docName;
            }
            if (data['doctorId'] != null) updated['doctorId'] = data['doctorId'];
            if (data['diagnosis'] != null) updated['diagnosis'] = data['diagnosis'];
            final comp = data['complaint'] ?? data['condition'];
            if (comp != null) {
              updated['complaint'] = comp;
              updated['condition'] = comp;
            }
            updated['vitals'] = LocalStorageService.mergeVitalsPreservingReceptionist(
              data['vitals'],
              entry['vitals'],
            );
            // ⚠️ Strict Receptionist Name & CNIC Immutability on LAN prescription saves:
            final bestName = LocalStorageService.resolveFirstValidPatientName([
              entry['patientName'],
              entry['name'],
              entry['fullName'],
              data['patientName'],
              data['name'],
              data['fullName'],
            ]);
            if (bestName.isNotEmpty) {
              updated['patientName'] = bestName;
              updated['name'] = bestName;
            }
            final bestCnic = LocalStorageService.resolveFirstValidCnic([
              entry['patientCnic'],
              entry['cnic'],
              entry['guardianCnic'],
              data['patientCnic'],
              data['cnic'],
              data['guardianCnic'],
            ]);
            if (bestCnic.isNotEmpty) {
              updated['patientCnic'] = bestCnic;
              updated['cnic'] = bestCnic;
            }
            if (data['labResults'] != null) updated['labResults'] = data['labResults'];
            if (data['extraCharge'] != null) updated['extraCharge'] = data['extraCharge'];
            updated['lanPushSig']     = LocalStorageService.lanPushSignature(updated);

            await box.put(k, updated);
            found = true;
          }
        }
      }
      if (found) LocalStorageService.invalidateLocalEntriesCache();

      if (kDebugMode && found) {
        vprint('╔════════════════════════════════════════════════════════════╗');
        vprint('║ ✅ PRESCRIPTION SAVED TO HIVE (ROUTER)                    ║');
        vprint('╠════════════════════════════════════════════════════════════╣');
        vprint('║ Serial: $serial');
        vprint('║ Entry Status Updated: completed');
        vprint('║ Prescription ID: ${data['id'] ?? serial}');
        vprint('╚════════════════════════════════════════════════════════════╝');
      }
    }

  }

  static Future<void> _handleDeletePrescription(Map<String, dynamic> data) async {
    final id = data['id']?.toString();
    if (id != null && id.isNotEmpty) {
      await LocalStorageService.deleteLocalPrescription(id);
      if (kDebugMode) vprint('✅ PRESCRIPTION DELETED → $id');
    }
  }

  // Updated signature: now receives fullMessage to access _serverPush flag
  static Future<void> _handleDispenseCompleted(
    Map<String, dynamic> data,
    Map<String, dynamic> fullMessage,
  ) async {
    final branchId = (data['branchId']?.toString() ?? '').toLowerCase().trim();
    final serial   = data['serial']?.toString().trim();

    if (branchId.isEmpty || serial == null || serial.isEmpty) {
      if (kDebugMode) vprint('❌ dispense_completed missing branchId or serial');
      return;
    }

    final normBranch = branchId.toLowerCase().trim();
    var cleanSerial = serial.trim();
    if (cleanSerial.toLowerCase().startsWith('$normBranch-')) {
      cleanSerial = cleanSerial.substring(normBranch.length + 1).trim();
    }
    final normSerial = cleanSerial.toLowerCase();
    final normSerialUpper = cleanSerial.toUpperCase();
    final canonicalKey = '$normBranch-$normSerialUpper';
    final box        = Hive.box(LocalStorageService.entriesBox);
    dynamic targetKey = canonicalKey;
    dynamic existing = box.get(canonicalKey) ?? box.get('$normBranch-$cleanSerial');

    if (existing == null) {
      for (final k in box.keys) {
        final kStr = k.toString().toLowerCase().trim();
        if (kStr == canonicalKey.toLowerCase() ||
            kStr == '$normBranch-$normSerial' ||
            kStr == normSerial ||
            kStr.endsWith('-$normSerial') ||
            kStr.endsWith('-$normSerialUpper'.toLowerCase())) {
          targetKey = k;
          existing = box.get(k);
          break;
        }
      }
    }

    if (existing != null) {
      final updated = Map<String, dynamic>.from(existing);
      updated['dispenseStatus'] = 'dispensed';
      updated['status']         = 'completed';
      updated['dispensedAt']    =
          data['dispensedAt'] ?? DateTime.now().toIso8601String();
      updated['dispensedBy']    = data['dispensedBy'] ?? data['dispenserName'];
      updated['completedAt']    =
          data['completedAt'] ?? DateTime.now().toIso8601String();

      // Guard: enrich with any incoming clinical or creator metadata if existing lacked them
      for (final f in [
        'patientName', 'name', 'patientCnic', 'cnic', 'guardianCnic', 'guardianName',
        'doctorName', 'prescribedBy', 'doctorId', 'createdByName', 'receptionistName',
        'tokenBy', 'createdBy', 'receptionistId', 'campId', 'dispensaryId', 'dispensaryTag', 'session',
      ]) {
        if (data[f] != null && (updated[f] == null || updated[f] == '' || updated[f] == 'Unknown' || updated[f] == 'Unknown Patient')) {
          updated[f] = data[f];
        }
      }
      updated['lanPushSig'] = LocalStorageService.lanPushSignature(updated);

      await box.put(targetKey, updated);
      if (targetKey != canonicalKey) {
        await box.put(canonicalKey, updated);
      }

      if (kDebugMode) {
        vprint('╔════════════════════════════════════════════════════════════╗');
        vprint('║ ✅ DISPENSE COMPLETED (ROUTER)                            ║');
        vprint('╠════════════════════════════════════════════════════════════╣');
        vprint('║ Serial: $normSerialUpper');
        vprint('║ Entry Key: $canonicalKey');
        vprint('║ Dispensed By: ${data['dispensedBy']}');
        vprint('╚════════════════════════════════════════════════════════════╝');
      }
    } else {
      // Lookup prescription and dispensary records to ensure entry is not created bare
      final presc = LocalStorageService.getLocalPrescription(normSerialUpper, branchId: normBranch);
      final newEntry = <String, dynamic>{
        if (presc != null) ...presc,
        ...data,
        'branchId': normBranch,
        'serial': normSerialUpper,
        'dispenseStatus': 'dispensed',
        'status': 'completed',
        'dispensedAt': data['dispensedAt'] ?? DateTime.now().toIso8601String(),
        'dispensedBy': data['dispensedBy'] ?? data['dispenserName'],
        'completedAt': data['completedAt'] ?? DateTime.now().toIso8601String(),
      };
      newEntry['lanPushSig'] = LocalStorageService.lanPushSignature(newEntry);
      await box.put(canonicalKey, newEntry);
      if (kDebugMode) vprint('✅ Created dispensed entry for: $canonicalKey');
    }

    // Keep LocalStorageService canonical entriesBox updated & deduplicated
    try {
      await LocalStorageService.updateDispenseStatus(normBranch, normSerialUpper, 'dispensed', receivedViaLan: true);
    } catch (e, st) { logQuiet(e, st, 'realtime_router#2'); }

    // Also update dispensaryBox so all records screens reflect 'dispensed' instantly
    try {
      if (Hive.isBoxOpen(LocalStorageService.dispensaryBox)) {
        final dBox = Hive.box(LocalStorageService.dispensaryBox);
        for (final k in dBox.keys) {
          final kStr = k.toString().toLowerCase().trim();
          if (kStr.endsWith('_$normSerial') || kStr == normSerial || kStr.contains('-$normSerial')) {
            final dVal = dBox.get(k);
            if (dVal is Map) {
              final updatedD = Map<String, dynamic>.from(dVal);
              updatedD['dispenseStatus'] = 'dispensed';
              updatedD['status'] = 'completed';
              updatedD['dispensedAt'] = data['dispensedAt'] ?? DateTime.now().toIso8601String();
              updatedD['dispensedBy'] = data['dispensedBy'];
              await dBox.put(k, updatedD);
            }
          }
        }
      }
    } catch (e, st) { logQuiet(e, st, 'realtime_router#3'); }

    // Stock: the dispensing PC sends the exact movements it made (each with its own id), so
    // applying them here — even twice, or after a catch-up — takes the stock exactly once.
    // A dispense from an older app version (deductedBatches only) is turned into movements
    // with ids derived from the token, so its resend is also counted once.
    try {
      final moves = StockSync.movesOfDispense(data, fullMessage);
      if (moves.isNotEmpty) await StockSync.applyIncoming(moves);
    } catch (e) {
      if (kDebugMode) vprint('[Router] dispense stock movements failed: $e');
    }

    // [P2] Enqueue serial status patch for direct Firestore upload.
    // queueType and dateKey are pulled from the now-updated Hive entry
    // (or the just-fetched existing entry) so they are as accurate as possible.
    if (fullMessage['_serverPush'] != true) {
      final entryForQueue = existing != null
          ? Map<String, dynamic>.from(existing)
          : <String, dynamic>{};

      await _queueLanCopy({
        'type':      'update_serial_status',
        'branchId':  branchId,
        'serial':    serial,
        'queueType': entryForQueue['queueType'],  // resolved by SyncService if null
        'dateKey':   entryForQueue['dateKey'],     // resolved by SyncService if null
        'data': {
          'dispenseStatus': 'dispensed',
          'status':         'completed',
          'dispensedAt':    data['dispensedAt'] ?? DateTime.now().toIso8601String(),
          'dispensedBy':    data['dispensedBy'] ?? '',
          'completedAt':    data['completedAt'] ?? DateTime.now().toIso8601String(),
        },
      });
      if (kDebugMode) {
        vprint('[P2] Enqueued update_serial_status (dispense) for direct upload: $serial');
      }
    }
  }

  static void _handleMedicineRestriction(Map<String, dynamic> data, Map<String, dynamic> full) {
    // Check for daysOfMedicine (1 is default, 2+ is multi-day)
    final days = int.tryParse(data['daysOfMedicine']?.toString() ?? '1') ?? 1;
    if (days <= 1) return;

    final bId = (full['branchId']?.toString() ?? data['branchId']?.toString())
        ?.toLowerCase().trim();
    
    // Resolve individual patient identity (child vs adult)
    final pId = LocalStorageService.resolveIndividualPatientId(data);

    if (bId != null && bId.isNotEmpty && pId.isNotEmpty) {
      LocalStorageService.saveMedicineRestriction(
        branchId:     bId,
        patientId:    pId,
        daysCovered:  days,
        patientName:  (data['patientName'] ?? data['name'] ?? full['patientName'])?.toString(),
        guardianCnic: (data['guardianCnic'] ?? full['guardianCnic'])?.toString(),
        phone:        (data['phone'] ?? data['contactNumber'] ?? full['phone'])?.toString(),
      );
      if (kDebugMode) {
        vprint('💊 [Router] Multi-day restriction applied: $pId ($days days)');
      }
    }
  }

  // ── INVENTORY: handle incoming stock update from another LAN device ──────────
  //
  // Two sub-cases:
  //   (a) Full medicine data (new registration or replaced item) → saveLocalInventoryItem
  //   (b) Quantity delta only (add-stock) → updateLocalStockQuantity
  //
  // In both cases we also enqueue for Firestore sync so the server can
  // upload when connectivity is restored.
  static const String _appliedStockOpsBox = 'applied_stock_ops';

  static Future<bool> stockOpAlreadyApplied(String opId) async {
    try {
      final box = await LocalStorageService.ensureBoxOpen(_appliedStockOpsBox);
      return box.containsKey(opId);
    } catch (_) {
      return false;
    }
  }

  static Future<void> markStockOpApplied(String opId) async {
    try {
      final box = await LocalStorageService.ensureBoxOpen(_appliedStockOpsBox);
      await box.put(opId, DateTime.now().millisecondsSinceEpoch);
      // Keep it small: forget operations older than 14 days (checked every 500 writes).
      if (box.length % 500 == 0) {
        final cutoff = DateTime.now().subtract(const Duration(days: 14)).millisecondsSinceEpoch;
        final old = box.keys.where((k) {
          final v = box.get(k);
          return v is int && v < cutoff;
        }).toList();
        if (old.isNotEmpty) await box.deleteAll(old);
      }
    } catch (e, st) { logQuiet(e, st, 'realtime_router#4'); }
  }

  static Future<void> _handleSaveStockItem(
    Map<String, dynamic> data,
    Map<String, dynamic> fullMessage,
  ) async {
    // Only older app versions still send this (new ones send stock_moves / stock_details).
    // A full item updates details only; a restock delta becomes one movement, once.
    await StockSync.handleLegacyStockItem(data, fullMessage);
  }

  static Future<void> _handleDeleteStockItem(Map<String, dynamic> data) async {
    final medicineId = (data['id'] ?? data['medicineId'])?.toString().trim();
    if (medicineId == null || medicineId.isEmpty) return;
    final pool = StockPool.fromKey(data['pool']?.toString()) ?? StockPool.ofLegacyRecord(data);
    if (pool == null) return;
    await StockLedger.markDeleted(pool.key, medicineId);
    if (kDebugMode) vprint('✅ STOCK ITEM DELETED via LAN → ${pool.key}|$medicineId');
  }

  static Future<void> _handleProformaEvent(Map<String, dynamic> data) async {
    try {
      final code = (data['code'] ?? data['itemCode'] ?? data['barcode'] ?? '').toString().trim();
      if (code.isEmpty) return;
      if (!Hive.isBoxOpen(LocalStorageService.masterProformaBox)) {
        await Hive.openBox(LocalStorageService.masterProformaBox);
      }
      final box = Hive.box(LocalStorageService.masterProformaBox);
      final item = Map<String, dynamic>.from(data);
      item['code'] = code;
      item['itemCode'] = (item['itemCode'] ?? code).toString().trim();
      final rawBar = (item['barcode'] ?? item['rollNo'] ?? '').toString().trim();
      final normBar = MasterProformaService.normalizeProformaBarcode(rawBar);
      if (normBar != null) {
        item['barcode'] = normBar;
        item['rollNo'] = normBar;
      } else if (rawBar.isNotEmpty &&
          !rawBar.startsWith('MED-') &&
          !rawBar.startsWith('EQUIP-') &&
          (item['packBarcode'] == null || item['packBarcode'].toString().trim().isEmpty)) {
        item['packBarcode'] = rawBar;
      }
      item['isProformaMaster'] = true;
      await box.put('proforma:$code', LocalStorageService.sanitize(item));
      if (kDebugMode) vprint('✅ Master Proforma item saved via LAN → $code');
    } catch (e) {
      if (kDebugMode) vprint('❌ Error handling proforma event via LAN: $e');
    }
  }

  static Future<void> _handleTokenReversalApproved(Map<String, dynamic> data) async {
    try {
      final branchId = (data['branchId'] ?? '').toString();
      final serial = (data['tokenSerial'] ?? data['serial'] ?? data['tokenId'])?.toString().trim();
      if (serial == null || serial.isEmpty) return;

      await LocalStorageService.markSerialReversed(branchId, serial);
      await LocalStorageService.deleteLocalEntry(branchId, serial);
      await LocalStorageService.deleteLocalPrescription(serial);

      // Also mark request as approved in local_edit_requests if present
      final reqId = (data['requestId'] ?? data['id'])?.toString();
      if (reqId != null && reqId.isNotEmpty) {
        if (Hive.isBoxOpen('local_edit_requests')) {
          final box = Hive.box('local_edit_requests');
          final raw = box.get(reqId);
          if (raw is Map) {
            final updated = Map<String, dynamic>.from(raw);
            updated['status'] = 'approved';
            await box.put(reqId, updated);
          }
        }
      }
      if (kDebugMode) vprint('✅ Token reversal applied via LAN → $serial');
    } catch (e) {
      if (kDebugMode) vprint('❌ Error handling token reversal via LAN: $e');
    }
  }

  static Future<void> _handleRequestEvent(String type, Map<String, dynamic> data) async {
    try {
      final reqId = (data['requestId'] ?? data['id'] ?? data['docId'])?.toString();
      if (reqId == null || reqId.isEmpty) return;

      if (!Hive.isBoxOpen('local_edit_requests')) {
        await LocalStorageService.openBoxSafe('local_edit_requests');
      }
      final box = Hive.box('local_edit_requests');

      if (type == RealtimeEvents.requestCreated || type == 'request_created') {
        final existing = box.get(reqId) ??
            (Hive.isBoxOpen(LocalStorageService.restockRequestsBox) ? Hive.box(LocalStorageService.restockRequestsBox).get(reqId) : null);
        if (existing is Map) {
          final existingStatus = (existing['status'] ?? '').toString().toLowerCase().trim();
          if (LocalStorageService.isDecidedRequestStatus(existingStatus)) {
            return; // Never revert a decided request (approved, rejected, acknowledged) back to pending
          }
        }
        final reqMap = Map<String, dynamic>.from(data);
        reqMap['status'] ??= 'pending';
        await box.put(reqId, reqMap);
        if (kDebugMode) vprint('✅ Local edit request stored via LAN → $reqId');
      } else if (type == RealtimeEvents.requestApproved || type == 'request_approved' || type == 'token_reversal_approved') {
        final existing = box.get(reqId);
        final map = existing is Map ? Map<String, dynamic>.from(existing) : Map<String, dynamic>.from(data);
        map['status'] = 'approved';
        if (data['reviewedAt'] != null) map['reviewedAt'] = data['reviewedAt'];
        if (data['reviewedBy'] != null) map['reviewedBy'] = data['reviewedBy'];
        if (data['reviewedByName'] != null) map['reviewedByName'] = data['reviewedByName'];
        if (data['doctorReason'] != null) map['doctorReason'] = data['doctorReason'];
        await box.put(reqId, map);

        if (Hive.isBoxOpen(LocalStorageService.restockRequestsBox)) {
          final rBox = Hive.box(LocalStorageService.restockRequestsBox);
          final rExisting = rBox.get(reqId);
          if (rExisting is Map) {
            final rMap = Map<String, dynamic>.from(rExisting);
            rMap['status'] = 'approved';
            if (data['reviewedAt'] != null) rMap['reviewedAt'] = data['reviewedAt'];
            if (data['reviewedBy'] != null) rMap['reviewedBy'] = data['reviewedBy'];
            if (data['reviewedByName'] != null) rMap['reviewedByName'] = data['reviewedByName'];
            await rBox.put(reqId, rMap);
          }
        }
        if (Hive.isBoxOpen('app_settings')) await Hive.box('app_settings').delete('pending_exception_$reqId');
        if (kDebugMode) vprint('✅ Local edit request marked approved via LAN → $reqId');
      } else if (type == RealtimeEvents.requestRejected || type == 'request_rejected' || type == 'token_reversal_rejected') {
        final existing = box.get(reqId);
        final map = existing is Map ? Map<String, dynamic>.from(existing) : Map<String, dynamic>.from(data);
        map['status'] = 'rejected';
        if (data['reviewedAt'] != null) map['reviewedAt'] = data['reviewedAt'];
        if (data['reviewedBy'] != null) map['reviewedBy'] = data['reviewedBy'];
        if (data['reviewedByName'] != null) map['reviewedByName'] = data['reviewedByName'];
        if (data['doctorReason'] != null) map['doctorReason'] = data['doctorReason'];
        if (data['rejectionReason'] != null) map['rejectionReason'] = data['rejectionReason'];
        await box.put(reqId, map);

        if (Hive.isBoxOpen(LocalStorageService.restockRequestsBox)) {
          final rBox = Hive.box(LocalStorageService.restockRequestsBox);
          final rExisting = rBox.get(reqId);
          if (rExisting is Map) {
            final rMap = Map<String, dynamic>.from(rExisting);
            rMap['status'] = 'rejected';
            if (data['reviewedAt'] != null) rMap['reviewedAt'] = data['reviewedAt'];
            if (data['reviewedBy'] != null) rMap['reviewedBy'] = data['reviewedBy'];
            if (data['reviewedByName'] != null) rMap['reviewedByName'] = data['reviewedByName'];
            if (data['rejectionReason'] != null) rMap['rejectionReason'] = data['rejectionReason'];
            await rBox.put(reqId, rMap);
          }
        }
        if (Hive.isBoxOpen('app_settings')) await Hive.box('app_settings').delete('pending_exception_$reqId');
        if (kDebugMode) vprint('✅ Local edit request marked rejected via LAN → $reqId');
      }
    } catch (e) {
      if (kDebugMode) vprint('❌ Error handling request event via LAN: $e');
    }
  }

  static Future<void> _handleAttendanceEvent(String type, Map<String, dynamic> data) async {
    try {
      final punchData = data['data'] is Map ? Map<String, dynamic>.from(data['data']) : Map<String, dynamic>.from(data);
      final branchId = (punchData['branchId'] ?? data['branchId'] ?? '').toString().toLowerCase().trim();
      final empId = (punchData['employeeId'] ?? punchData['empId'] ?? punchData['userId'] ?? data['employeeId'] ?? punchData['pin'] ?? punchData['localId'] ?? punchData['id'] ?? '').toString();
      final dt = (punchData['date'] ?? punchData['dateKey'] ?? DateFormat('yyyy-MM-dd').format(DateTime.now())).toString();

      // Clock drift check (Pillar 2-E)
      final punchTimeStr = punchData['timestamp'] ?? punchData['time'] ?? punchData['punchTime'];
      if (punchTimeStr != null) {
        final punchTime = DateTime.tryParse(punchTimeStr.toString());
        if (punchTime != null) {
          final diff = DateTime.now().difference(punchTime).abs();
          if (diff.inMinutes > 15) {
            punchData['clock_drift_warning'] = true;
            punchData['drift_minutes'] = diff.inMinutes;
            if (kDebugMode) {
              vprint('⚠️ Biometric punch clock drift detected: ${diff.inMinutes} mins for employee $empId');
            }
          }
        }
      }

      final box = await LocalStorageService.openBoxSafe(LocalStorageService.attendanceBox);
      punchData['branchId'] = branchId;
      // A punch received over LAN is uploaded by the device that recorded it. Without
      // these flags every PC on the LAN queued the same punch and uploaded it again.
      punchData['syncStatus'] = 'synced';
      punchData['synced'] = true;
      punchData['pendingSync'] = false;
      punchData['receivedViaLan'] = true;
      final id = punchData['id']?.toString() ?? punchData['logId']?.toString() ?? (empId.isNotEmpty ? 'att_${branchId}_${empId}_$dt' : 'att_${DateTime.now().microsecondsSinceEpoch}');

      // Write locally to Hive box (Never re-broadcast on LAN to eliminate LAN Echo Loop - Pillar 2-A)
      await box.put(id, LocalStorageService.sanitize(punchData));

      if (kDebugMode) {
        vprint('✅ ATTENDANCE / BIOMETRIC EVENT saved locally via LAN → $type ($id)');
      }
    } catch (e) {
      if (kDebugMode) vprint('❌ _handleAttendanceEvent error: $e');
    }
  }

  static Future<void> _handleMadrassaEvent(String type, Map<String, dynamic> data) async {
    try {
      // Cache only: the PC that saved these uploads them.
      if (type == RealtimeEvents.saveMadrassaTeacherAttendance) {
        final branchId = data['branchId']?.toString() ?? '';
        final dateKey = (data['dateKey'] ?? data['date'])?.toString() ?? '';
        if (branchId.isNotEmpty && dateKey.isNotEmpty) {
          await MadrassaLocalStorage.cacheTeacherAttendance(branchId, dateKey, data);
        }
        return;
      }
      if (type == 'save_madrassa_holiday' || type == 'delete_madrassa_holiday') {
        final branchId = data['branchId']?.toString() ?? '';
        final id = data['id']?.toString() ?? '';
        if (branchId.isNotEmpty && id.isNotEmpty) {
          await MadrassaLocalStorage.cacheHoliday(branchId, id, type == 'delete_madrassa_holiday' ? null : data);
        }
        return;
      }
      if (type == RealtimeEvents.saveMadrassaStudent || type == RealtimeEvents.saveMadrassaAdmission) {
        final branchId = data['branchId']?.toString() ?? '';
        final studentId = data['studentId']?.toString() ?? data['id']?.toString() ?? '';
        if (branchId.isNotEmpty && studentId.isNotEmpty) {
          // The sender uploads it; arriving as 'pending' made every PC's backfill re-upload it.
          await MadrassaLocalStorage.cacheStudent(branchId, studentId, {
            ...data,
            'syncStatus': 'synced',
            'pendingSync': false,
          });
          if (kDebugMode) vprint('✅ MADRASSA STUDENT cached via LAN → $studentId');
          return;
        }
      }
      if (type == RealtimeEvents.saveMadrassaAttendance || type == RealtimeEvents.saveMadrassaDailyLog) {
        final branchId = data['branchId']?.toString() ?? '';
        final dateKey = data['date']?.toString() ?? data['dateKey']?.toString() ?? DateFormat('yyyy-MM-dd').format(DateTime.now());
        final logData = data['logData'] is Map
            ? Map<String, dynamic>.from(data['logData'])
            : (data['data'] is Map ? Map<String, dynamic>.from(data['data']) : data);
        if (branchId.isNotEmpty) {
          await MadrassaLocalStorage.cacheDailyLog(branchId, dateKey, logData);
          if (kDebugMode) vprint('✅ MADRASSA DAILY LOG cached via LAN → $dateKey');
          return;
        }
      }
      if (type == RealtimeEvents.saveMadrassaFeePayment) {
        final branchId = data['branchId']?.toString() ?? '';
        final year = (data['year'] as num?)?.toInt() ?? DateTime.now().year;
        final month = (data['month'] as num?)?.toInt() ?? DateTime.now().month;
        final studentId = data['studentId']?.toString() ?? '';
        final feeData = data['data'] is Map ? Map<String, dynamic>.from(data['data']) : data;
        if (branchId.isNotEmpty && studentId.isNotEmpty) {
          // Cache only: the PC that took the payment uploads it (madrassa items are never
          // dropped on LAN clients). Re-saving re-queued, re-broadcast and rewrote it.
          await MadrassaLocalStorage.cacheFeePayment(branchId, {
            ...feeData,
            'studentId': studentId,
            'year': year,
            'month': month,
          });
          if (kDebugMode) vprint('✅ MADRASSA FEE PAYMENT cached via LAN → $studentId ($year-$month)');
          return;
        }
      }
      if (type == RealtimeEvents.deleteMadrassaStudent) {
        final studentId = data['studentId']?.toString() ?? data['id']?.toString() ?? '';
        if (studentId.isNotEmpty) {
          final box = await LocalStorageService.ensureBoxOpen(LocalStorageService.madrassaStudentsBox);
          final cleanId = studentId.contains('__std__') ? studentId.split('__std__').last.trim() : studentId.trim();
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
          await box.flush();
          if (kDebugMode) vprint('✅ MADRASSA STUDENT permanently deleted via LAN → $studentId');
          return;
        }
      }
      if (type == RealtimeEvents.offboardMadrassaStudent) {
        final branchId = data['branchId']?.toString() ?? '';
        final studentId = data['studentId']?.toString() ?? data['id']?.toString() ?? '';
        final status = data['status']?.toString() ?? 'left';
        if (branchId.isNotEmpty && studentId.isNotEmpty) {
          final studentCache = MadrassaLocalStorage.getStudentCached(branchId, studentId);
          if (studentCache != null) {
            studentCache['status'] = status;
            studentCache['batch'] = status;
            if (data['effectiveDate'] != null) {
              studentCache['offboardedAt'] = data['effectiveDate'];
            }
            await MadrassaLocalStorage.cacheStudent(branchId, studentId, studentCache);
          }
          if (kDebugMode) vprint('✅ MADRASSA STUDENT offboarded via LAN → $studentId');
          return;
        }
      }
      final boxName = type == RealtimeEvents.saveMadrassaFee ? 'madrassa_fees' : 'madrassa_box';
      final box = await LocalStorageService.openBoxSafe(boxName);
      final id = data['id']?.toString() ?? data['receiptNo']?.toString() ?? data['admissionNo']?.toString() ?? 'mad_${DateTime.now().microsecondsSinceEpoch}';
      await box.put(id, LocalStorageService.sanitize(data));
      if (kDebugMode) vprint('✅ MADRASSA EVENT saved via LAN → $type ($id)');
    } catch (e) {
      if (kDebugMode) vprint('❌ _handleMadrassaEvent error: $e');
    }
  }

  static Future<void> _handleFinanceEvent(String type, Map<String, dynamic> data) async {
    try {
      String boxName = 'finance_entries';
      if (type == RealtimeEvents.saveExpense || type == RealtimeEvents.deleteExpense) {
        boxName = 'finance_expenses';
      } else if (type == RealtimeEvents.saveLoan || type == RealtimeEvents.deleteLoan) {
        boxName = 'finance_loans';
      }
      final box = await LocalStorageService.openBoxSafe(boxName);
      final id = data['id']?.toString() ?? 'fin_${DateTime.now().microsecondsSinceEpoch}';
      if (type == RealtimeEvents.deleteExpense || type == RealtimeEvents.deleteLoan) {
        await box.delete(id);
        if (kDebugMode) vprint('✅ FINANCE ITEM DELETED via LAN → $type ($id)');
      } else {
        await box.put(id, LocalStorageService.sanitize(data));
        if (kDebugMode) vprint('✅ FINANCE EVENT saved via LAN → $type ($id)');
      }
    } catch (e) {
      if (kDebugMode) vprint('❌ _handleFinanceEvent error: $e');
    }
  }

  static Future<void> _handleDonationEvent(String type, Map<String, dynamic> data) async {
    try {
      final box = await LocalStorageService.openBoxSafe(DonationsLocalStorage.donationsBox);
      final id = data['localId']?.toString() ?? data['id']?.toString() ?? data['receiptNoClean']?.toString() ?? 'don_${DateTime.now().microsecondsSinceEpoch}';
      final branchId = (data['branchId']?.toString() ?? LocalStorageService.getActiveBranchId() ?? '').toLowerCase().trim();
      final date = data['date']?.toString() ?? DateTime.now().toIso8601String().substring(0, 10);
      final hiveKey = data['hiveKey']?.toString() ?? '${branchId}_${date}_$id';
      // lanReceived: another PC took this donation and uploads it; this PC's backfill skips it.
      final sanitized = LocalStorageService.sanitize(data);
      await box.put(hiveKey, {...sanitized, 'lanReceived': true});
      await _queueLanCopy({
        'type': 'save_donation',
        'branchId': branchId,
        'localId': id,
        'hiveKey': hiveKey,
        'data': sanitized,
      });
      SyncService().triggerUpload(urgent: true);
      if (kDebugMode) vprint('✅ DONATION EVENT saved via LAN → $type ($hiveKey)');
    } catch (e) {
      if (kDebugMode) vprint('❌ _handleDonationEvent error: $e');
    }
  }

  static Future<void> _handleDonationBoxEvent(String type, Map<String, dynamic> data) async {
    try {
      if (type == RealtimeEvents.saveDonationBox) {
        final boxKey = (data['id'] ?? data['firestoreId'])?.toString() ?? '';
        if (boxKey.isEmpty) return; // older senders sent no id; never store under ''
        final box = DonationBox.fromMap(data, boxKey);
        final hiveBox = await LocalStorageService.openBoxSafe(DonationBoxStorage.boxesBoxName);
        await hiveBox.put(box.id, box.toMap());
        await _queueLanCopy({
          'type': 'save_donation_box',
          'entityId': box.id,
          'boxId': box.id,
          'branchId': box.branchId,
          'data': box.toMap(),
        });
        SyncService().triggerUpload(urgent: true);
        if (kDebugMode) vprint('✅ DONATION BOX saved via LAN → ${box.boxNumber}');
      } else if (type == RealtimeEvents.saveBoxOpening) {
        final openingKey = (data['id'] ?? data['firestoreId'])?.toString() ?? '';
        if (openingKey.isEmpty) return; // older senders sent no id; never store under ''
        final opening = BoxOpening.fromMap(data, openingKey);
        final openingsBox = await LocalStorageService.openBoxSafe(DonationBoxStorage.openingsBoxName);
        await openingsBox.put(opening.id, opening.toMap());
        await _queueLanCopy({
          'type': 'save_box_opening',
          'entityId': opening.id,
          'openingId': opening.id,
          'boxId': opening.boxId,
          'branchId': opening.branchId,
          'data': opening.toMap(),
        });
        SyncService().triggerUpload(urgent: true);
        if (kDebugMode) vprint('✅ BOX OPENING saved via LAN → ${opening.boxNumber} (${opening.amount})');
      }
    } catch (e) {
      if (kDebugMode) vprint('❌ _handleDonationBoxEvent error: $e');
    }
  }

  static Future<void> _handleDasterkhwanEvent(String type, Map<String, dynamic> data) async {
    try {
      if (type == RealtimeEvents.saveOfficeBoyToken) {
        final tokenBox = await LocalStorageService.openBoxSafe('dasterkhwaan_tokens');
        final isReverse = data['action'] == 'reverse';
        final branchId = data['branchId']?.toString() ?? '';
        final dateKey = data['dateKey']?.toString() ?? DateTime.now().toIso8601String().substring(0, 10);

        if (isReverse) {
          final tokenIds = List<String>.from((data['tokenIds'] as List? ?? []).map((e) => e.toString()));
          for (final tid in tokenIds) {
            await tokenBox.delete(tid);
          }
          final revBatchId = data['batchId']?.toString() ?? 'rev_${branchId}_${dateKey}_${tokenIds.join('_')}';
          await _queueLanCopy({
            'type': 'reverse_dasterkhwan_tokens',
            'entityId': revBatchId,
            'branchId': branchId,
            'dateKey': dateKey,
            'data': data,
          });
          SyncService().triggerUpload(urgent: true);
          if (kDebugMode) vprint('✅ DASTERKHWAAN TOKENS REVERSED via LAN → ${tokenIds.length} tokens');
        } else {
          final tokensList = List<dynamic>.from(data['tokens'] as List? ?? []);
          final myDevice = await PreLoginSecurityService.getDeviceId();
          for (final t in tokensList) {
            if (t is Map) {
              final tMap = Map<String, dynamic>.from(t);
              final tid = tMap['id']?.toString() ?? 'dst_${DateTime.now().microsecondsSinceEpoch}';
              // This PC's own tokens coming back (e.g. a catch-up after a reconnect, when the
              // echo filter by connection id no longer matches): keep our own record. Marking
              // it lanReceived made this PC treat its own tokens as another PC's, so they were
              // never uploaded.
              final origin = (tMap['originDevice'] ?? '').toString();
              if (origin.isNotEmpty && origin == myDevice) continue;
              // The issuing PC uploads this token; mark the copy so no backfill here re-uploads it.
              tMap['lanReceived'] = true;
              await tokenBox.put(tid, LocalStorageService.sanitize(tMap));
            }
          }
          final firstNum = tokensList.isNotEmpty && tokensList.first is Map ? (tokensList.first['number'] ?? '') : '';
          final lastNum = tokensList.isNotEmpty && tokensList.last is Map ? (tokensList.last['number'] ?? '') : '';
          final batchId = data['batchId']?.toString() ?? 'dst_batch_${branchId}_${dateKey}_${firstNum}_$lastNum';
          await _queueLanCopy({
            'type': 'save_dasterkhwan_tokens',
            'entityId': batchId,
            'branchId': branchId,
            'dateKey': dateKey,
            'data': data,
          });
          SyncService().triggerUpload(urgent: true);
          if (kDebugMode) vprint('✅ DASTERKHWAAN TOKENS SAVED via LAN → ${tokensList.length} tokens');
        }
        return;
      }

      if (type == RealtimeEvents.saveKitchenServeLog) {
        final tokenBox = await LocalStorageService.openBoxSafe('dasterkhwaan_tokens');
        final tokenId = data['tokenId']?.toString();
        if (tokenId != null && tokenId.isNotEmpty) {
          final existing = tokenBox.get(tokenId);
          if (existing is Map) {
            final updated = Map<String, dynamic>.from(existing)
              ..['served'] = true
              ..['servedTime'] = data['timestamp'] ?? DateTime.now().toIso8601String();
            await tokenBox.put(tokenId, updated);
          }
        }
        await _queueLanCopy({
          'type': 'serve_dasterkhwan_token',
          'branchId': data['branchId']?.toString() ?? '',
          'dateKey': data['dateKey']?.toString() ?? DateTime.now().toIso8601String().substring(0, 10),
          'data': data,
        });
        SyncService().triggerUpload(urgent: true);
        if (kDebugMode) vprint('✅ DASTERKHWAAN KITCHEN SERVE LOG saved via LAN → $tokenId');
        return;
      }

      final box = await LocalStorageService.openBoxSafe('dasterkhwaan_entries');
      final id = data['id']?.toString() ?? 'das_${DateTime.now().microsecondsSinceEpoch}';
      await box.put(id, LocalStorageService.sanitize(data));
      if (kDebugMode) vprint('✅ DASTERKHWAAN EVENT saved via LAN → $type ($id)');
    } catch (e) {
      if (kDebugMode) vprint('❌ _handleDasterkhwanEvent error: $e');
    }
  }

  static Future<void> _handleSupervisorEvent(String type, Map<String, dynamic> data) async {
    try {
      final box = await LocalStorageService.openBoxSafe('local_edit_requests');
      final id = data['requestId']?.toString() ?? data['id']?.toString() ?? 'sup_${DateTime.now().microsecondsSinceEpoch}';
      await box.put(id, LocalStorageService.sanitize(data));
      if (kDebugMode) vprint('✅ SUPERVISOR EVENT saved via LAN → $type ($id)');
    } catch (e) {
      if (kDebugMode) vprint('❌ _handleSupervisorEvent error: $e');
    }
  }

  static Future<void> _handleWorkflowEvent(
      String type, Map<String, dynamic> data) async {
    try {
      final box = await LocalStorageService.openBoxSafe('local_workflow_requests');
      final requestId = (data['requestId'] ?? data['id'])?.toString();
      if (requestId == null || requestId.isEmpty) return;
      final existing = box.get(requestId);
      final merged = <String, dynamic>{
        if (existing is Map) ...Map<String, dynamic>.from(existing),
        ...data,
        'eventType': type,
        'updatedAt': DateTime.now().toIso8601String(),
      };
      await box.put(requestId, LocalStorageService.sanitize(merged));
    } catch (e) {
      if (kDebugMode) vprint('❌ _handleWorkflowEvent error: $e');
    }
  }

  static Future<void> _handleLibraryEvent(String type, Map<String, dynamic> data) async {
    try {
      final box = await LocalStorageService.openBoxSafe('library_box');
      final id = data['id']?.toString() ?? data['bookId']?.toString() ?? 'lib_${DateTime.now().microsecondsSinceEpoch}';
      if (type == RealtimeEvents.deleteLibraryBook) {
        await box.delete(id);
        if (kDebugMode) vprint('✅ LIBRARY BOOK DELETED via LAN → $id');
      } else {
        await box.put(id, LocalStorageService.sanitize(data));
        if (kDebugMode) vprint('✅ LIBRARY EVENT saved via LAN → $type ($id)');
      }
    } catch (e) {
      if (kDebugMode) vprint('❌ _handleLibraryEvent error: $e');
    }
  }

  static Future<void> _handleStaffEvent(String type, Map<String, dynamic> data) async {
    try {
      final box = await LocalStorageService.openBoxSafe(LocalStorageService.usersBox);
      final id = data['uid']?.toString() ?? data['id']?.toString() ?? 'usr_${DateTime.now().microsecondsSinceEpoch}';
      await box.put(id, LocalStorageService.sanitize(data));
      if (kDebugMode) vprint('✅ STAFF/FACULTY PROFILE saved via LAN → $type ($id)');
    } catch (e) {
      if (kDebugMode) vprint('❌ _handleStaffEvent error: $e');
    }
  }

  static Future<void> _handleTokenExceptionApproved(
    Map<String, dynamic> data,
    Map<String, dynamic> fullMessage,
  ) async {
    final branchId = (fullMessage['branchId']?.toString() ??
                     data['branchId']?.toString() ??
                     '').toLowerCase().trim();
    final patientId = (data['patientId'] ?? data['id'])?.toString();
    final reason = data['reason']?.toString() ?? 'Approved by Doctor';
    final approvedBy = (data['approvedBy'] ?? data['doctorName'])?.toString() ?? 'Doctor';
    final requestId = (data['requestId'] ?? data['docId'])?.toString();

    // The day the exception is for. Catch-ups re-send old approvals; yesterday's approval
    // must not become an exception for today.
    String? forDay = data['dateKey']?.toString().trim();
    if (forDay == null || forDay.isEmpty) {
      final at = DateTime.tryParse(
          (data['approvedAt'] ?? data['reviewedAt'] ?? data['createdAt'] ?? '').toString());
      if (at != null) forDay = CampSessionService.resolveShiftAndDateKey(at, branchId).dateKey;
    }
    // The shift's date, as the token desk looks exceptions up (a night shift after midnight).
    final today = CampSessionService.resolveShiftAndDateKey(null, branchId).dateKey;
    final isForToday = forDay == null || forDay.isEmpty || forDay == today;

    if (isForToday && branchId.isNotEmpty && patientId != null && patientId.isNotEmpty) {
      await LocalStorageService.grantTokenException(
        branchId,
        patientId,
        dateKey: today,
        reason: reason,
        approvedBy: approvedBy,
        requestId: requestId,
      );
      if (kDebugMode) vprint('✅ TOKEN EXCEPTION APPROVED & GRANTED → $branchId-$patientId ($reason)');
    }
    // The receptionist's own copy of the request (and the server's) must show the decision,
    // or it stays pending on screen and in their upload queue.
    if (requestId != null && requestId.isNotEmpty) {
      await LocalStorageService.markLocalRequestDecided(requestId, 'approved', fields: {
        'doctorReason': reason,
        'approvedBy': approvedBy,
        'reviewedAt': data['approvedAt'] ?? DateTime.now().toIso8601String(),
      });
    }
  }

  static Future<void> _handleTokenExceptionRequest(
    Map<String, dynamic> data,
    Map<String, dynamic> fullMessage,
  ) async {
    final requestId = data['requestId']?.toString() ??
        'local_${DateTime.now().millisecondsSinceEpoch}';
    // A replayed request (outbox resend, catch-up) must not come back after it was decided.
    if (LocalStorageService.isLocalRequestDecided(requestId)) return;
    final localReq = <String, dynamic>{
      'id':          requestId,
      'requestType': 'token_exception',
      'status':      'pending',
      'patientId':   data['patientId'] ?? '',
      'patientName': data['patientName'] ?? 'Unknown',
      'restriction': data['restriction'],
      'branchId':    fullMessage['branchId'] ?? data['branchId'] ?? '',
      'requestedAt': DateTime.now().toIso8601String(),
    };
    if (Hive.isBoxOpen('app_settings')) {
      await Hive.box('app_settings').put(
          'pending_exception_$requestId',
          LocalStorageService.sanitize(localReq));
      if (kDebugMode) vprint('✅ TOKEN EXCEPTION REQUEST STORED LOCALLY → $requestId');
    }
  }

  static Future<void> _handleSaveEmployee(
    Map<String, dynamic> data,
    Map<String, dynamic> fullMessage,
  ) async {
    final localId = data['localId']?.toString() ?? data['id']?.toString();
    if (localId == null || localId.isEmpty) return;

    // Permanently reject placeholder ghost employees received over LAN
    if (FinanceLocalStorage.isPlaceholderEmployee(data)) return;
    // A deleted employee never comes back through an old LAN message (catch-up / replay).
    if (FinanceLocalStorage.isEmployeeDeleted(localId)) return;

    try {
      if (!Hive.isBoxOpen(LocalStorageService.employeesBox)) {
        await LocalStorageService.openBoxSafe(LocalStorageService.employeesBox);
      }
      final empBox = Hive.box(LocalStorageService.employeesBox);
      final existing = empBox.get(localId);
      // An older copy never overwrites a newer local edit.
      if (existing is Map) {
        final mine = FinanceLocalStorage.employeeUpdatedAt(existing);
        final theirs = FinanceLocalStorage.employeeUpdatedAt(data);
        if (mine != null && theirs != null && theirs.isBefore(mine)) return;
      }

      final record = existing is Map
          ? (Map<String, dynamic>.from(existing)..addAll(data))
          : Map<String, dynamic>.from(data);
      record['id'] = localId;
      record['localId'] = localId;
      record['syncStatus'] = 'synced';
      await empBox.put(localId, LocalStorageService.sanitize(record));

      final pin = (record['biometricPin'] ?? record['pin'])?.toString().trim() ?? '';
      if (pin.isNotEmpty && Hive.isBoxOpen(LocalStorageService.biometricCredentialsBox)) {
        final credBox = Hive.box(LocalStorageService.biometricCredentialsBox);
        final isTeacher = (record['role']?.toString().toLowerCase().contains('teacher') == true) ||
            (record['department']?.toString().toLowerCase().contains('teacher') == true);
        await credBox.put(localId, {
          'id': localId,
          'biometricPin': pin,
          'entityId': localId,
          'entityName': record['name']?.toString() ?? 'Employee',
          'entityType': isTeacher ? 'teacher' : 'employee',
          'branchId': record['branchId']?.toString() ?? 'karachi',
          'enrolledAt': record['createdAt']?.toString() ?? DateTime.now().toIso8601String(),
          'active': record['isActive'] != false,
        });
      }
      if (kDebugMode) vprint('✅ EMPLOYEE SYNCED OVER LAN: ${record["name"]} ($localId)');
    } catch (e) {
      if (kDebugMode) vprint('❌ Error saving employee over LAN: $e');
    }
  }

  static Future<void> _handleDeleteEmployee(
    Map<String, dynamic> data,
    Map<String, dynamic> fullMessage,
  ) async {
    final localId = data['localId']?.toString() ?? data['id']?.toString();
    if (localId == null || localId.isEmpty) return;

    try {
      // Only a real delete (not a branch transfer) goes on the deleted list.
      if (data['permanent'] == true) {
        await FinanceLocalStorage.addDeletedEmployeeTombstone(localId);
      }
      if (Hive.isBoxOpen(LocalStorageService.employeesBox)) {
        await Hive.box(LocalStorageService.employeesBox).delete(localId);
      }
      if (Hive.isBoxOpen(LocalStorageService.biometricCredentialsBox)) {
        await Hive.box(LocalStorageService.biometricCredentialsBox).delete(localId);
      }
      if (kDebugMode) vprint('✅ EMPLOYEE DELETED OVER LAN: $localId');
    } catch (e) {
      if (kDebugMode) vprint('❌ Error deleting employee over LAN: $e');
    }
  }
}

// ── Entries-box keys of one token ───────────────────────────────────────────────
//
// A prescription must update EVERY stored copy of its token: the same token can sit under
// more than one key (branch key, camp key, legacy key). The rule for "a copy of this token"
// is unchanged from the original code:
//     key == '<branch>-<serial>'  ||  key == '<serial>'  ||  key ends with '-<serial>'
// (compared in lower case). Originally that test ran over every key of the whole token
// history for each prescription message; a catch-up re-sends hundreds of them. Now the keys
// are grouped once by their last "-" segment (the token number) and kept up to date from the
// box's own change events, so the same test runs over a few hundred keys instead of all.

Box? _serialIdxBox;
Map<String, Set<dynamic>> _serialIdx = {};
StreamSubscription<BoxEvent>? _serialIdxSub;

String _lastKeySegment(String lowerKey) {
  final i = lowerKey.lastIndexOf('-');
  return i < 0 ? lowerKey : lowerKey.substring(i + 1);
}

void _ensureSerialIndex(Box box) {
  if (identical(_serialIdxBox, box)) return;
  _serialIdxSub?.cancel();
  _serialIdxBox = box;
  final idx = <String, Set<dynamic>>{};
  for (final k in box.keys) {
    idx.putIfAbsent(_lastKeySegment(k.toString().toLowerCase().trim()), () => <dynamic>{}).add(k);
  }
  _serialIdx = idx;
  _serialIdxSub = box.watch().listen((e) {
    final seg = _lastKeySegment(e.key.toString().toLowerCase().trim());
    if (e.deleted) {
      _serialIdx[seg]?.remove(e.key);
    } else {
      _serialIdx.putIfAbsent(seg, () => <dynamic>{}).add(e.key);
    }
  }, onError: (_) {});
}

/// Every entries-box key that holds the token [normSerial] (lower case), by the original rule.
List<dynamic> _entryKeysForSerial(Box box, String normBranch, String normSerial) {
  _ensureSerialIndex(box);
  bool isCopy(dynamic k) {
    final kStr = k.toString().toLowerCase().trim();
    return kStr == '$normBranch-$normSerial' || kStr == normSerial || kStr.endsWith('-$normSerial');
  }

  final out = <dynamic>{
    for (final k in _serialIdx[_lastKeySegment(normSerial)] ?? const <dynamic>{})
      if (box.containsKey(k) && isCopy(k)) k,
  };
  // A key written a moment ago may not have reached the index yet (change events arrive on
  // the next turn of the event loop): look the usual key shapes up directly as well.
  final up = normSerial.toUpperCase();
  for (final k in <String>{'$normBranch-$up', '$normBranch-$normSerial', '${normBranch.toUpperCase()}-$up', up, normSerial}) {
    if (box.containsKey(k) && isCopy(k)) out.add(k);
  }
  return out.toList();
}

/// Public form for the LAN server (server.dart, 2026-12-04): the keys of token [normSerial],
/// SORTED the way Hive orders string keys, so `.first` is the key the old full walk
/// (`for (k in box.keys) if (rule) {…; break;}`) stopped at.
List<dynamic> entryKeysForSerialInKeyOrder(Box box, String normBranch, String normSerial) {
  final keys = _entryKeysForSerial(box, normBranch, normSerial);
  keys.sort((a, b) => a.toString().compareTo(b.toString()));
  return keys;
}

// ── Entries-box keys by entryUid (2026-12-04) ──────────────────────────────────
// The LAN server looked a token up by `entryUid` with a walk over the WHOLE token history
// per prescription / dispense message (server freeze log 2026-12-04: a desk re-sending
// ~2,600 prescriptions → 50–75 s freezes). The index maps uid → keys and is kept current
// from the box's change events; every hit is checked against the CURRENT value.

Box? _uidIdxBox;
final Map<String, Set<dynamic>> _uidIdx = {};
final Map<dynamic, String> _uidOfKey = {};
StreamSubscription<BoxEvent>? _uidIdxSub;

String _uidOf(dynamic v) => v is Map ? (v['entryUid']?.toString().trim() ?? '') : '';

void _indexUid(dynamic key, dynamic value) {
  final old = _uidOfKey.remove(key);
  if (old != null) _uidIdx[old]?.remove(key);
  final uid = _uidOf(value);
  if (uid.isEmpty) return;
  _uidOfKey[key] = uid;
  _uidIdx.putIfAbsent(uid, () => <dynamic>{}).add(key);
}

void _ensureUidIndex(Box box) {
  if (identical(_uidIdxBox, box)) return;
  _uidIdxSub?.cancel();
  _uidIdxBox = box;
  _uidIdx.clear();
  _uidOfKey.clear();
  for (final k in box.keys) {
    _indexUid(k, box.get(k));
  }
  _uidIdxSub = box.watch().listen((e) => _indexUid(e.key, e.deleted ? null : e.value), onError: (_) {});
}

/// The first key (Hive key order) whose CURRENT value has `entryUid == uid`, or null —
/// the same answer as the old full walk.
dynamic entryKeyForUid(Box box, String uid) {
  if (uid.isEmpty) return null;
  _ensureUidIndex(box);
  final hits = [
    for (final k in _uidIdx[uid] ?? const <dynamic>{})
      if (_uidOf(box.get(k)) == uid) k
  ]..sort((a, b) => a.toString().compareTo(b.toString()));
  return hits.isEmpty ? null : hits.first;
}

/// For the tests: the plain full scan the index replaces.
@visibleForTesting
List<dynamic> entryKeysForSerialByScan(Box box, String normBranch, String normSerial) => box.keys.where((k) {
      final kStr = k.toString().toLowerCase().trim();
      return kStr == '$normBranch-$normSerial' || kStr == normSerial || kStr.endsWith('-$normSerial');
    }).toList();

@visibleForTesting
List<dynamic> entryKeysForSerialIndexed(Box box, String normBranch, String normSerial) =>
    _entryKeysForSerial(box, normBranch, normSerial);