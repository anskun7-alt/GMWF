// lib/realtime/server_sync_manager.dart
//
// [ARCH DECISION] This ServerSyncManager is dead code as of 2026-08-27 (only its static initHive helper is called at startup).
// The live ServerSyncManager is embedded in lib/pages/server.dart (Server Dashboard).
//
// FULLY UPDATED — Deduplication, User Attribution, Failed Box & Complete Downloads
//
// EXISTING (preserved):
//
//   [USER-TRACK] Full user identity captured per message.
//     - _connectedUsers map tracks {username, role, branchId, clientId}
//       for every identified socket.
//     - Every _interceptMessage() call resolves the performer:
//         primary:  _senderUsername from enriched message
//         fallback: stored connection identity from _connectedUsers
//         last:     'unknown_<clientId>'
//     - All save operations (_saveEntry, _savePrescription, _saveDispense,
//       _savePatient, _saveDispensaryRecord) embed:
//           performedBy, performedByRole, performedByClientId, performedAt
//     - _executeOp() writes these audit fields to Firestore.
//
//   [FAIL-BOX] Dead-letter box 'server_sync_failed'
//     - Operations that exhaust max attempts (5) are moved to the failed
//       box with failedAt, reason, originalKey metadata — instead of being
//       silently deleted.
//     - retryFailedBox() moves entries back to the main queue.
//     - Called automatically on every connectivity-restore event.
//
// NEW IN THIS REVISION:
//
//   [DOWNLOADS] All previously-stubbed download methods are now fully
//     implemented:
//       _downloadTodayTokens()     — fetches today's serials for all queue types
//       _downloadPatients()        — fetches all patients for the branch
//       _downloadInventory()       — fetches all inventory items
//       _downloadPrescriptions()   — fetches all CNIC-keyed prescriptions
//       _downloadTodayDispensary() — fetches today's dispensary records

import 'package:gmwf/services/injection_visit.dart';
import 'package:gmwf/utils/quiet_log.dart';
import 'package:gmwf/utils/ui_stall_monitor.dart';
import 'package:gmwf/services/network_health_service.dart';
import 'dart:async';
import 'package:gmwf/services/finance_local_storage.dart';
import 'package:gmwf/services/deleted_records.dart';
import 'package:gmwf/services/user_record_rules.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:intl/intl.dart';

import '../services/local_storage_service.dart';
import '../services/medicine_block.dart';
import '../services/serial_branch.dart';
import '../services/patient_record_rules.dart';
import '../services/queue_rx_compact.dart';
import '../services/camp_session_service.dart';
import '../services/quota_service.dart';
import '../services/cloud/cloud_db.dart';
import '../services/cloud/sync_log.dart';
import '../services/stock/days_given.dart';
import '../services/stock_floor.dart';
import '../services/sync_service.dart';
import '../pages/madrassa/utils/madrassa_local_storage.dart';
import 'lan_server.dart';
import 'realtime_events.dart';

// ── Lightweight user context record ───────────────────────────────────────────
class _UserContext {
  final String username;
  final String role;
  final String clientId;

  const _UserContext({
    required this.username,
    required this.role,
    required this.clientId,
  });

  Map<String, dynamic> toAuditMap() => {
    'performedBy':         username,
    'performedByRole':     role,
    'performedByClientId': clientId,
    'performedAt':         DateTime.now().toIso8601String(),
  };
}

class ServerSyncManager {
  // ── Singleton ──────────────────────────────────────────────────────────────
  static final ServerSyncManager _i = ServerSyncManager._();
  factory ServerSyncManager() => _i;
  ServerSyncManager._();

  // ── State ──────────────────────────────────────────────────────────────────
  LanServer? _server;
  String? _branchId;
  bool _running   = false;
  bool _uploading = false;

  Function(Map<String, dynamic>)? _prevOnMessage;
  Function(String socketId, Map<String, dynamic>)? _prevOnConnected;
  Function(String socketId)? _prevOnDisconnected;

  Timer? _syncTimer;
  Timer? _downloadTimer;
  Timer? _catchUpTimer;
  StreamSubscription? _connSub;

  final Map<String, Map<String, dynamic>> _pendingPrescriptions = {};

  // Per-client serial tracking
  final Map<String, Set<String>> _clientSeenSerials = {};
  static const int _maxSeenPerClient = 2000;
  DateTime? _lastTokenDownloadTime;

  // [USER-TRACK] Connected user identity by socketId
  final Map<String, _UserContext> _connectedUsers = {};

  static const _serverQueueBox  = 'server_sync_queue';
  static const _editRequestsBox = 'local_edit_requests';
  static const _failedBox       = 'server_sync_failed';

  final _db = FirebaseFirestore.instance;

  // ── Queue-type resolver ────────────────────────────────────────────────────
  static String resolveQueueType(String? raw) {
    if (raw == null || raw.trim().isEmpty) return 'zakat';
    final s = raw.toLowerCase().trim();
    if (s == 'non-zakat' || s == 'non zakat' || s == 'nonzakat' ||
        s == 'non_zakat' || s.startsWith('non')) {
      return 'non-zakat';
    }
    if (s == 'gmwf' || s == 'gm wf' || s == 'gm-wf' || s == 'gm_wf') return 'gmwf';
    if (s == 'zakat') return 'zakat';
    debugPrint('[SSM] ⚠️ Unknown queueType "$raw" — defaulting to zakat');
    return 'zakat';
  }

  static String _dateKeyFromSerial(String serial, String fallback) {
    if (serial.contains('-')) {
      final parts = serial.split('-');
      if (parts.isNotEmpty) {
        final part = parts[0].toUpperCase() == 'X'
            ? (parts.length > 1 ? parts[1] : '')
            : parts[0];
        if (part.length == 6 && int.tryParse(part) != null) return part;
      }
    }
    return fallback;
  }

  // ── Public API ─────────────────────────────────────────────────────────────
  Future<void> start({
    required LanServer server,
    required String branchId,
  }) async {
    final cleanBranch = branchId.toLowerCase().trim();

    if (_running && _branchId == cleanBranch && _server == server) {
      debugPrint('[SSM] Already running for branch $cleanBranch — skipping');
      return;
    }

    stop();

    _server   = server;
    _branchId = cleanBranch;
    _running  = true;
    _clientSeenSerials.clear();
    _connectedUsers.clear();

    debugPrint('╔══════════════════════════════════════════════════════╗');
    debugPrint('║  ServerSyncManager  STARTED  branch: $_branchId');
    debugPrint('╚══════════════════════════════════════════════════════╝');

    _prevOnMessage = server.onMessageReceived;
    server.onMessageReceived = (msg) {
      _interceptMessage(msg);
      _prevOnMessage?.call(msg);
    };

        _prevOnConnected = server.onClientConnected;
    server.onClientConnected = (socketId, info) {
      _clientSeenSerials[socketId] = {};

      // [USER-TRACK] Store identity for this socket as fallback source.
      final username = (info['username'] as String?)?.trim() ?? '';
      final role     = (info['role']     as String?)?.trim() ?? 'unknown';
      final clientId = (info['clientId'] as String?)?.trim() ?? socketId;
      _connectedUsers[socketId] = _UserContext(
        username: username.isNotEmpty ? username : role,
        role:     role,
        clientId: clientId,
      );

      _prevOnConnected?.call(socketId, info);

      // Immediately push catch-up to the connecting client from authoritative local Hive cache.
      _pushCatchUpToSocket(socketId, info).ignore();

      // Refresh today's tokens from Firestore in the background if cooldown has passed
      Future.delayed(const Duration(milliseconds: 500), () async {
        if (!_running) return;
        await _downloadTodayTokens();
      });
    };

    _prevOnDisconnected = server.onClientDisconnected;
    server.onClientDisconnected = (socketId) {
      _clientSeenSerials.remove(socketId);
      _connectedUsers.remove(socketId);
      debugPrint('[SSM] Cleaned seen-set & user for disconnected: $socketId');
      _prevOnDisconnected?.call(socketId);
    };

    // Revive any items stuck by the old infinite-retry bug BEFORE the first upload pass.
    _recoverStuckServerQueue();
    purgeDuplicateServerQueue().ignore();
    _uploadQueue().ignore();

    _syncTimer = Timer.periodic(const Duration(seconds: 10), (_) {
      if (_running) _uploadQueue().ignore();
    });

    _connSub = Connectivity().onConnectivityChanged.listen((results) {
      final online = results.any((r) => r != ConnectivityResult.none);
      if (online && _running) {
        retryFailedBox();
        _uploadQueue().ignore();
      }
    });
  }

  void stop() {
    _running = false;
    _syncTimer?.cancel();
    _downloadTimer?.cancel();
    _catchUpTimer?.cancel();
    _connSub?.cancel();
    _clientSeenSerials.clear();
    _connectedUsers.clear();

    if (_server != null) {
      _server!.onMessageReceived    = _prevOnMessage;
      _server!.onClientConnected    = _prevOnConnected;
      _server!.onClientDisconnected = _prevOnDisconnected;
    }
    _prevOnMessage = _prevOnConnected = _prevOnDisconnected = null;
    _server = null;

    debugPrint('[SSM] Stopped');
  }

  static Future<void> initHive() async {
    await LocalStorageService.openBoxSafe(_serverQueueBox);
    await LocalStorageService.openBoxSafe(_editRequestsBox);
    await LocalStorageService.openBoxSafe(_failedBox);
  }


  // ── [FAIL-BOX] Move dead-letter entries back to main queue ─────────────────
  void retryFailedBox() {
    try {
      final failed = Hive.box(_failedBox);
      if (failed.isEmpty) return;

      final queue  = Hive.box(_serverQueueBox);
      final cutoff = DateTime.now().subtract(const Duration(hours: 24));
      int moved    = 0;

      for (final key in failed.keys.toList()) {
        final raw = failed.get(key);
        if (raw is! Map) { failed.delete(key); continue; }

        final item = Map<String, dynamic>.from(raw);

        // Expire entries older than 24 h
        final tsStr = (item['createdAt'] ?? item['_failedAt'])?.toString();
        final ts    = tsStr != null ? DateTime.tryParse(tsStr) : null;
        // (never a request or decision: it goes back into the queue however old it is)
        if (ts != null && ts.isBefore(cutoff) && !SyncService.isRequestQueueItem(item)) {
          failed.delete(key);
          debugPrint('[SSM] Expired failed entry: ${item['type']}');
          continue;
        }

        item.remove('_attempts');
        item.remove('_err');
        item.remove('_failedAt');
        item.remove('_originalKey');
        final newKey = 'ssync_retry_${DateTime.now().microsecondsSinceEpoch}';
        queue.put(newKey, LocalStorageService.sanitize(item));
        failed.delete(key);
        moved++;
      }

      if (moved > 0) {
        debugPrint('[SSM] ♻️ Moved $moved failed entries back to upload queue');
        _uploadQueue().ignore();
      }
    } catch (e) {
      debugPrint('[SSM] retryFailedBox error: $e');
    }
  }

  // ── Startup Server Queue Recovery ──────────────────────────────────────────
  /// Fixes items in server_sync_queue that were permanently stuck by the old
  /// _attempts=0 reset bug:
  ///
  ///   Before fix: op['_attempts'] = 0  → item stays at HEAD forever
  ///   After fix:  any item with _attempts < 5 but age > 15 min is reset to 0
  ///
  /// Also revives eligible items from server_sync_failed (dead-letter) within
  /// 48h that were quarantined due to transient errors rather than logic bugs.
  void _recoverStuckServerQueue() {
    try {
      final now = DateTime.now();
      const recoverableWindow = Duration(hours: 48);
      int revived = 0;

      // ── 1. Reset corrupted _attempts in server_sync_queue ─────────────────
      if (Hive.isBoxOpen(_serverQueueBox)) {
        final q = Hive.box(_serverQueueBox);
        for (final key in q.keys.toList()) {
          final raw = q.get(key);
          if (raw is! Map) continue;
          final item = Map<String, dynamic>.from(raw);

          final attempts = (item['_attempts'] as num?)?.toInt() ?? 0;
          final createdAtStr = item['createdAt']?.toString();
          final createdAt = createdAtStr != null ? DateTime.tryParse(createdAtStr) : null;
          final isOld = createdAt != null && now.difference(createdAt).inMinutes > 15;

          // Reset if old and stuck with non-zero attempts below threshold
          if (isOld && attempts > 0 && attempts < 5) {
            item['_attempts'] = 0;
            item['_recoveredAt'] = now.toIso8601String();
            q.put(key, LocalStorageService.sanitize(item));
            revived++;
          }
        }
      }

      // ── 2. Re-queue eligible server_sync_failed entries ──────────────────
      if (Hive.isBoxOpen(_failedBox)) {
        final failed = Hive.box(_failedBox);
        if (failed.isNotEmpty && Hive.isBoxOpen(_serverQueueBox)) {
          final queue = Hive.box(_serverQueueBox);
          for (final key in failed.keys.toList()) {
            final raw = failed.get(key);
            if (raw is! Map) { failed.delete(key); continue; }
            final item = Map<String, dynamic>.from(raw);

            // A request or decision always goes back into the queue (never set aside for good).
            final isRequestOp = SyncService.isRequestQueueItem(item);
            if (item['permanentlyFailed'] == true && !isRequestOp) continue;

            final tsStr = (item['createdAt'] ?? item['_failedAt'])?.toString();
            final ts = tsStr != null ? DateTime.tryParse(tsStr) : null;
            if (ts != null && now.difference(ts) > recoverableWindow && !isRequestOp) continue;
            if (isRequestOp) item.remove('permanentlyFailed');

            item.remove('_attempts');
            item.remove('_err');
            item.remove('_failedAt');
            item.remove('_originalKey');
            item['_recoveredAt'] = now.toIso8601String();

            final newKey = 'ssync_startup_recovery_${now.microsecondsSinceEpoch}_$key';
            queue.put(newKey, LocalStorageService.sanitize(item));
            failed.delete(key);
            revived++;
          }
        }
      }

      if (revived > 0) {
        debugPrint('[SSM] ♻️ Startup recovery: revived $revived stuck server queue item(s)');
      } else {
        debugPrint('[SSM] Startup recovery complete — server queue clean');
      }
    } catch (e) {
      debugPrint('[SSM] _recoverStuckServerQueue error: $e');
    }
  }

  // ── Periodic Catch-up ─────────────────────────────────────────────────────
    void _periodicCatchUpAll() async {
    if (_server == null || _branchId == null || !_running) return;
    final clients = _server!.getConnectedClients();
    if (clients.isEmpty) return;

    await _downloadTodayTokens();
    if (!_running) return;

    debugPrint('[SSM] Periodic catch-up: pushing to ${clients.length} client(s)');
    for (final client in clients) {
      final socketId = client['socketId']?.toString();
      if (socketId == null || socketId.isEmpty) continue;
      _pushCatchUpToSocket(socketId, Map<String, dynamic>.from(client)).ignore();
    }
  }

  // ── Message Interception ───────────────────────────────────────────────────
  void _interceptMessage(Map<String, dynamic> msg) {
    if (_branchId == null || !_running) return;

    final type = msg['event_type']?.toString() ?? '';
    final data = (msg['data'] is Map)
        ? Map<String, dynamic>.from(msg['data'] as Map)
        : Map<String, dynamic>.from(msg);

    for (final field in ['queueType', 'dateKey', 'serial', 'branchId']) {
      if (!data.containsKey(field) && msg.containsKey(field)) {
        data[field] = msg[field];
      }
    }

    if (type == 'ack_serials') {
      _handleClientAck(msg);
      return;
    }

        if (type == 'request_catch_up' || type == 'request_full_lan_sync') {
      final socketId = msg['_socketId']?.toString();
      final info = socketId == null
          ? null
          : _server?.getConnectedClients().cast<Map<String, dynamic>?>().firstWhere(
                (client) => client?['socketId']?.toString() == socketId,
                orElse: () => null,
              );
      final forceAll = msg['forceAll'] == true || msg['force'] == true || type == 'request_full_lan_sync';
      if (socketId != null && info != null) {
        // The catch-up is served from this server's local cache. The cloud refresh is only a
        // bonus: with no internet it used to hold the push back for the SDK's whole offline
        // timeout, so a PC that reconnected got its missed tokens/prescriptions very late.
        // Never wait more than 3 s for it.
        _downloadTodayTokens()
            .timeout(const Duration(seconds: 3), onTimeout: () {})
            .catchError((_) {})
            .whenComplete(() {
          if (_running) _pushCatchUpToSocket(socketId, info, forceAll: forceAll);
        });
      }
      return;
    }

    if (type == 'force_all_users_cloud_sync') {
      debugPrint('[SSM] ☁️ Force Global Sync requested: immediately flushing upload queue...');
      _uploadQueue().ignore();
      return;
    }

    final user = _resolveUser(msg);
    debugPrint('[SSM] intercept: $type | serial=${data['serial']} | by=${user.username}');

    switch (type) {
      case 'save_entry':
      case 'token_created':
        _saveEntry(data, msg, user: user);
        _flushPendingPrescription(data['serial']?.toString().trim());
        break;

      case 'save_prescription':
      case 'prescription_created':
        _savePrescription(data, msg, user: user);
        _handlePrescriptionRestriction(data, msg);
        break;

      case 'dispense_completed':
        _saveDispense(data, msg, user: user);
        break;

      case 'save_patient':
        _savePatient(data, msg, user: user);
        break;

      case 'delete_patient':
        // A desk deleted a patient: remembered and applied here; the cloud delete is queued
        // by this server (2026-12-03 — before, no PC ever heard of a delete).
        final delId = (data['patientId'] ?? data['id'] ?? '').toString().trim();
        if (delId.isNotEmpty) {
          unawaited(LocalStorageService.deleteLocalPatient(delId,
              fromSync: true, madeAt: PatientRecordRules.deleteMadeAtFromMessage(data, msg)));
        }
        break;

      case 'save_dispensary_record':
        _saveDispensaryRecord(data, msg, user: user);
        break;

      case 'save_stock_item':
        final medData = data['data'] is Map ? Map<String, dynamic>.from(data['data']) : data;
        final medicineId = data['medicineId']?.toString() ?? medData['id']?.toString() ?? medData['medicineId']?.toString() ?? medData['docId']?.toString();
        final delta = data['_quantityDelta'] ?? medData['_quantityDelta'];

        if (delta != null && medicineId != null) {
          final deltaVal = (delta is num)
              ? delta.toDouble()
              : double.tryParse(delta.toString()) ?? 0.0;

          if (deltaVal != 0) {
            debugPrint('[SSM] Intercepted stock addition for $medicineId delta=$deltaVal');
            // Update local Hive for immediate visual consistency on host
            final existing = LocalStorageService.getLocalInventoryItem(medicineId);
            if (existing != null) {
              LocalStorageService.updateLocalStockQuantity(medicineId, deltaVal);
            } else {
              LocalStorageService.saveLocalInventoryItem(medData);
            }

            // Enqueue for Firestore
            _enqueue({
              'type': 'add_inventory_stock',
              'branchId': data['branchId'] ?? _branchId,
              'medicineId': medicineId,
              'quantity': deltaVal,
              'performedBy': data['performedBy'] ?? user.clientId,
              'performedByName': data['performedByName'] ?? user.username,
              'logData': data['logData'] ?? msg['logData'],
              'createdAt': DateTime.now().toIso8601String(),
            });
          }
        } else if (medicineId != null) {
          debugPrint('[SSM] Intercepted new medicine registration: $medicineId');
          // Update local Hive
          LocalStorageService.saveLocalInventoryItem(medData);

          // Enqueue for Firestore
          _enqueue({
            'type': 'register_medicine',
            'branchId': data['branchId'] ?? _branchId,
            'medicineId': medicineId,
            'data': medData,
            'logData': data['logData'] ?? msg['logData'],
            'createdAt': DateTime.now().toIso8601String(),
          });
        }
        break;

      case RealtimeEvents.tokenExceptionRequest:
        _saveTokenExceptionRequest(data, msg, user: user);
        break;

      case RealtimeEvents.tokenExceptionApproved:
        _saveTokenExceptionApproval(data, msg, user: user);
        break;

      case RealtimeEvents.workflowRequest:
      case RealtimeEvents.workflowDecision:
        _saveWorkflowEvent(type, data, msg, user: user);
        break;

      // ── ATTENDANCE ────────────────────────────────────────────────────────
      case RealtimeEvents.saveBiometricLog:
      case RealtimeEvents.saveEmployeeAttendance:
      case RealtimeEvents.saveFacultyAttendance:
      case RealtimeEvents.saveStudentAttendance:
        _saveAttendance(type, data, msg, user: user);
        break;

      // ── MADRASSA & SCHOOL ──────────────────────────────────────────────────
      case RealtimeEvents.saveMadrassaAdmission:
      case RealtimeEvents.saveMadrassaStudent:
      case RealtimeEvents.saveMadrassaAttendance:
      case RealtimeEvents.saveMadrassaDailyLog:
      case RealtimeEvents.saveMadrassaFee:
      case RealtimeEvents.saveMadrassaFeePayment:
      case RealtimeEvents.saveMadrassaHifzProgress:
      case RealtimeEvents.saveExamResult:
        _saveMadrassa(type, data, msg, user: user);
        break;

      // ── FINANCE ───────────────────────────────────────────────────────────
      case RealtimeEvents.saveExpense:
      case RealtimeEvents.deleteExpense:
      case RealtimeEvents.saveLoan:
      case RealtimeEvents.deleteLoan:
      case RealtimeEvents.saveFinanceEntry:
        _saveFinance(type, data, msg, user: user);
        break;

      // ── DONATIONS ─────────────────────────────────────────────────────────
      case RealtimeEvents.saveDonationReceipt:
      case RealtimeEvents.saveDonor:
      case RealtimeEvents.saveDonationCollection:
      case RealtimeEvents.saveDonationBox:
      case RealtimeEvents.saveBoxOpening:
        _saveDonation(type, data, msg, user: user);
        break;

      // ── DASTERKHWAAN ──────────────────────────────────────────────────────
      case RealtimeEvents.saveDasterkhwanEntry:
      case RealtimeEvents.saveDasterkhwanStock:
      case RealtimeEvents.saveOfficeBoyToken:
      case RealtimeEvents.saveKitchenServeLog:
        _saveDasterkhwan(type, data, msg, user: user);
        break;

      // ── SUPERVISOR ────────────────────────────────────────────────────────
      case RealtimeEvents.saveSupervisorAction:
      case RealtimeEvents.approveEditRequest:
      case RealtimeEvents.rejectEditRequest:
        _saveSupervisor(type, data, msg, user: user);
        break;

      // ── EMPLOYEES ─────────────────────────────────────────────────────────
      case RealtimeEvents.saveEmployee:
        _saveEmployee(data, msg, user: user);
        break;

      case RealtimeEvents.deleteEmployee:
        _deleteEmployee(data, msg, user: user);
        break;

      // ── USERS ─────────────────────────────────────────────────────────────
      case RealtimeEvents.saveUser:
      case 'save_user':
        _saveUser(data, msg, user: user);
        break;

      case RealtimeEvents.deleteUser:
      case 'delete_user':
        _deleteUser(data, msg, user: user);
        break;
    }
  }

  // ── [USER-TRACK] Resolve user context from message ─────────────────────────
  _UserContext _resolveUser(Map<String, dynamic> msg) {
    final username = (msg['_senderUsername'] as String?)?.trim() ??
                     (msg['_username']       as String?)?.trim();
    final role     = (msg['_senderRole']   as String?)?.trim() ?? 'unknown';
    final clientId = (msg['_clientId']     as String?)?.trim() ?? '';
    final socketId = (msg['_socketId']     as String?)?.trim() ?? '';

    if (username != null && username.isNotEmpty) {
      return _UserContext(username: username, role: role, clientId: clientId);
    }

    if (socketId.isNotEmpty && _connectedUsers.containsKey(socketId)) {
      return _connectedUsers[socketId]!;
    }

    final fallbackUsername = role != 'unknown' ? role : 'unknown_$clientId';
    debugPrint('[SSM] ⚠️ Username not found for socket=$socketId, using: $fallbackUsername');
    return _UserContext(
      username: fallbackUsername,
      role:     role,
      clientId: clientId,
    );
  }

  void _handleClientAck(Map<String, dynamic> msg) {
    final socketId = (msg['_socketId'] ?? msg['_clientId'] ?? '').toString();
    final serials  = msg['serials'];
    if (socketId.isEmpty || serials is! List) return;

    _clientSeenSerials[socketId] ??= {};
    for (final s in serials) {
      final serial = s?.toString().trim() ?? '';
      if (serial.isNotEmpty) _clientSeenSerials[socketId]!.add(serial);
    }

    final seen = _clientSeenSerials[socketId]!;
    if (seen.length > _maxSeenPerClient) {
      final overflow = seen.length - _maxSeenPerClient;
      seen.removeAll(seen.take(overflow).toList());
    }
  }

  void _flushPendingPrescription(String? serial) {
    if (serial == null || serial.isEmpty) return;
    final pending = _pendingPrescriptions.remove(serial);
    if (pending != null) {
      _savePrescription(pending, pending);
    }
  }

  // ── Save Methods ───────────────────────────────────────────────────────────

  void _saveEntry(
    Map<String, dynamic> data,
    Map<String, dynamic> full, {
    _UserContext? user,
  }) {
    final branchId = _field(data, full, 'branchId') ?? _branchId!;
    final serial   = data['serial']?.toString().trim();
    if (serial == null || serial.isEmpty) return;
    final dateKey   = data['dateKey']?.toString() ??
        _dateKeyFromSerial(serial, _todayKey());
    final queueType = resolveQueueType(
        (data['queueType'] ?? full['queueType'])?.toString());

    final entry = <String, dynamic>{
      'serial':      serial,
      'branchId':    branchId,
      'queueType':   queueType,
      'patientId':   data['patientId']   ?? '',
      'patientName': data['patientName'] ?? data['name'] ?? 'Unknown',
      'patientCnic': data['patientCnic'] ?? data['cnic'] ?? '',
      'createdAt':   data['createdAt']   ?? data['time'] ?? data['timestamp'] ?? DateTime.now().toIso8601String(),
      'status':      data['status']      ?? 'waiting',
      'dateKey':     dateKey,
      if (data['session'] != null) 'session': data['session'],
      if (data['shift'] != null) 'shift': data['shift'],
      if (data['createdBy'] != null) 'createdBy': data['createdBy'],
      if (data['createdByName'] != null) 'createdByName': data['createdByName'],
    };

    data.forEach((k, v) {
      if (!entry.containsKey(k) && v != null) entry[k] = v;
    });

    if (user != null) {
      final audit = user.toAuditMap();
      audit.forEach((k, v) {
        if (!entry.containsKey(k) && v != null) entry[k] = v;
      });
    }

    LocalStorageService.saveEntryLocal(branchId, serial, entry).then((stored) {
      // A serial collision (same serial already held by another patient) is kept locally
      // for supervisor review; uploading it would merge this patient into the other
      // patient's cloud record for that serial.
      if (!stored) return;
      _enqueue({
        'type':      'save_entry',
        'branchId':  branchId,
        'dateKey':   dateKey,
        'queueType': queueType,
        'serial':    serial,
        'data':      entry,
      });
    });
  }

  void _savePrescription(
    Map<String, dynamic> data,
    Map<String, dynamic> full, {
    _UserContext? user,
  }) {
    final branchId = _field(data, full, 'branchId') ?? _branchId!;
    final serial   = (data['serial'] ?? data['id'])?.toString().trim();
    if (serial == null || serial.isEmpty) return;
    final cleanSerial = CampSessionService.cleanSerial(serial, branchId);
    final prescWithBranch = {
      ...data,
      'branchId': branchId,
      'serial':   cleanSerial,
      ...?user?.toAuditMap(),
    };

    LocalStorageService.saveLocalPrescription(prescWithBranch);

    final normBranch = branchId.toLowerCase().trim();
    final normSerial = cleanSerial.toUpperCase();
    final canonicalKey = '$normBranch-$normSerial';
    final box      = Hive.box(LocalStorageService.entriesBox);

    Map<String, dynamic>? existing;
    final candidateKeys = <String>{
      canonicalKey,
      '$normBranch-$cleanSerial',
      normSerial,
      cleanSerial,
      if (serial != cleanSerial) serial,
      if (serial != cleanSerial) '$normBranch-${serial.toUpperCase()}',
    };
    for (final ck in candidateKeys) {
      final direct = box.get(ck);
      if (direct is Map) {
        existing = Map<String, dynamic>.from(direct);
        break;
      }
    }

    if (existing != null) {
      if (!LocalStorageService.mayReplacePrescription(prescWithBranch, existing['prescription'])) {
        return;
      }
      final upd = Map<String, dynamic>.from(existing);
      upd['status']      = 'completed';
      upd['completedAt'] = data['completedAt'] ?? DateTime.now().toIso8601String();
      final embeddedRx   = LocalStorageService.prescriptionForEmbedding(prescWithBranch);
      upd['prescription'] = embeddedRx;
      final rxMeds = embeddedRx['medicines'] ?? embeddedRx['prescriptions'] ?? data['medicines'] ?? data['prescriptions'];
      if (rxMeds is List && rxMeds.isNotEmpty) {
        upd['medicines'] = rxMeds;
        upd['prescriptions'] = rxMeds;
      }
      if (data['doctorName'] != null) upd['doctorName'] = data['doctorName'];
      if (data['doctorId'] != null) upd['doctorId'] = data['doctorId'];
      if (data['daysOfMedicine'] != null) upd['daysOfMedicine'] = data['daysOfMedicine'];
      if (user != null) {
        final audit = user.toAuditMap();
        audit.forEach((k, v) {
          if (k != 'createdBy' && k != 'createdByName' && k != 'receptionistId' && k != 'receptionistName') {
            upd[k] = v;
          }
        });
      }
      box.put(canonicalKey, upd);
      for (final ck in candidateKeys) {
        if (ck != canonicalKey && box.containsKey(ck)) {
          box.delete(ck);
        }
      }
    } else {
      _pendingPrescriptions[cleanSerial] = data;
    }

    final cnic = _cleanCnic(
      data['patientCnic']?.toString() ??
          data['cnic']?.toString() ??
          'unknown_$serial',
    );

    final queueType = resolveQueueType(
        (existing?['queueType'] ?? data['queueType'])?.toString());
    final dateKey   = existing?['dateKey']?.toString() ??
        _dateKeyFromSerial(serial, _todayKey());

    _enqueue({
      'type':     'save_prescription',
      'branchId': branchId,
      'cnic':     cnic,
      'serial':   serial,
      'data':     prescWithBranch,
    });

    _enqueue({
      'type':      'update_serial_status',
      'branchId':  branchId,
      'serial':    serial,
      'queueType': queueType,
      'dateKey':   dateKey,
      'data': {
        'status':      'completed',
        'completedAt': data['completedAt'] ?? DateTime.now().toIso8601String(),
        ...?user?.toAuditMap(),
      },
    });
  }

  void _saveDispense(
    Map<String, dynamic> data,
    Map<String, dynamic> full, {
    _UserContext? user,
  }) {
    final branchId = _field(data, full, 'branchId') ?? _branchId!;
    final serial   = data['serial']?.toString().trim();
    if (serial == null || serial.isEmpty) return;

    final now    = DateTime.now().toIso8601String();
    final update = {
      'dispenseStatus': 'dispensed',
      'status':         'completed',
      'dispensedAt':    data['dispensedAt'] ?? now,
      'dispensedBy':    data['dispensedBy'] ?? user?.username ?? '',
      'completedAt':    data['completedAt'] ?? now,
      ...?user?.toAuditMap(),
    };
    DaysGiven.copyInto(update, data);

    LocalStorageService.updateLocalEntryField(branchId, serial, update);
    debugPrint('[SSM] ✅ dispense saved: $branchId-$serial by ${user?.username}');

    final entryKey  = '$branchId-$serial';
    final box       = Hive.box(LocalStorageService.entriesBox);
    final existing  = box.get(entryKey);

    final rawQT     = (existing?['queueType'] ?? data['queueType'])?.toString();
    final queueType = resolveQueueType(rawQT);
    final dateKey   = existing?['dateKey']?.toString() ??
        _dateKeyFromSerial(serial, _todayKey());

    _enqueue({
      'type':      'update_serial_status',
      'branchId':  branchId,
      'serial':    serial,
      'queueType': queueType,
      'dateKey':   dateKey,
      'data':      update,
    });

  }

  void _maybeDeductInventoryFromRemote(
      String branchId, String serial, Map<String, dynamic> data) {
    if (data['_serverPush'] == true) return;
    _deductInventory(branchId, serial, data);
  }

  void _deductInventory(
      String branchId, String serial, Map<String, dynamic> data) {
    try {
      final medicines = data['medicines'] as List? ?? [];
      for (final med in medicines) {
        if (med is! Map) continue;
        final medMap     = Map<String, dynamic>.from(med);
        final medicineId =
            (medMap['medicineId'] ?? medMap['id'] ?? '').toString().trim();
        final qtyNum = (medMap['quantity'] ?? medMap['qty'] ?? 0) as num;

        if (medicineId.isEmpty || qtyNum <= 0) continue;

        _enqueue({
          'type':       'update_inventory',
          'branchId':   branchId,
          'medicineId': medicineId,
          'delta':      -qtyNum.toDouble(),
          'serial':     serial,
          'data': {
            'medicineId': medicineId,
            'delta':      -qtyNum.toDouble(),
            'serial':     serial,
          },
        });
      }
    } catch (e) {
      debugPrint('[SSM] _deductInventory error: $e');
    }
  }

  void _savePatient(
    Map<String, dynamic> data,
    Map<String, dynamic> full, {
    _UserContext? user,
  }) {
    final p = data['data'] is Map
        ? Map<String, dynamic>.from(data['data'])
        : data;
    final patientData = {
      ...p,
      'branchId': _branchId,
      ...?user?.toAuditMap(),
    };
    LocalStorageService.saveLocalPatient(patientData, isFromSync: true);
  }

  void _saveWorkflowEvent(
    String eventType,
    Map<String, dynamic> data,
    Map<String, dynamic> full, {
    _UserContext? user,
  }) {
    final requestId = (data['requestId'] ?? data['id'])?.toString().trim();
    if (requestId == null || requestId.isEmpty) return;

    final request = <String, dynamic>{
      ...data,
      'requestId': requestId,
      'branchId': _field(data, full, 'branchId') ?? _branchId,
      'eventType': eventType,
      'updatedAt': DateTime.now().toIso8601String(),
      ...?user?.toAuditMap(),
    };
    final box = Hive.box(_editRequestsBox);
    final existing = box.get(requestId);
    if (existing is Map) {
      final existingStatus = (existing['status'] ?? '').toString().toLowerCase().trim();
      final incomingStatus = (request['status'] ?? 'pending').toString().toLowerCase().trim();
      if ((existingStatus == 'approved' || existingStatus == 'rejected') && incomingStatus == 'pending') {
        request['status'] = existingStatus;
        if (existing['reviewedAt'] != null) request['reviewedAt'] = existing['reviewedAt'];
        if (existing['reviewedBy'] != null) request['reviewedBy'] = existing['reviewedBy'];
      }
    }
    box.put(requestId, LocalStorageService.sanitize(request));
    _enqueue({
      'type': 'workflow_request',
      'branchId': request['branchId'],
      'requestId': requestId,
      'data': request,
    });
  }

  void _saveDispensaryRecord(
    Map<String, dynamic> data,
    Map<String, dynamic> full, {
    _UserContext? user,
  }) {
    final branchId = _field(data, full, 'branchId') ?? _branchId!;
    final serial   = data['serial']?.toString().trim();
    final dateKey  = data['dateKey']?.toString() ?? _todayKey();
    if (serial == null || serial.isEmpty) return;

    final record = {
      ...data,
      'branchId': branchId,
      'dateKey':  dateKey,
      ...?user?.toAuditMap(),
    };
    LocalStorageService.saveLocalDispensaryRecord(record);

    _enqueue({
      'type':     'save_dispensary_record',
      'branchId': branchId,
      'dateKey':  dateKey,
      'serial':   serial,
      'data':     record,
    });
  }

  void _saveAttendance(String eventType, Map<String, dynamic> data, Map<String, dynamic> full, {_UserContext? user}) {
    final branchId = _field(data, full, 'branchId') ?? _branchId!;

    // For biometric raw punches: enforce deterministic key and 24h freshness to prevent queue floods
    if (eventType == RealtimeEvents.saveBiometricLog) {
      final pin = (data['pin'] ?? '').toString().trim();
      final devIp = (data['deviceIp'] ?? '').toString().trim();
      final timeStr = (data['timestamp'] ?? data['deviceTimestamp'] ?? '').toString().trim();
      if (timeStr.isNotEmpty) {
        final parsedTime = DateTime.tryParse(timeStr);
        if (parsedTime != null && DateTime.now().difference(parsedTime).inDays.abs() > 90) {
          // Stale log (> 90 days): skip queueing
          return;
        }
      }
      final cleanTime = timeStr.replaceAll(RegExp(r'[^0-9]'), '');
      final id = 'bio_${devIp}_${pin}_$cleanTime';
      final rec = {...data, 'branchId': branchId, ...?user?.toAuditMap()};
      _enqueue({
        'type': 'save_attendance',
        'subType': eventType,
        'branchId': branchId,
        'docId': id,
        'data': rec,
      });
      return;
    }

    final id = data['id']?.toString() ?? data['punchId']?.toString() ?? 'att_${DateTime.now().microsecondsSinceEpoch}';
    final rec = {...data, 'branchId': branchId, ...?user?.toAuditMap()};
    _enqueue({
      'type': 'save_attendance',
      'subType': eventType,
      'branchId': branchId,
      'docId': id,
      'data': rec,
    });
  }

  void _saveMadrassa(String eventType, Map<String, dynamic> data, Map<String, dynamic> full, {_UserContext? user}) {
    final branchId = _field(data, full, 'branchId') ?? _branchId!;
    final String id;
    if (eventType == RealtimeEvents.saveMadrassaDailyLog || eventType == RealtimeEvents.saveMadrassaAttendance) {
      id = (data['dateKey'] ?? data['date'] ?? DateFormat('yyyy-MM-dd').format(DateTime.now())).toString();
    } else if (eventType == RealtimeEvents.saveMadrassaStudent || eventType == RealtimeEvents.saveMadrassaAdmission) {
      id = (data['studentId'] ?? data['id'] ?? 'stu_${DateTime.now().microsecondsSinceEpoch}').toString();
    } else if (eventType == RealtimeEvents.saveMadrassaFeePayment) {
      id = (data['id'] ?? '${data['year']}_${data['month']}_${data['studentId']}').toString();
    } else {
      id = data['id']?.toString() ?? data['receiptNo']?.toString() ?? data['admissionNo']?.toString() ?? 'mad_${DateTime.now().microsecondsSinceEpoch}';
    }
    final rec = {...data, 'branchId': branchId, ...?user?.toAuditMap()};
    _enqueue({
      'type': 'save_madrassa',
      'subType': eventType,
      'branchId': branchId,
      'docId': id,
      'data': rec,
    });
  }

  void _saveFinance(String eventType, Map<String, dynamic> data, Map<String, dynamic> full, {_UserContext? user}) {
    final branchId = _field(data, full, 'branchId') ?? _branchId!;
    final id = data['id']?.toString() ?? 'fin_${DateTime.now().microsecondsSinceEpoch}';
    final rec = {...data, 'branchId': branchId, ...?user?.toAuditMap()};
    _enqueue({
      'type': eventType.contains('delete') ? 'delete_finance' : 'save_finance',
      'subType': eventType,
      'branchId': branchId,
      'docId': id,
      'data': rec,
    });
  }

  void _saveDonation(String eventType, Map<String, dynamic> data, Map<String, dynamic> full, {_UserContext? user}) {
    final branchId = _field(data, full, 'branchId') ?? _branchId!;
    final id = data['id']?.toString() ?? data['receiptNumber']?.toString() ?? 'don_${DateTime.now().microsecondsSinceEpoch}';
    final rec = {...data, 'branchId': branchId, ...?user?.toAuditMap()};
    _enqueue({
      'type': 'save_donation',
      'subType': eventType,
      'branchId': branchId,
      'docId': id,
      'data': rec,
    });
  }

  void _saveDasterkhwan(String eventType, Map<String, dynamic> data, Map<String, dynamic> full, {_UserContext? user}) {
    final branchId = _field(data, full, 'branchId') ?? _branchId!;
    final id = data['id']?.toString() ?? 'das_${DateTime.now().microsecondsSinceEpoch}';
    final rec = {...data, 'branchId': branchId, ...?user?.toAuditMap()};
    _enqueue({
      'type': 'save_dasterkhwan',
      'subType': eventType,
      'branchId': branchId,
      'docId': id,
      'data': rec,
    });
  }

  void _saveSupervisor(String eventType, Map<String, dynamic> data, Map<String, dynamic> full, {_UserContext? user}) {
    final branchId = _field(data, full, 'branchId') ?? _branchId!;
    final id = data['requestId']?.toString() ?? data['id']?.toString() ?? 'sup_${DateTime.now().microsecondsSinceEpoch}';
    final rec = {...data, 'branchId': branchId, ...?user?.toAuditMap()};
    _enqueue({
      'type': 'save_supervisor',
      'subType': eventType,
      'branchId': branchId,
      'docId': id,
      'data': rec,
    });
  }

  void _saveEmployee(Map<String, dynamic> data, Map<String, dynamic> full, {_UserContext? user}) {
    final branchId = _field(data, full, 'branchId') ?? _branchId!;
    final localId = data['localId']?.toString() ?? data['id']?.toString() ?? '';
    if (localId.isEmpty) return;

    if (FinanceLocalStorage.isEmployeeDeleted(localId)) return;
    final rec = {...data, 'branchId': branchId, 'localId': localId, ...?user?.toAuditMap()};

    // Update local Hive box on host
    try {
      if (Hive.isBoxOpen(LocalStorageService.employeesBox)) {
        final box = Hive.box(LocalStorageService.employeesBox);
        final existing = box.get(localId);
        if (existing is Map) {
          final mine = FinanceLocalStorage.employeeUpdatedAt(existing);
          final theirs = FinanceLocalStorage.employeeUpdatedAt(rec);
          // An older copy from a desk never overwrites the newer one here or in the cloud.
          if (mine != null && theirs != null && theirs.isBefore(mine)) return;
        }
        final merged = existing is Map ? (Map<String, dynamic>.from(existing)..addAll(rec)) : rec;
        merged['syncStatus'] = 'synced';
        box.put(localId, LocalStorageService.sanitize(merged));
      }
    } catch (e, st) { logQuiet(e, st, 'server_sync_manager#1'); }

    _enqueue({
      'type': 'save_employee',
      'branchId': branchId,
      'localId': localId,
      'data': rec,
    });
  }

  void _deleteEmployee(Map<String, dynamic> data, Map<String, dynamic> full, {_UserContext? user}) {
    final branchId = _field(data, full, 'branchId') ?? _branchId!;
    final localId = data['localId']?.toString() ?? data['id']?.toString() ?? '';
    if (localId.isEmpty) return;

    final permanent = data['permanent'] == true;
    try {
      if (permanent) unawaited(FinanceLocalStorage.addDeletedEmployeeTombstone(localId));
      if (Hive.isBoxOpen(LocalStorageService.employeesBox)) {
        Hive.box(LocalStorageService.employeesBox).delete(localId);
      }
    } catch (e, st) { logQuiet(e, st, 'server_sync_manager#2'); }

    _enqueue({
      'type': 'delete_employee',
      'branchId': branchId,
      'localId': localId,
      if (permanent) 'permanent': true,
    });
  }

  void _saveUser(Map<String, dynamic> data, Map<String, dynamic> full, {_UserContext? user}) {
    final branchId = LocalStorageService.sanitizeBranchId(
      _field(data, full, 'branchId') ?? _branchId,
      fallback: _branchId ?? 'karachi',
    );
    final uid = (data['uid'] ?? data['id'] ?? '').toString().trim();
    if (uid.isEmpty) return;

    final rec = {...data, 'branchId': branchId, 'uid': uid, ...?user?.toAuditMap()};

    // Update local Hive box on host. A deleted account, or an older copy than the one
    // here, is neither stored nor uploaded (it used to undo newer edits and deletes).
    unawaited(() async {
      try {
        final taken = await LocalStorageService.saveUserOffline(
          uid: uid,
          branchId: branchId,
          userData: rec,
          fromSync: true,
        );
        if (!taken) return;
        _enqueue({
          'type': 'save_user',
          'branchId': branchId,
          'uid': uid,
          'data': rec,
          if (data['staleBranchIds'] is List) 'staleBranchIds': data['staleBranchIds'],
        });
      } catch (e, st) { logQuiet(e, st, 'server_sync_manager#3'); }
    }());
  }

  void _deleteUser(Map<String, dynamic> data, Map<String, dynamic> full, {_UserContext? user}) {
    final branchId = LocalStorageService.sanitizeBranchId(
      _field(data, full, 'branchId') ?? _branchId,
      fallback: _branchId ?? 'karachi',
    );
    final uid = (data['uid'] ?? data['id'] ?? '').toString().trim();
    if (uid.isEmpty) return;

    unawaited(DeletedRecords.addAll(DeletedRecords.user,
            UserRecordRules.idsOf(uid: uid, email: data['email'], username: data['username']))
        .then((_) => UserRecordRules.removeDeletedLocally()));
    _enqueue({
      'type': 'delete_user',
      'branchId': branchId,
      'uid': uid,
      'email': data['email']?.toString(),
      'username': data['username']?.toString(),
    });
  }

  // ── Catch-up Push ─────────────────────────────────────────────────────────
  Future<void> _pushCatchUpToSocket(
      String socketId, Map<String, dynamic> info, {bool forceAll = false}) async {
    if (_server == null || _branchId == null || !_running) return;

    final role = (info['role'] ?? '').toString().toLowerCase();

    final shiftInfo = CampSessionService.resolveShiftAndDateKey(null, _branchId);
    final today = shiftInfo.dateKey;
    final entries = LocalStorageService.getLocalEntries(_branchId!)
        .where((e) {
          final dk = (e['dateKey'] ?? '').toString().trim();
          final serial = (e['serial'] ?? '').toString().trim();
          final serialDk = _dateKeyFromSerial(serial, '');
          if (dk == today || serialDk == today) return true;
          final createdAt = (e['createdAt'] ?? e['timestamp'] ?? '').toString().trim();
          if (createdAt.isNotEmpty) {
            final parsed = DateTime.tryParse(createdAt);
            if (parsed != null) {
              final entryDk = CampSessionService.resolveShiftAndDateKey(parsed, _branchId).dateKey;
              if (entryDk == today) return true;
            }
          }
          return false;
        })
        .toList();

    final clientSeen = forceAll ? <String>{} : (_clientSeenSerials[socketId] ?? <String>{});
    final unseen = entries.where((e) {
      final serial = e['serial']?.toString().trim() ?? '';
      final statusKey = '$serial|${e['status'] ?? 'waiting'}|${e['dispenseStatus'] ?? 'pending'}';
      return serial.isNotEmpty && (forceAll || !clientSeen.contains(statusKey));
    }).toList();

    debugPrint('[SSM] Catch-up to $role ($socketId): ${unseen.length} entries (forceAll: $forceAll)');

    for (final entry in unseen) {
      if (!_running || _server == null) break;

      final serial = entry['serial']?.toString() ?? '';
      if (serial.isEmpty) continue;

      final entryCopy = Map<String, dynamic>.from(entry);
      final found = LocalStorageService.getLocalPrescription(
            serial,
            cnic: (entry['patientCnic'] ?? entry['cnic'])?.toString(),
            patientName: (entry['patientName'] ?? entry['name'])?.toString(),
            patientId: entry['patientId']?.toString(),
          ) ??
          (entry['prescription'] is Map ? Map<String, dynamic>.from(entry['prescription'] as Map) : null);
      // Only this token's own prescription (not one stored under the same number earlier).
      final presc = (entry['dispenseStatus'] ?? '') == 'dispensed' ||
              LocalStorageService.prescriptionFitsToken(found, entry)
          ? found
          : null;
      if (presc == null && found != null) {
        entryCopy.remove('prescription');
        entryCopy.remove('medicines');
        entryCopy.remove('prescriptions');
      }
      if (presc != null && presc.isNotEmpty) {
        entryCopy['status'] = 'completed';
        entryCopy['prescription'] = presc;
        entryCopy['prescriptionId'] = presc['id'] ?? serial;
      }
      if ((entry['dispenseStatus'] ?? '') == 'dispensed') {
        entryCopy['status'] = 'completed';
        entryCopy['dispenseStatus'] = 'dispensed';
      }

      _sendToSocket(socketId, {
        'event_type':  'save_entry',
        'branchId':    _branchId,
        'data':        entryCopy,
        '_serverPush': true,
        'isCatchUp':   true,
        '_isReplay':   true,
        '_timestamp':  DateTime.now().millisecondsSinceEpoch,
        '_messageId':  'catchup_${entryCopy['serial']}_${entryCopy['status']}_${DateTime.now().millisecondsSinceEpoch}',
      });

      if (presc != null && presc.isNotEmpty) {
        _sendToSocket(socketId, {
          'event_type':  'save_prescription',
          'branchId':    _branchId,
          'data':        presc,
          '_serverPush': true,
          'isCatchUp':   true,
          '_isReplay':   true,
          '_timestamp':  DateTime.now().millisecondsSinceEpoch,
          '_messageId':  'catchup_presc_${serial}_${DateTime.now().millisecondsSinceEpoch}',
        });
      }

      if ((entryCopy['dispenseStatus'] ?? '') == 'dispensed') {
        _sendToSocket(socketId, {
          'event_type':  'dispense_completed',
          'branchId':    _branchId,
          'data':        entryCopy,
          '_serverPush': true,
          'isCatchUp':   true,
          '_isReplay':   true,
          '_timestamp':  DateTime.now().millisecondsSinceEpoch,
          '_messageId':  'catchup_disp_${serial}_${DateTime.now().millisecondsSinceEpoch}',
        });
      }

      final statusKey = '$serial|${entryCopy['status'] ?? 'waiting'}|${entryCopy['dispenseStatus'] ?? 'pending'}';
      _clientSeenSerials[socketId] ??= {};
      _clientSeenSerials[socketId]!.add(statusKey);
      if (_clientSeenSerials[socketId]!.length > _maxSeenPerClient) {
        _clientSeenSerials[socketId]!.remove(_clientSeenSerials[socketId]!.first);
      }

      await Future.delayed(const Duration(milliseconds: 25));
    }

    // Push latest inventory stock from LAN server to client
    try {
      final stockItems = LocalStorageService.getAllLocalStockItems(branchId: _branchId);
      if (stockItems.isNotEmpty) {
        debugPrint('[SSM] Pushing ${stockItems.length} inventory stock items to $role ($socketId)');
        _sendToSocket(socketId, {
          'event_type':  'inventory_stock_sync',
          'branchId':    _branchId,
          'data':        stockItems,
          '_serverPush': true,
          'isCatchUp':   true,
        });
      }
    } catch (e) {
      debugPrint('[SSM] Inventory catch-up push error: $e');
    }
  }

  bool _sendToSocket(String socketId, Map<String, dynamic> payload) {
    try {
      return _server?.sendToSocket(socketId, jsonEncode(payload)) ?? false;
    } catch (e) {
      debugPrint('[SSM] sendToSocket failed: $e');
      return false;
    }
  }

  // ── Upload Queue ───────────────────────────────────────────────────────────
  // ── Upload Queue ───────────────────────────────────────────────────────────
  static Future<int> purgeDuplicateServerQueue() async {
    try {
      if (!Hive.isBoxOpen(_serverQueueBox)) return 0;
      final box = Hive.box(_serverQueueBox);
      final initialCount = box.length;
      if (initialCount <= 1) return 0;

      final Map<String, dynamic> uniqueLatest = {};
      final List<dynamic> keysToDelete = [];

      for (final key in box.keys) {
        final raw = box.get(key);
        if (raw == null || raw is! Map) {
          keysToDelete.add(key);
          continue;
        }
        final item = Map<String, dynamic>.from(raw);
        final type = (item['type'] ?? '').toString();
        final subType = (item['subType'] ?? '').toString();

        // Stale historical biometric log purge (> 24h)
        if (subType == 'save_biometric_log' || type == 'save_biometric_log') {
          final ts = (item['data']?['timestamp'] ?? item['data']?['deviceTimestamp'] ?? item['createdAt'] ?? '').toString();
          if (ts.isNotEmpty) {
            final parsed = DateTime.tryParse(ts);
            if (parsed != null && DateTime.now().difference(parsed).inHours.abs() > 24) {
              keysToDelete.add(key);
              continue;
            }
          }
        }

        final serial = (item['serial'] ?? item['data']?['serial'] ?? '').toString();
        final patientId = (item['patientId'] ?? item['data']?['patientId'] ?? item['id'] ?? '').toString();
        final medicineId = (item['medicineId'] ?? '').toString();
        final empId = (item['employeeId'] ?? item['data']?['employeeId'] ?? '').toString();
        final docId = (item['docId'] ?? item['data']?['id'] ?? '').toString();
        final dateKey = (item['dateKey'] ?? item['date'] ?? item['data']?['dateKey'] ?? item['data']?['date'] ?? '').toString();

        final uniqueKey = '${type}_${serial}_${patientId}_${medicineId}_${empId}_${docId}_${dateKey}';
        if (uniqueKey.replaceAll('_', '').isEmpty) continue;

        if (uniqueLatest.containsKey(uniqueKey)) {
          final existingKey = uniqueLatest[uniqueKey]['_boxKey'];
          keysToDelete.add(existingKey);
        }
        uniqueLatest[uniqueKey] = {...item, '_boxKey': key};
      }

      for (final key in keysToDelete) {
        await box.delete(key);
      }
      final purged = initialCount - box.length;
      if (purged > 0) {
        debugPrint('[SSM] 🧹 Purged $purged redundant duplicate server queue items. Remaining: ${box.length}');
      }
      return purged;
    } catch (e) {
      debugPrint('[SSM] Error purging duplicate server queue: $e');
      return 0;
    }
  }

  /// Shape stored in server_sync_queue: one medicine list per token item (see QueueRxCompact).
  @visibleForTesting
  static Map<String, dynamic> queueShape(Map op) =>
      QueueRxCompact.compact(Map<String, dynamic>.from(op));

  /// Shape sent to the cloud: copies put back. Old items without the marker pass unchanged.
  @visibleForTesting
  static Map<String, dynamic> uploadShape(Map raw) =>
      QueueRxCompact.expand(Map<String, dynamic>.from(raw));

  void _enqueue(Map<String, dynamic> op) {
    if (SerialBranch.isMisfiled(op)) {
      SerialBranch.note('server queue', op['serial'] ?? (op['data'] as Map?)?['serial'], op['branchId']);
      return;
    }
    try {
      final box = Hive.box(_serverQueueBox);
      final opCopy = Map<String, dynamic>.from(op);
      final type = (opCopy['type'] ?? 'unknown').toString();
      final serial = (opCopy['serial'] ?? opCopy['data']?['serial'] ?? '').toString();
      final patientId = (opCopy['patientId'] ?? opCopy['data']?['patientId'] ?? opCopy['id'] ?? '').toString();
      final medicineId = (opCopy['medicineId'] ?? '').toString();
      final empId = (opCopy['employeeId'] ?? opCopy['data']?['employeeId'] ?? '').toString();
      final docId = (opCopy['docId'] ?? opCopy['data']?['id'] ?? '').toString();
      final dateKey = (opCopy['dateKey'] ?? opCopy['date'] ?? opCopy['data']?['dateKey'] ?? opCopy['data']?['date'] ?? '').toString();

      final targetUniqueKey = '${type}_${serial}_${patientId}_${medicineId}_${empId}_${docId}_${dateKey}';
      
      // Deterministic key for instant O(1) deduplication without scanning the box
      final String key = targetUniqueKey.replaceAll('_', '').isNotEmpty
          ? 'ssync_${type}_${serial}_${patientId}_${medicineId}_${empId}_${docId}_${dateKey}'
          : 'ssync_${DateTime.now().microsecondsSinceEpoch}';

      opCopy['createdAt'] = DateTime.now().toIso8601String();
      box.put(key, queueShape(LocalStorageService.sanitize(opCopy)));
      if (_running) {
        _uploadQueue().ignore();
      }
    } catch (e) {
      debugPrint('[SSM] _enqueue failed: $e');
    }
  }

  bool _isBacklogOp(Map op) {
    if (op['backlog'] == true) return true;
    final createdStr = op['createdAt']?.toString();
    if (createdStr != null && createdStr.isNotEmpty) {
      final created = DateTime.tryParse(createdStr);
      if (created != null && DateTime.now().difference(created).inHours.abs() >= 24) {
        return true;
      }
    }
    final serial = (op['serial'] ?? op['data']?['serial'])?.toString().trim();
    if (serial != null && serial.isNotEmpty) {
      final dateKey = CampSessionService.getDateKeyFromSerial(serial);
      if (dateKey.length == 6 && dateKey != _todayKey()) return true;
    }
    final dateKey = (op['dateKey'] ?? op['date'] ?? op['data']?['dateKey'] ?? op['data']?['date'])?.toString().trim();
    if (dateKey != null && dateKey.isNotEmpty) {
      if (dateKey.length == 6 && RegExp(r'^\d{6}$').hasMatch(dateKey) && dateKey != _todayKey()) return true;
      if (dateKey.length >= 10 && RegExp(r'^\d{4}-\d{2}-\d{2}').hasMatch(dateKey)) {
        final todayIso = DateFormat('yyyy-MM-dd').format(DateTime.now());
        if (!dateKey.startsWith(todayIso)) return true;
      }
    }
    return false;
  }

  int _opPrecedence(Map op) {
    final type = (op['type'] ?? '').toString();
    switch (type) {
      case 'save_patient':
        return 1;
      case 'save_entry':
        return 2;
      case 'save_prescription':
        return 3;
      case 'update_serial_status':
      case 'save_dispense':
        return 4;
      case 'update_inventory':
      case 'add_inventory_stock':
        return 5;
      case 'save_attendance':
      case 'save_biometric_log':
        return 6;
      default:
        return 10;
    }
  }

  int _compareServerOps(Map a, Map b) {
    final precA = _opPrecedence(a);
    final precB = _opPrecedence(b);
    if (precA != precB) return precA.compareTo(precB);
    final timeA = (a['createdAt'] ?? '') as String;
    final timeB = (b['createdAt'] ?? '') as String;
    if (timeA.isNotEmpty && timeB.isNotEmpty) {
      final cmp = timeA.compareTo(timeB);
      if (cmp != 0) return cmp;
    }
    return 0;
  }

  Future<void> _uploadQueue() async {
    if (_uploading || !_running) return;

    final conn = await Connectivity().checkConnectivity();
    if (conn.every((r) => r == ConnectivityResult.none)) return;

    // Firestore said the daily write quota is used up: nothing is accepted before the
    // reset, so don't send (ops stay queued and go up after the reset).
    if (QuotaService.isPausedForDailyReset) return;
    final stalled = _stalledUntil;
    if (stalled != null && DateTime.now().isBefore(stalled)) return;

    _uploading = true;
    UiStallMonitor.mark('server: cloud upload pass');
    final started = DateTime.now();
    var uploaded = 0;
    var networkFailures = 0;
    var stop = false;
    try {
      final box  = Hive.box(_serverQueueBox);
      final now = DateTime.now();
      final rawLiveKeys = <dynamic>[], rawBacklogKeys = <dynamic>[];
      int scanned = 0;
      for (final k in box.keys) {
        if (++scanned % 25 == 0) {
          await Future.delayed(Duration.zero);
        }
        final v = box.get(k);
        if (v is! Map) {
          rawLiveKeys.add(k);
        } else {
          final next = DateTime.tryParse((v['_nextRetryAt'] ?? '').toString());
          if (next == null || !now.isBefore(next)) {
            (_isBacklogOp(v) ? rawBacklogKeys : rawLiveKeys).add(k);
          }
        }
      }

      // Promote any backlog parent (patient/entry) needed by an express child
      final livePatientIds = <String>{};
      final liveSerials = <String>{};
      for (final k in rawLiveKeys) {
        final raw = box.get(k);
        if (raw is Map) {
          final pid = (raw['patientId'] ?? raw['data']?['patientId'] ?? raw['id'])?.toString().trim();
          if (pid != null && pid.isNotEmpty) livePatientIds.add(pid);
          final s = (raw['serial'] ?? raw['data']?['serial'])?.toString().trim();
          if (s != null && s.isNotEmpty) liveSerials.add(s);
        }
      }

      if (livePatientIds.isNotEmpty || liveSerials.isNotEmpty) {
        final promoted = <dynamic>[];
        for (final bk in rawBacklogKeys) {
          final raw = box.get(bk);
          if (raw is Map) {
            final type = (raw['type'] ?? '').toString();
            if (type == 'save_patient') {
              final pid = (raw['patientId'] ?? raw['data']?['patientId'] ?? raw['id'])?.toString().trim();
              if (pid != null && livePatientIds.contains(pid)) promoted.add(bk);
            } else if (type == 'save_entry') {
              final s = (raw['serial'] ?? raw['data']?['serial'])?.toString().trim();
              if (s != null && liveSerials.contains(s)) promoted.add(bk);
            }
          }
        }
        for (final pk in promoted) {
          rawBacklogKeys.remove(pk);
          rawLiveKeys.add(pk);
        }
      }

      rawLiveKeys.sort((a, b) {
        final rawA = box.get(a);
        final rawB = box.get(b);
        if (rawA is Map && rawB is Map) return _compareServerOps(rawA, rawB);
        return 0;
      });

      rawBacklogKeys.sort((a, b) {
        final rawA = box.get(a);
        final rawB = box.get(b);
        if (rawA is Map && rawB is Map) return _compareServerOps(rawA, rawB);
        return 0;
      });

      const int maxBatchSize = 100;
      final int expressCount = min(80, rawLiveKeys.length);
      final int remainingCapacity = maxBatchSize - expressCount;
      final int freightCount = min(remainingCapacity, rawBacklogKeys.length);

      final keys = <dynamic>[];
      keys.addAll(rawLiveKeys.take(expressCount));
      keys.addAll(rawBacklogKeys.take(freightCount));
      if (keys.length < maxBatchSize && rawLiveKeys.length > expressCount) {
        keys.addAll(rawLiveKeys.skip(expressCount).take(maxBatchSize - keys.length));
      }

      for (final key in keys) {
        if (!_running) break;

        final raw = box.get(key);
        if (raw == null || raw is! Map) {
          box.delete(key);
          continue;
        }

        final op       = uploadShape(raw)..remove('_handedOffAt');
        final attempts = (op['_attempts'] as int?) ?? 0;

        // Token and prescription writes are durable until Firestore accepts
        // them. Quota exhaustion must never remove a LAN-delivered record.
        // A request or decision is never quarantined: it stays queued on an hourly retry.
        final isRequestOp = SyncService.isRequestQueueItem(op);
        if (attempts >= 5 && !isRequestOp) {
          debugPrint('[ServerSyncManager] ⚠️ Quarantining failed op $key after 5 attempts: ${op['_err']}');
          _moveToFailedBox(key, op, reason: op['_err']?.toString() ?? 'max attempts (5)');
          box.delete(key);
          continue;
        }

        try {
          // Each write waits for Firestore's real answer (REST). The time limit only guards
          // against a read that never answers; a timed-out op is retried (idempotent writes).
          await CloudDb.runWith(const CloudWriteContext(), () => _executeOp(op))
              .timeout(const Duration(seconds: 120));
          await box.delete(key);
          uploaded++;
          SyncService.lastUploadOkAt = DateTime.now();
          networkFailures = 0;
        } catch (e) {
          final err = e.toString().substring(0, e.toString().length.clamp(0, 200));
          op['_err'] = err;
          if (QuotaService.isQuotaError(e) && QuotaService.isPausedForDailyReset) {
            // Daily quota used up: the op waits for the reset, it is not a failure.
            await box.put(key, queueShape(op));
            stop = true;
            break;
          }
          if (_isTransientCloudError(e)) {
            // No network / no answer: retry later without counting toward quarantine.
            op['_nextRetryAt'] = DateTime.now().add(const Duration(seconds: 30)).toIso8601String();
            await box.put(key, queueShape(op));
            if (++networkFailures >= 3) {
              _stalledUntil = DateTime.now().add(const Duration(minutes: 2));
              SyncLog.write('[Server] ⏸️ Cloud not reachable ($err) — server uploads retry in 2 minutes');
              stop = true;
              break;
            }
            continue;
          }
          if (isRequestOp && attempts + 1 >= 5) {
            // Someone is waiting on it: kept in the queue, tried again every hour.
            op['_attempts'] = 5;
            op['_nextRetryAt'] = DateTime.now().add(SyncService.requestSlowRetry).toIso8601String();
            await box.put(key, queueShape(op));
            SyncLog.write('[Server] ⚠️ Request upload ${op['type']} $key still failing — kept in the queue, '
                'next try in ${SyncService.requestSlowRetry.inMinutes} min. Reason: $err');
            await Future.delayed(const Duration(milliseconds: 10));
            continue;
          }
          op['_attempts'] = attempts + 1;
          op['_nextRetryAt'] = DateTime.now()
              .add(Duration(seconds: min(1800, pow(2, min(attempts + 5, 11)).toInt())))
              .toIso8601String();
          await box.put(key, queueShape(op));
          SyncLog.write('[Server] Upload failed for ${op['type']} (attempt ${attempts + 1}/5): $err');
        }

        await Future.delayed(const Duration(milliseconds: 10));
      }

      if (uploaded > 0 || stop) {
        SyncLog.write('[Server] Upload pass: $uploaded op(s) uploaded, ${box.length} still queued, '
            '${DateTime.now().difference(started).inSeconds}s. Today: ${QuotaService.dailyWriteCount} writes from this PC'
            '${QuotaService.isPausedForDailyReset ? ' — quota used up, waiting for the reset' : ''}');
      }

      final checkAt = DateTime.now();
      bool hasReadyOps = false;
      if (!stop) {
        for (final k in box.keys) {
          final v = box.get(k);
          if (v is! Map) {
            hasReadyOps = true;
            break;
          }
          final next = DateTime.tryParse((v['_nextRetryAt'] ?? '').toString());
          if (next == null || !checkAt.isBefore(next)) {
            hasReadyOps = true;
            break;
          }
        }
      }
      if (_running && hasReadyOps && !QuotaService.isPausedForDailyReset) {
        Future.delayed(const Duration(seconds: 2), () {
          if (_running) _uploadQueue().ignore();
        });
      }
    } finally {
      _uploading = false;
    }
  }

  /// Set when the cloud cannot be reached; upload passes wait until then.
  DateTime? _stalledUntil;

  static bool _isTransientCloudError(Object e) => isTransientCloudError(e);

  /// No internet, the daily limit / a rate limit, or a timeout: never counted as a try.
  @visibleForTesting
  static bool isTransientCloudError(Object e) {
    if (e is TimeoutException || e is SocketException || e is HandshakeException || e is HttpException) return true;
    // A quota refusal that did not set the pause (or whose pause just ended) is still not
    // the record's fault.
    if (QuotaService.isQuotaError(e)) return true;
    final s = e.toString().toLowerCase();
    return s.contains('unavailable') || s.contains('deadline') || s.contains('network') ||
        s.contains('failed to connect') || s.contains('connection') || s.contains('aborted') ||
        s.contains('[cloud_firestore/internal]') || s.contains('unauthenticated') ||
        s.contains('socket') || s.contains('timeout') || s.contains('timed out') ||
        s.contains('failed host lookup') || s.contains('too many requests');
  }

  // ── [FAIL-BOX] Move op to dead-letter box ─────────────────────────────────
  void _moveToFailedBox(dynamic originalKey, Map<String, dynamic> op,
      {String? reason}) {
    try {
      final failed    = Hive.box(_failedBox);
      final failedKey = 'failed_${DateTime.now().microsecondsSinceEpoch}';
      final entry     = Map<String, dynamic>.from(op);
      entry['_failedAt']    = DateTime.now().toIso8601String();
      entry['_failReason']  =
          reason?.substring(0, reason.length.clamp(0, 300));
      entry['_originalKey'] = originalKey?.toString();
      failed.put(failedKey, LocalStorageService.sanitize(entry));

      debugPrint('[SSM] ⚠️ Op moved to failed box: ${op['type']} '
          'serial=${op['serial']} key=$failedKey');
    } catch (e) {
      debugPrint('[SSM] _moveToFailedBox error: $e');
    }
  }

  // ── Execute Op ────────────────────────────────────────────────────────────
  Future<void> _executeOp(Map<String, dynamic> op) async {
    // Same paths and data as before, but each write goes to Firestore's REST API and
    // completes only when Firestore has accepted it (see CloudDb). An SDK write the server
    // never answered used to hang this whole uploader until the app was restarted.
    // ignore: no_leading_underscores_for_local_identifiers
    final _db = CloudDb.instance;
    final type      = op['type']?.toString() ?? '';
    final branchId  = (op['branchId'] ?? _branchId!).toString();
    final data      = Map<String, dynamic>.from(op['data'] ?? {});
    final cleanData = LocalStorageService.sanitizeForCloudUpload(data);

    switch (type) {
      case 'save_entry':
        final dateKey = (op['dateKey'] ?? cleanData['dateKey'])?.toString();
        final serial  = op['serial']?.toString();
        if (dateKey == null || serial == null) return;

        final queueType = resolveQueueType(
            (op['queueType'] ?? cleanData['queueType'])?.toString());

        final upperSerial = serial.trim().toUpperCase();
        cleanData['serial'] = upperSerial;
        final campDocKey = CampSessionService.getCampDateDocId(
          branchId: branchId,
          dateKey: dateKey,
          campId: cleanData['campId']?.toString() ?? cleanData['dispensaryId']?.toString(),
          dispensaryTag: cleanData['dispensaryTag']?.toString(),
          serial: upperSerial,
        );

        await _db
            .collection('branches').doc(branchId)
            .collection('serials').doc(campDocKey)
            .collection(queueType).doc(upperSerial)
            .set(cleanData, SetOptions(merge: true));

        // Direct write to dispensary collection
        try {
          await _db
              .collection('branches').doc(branchId)
              .collection('dispensary').doc(dateKey)
              .collection(dateKey).doc(upperSerial)
              .set(cleanData, SetOptions(merge: true));
        } catch (e, st) { logQuiet(e, st, 'server_sync_manager#4'); }

        if (serial != upperSerial) {
          try {
            await _db
                .collection('branches').doc(branchId)
                .collection('serials').doc(campDocKey)
                .collection(queueType).doc(serial.toLowerCase())
                .delete();
          } catch (e, st) { logQuiet(e, st, 'server_sync_manager#5'); }
        }

        final num = int.tryParse(upperSerial.split('-').last);
        if (num != null) {
          await _db
              .collection('branches').doc(branchId)
              .collection('serials').doc(campDocKey)
              .set({'lastSerialNumber': num}, SetOptions(merge: true));
        }
        break;

      case 'save_prescription':
        final serial = op['serial']?.toString();
        if (serial == null) return;
        final upperSerial = serial.trim().toUpperCase();
        cleanData['serial'] = upperSerial;

        String? rawQT   = (op['queueType'] ?? data['queueType'])?.toString();
        String? dateKey = (op['dateKey']   ?? data['dateKey'])?.toString();

        Map<String, dynamic>? local;
        if (rawQT == null || dateKey == null) {
          local = LocalStorageService.getLocalEntry(branchId, serial);
          rawQT   ??= local?['queueType']?.toString();
          dateKey ??= local?['dateKey']?.toString() ?? _todayKey();
        }
        final queueType = resolveQueueType(rawQT);
        final campDocKey = CampSessionService.getCampDateDocId(
          branchId: branchId,
          dateKey: dateKey,
          campId: cleanData['campId']?.toString() ?? cleanData['dispensaryId']?.toString() ?? local?['campId']?.toString() ?? local?['dispensaryId']?.toString(),
          dispensaryTag: cleanData['dispensaryTag']?.toString() ?? local?['dispensaryTag']?.toString(),
          serial: upperSerial,
        );

        final updateMap = <String, dynamic>{
          'status':         'completed',
          'completedAt':    cleanData['completedAt'] ?? DateTime.now().toIso8601String(),
          'dispenseStatus': cleanData['dispenseStatus'] ?? 'pending',
        };
        for (final f in ['doctorName', 'doctorId', 'daysOfMedicine', 'extraCharge', 'vitals', 'prescription', 'medicines', 'diagnosis', 'complaints']) {
          if (cleanData.containsKey(f) && cleanData[f] != null) {
            updateMap[f] = cleanData[f];
          }
        }

        await _db
            .collection('branches').doc(branchId)
            .collection('serials').doc(campDocKey)
            .collection(queueType).doc(upperSerial)
            .set(updateMap, SetOptions(merge: true));

        // Direct write to prescriptions collections (patientId scoped to strictly separate child and adult records)
        final cnic = (op['cnic'] ?? _cleanCnic(cleanData['patientCnic']?.toString() ?? '')).toString();
        final rawPid = (cleanData['patientId'] ?? op['patientId'])?.toString().trim();
        final patientKey = (rawPid != null && rawPid.isNotEmpty && rawPid != 'unknown')
            ? rawPid
            : LocalStorageService.resolveIndividualPatientId(cleanData);
        final prescriptionPayload = Map<String, dynamic>.from(cleanData)..addAll(updateMap);

        if (patientKey.isNotEmpty) {
          try {
            await _db.collection('branches').doc(branchId)
                .collection('prescriptions').doc(patientKey)
                .collection('prescriptions').doc(upperSerial)
                .set(prescriptionPayload, SetOptions(merge: true));
          } catch (e, st) { logQuiet(e, st, 'server_sync_manager#6'); }
          try {
            await _db.collection('branches').doc(branchId)
                .collection('patients').doc(patientKey)
                .collection('prescriptions').doc(upperSerial)
                .set(prescriptionPayload, SetOptions(merge: true));
          } catch (e, st) { logQuiet(e, st, 'server_sync_manager#7'); }
        }

        if (cnic.isNotEmpty && cnic != patientKey) {
          try {
            await _db.collection('branches').doc(branchId)
                .collection('prescriptions').doc(cnic)
                .collection('prescriptions').doc(upperSerial)
                .set(prescriptionPayload, SetOptions(merge: true));
          } catch (e, st) { logQuiet(e, st, 'server_sync_manager#8'); }
          try {
            await _db.collection('branches').doc(branchId)
                .collection('patients').doc(cnic)
                .collection('prescriptions').doc(upperSerial)
                .set(prescriptionPayload, SetOptions(merge: true));
          } catch (e, st) { logQuiet(e, st, 'server_sync_manager#9'); }
        }

        // Direct write to dispensary daily records
        try {
          await _db.collection('branches').doc(branchId)
              .collection('dispensary').doc(dateKey)
              .collection(dateKey).doc(upperSerial)
              .set(Map<String, dynamic>.from(cleanData)..addAll(updateMap), SetOptions(merge: true));
        } catch (e, st) { logQuiet(e, st, 'server_sync_manager#10'); }

        _handlePrescriptionRestriction(cleanData, op);
        break;

      case 'update_serial_status':
        final serial = op['serial']?.toString();
        if (serial == null) return;

        String? rawQT   = (op['queueType'] ?? data['queueType'])?.toString();
        String? dateKey = (op['dateKey']   ?? data['dateKey'])?.toString();

        Map<String, dynamic>? local;
        if (rawQT == null || dateKey == null) {
          local = LocalStorageService.getLocalEntry(branchId, serial);
          rawQT   ??= local?['queueType']?.toString();
          dateKey ??= local?['dateKey']?.toString() ?? _todayKey();
        }

        final upperSerial = serial.trim().toUpperCase();
        cleanData['serial'] = upperSerial;
        final queueType = resolveQueueType(rawQT);
        final campDocKey = CampSessionService.getCampDateDocId(
          branchId: branchId,
          dateKey: dateKey,
          campId: cleanData['campId']?.toString() ?? cleanData['dispensaryId']?.toString() ?? local?['campId']?.toString() ?? local?['dispensaryId']?.toString(),
          dispensaryTag: cleanData['dispensaryTag']?.toString() ?? local?['dispensaryTag']?.toString(),
          serial: upperSerial,
        );

        await _db
            .collection('branches').doc(branchId)
            .collection('serials').doc(campDocKey)
            .collection(queueType).doc(upperSerial)
            .set(cleanData, SetOptions(merge: true));

        // Direct write to dispensary collection
        try {
          await _db.collection('branches').doc(branchId)
              .collection('dispensary').doc(dateKey)
              .collection(dateKey).doc(upperSerial)
              .set(cleanData, SetOptions(merge: true));
        } catch (e, st) { logQuiet(e, st, 'server_sync_manager#11'); }
        break;

      case 'save_dispensary_record':
        final serial = op['serial']?.toString();
        if (serial == null) return;
        final upperSerial = serial.trim().toUpperCase();
        cleanData['serial'] = upperSerial;

        String? rawQT   = (op['queueType'] ?? data['queueType'])?.toString();
        String? dateKey = (op['dateKey']   ?? data['dateKey'])?.toString();

        Map<String, dynamic>? local;
        if (rawQT == null || dateKey == null) {
          local = LocalStorageService.getLocalEntry(branchId, serial);
          rawQT   ??= local?['queueType']?.toString();
          dateKey ??= local?['dateKey']?.toString() ?? _todayKey();
        }
        final queueType = resolveQueueType(rawQT);
        final campDocKey = CampSessionService.getCampDateDocId(
          branchId: branchId,
          dateKey: dateKey,
          campId: cleanData['campId']?.toString() ?? cleanData['dispensaryId']?.toString() ?? local?['campId']?.toString() ?? local?['dispensaryId']?.toString(),
          dispensaryTag: cleanData['dispensaryTag']?.toString() ?? local?['dispensaryTag']?.toString(),
          serial: upperSerial,
        );

        final statusPatch = {
          'dispenseStatus': cleanData['dispenseStatus'] ?? 'dispensed',
          'status': 'completed',
          if (cleanData['dispensedAt'] != null) 'dispensedAt': cleanData['dispensedAt'],
          if (cleanData['dispensedBy'] != null) 'dispensedBy': cleanData['dispensedBy'],
          if (cleanData['completedAt'] != null) 'completedAt': cleanData['completedAt'],
        };

        await _db
            .collection('branches').doc(branchId)
            .collection('serials').doc(campDocKey)
            .collection(queueType).doc(upperSerial)
            .set(statusPatch, SetOptions(merge: true));

        // Direct write to dispensary collection
        try {
          await _db.collection('branches').doc(branchId)
              .collection('dispensary').doc(dateKey)
              .collection(dateKey).doc(upperSerial)
              .set(Map<String, dynamic>.from(cleanData)..addAll(statusPatch), SetOptions(merge: true));
        } catch (e, st) { logQuiet(e, st, 'server_sync_manager#12'); }
        break;

      case 'save_patient':
        final patientId = op['patientId']?.toString();
        if (patientId == null) return;
        await _db
            .collection('branches').doc(branchId)
            .collection('patients').doc(patientId)
            .set(cleanData, SetOptions(merge: true));
        break;

      case 'workflow_request':
        final requestId = op['requestId']?.toString() ?? cleanData['requestId']?.toString();
        if (requestId == null || requestId.isEmpty) return;
        await _db
            .collection('branches').doc(branchId)
            .collection('edit_requests').doc(requestId)
            .set(cleanData, SetOptions(merge: true));
        break;

      case 'update_inventory':
        final medicineId = op['medicineId']?.toString();
        if (medicineId == null || medicineId.isEmpty) return;
        final delta = (op['delta'] is num)
            ? (op['delta'] as num).toDouble()
            : double.tryParse(op['delta']?.toString() ?? '') ?? 0.0;
        if (delta == 0) return;

        final invCol = CampSessionService.getCampInventoryPath(
          branchId: branchId,
          campId: op['campId']?.toString() ?? cleanData['campId']?.toString(),
          serial: op['serial']?.toString() ?? cleanData['serial']?.toString(),
        );

        final docRef = _db
            .collection('branches').doc(branchId)
            .collection(invCol).doc(medicineId);
        await docRef.set({
          'quantity': FieldValue.increment(delta),
          'lastUpdated': FieldValue.serverTimestamp(),
        }, SetOptions(merge: true));
        // A deduction larger than the cloud quantity would leave it negative; floor it at 0.
        if (delta < 0) unawaited(StockFloor.repair(docRef.path));
        break;

      case 'approve_token_exception':
        final pId = op['patientId']?.toString() ?? cleanData['patientId']?.toString();
        final reqId = op['requestId']?.toString() ?? cleanData['requestId']?.toString();
        if (pId != null && pId.isNotEmpty) {
          await LocalStorageService.grantTokenException(
            branchId,
            pId,
            reason: cleanData['doctorReason']?.toString() ?? 'Approved by Doctor',
            approvedBy: cleanData['approvedBy']?.toString() ?? 'Doctor',
            requestId: reqId,
            dateKey: cleanData['dateKey']?.toString(),
            emergency: InjectionVisit.isEmergency(cleanData),
          );
        }
        if (reqId != null) {
          await _db
              .collection('branches').doc(branchId)
              .collection('edit_requests').doc(reqId)
              .set(cleanData, SetOptions(merge: true));
        }
        break;

      case 'save_token_exception_request':
        final requestId = op['requestId']?.toString() ?? cleanData['requestId']?.toString();
        if (requestId == null) return;
        await _db
              .collection('branches').doc(branchId)
              .collection('edit_requests').doc(requestId)
              .set(cleanData, SetOptions(merge: true));
        break;

      case 'add_inventory_stock':
        final medicineId = op['medicineId']?.toString();
        final qty = op['quantity'];
        if (medicineId == null) return;

        final qtyVal = (qty is num) ? qty.toDouble() : double.tryParse(qty?.toString() ?? '') ?? 0.0;
        if (qtyVal == 0) return;

        final addInvCol = CampSessionService.getCampInventoryPath(
          branchId: branchId,
          campId: op['campId']?.toString() ?? cleanData['campId']?.toString(),
          serial: op['serial']?.toString() ?? cleanData['serial']?.toString(),
        );

        await _db
            .collection('branches').doc(branchId)
            .collection(addInvCol).doc(medicineId)
            .update({'quantity': FieldValue.increment(qtyVal)});

        // Log the action
        final opLog = op['logData'] != null ? Map<String, dynamic>.from(op['logData']) : null;
        if (opLog != null) {
          await _db
              .collection('branches').doc(branchId)
              .collection('inventory_log').add({
            ...opLog,
            'timestamp': FieldValue.serverTimestamp(),
          });
        } else {
          await _db
              .collection('branches').doc(branchId)
              .collection('inventory_log').add({
            'action': 'add_stock',
            'medicineId': medicineId,
            'quantityAdded': qtyVal,
            'performedBy': op['performedBy'] ?? '',
            'performedByName': op['performedByName'] ?? '',
            'timestamp': FieldValue.serverTimestamp(),
          });
        }
        break;

      case 'register_medicine':
      case 'add_stock':
      case 'add_proforma_stock':
        final medData = Map<String, dynamic>.from(op['data'] ?? {});
        final medicineId = op['medicineId']?.toString() ?? medData['id']?.toString() ?? medData['docId']?.toString() ?? '';
        if (medicineId.isEmpty) return;

        // Clean local-only fields
        final fsData = Map<String, dynamic>.from(medData)
          ..remove('id')
          ..remove('syncStatus');

        final regInvCol = CampSessionService.getCampInventoryPath(
          branchId: branchId,
          campId: op['campId']?.toString() ?? medData['campId']?.toString() ?? medData['dispensaryId']?.toString(),
        );

        await _db
            .collection('branches').doc(branchId)
            .collection(regInvCol).doc(medicineId)
            .set(fsData, SetOptions(merge: true));

        final logData = op['logData'] != null ? Map<String, dynamic>.from(op['logData']) : null;
        if (logData != null) {
          await _db
              .collection('branches').doc(branchId)
              .collection('inventory_log').add({
            ...logData,
            'timestamp': FieldValue.serverTimestamp(),
          });
        } else {
          // Log the action
          await _db
              .collection('branches').doc(branchId)
              .collection('inventory_log').add({
            'action': op['action'] ?? 'medicine_registered_directly',
            'medicineName': fsData['name'] ?? '',
            'medicineType': fsData['type'] ?? '',
            'dose': fsData['dose'] ?? '',
            'expiryDate': fsData['expiryDate'] ?? '',
            'quantityAdded': fsData['quantity'] ?? 0,
            'price': fsData['price'] ?? '',
            'performedBy': fsData['createdBy'] ?? op['performedBy'] ?? '',
            'performedByName': fsData['createdByName'] ?? op['performedByName'] ?? '',
            'timestamp': FieldValue.serverTimestamp(),
            'docId': medicineId,
          });
        }
        break;

      case 'save_inventory_log':
        final logData = Map<String, dynamic>.from(op['data'] ?? op['logData'] ?? {});
        final logCol = _db.collection('branches').doc(branchId).collection('inventory_log');
        final logId = (logData['id'] ?? op['docId'] ?? '').toString();
        final logDoc = {...logData, 'timestamp': FieldValue.serverTimestamp()};
        if (logId.isNotEmpty) {
          await logCol.doc(logId).set(logDoc, SetOptions(merge: true));
        } else {
          await logCol.add(logDoc);
        }
        break;

      case 'save_attendance':
      case 'save_attendance_record':
      case 'save_employee_attendance':
      case 'save_biometric_log':
        final docId = op['docId']?.toString() ?? 'att_${DateTime.now().microsecondsSinceEpoch}';
        final employeeId = (cleanData['employeeId'] ?? cleanData['empId'] ?? cleanData['userId'] ?? cleanData['pin'] ?? docId).toString();
        final dateKey = (cleanData['date'] ?? cleanData['dateKey'] ?? op['date'] ?? _todayKey()).toString();

        await _db
            .collection('branches').doc(branchId)
            .collection('employee_attendance').doc(dateKey)
            .set({'date': dateKey, 'branchId': branchId, 'lastUpdated': FieldValue.serverTimestamp()}, SetOptions(merge: true));

        await _db
            .collection('branches').doc(branchId)
            .collection('employee_attendance').doc(dateKey)
            .collection('records').doc(employeeId)
            .set(cleanData, SetOptions(merge: true));
        break;

      case 'save_madrassa':
        final docId = op['docId']?.toString() ?? 'mad_${DateTime.now().microsecondsSinceEpoch}';
        final subType = op['subType']?.toString() ?? '';
        if (subType == RealtimeEvents.saveMadrassaDailyLog || subType == RealtimeEvents.saveMadrassaAttendance) {
          final logData = cleanData['data'] is Map
              ? Map<String, dynamic>.from(cleanData['data'])
              : (cleanData['logData'] is Map ? Map<String, dynamic>.from(cleanData['logData']) : cleanData);
          // The desk's local sync flags ride inside the day map; uploaded, every PC
          // downloaded the day as "pending" and re-uploaded it.
          for (final f in const ['syncStatus', 'pendingSync', 'synced', 'lastSyncedAt']) {
            logData.remove(f);
          }
          await _db
              .collection('branches').doc(branchId)
              .collection('madrassa_daily_logs').doc(docId)
              .set(logData, SetOptions(merge: true));
        } else if (subType == RealtimeEvents.saveMadrassaStudent || subType == RealtimeEvents.saveMadrassaAdmission) {
          final studentData = cleanData['data'] is Map ? Map<String, dynamic>.from(cleanData['data']) : cleanData;
          // Status fields only from a status change or an admission (user, 2026-12-18).
          final cloudData = MadrassaLocalStorage.cloudStudentFields(studentData,
              statusChange: subType == RealtimeEvents.saveMadrassaAdmission || studentData['statusChange'] == true,
              photoChange: subType == RealtimeEvents.saveMadrassaAdmission || studentData['photoChange'] == true);
          await _db
              .collection('branches').doc(branchId)
              .collection('madrassa_students').doc(docId)
              .set(cloudData, SetOptions(merge: true));
        } else if (subType == RealtimeEvents.saveMadrassaFeePayment) {
          final feeData = cleanData['data'] is Map ? Map<String, dynamic>.from(cleanData['data']) : cleanData;
          await _db
              .collection('branches').doc(branchId)
              .collection('madrassa_fee_payments').doc(docId)
              .set(feeData, SetOptions(merge: true));
        } else {
          final coll = subType == RealtimeEvents.saveMadrassaFee ? 'fees' : 'records';
          await _db
              .collection('branches').doc(branchId)
              .collection('madrassa').doc(coll)
              .collection('items').doc(docId)
              .set(cleanData, SetOptions(merge: true));
        }
        break;

      case 'save_finance':
        final docId = op['docId']?.toString() ?? 'fin_${DateTime.now().microsecondsSinceEpoch}';
        final subType = op['subType']?.toString() ?? '';
        String coll = 'ledger';
        if (subType.contains('expense')) coll = 'expenses';
        else if (subType.contains('loan')) coll = 'loans';
        await _db
            .collection('branches').doc(branchId)
            .collection('finance').doc(coll)
            .collection('records').doc(docId)
            .set(cleanData, SetOptions(merge: true));
        break;

      case 'delete_finance':
        final docId = op['docId']?.toString();
        if (docId != null) {
          final subType = op['subType']?.toString() ?? '';
          String coll = 'ledger';
          if (subType.contains('expense')) coll = 'expenses';
          else if (subType.contains('loan')) coll = 'loans';
          await _db
              .collection('branches').doc(branchId)
              .collection('finance').doc(coll)
              .collection('records').doc(docId)
              .delete();
        }
        break;

      case 'save_donation':
        final docId = op['docId']?.toString() ?? 'don_${DateTime.now().microsecondsSinceEpoch}';
        final subType = op['subType']?.toString() ?? '';
        if (subType == RealtimeEvents.saveDonationBox) {
          final boxNumber = cleanData['boxNumber']?.toString() ?? '';
          final boxId = cleanData['id']?.toString() ?? docId;
          final dId = boxNumber.isNotEmpty ? boxNumber : boxId;
          await _db
              .collection('branches').doc(branchId)
              .collection('donation_boxes').doc(dId)
              .set({...cleanData, 'syncedAt': FieldValue.serverTimestamp()}, SetOptions(merge: true));
        } else if (subType == RealtimeEvents.saveBoxOpening) {
          final boxNumber = cleanData['boxNumber']?.toString() ?? '';
          final boxId = cleanData['boxId']?.toString() ?? '';
          final pDoc = boxNumber.isNotEmpty ? boxNumber : (boxId.isNotEmpty ? boxId : 'unknown');
          final oId = cleanData['id']?.toString() ?? docId;
          await _db
              .collection('branches').doc(branchId)
              .collection('donation_boxes').doc(pDoc)
              .collection('openings').doc(oId)
              .set({...cleanData, 'syncedAt': FieldValue.serverTimestamp()}, SetOptions(merge: true));
        } else {
          await _db
              .collection('branches').doc(branchId)
              .collection('donations').doc(docId)
              .set(cleanData, SetOptions(merge: true));
          await _db
              .collection('donations').doc(docId)
              .set(cleanData, SetOptions(merge: true));
        }
        break;

      case 'save_dasterkhwan':
        final subType = op['subType']?.toString() ?? '';
        if (subType == RealtimeEvents.saveOfficeBoyToken) {
          final isReverse = cleanData['action'] == 'reverse';
          final dateKey = cleanData['dateKey']?.toString() ?? DateTime.now().toIso8601String().substring(0, 10);
          final dayDocRef = _db.collection('branches').doc(branchId).collection('dasterkhwaan').doc(dateKey);
          final tokensColRef = dayDocRef.collection('tokens');

          if (isReverse) {
            final tokenIds = List<String>.from((cleanData['tokenIds'] as List? ?? []).map((e) => e.toString()));
            final qty = (cleanData['quantity'] as num?)?.toInt() ?? tokenIds.length;
            final batch = _db.batch();
            for (final tid in tokenIds) {
              batch.delete(tokensColRef.doc(tid));
            }
            batch.set(dayDocRef, {
              'totalTokens': FieldValue.increment(-qty),
              'lastUpdated': FieldValue.serverTimestamp(),
            }, SetOptions(merge: true));
            await batch.commit();
          } else {
            final tokensList = List<dynamic>.from(cleanData['tokens'] as List? ?? []);
            final qty = (cleanData['quantity'] as num?)?.toInt() ?? tokensList.length;
            final session = cleanData['session']?.toString() ?? 'lunch';
            final batch = _db.batch();
            for (final t in tokensList) {
              if (t is Map) {
                final tMap = Map<String, dynamic>.from(t);
                final tid = tMap['id']?.toString() ?? tokensColRef.doc().id;
                batch.set(tokensColRef.doc(tid), {
                  'number': tMap['number'] ?? 1,
                  'served': tMap['served'] == true,
                  'session': tMap['session'] ?? session,
                  'time': FieldValue.serverTimestamp(),
                  'issuedBy': tMap['issuedBy'] ?? '',
                  'localId': tid,
                }, SetOptions(merge: true));
              }
            }
            batch.set(dayDocRef, {
              'totalTokens': FieldValue.increment(qty),
              'session_${session}_total': FieldValue.increment(qty),
              'lastUpdated': FieldValue.serverTimestamp(),
            }, SetOptions(merge: true));
            await batch.commit();
          }
        } else if (subType == RealtimeEvents.saveKitchenServeLog) {
          final dateKey = cleanData['dateKey']?.toString() ?? DateTime.now().toIso8601String().substring(0, 10);
          final tokenId = cleanData['tokenId']?.toString();
          if (tokenId != null && tokenId.isNotEmpty) {
            await _db
                .collection('branches').doc(branchId)
                .collection('dasterkhwaan').doc(dateKey)
                .collection('tokens').doc(tokenId)
                .set({
                  'served': true,
                  'servedTime': FieldValue.serverTimestamp(),
                }, SetOptions(merge: true));
          }
        } else {
          final docId = op['docId']?.toString() ?? 'das_${DateTime.now().microsecondsSinceEpoch}';
          await _db
              .collection('branches').doc(branchId)
              .collection('dasterkhwaan').doc('entries')
              .collection('records').doc(docId)
              .set(cleanData, SetOptions(merge: true));
        }
        break;

      case 'save_supervisor':
        final docId = op['docId']?.toString() ?? 'sup_${DateTime.now().microsecondsSinceEpoch}';
        await _db
            .collection('branches').doc(branchId)
            .collection('edit_requests').doc(docId)
            .set(cleanData, SetOptions(merge: true));
        break;

      case 'save_employee':
        final localId = op['localId']?.toString() ?? cleanData['localId']?.toString() ?? cleanData['id']?.toString();
        final bId = op['branchId']?.toString() ?? cleanData['branchId']?.toString() ?? branchId;
        if (localId == null || localId.isEmpty) return;
        if (FinanceLocalStorage.isEmployeeDeleted(localId)) return;
        final fsData = Map<String, dynamic>.from(cleanData)..remove('syncStatus');
        await _db.collection('branches').doc(bId).collection('employees').doc(localId).set(fsData, SetOptions(merge: true));
        break;

      case 'delete_employee':
        final localId = op['localId']?.toString();
        final bId = op['branchId']?.toString() ?? branchId;
        if (localId == null || localId.isEmpty) return;
        if (op['permanent'] == true) {
          await DeletedRecords.markInCloud(DeletedRecords.employee, [localId], db: _db);
        }
        await _db.collection('branches').doc(bId).collection('employees').doc(localId).delete();
        break;

      case 'save_user':
        final uid = (op['uid'] ?? cleanData['uid'] ?? cleanData['id'] ?? '').toString().trim();
        // The record's own branch first (the op's may be this server's branch).
        final bId = LocalStorageService.sanitizeBranchId(
          (cleanData['branchId'] ?? op['branchId'] ?? branchId).toString(),
          fallback: branchId,
        );
        if (uid.isEmpty) return;
        if (UserRecordRules.isDeletedUser(uid: uid, email: cleanData['email'], username: cleanData['usernameLower'] ?? cleanData['username'])) {
          return; // deleted since queued: never upload it again
        }

        final fsData = LocalStorageService.sanitizeForCloudUpload(cleanData);
        if (bId.isNotEmpty && bId != 'all' && bId != 'global') {
          fsData['branchId'] = bId;
        }
        // The record's own status (no longer forced to active: that undid revokes / deletes).
        UserRecordRules.applyStatusDefaults(fsData);
        if (fsData['isDeleted'] != true) fsData.remove('deletedAt');
        fsData.remove('pendingSync');
        fsData.remove('cloudPushedAt');
        if (UserRecordRules.updatedAtOf(cleanData) == null) {
          fsData['updatedAt'] = FieldValue.serverTimestamp();
        }

        // Write to BOTH root and branch. deletedAt is deleted explicitly: leaving it out of a
        // merge write kept the old value, and restored accounts stayed "Access Revoked".
        final cloudUser = {...fsData, if (fsData['isDeleted'] != true) 'deletedAt': FieldValue.delete()};
        await _db.collection('users').doc(uid).set(cloudUser, SetOptions(merge: true)).timeout(const Duration(seconds: 10));
        if (bId.isNotEmpty && bId != 'all' && bId != 'global') {
          await _db.collection('branches').doc(bId).collection('users').doc(uid).set(cloudUser, SetOptions(merge: true)).timeout(const Duration(seconds: 10)).catchError((_) {});
        }
        for (final old in UserRecordRules.staleBranchesOf(op, bId)) {
          await _db.collection('branches').doc(old).collection('users').doc(uid).delete().catchError((_) {});
        }
        await UserRecordRules.markUploaded(uid: uid, uploadedUpdatedAt: UserRecordRules.updatedAtOf(cleanData));
        break;

      case 'delete_user':
        final uid = (op['uid'] ?? cleanData['uid'] ?? cleanData['id'] ?? '').toString().trim();
        final bId = LocalStorageService.sanitizeBranchId(
          (op['branchId'] ?? cleanData['branchId'] ?? branchId).toString(),
          fallback: branchId,
        );
        final deletePayload = {
          'isDeleted': true,
          'status': 'deleted',
          'accountStatus': 'deleted',
          'deletedAt': FieldValue.serverTimestamp(),
          'updatedAt': DateTime.now().toUtc().toIso8601String(),
        };
        await DeletedRecords.markInCloud(
            DeletedRecords.user, UserRecordRules.idsOf(uid: uid, email: op['email'], username: op['username']),
            db: _db);
        if (uid.isNotEmpty) {
          await _db.collection('users').doc(uid).set(deletePayload, SetOptions(merge: true)).timeout(const Duration(seconds: 10)).catchError((_) {});
          if (bId.isNotEmpty && bId != 'all' && bId != 'global') {
            await _db.collection('branches').doc(bId).collection('users').doc(uid).set(deletePayload, SetOptions(merge: true)).timeout(const Duration(seconds: 10)).catchError((_) {});
          }
        }
        break;

      default:
        debugPrint('[SSM] Unknown op type: $type');
    }
  }

  // ── Downloads ──────────────────────────────────────────────────────────────

    Future<void> _downloadAllFromFirestore() async {
    if (_branchId == null || !_running) return;
    final conn = await Connectivity().checkConnectivity();
    if (conn.every((r) => r == ConnectivityResult.none)) return;

    // Today's tokens & dispensary records are small and time-critical —
    // ALWAYS refresh these, never gate behind the heavy-data cooldown below.
    // Gating this was the root cause of tokens "disappearing" after a LAN
    // disconnect: once connected, clients stop listening to Firestore
    // directly and rely entirely on this server's local cache for catch-up.
    // If that cache goes stale for up to 30 minutes, any token written to
    // Firestore during that window was invisible to every other device.
    await Future.wait([
      _downloadTodayTokens(),
      _downloadTodayDispensary(),
    ]);

    // ── 30-minute cooldown guard for the heavier, slower-changing data ────────
    final settings = Hive.box('app_settings');
    final ttlKey = 'ssm_last_download_$_branchId';
    final lastStr = settings.get(ttlKey) as String?;
    final last = lastStr != null ? DateTime.tryParse(lastStr) : null;
    final now = DateTime.now();
    if (last != null && now.difference(last) < const Duration(minutes: 30)) {
      debugPrint('[SSM] Heavy-data download cooldown active for $_branchId — skipping');
      return;
    }
    await settings.put(ttlKey, now.toIso8601String());

    await Future.wait([
      _downloadPatients(),
      _downloadInventory(),
      _downloadPrescriptions(),
      _downloadAttendance(),
      _downloadMadrassa(),
      _downloadFinance(),
      _downloadDonations(),
    ]);
  }

  /// Fetches today's serial documents for all three queue types and saves
  /// them to the local entries box.
  Future<void> _downloadTodayTokens({bool force = false}) async {
    if (_branchId == null || !_running) return;
    if (!force && _lastTokenDownloadTime != null &&
        DateTime.now().difference(_lastTokenDownloadTime!) < const Duration(minutes: 5)) {
      debugPrint('[SSM] _downloadTodayTokens skipped (throttled by 5m cooldown)');
      return;
    }
    // Offline: nothing to download, and the cloud calls would only hang. LAN routing keeps
    // working from the local cache.
    if (!NetworkHealthService().isStableOnline) {
      debugPrint('[SSM] _downloadTodayTokens skipped (no stable internet; LAN cache is used)');
      return;
    }
    _lastTokenDownloadTime = DateTime.now();
    try {
      final today      = _todayKey();
      final queueTypes = ['zakat', 'non-zakat', 'gmwf'];

      for (final queueType in queueTypes) {
        final snap = await _db
            .collection('branches')
            .doc(_branchId)
            .collection('serials')
            .doc(today)
            .collection(queueType)
            .get();

        for (final doc in snap.docs) {
          final d = doc.data();
          d['serial']    = doc.id;
          d['queueType'] = queueType;
          d['dateKey']   = today;
          d['branchId']  = _branchId;
          if (!CampSessionService.isSerialMatchingBranch(doc.id, _branchId)) continue;
          LocalStorageService.saveEntryLocal(_branchId!, doc.id, d);
        }
      }
      debugPrint('[SSM] Downloaded today tokens for $_branchId ($today)');
    } catch (e) {
      debugPrint('[SSM] _downloadTodayTokens error: $e');
    }
  }

  /// Fetches all patient documents for the branch and saves them locally.
  Future<void> _downloadPatients() async {
    if (_branchId == null || !_running) return;
    try {
      final snap = await _db
          .collection('branches')
          .doc(_branchId)
          .collection('patients')
          .get();

      final List<Map<String, dynamic>> patientsList = [];
      for (final doc in snap.docs) {
        final d = doc.data();
        d['patientId'] = doc.id;
        d['branchId']  = _branchId;
        patientsList.add(d);
        // Mark synced so backfill never re-uploads patients from Firestore
        await Hive.box('app_flags').put('patient_synced_${doc.id}', true);
      }
      await LocalStorageService.saveAllLocalPatients(patientsList);
      debugPrint('[SSM] Downloaded ${snap.docs.length} patients for $_branchId');
    } catch (e) {
      debugPrint('[SSM] _downloadPatients error: $e');
    }
  }

  /// Fetches all inventory documents for the branch and saves them locally.
  Future<void> _downloadInventory() async {
    if (_branchId == null || !_running) return;
    try {
      final snap = await _db
          .collection('branches')
          .doc(_branchId)
          .collection('inventory')
          .get();

      for (final doc in snap.docs) {
        final d = doc.data();
        final medId = doc.id;
        d['medicineId'] = medId;
        d['branchId']   = _branchId;

        // Protect local higher stock quantities from being overwritten by stale cloud cache
        try {
          if (Hive.isBoxOpen(LocalStorageService.stockBox)) {
            final stockBox = Hive.box(LocalStorageService.stockBox);
            final localItem = stockBox.get('stock:$medId') ?? stockBox.get(medId);
            if (localItem is Map) {
              final localQty = (localItem['quantity'] as num?)?.toInt() ?? 0;
              final remoteQty = (d['quantity'] as num?)?.toInt() ?? 0;
              if (localQty > remoteQty) {
                d['quantity'] = localQty;
              }
            }
          }
        } catch (e, st) { logQuiet(e, st, 'server_sync_manager#13'); }

        LocalStorageService.saveLocalInventoryItem(d);
      }
      debugPrint('[SSM] Downloaded ${snap.docs.length} inventory items for $_branchId');
    } catch (e) {
      debugPrint('[SSM] _downloadInventory error: $e');
    }
  }

  /// Fetches all CNIC-keyed prescription subcollections and saves them locally.
  Future<void> _downloadPrescriptions() async {
    if (_branchId == null || !_running) return;
    try {
      final cnicDocs = await _db
          .collection('branches')
          .doc(_branchId)
          .collection('prescriptions')
          .get();

      int total = 0;
      for (final cnicDoc in cnicDocs.docs) {
        final presSnap = await _db
            .collection('branches')
            .doc(_branchId)
            .collection('prescriptions')
            .doc(cnicDoc.id)
            .collection('prescriptions')
            .get();

        for (final presDoc in presSnap.docs) {
          final d = presDoc.data();
          d['id']          = presDoc.id;
          d['patientCnic'] = cnicDoc.id;
          final pSerial = (d['serial'] ?? presDoc.id).toString();
          if (!CampSessionService.isSerialMatchingBranch(pSerial, _branchId)) continue;
          d['branchId']    = _branchId;
          await LocalStorageService.saveLocalPrescription(d);
          total++;
        }
      }
      debugPrint('[SSM] Downloaded $total prescriptions for $_branchId');
    } catch (e) {
      debugPrint('[SSM] _downloadPrescriptions error: $e');
    }
  }

  /// Fetches today's dispensary records and saves them locally.
  Future<void> _downloadTodayDispensary() async {
    if (_branchId == null || !_running) return;
    try {
      final today = _todayKey();
      final snap  = await _db
          .collection('branches')
          .doc(_branchId)
          .collection('dispensary')
          .doc(today)
          .collection(today)
          .get();

      for (final doc in snap.docs) {
        final d = doc.data();
        d['serial']   = doc.id;
        d['dateKey']  = today;
        d['branchId'] = _branchId;
        LocalStorageService.saveLocalDispensaryRecord(d);
      }
      debugPrint('[SSM] Downloaded ${snap.docs.length} dispensary records for $_branchId ($today)');
    } catch (e) {
      debugPrint('[SSM] _downloadTodayDispensary error: $e');
    }
  }

  // ── Helpers ────────────────────────────────────────────────────────────────
  String _todayKey() => DateFormat('ddMMyy').format(DateTime.now());

  String? _field(
    Map<String, dynamic> data,
    Map<String, dynamic> full,
    String field,
  ) =>
      data[field]?.toString() ??
      full[field]?.toString() ??
      full['_senderBranch']?.toString();

  String _cleanCnic(String raw) =>
      raw.replaceAll(RegExp(r'[-\s]'), '').toLowerCase();

  void _saveTokenExceptionRequest(
    Map<String, dynamic> data,
    Map<String, dynamic> full, {
    _UserContext? user,
  }) {
    final branchId  = _field(data, full, 'branchId') ?? _branchId!;
    final requestId = data['requestId']?.toString() ?? 'unknown_${DateTime.now().millisecondsSinceEpoch}';
    
    final record = {
      ...data,
      'branchId': branchId,
      'status':   'pending',
      'requestedAt': DateTime.now().toIso8601String(),
      ...?user?.toAuditMap(),
    };

    _enqueue({
      'type':      'save_token_exception_request',
      'branchId':  branchId,
      'requestId': requestId,
      'data':      record,
    });
  }

  void _saveTokenExceptionApproval(
    Map<String, dynamic> data,
    Map<String, dynamic> full, {
    _UserContext? user,
  }) {
    final branchId  = _field(data, full, 'branchId') ?? _branchId!;
    final requestId = data['requestId']?.toString();
    final patientId = data['patientId']?.toString();
    if (requestId == null) return;

    final update = {
      'status':         'approved',
      'doctorReason':   data['reason'] ?? data['doctorReason'] ?? '',
      'approvedBy':     user?.username ?? 'Doctor',
      'approvedByName': user?.username ?? 'Doctor',
      'approvedAt':     DateTime.now().toIso8601String(),
      if (data['dateKey'] != null) 'dateKey': data['dateKey'],
      if (InjectionVisit.isEmergency(data)) InjectionVisit.emergencyField: true,
      ...?user?.toAuditMap(),
    };

    _enqueue({
      'type':      'approve_token_exception',
      'branchId':  branchId,
      'requestId': requestId,
      'patientId': patientId, // CRITICAL: pass to SyncService
      'data':      update,
    });
  }

  void _handlePrescriptionRestriction(Map<String, dynamic> data, Map<String, dynamic> full) {
    final bId = _field(data, full, 'branchId') ?? _branchId;
    if (bId != null) MedicineBlock.follow(data, branchId: bId).ignore();
  }

  // ── Additional Module Download Methods ──────────────────────────────────────

  Future<void> _downloadAttendance() async {
    if (_branchId == null || !_running) return;
    try {
      final box = await LocalStorageService.openBoxSafe(LocalStorageService.attendanceBox);
      final dateDocsSnap = await _db
          .collection('branches').doc(_branchId)
          .collection('employee_attendance')
          .limit(7)
          .get();

      int count = 0;
      for (final dateDoc in dateDocsSnap.docs) {
        final dStr = dateDoc.id;
        final recSnap = await dateDoc.reference.collection('records').get();
        for (final doc in recSnap.docs) {
          final employeeId = doc.id;
          final key = '${employeeId}_$dStr';
          box.put(key, LocalStorageService.sanitize(doc.data()));
          count++;
        }
      }
      debugPrint('[SSM] Downloaded $count attendance records for $_branchId');
    } catch (e) {
      debugPrint('[SSM] _downloadAttendance error: $e');
    }
  }

  Future<void> _downloadMadrassa() async {
    if (_branchId == null || !_running) return;
    try {
      final feesSnap = await _db
          .collection('branches').doc(_branchId)
          .collection('madrassa').doc('fees')
          .collection('items').get();

      final feesBox = await LocalStorageService.openBoxSafe('madrassa_fees');
      for (final doc in feesSnap.docs) {
        feesBox.put(doc.id, LocalStorageService.sanitize(doc.data()));
      }
      debugPrint('[SSM] Downloaded ${feesSnap.docs.length} madrassa fee records for $_branchId');
    } catch (e) {
      debugPrint('[SSM] _downloadMadrassa error: $e');
    }
  }

  Future<void> _downloadFinance() async {
    if (_branchId == null || !_running) return;
    try {
      for (final coll in ['expenses', 'loans', 'ledger']) {
        final snap = await _db
            .collection('branches').doc(_branchId)
            .collection('finance').doc(coll)
            .collection('records').get();

        String boxName = 'finance_entries';
        if (coll == 'expenses') boxName = 'finance_expenses';
        else if (coll == 'loans') boxName = 'finance_loans';

        final box = await LocalStorageService.openBoxSafe(boxName);
        for (final doc in snap.docs) {
          box.put(doc.id, LocalStorageService.sanitize(doc.data()));
        }
      }
      debugPrint('[SSM] Downloaded finance records for $_branchId');
    } catch (e) {
      debugPrint('[SSM] _downloadFinance error: $e');
    }
  }

  Future<void> _downloadDonations() async {
    if (_branchId == null || !_running) return;
    try {
      final snap = await _db
          .collection('branches').doc(_branchId)
          .collection('donations').doc('receipts')
          .collection('records').get();

      final box = await LocalStorageService.openBoxSafe('donations_box');
      for (final doc in snap.docs) {
        box.put(doc.id, LocalStorageService.sanitize(doc.data()));
      }
      debugPrint('[SSM] Downloaded ${snap.docs.length} donation records for $_branchId');
    } catch (e) {
      debugPrint('[SSM] _downloadDonations error: $e');
    }
  }
}
