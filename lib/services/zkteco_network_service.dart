// lib/services/zkteco_network_service.dart

import 'package:gmwf/utils/quiet_log.dart';
import 'package:gmwf/services/cloud/cloud_db.dart';
import 'package:gmwf/utils/ui_stall_monitor.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:intl/intl.dart';
import 'cloud/sync_log.dart';
import 'package:uuid/uuid.dart';
import '../models/biometric_device_config.dart';
import '../models/biometric_credential.dart';
import 'biometric/biometric_engine.dart';
import 'biometric/biometric_sync.dart';
import 'local_storage_service.dart';
import 'finance_local_storage.dart';
import 'camp_session_service.dart';
import 'sync_service.dart';
import '../realtime/realtime_events.dart';
import '../realtime/realtime_manager.dart';
import '../realtime/lan_server.dart';

class ZkTecoNetworkService {
  static const int defaultHttpPort = 8088;
  static const int defaultSocketPort = 4370;
  static const Uuid _uuid = Uuid();

  static HttpServer? _httpServer;
  static RawDatagramSocket? _udpSocket;
  static bool _isListening = false;
  static Timer? _activePollingTimer;
  static StreamSubscription? _firestorePunchesSub;

  // [FIX-3.2] Persistent Hive-backed & fast in-memory punch deduplication store with 24h TTL and 10000 max size
  static const int _dedupMaxSize = 10000;
  static const Duration _dedupTtl = Duration(hours: 24);
  static final Map<String, DateTime> _inMemoryDedup = {};
  static final Map<String, DateTime> _pinLastPunchTime = {};

  static bool isPunchDuplicate(String dedupKey, {String? pin, String? deviceIp, DateTime? timestamp}) {
    final now = DateTime.now();

    // 1. Fast in-memory exact match check
    if (_inMemoryDedup.containsKey(dedupKey)) {
      final cachedAt = _inMemoryDedup[dedupKey]!;
      if (now.difference(cachedAt) <= _dedupTtl) {
        return true;
      }
      _inMemoryDedup.remove(dedupKey);
    }

    // 2. Hardware multi-beep debounce: If the same PIN scans on the same device within 15 seconds
    if (pin != null && pin.isNotEmpty && deviceIp != null && deviceIp.isNotEmpty) {
      final pinKey = '${deviceIp}_$pin';
      final lastPunch = _pinLastPunchTime[pinKey];
      final punchTime = timestamp ?? now;
      if (lastPunch != null && punchTime.difference(lastPunch).inSeconds.abs() < 15) {
        debugPrint('[ZkTecoNetworkService] Debounced rapid multi-scan for PIN $pin on $deviceIp (< 15s)');
        return true;
      }
    }

    // 3. Persistent Hive check
    try {
      if (!Hive.isBoxOpen(LocalStorageService.zktecoPunchDedupBox)) {
        return false;
      }
      final box = Hive.box(LocalStorageService.zktecoPunchDedupBox);
      final raw = box.get(dedupKey);
      if (raw == null) return false;
      final recordedAt = DateTime.tryParse(raw.toString());
      if (recordedAt != null && now.difference(recordedAt) > _dedupTtl) {
        box.delete(dedupKey);
        return false;
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  static void recordPunchDedupKey(String dedupKey, {String? pin, String? deviceIp, DateTime? timestamp}) {
    final now = DateTime.now();
    _inMemoryDedup[dedupKey] = now;
    if (_inMemoryDedup.length > _dedupMaxSize) {
      _inMemoryDedup.remove(_inMemoryDedup.keys.first);
    }

    if (pin != null && pin.isNotEmpty && deviceIp != null && deviceIp.isNotEmpty) {
      _pinLastPunchTime['${deviceIp}_$pin'] = timestamp ?? now;
      if (_pinLastPunchTime.length > 5000) {
        _pinLastPunchTime.remove(_pinLastPunchTime.keys.first);
      }
    }

    try {
      if (Hive.isBoxOpen(LocalStorageService.zktecoPunchDedupBox)) {
        final box = Hive.box(LocalStorageService.zktecoPunchDedupBox);
        box.put(dedupKey, now.toIso8601String());

        // Max-size purge if over 10000 entries
        if (box.length > _dedupMaxSize) {
          final overflow = box.length - _dedupMaxSize;
          final keysToRemove = box.keys.take(overflow).toList();
          for (final k in keysToRemove) {
            box.delete(k);
          }
        }
      }
    } catch (e) {
      debugPrint('[ZkTecoNetworkService] Dedup record notice: $e');
    }
  }

  /// Canonical second-precision deduplication key to eliminate microsecond variance duplicates
  static String buildCanonicalDedupKey(String pin, DateTime timestamp, [String deviceIp = '']) {
    final y = timestamp.year.toString();
    final m = timestamp.month.toString().padLeft(2, '0');
    final d = timestamp.day.toString().padLeft(2, '0');
    final h = timestamp.hour.toString().padLeft(2, '0');
    final min = timestamp.minute.toString().padLeft(2, '0');
    final s = timestamp.second.toString().padLeft(2, '0');
    final dev = deviceIp.isNotEmpty ? '${deviceIp}_' : '';
    return '${dev}${pin}_${y}${m}${d}_${h}${min}${s}';
  }

  /// Feature Flag: Per-device map controlling whether Flutter app actively polls hardware devices over UDP/TCP.
  /// Defaults to true for all devices.
  static Map<String, bool> enableDartPollingByDevice = {};

  /// Returns whether Dart active UDP polling is enabled for a given device IP.
  /// Any device IP not explicitly set to false defaults to true (polling enabled).
  static bool isDartPollingEnabledForDevice(String ipAddress) {
    return enableDartPollingByDevice[ipAddress] ?? true;
  }

  // Streams & Notifiers for UI update
  static final StreamController<Map<String, dynamic>> _punchStreamController =
      StreamController<Map<String, dynamic>>.broadcast();
  static Stream<Map<String, dynamic>> get punchStream => _punchStreamController.stream;

  static final ValueNotifier<bool> isServerRunningNotifier = ValueNotifier<bool>(false);
  static final ValueNotifier<int> totalPunchesReceivedNotifier = ValueNotifier<int>(0);

  static StreamSubscription? _remoteDevicesSub;
  static StreamSubscription? _remoteCredsSub;

  // ── Initialization & Start ──────────────────────────────────────────────────

  /// Starts the embedded HTTP Server (for ZKTeco ADMS Push) and UDP socket listener
  static Future<bool> startServer({int httpPort = defaultHttpPort}) async {
    // Desktop only: on an Android phone this bound ports 8088/4370 and polled the
    // devices every 5 min (disabling each one while it downloads its log),
    // competing with the branch PC's poller and draining the battery.
    if (kIsWeb || !(Platform.isWindows || Platform.isLinux || Platform.isMacOS)) return false;
    if (_isListening) {
      unawaited(BiometricEngine.instance.ensureState());
      return true;
    }

    try {
      // 1–3. (Redesign 2026-12-01, decisions D1/D2.) The PC reads the devices on port 4370
      // through the Python engine only, on the branch's reader PC. The port-8088 push
      // listener, the UDP listener and the in-app (Dart) reader are no longer started: the
      // Dart reader sent malformed packets and every device timed out.
      isServerRunningNotifier.value = true;
      _isListening = true;
      try {
        if (!Hive.isBoxOpen(LocalStorageService.biometricDevicesBox)) {
          await LocalStorageService.openBoxSafe(LocalStorageService.biometricDevicesBox);
        }
      } catch (e, st) { logQuiet(e, st, 'zkteco_network_service#1'); }
      unawaited(BiometricEngine.instance.ensureState());
      BiometricSync.start();

      // 4. Ensure unmapped punches box is open and ready
      try {
        if (!Hive.isBoxOpen(LocalStorageService.unmappedPunchesBox)) {
          await LocalStorageService.openBoxSafe(LocalStorageService.unmappedPunchesBox);
        }
      } catch (e) {
        debugPrint('[ZkTecoNetworkService] Unmapped box init notice: $e');
      }

      // 5. Cloud refresh of biometric devices & credentials. It ran at every launch on every
      // PC and, with no branch known yet, read these collections for ALL branches. Now at
      // most every 12 h per PC, and only for this PC's branch once it is known (the
      // branch-scoped listeners started by the attendance screens keep them current).
      unawaited(_startupCloudRefresh());

      // 6. Start listening to Cloud Firestore for biometric punches from Python services —
      // 2 minutes after start. At launch it replayed up to 2,000 cloud punches one by one on the
      // screen thread: the ~60 s start-up freeze in the clinic perf log (it opened the
      // credentials → employees → attendance boxes, then the screen froze).
      _serviceStartedAt ??= DateTime.now();
      // Old Python engines wrote to the cloud list 'biometric_punches'. Only the reader PC
      // replays what is left there (every PC replaying it re-uploaded it as its own).
      Timer(const Duration(minutes: 2), () {
        if (!BiometricEngine.instance.isReaderPc) return;
        UiStallMonitor.mark('zkteco: cloud punch replay');
        listenToFirestorePunches();
      });

      // 7. Queue any attendance recorded on this PC that is not in the cloud yet — after the
      // app has finished starting, so the full scan doesn't compete with the first screens.
      Future.delayed(const Duration(minutes: 2), syncAllRecordedAttendanceToFirestore);

      return true;
    } catch (e) {
      debugPrint('[ZkTecoNetworkService] Failed to start server: $e');
      isServerRunningNotifier.value = false;
      _isListening = false;
      return false;
    }
  }

  static Future<void> _startupCloudRefresh() async {
    const flagKey = 'zk_cloud_refresh_at';
    try {
      final flags = Hive.isBoxOpen('app_flags') ? Hive.box('app_flags') : null;
      final last = DateTime.tryParse(flags?.get(flagKey)?.toString() ?? '');
      if (last != null && DateTime.now().difference(last) < const Duration(hours: 12)) return;
      final branch = (LocalStorageService.getActiveBranchId() ?? '').trim().toLowerCase();
      final scoped = branch.isNotEmpty && branch != 'all' && branch != 'global' ? branch : null;
      await syncBiometricDevicesFromFirestore(branchId: scoped);
      await syncBiometricCredentialsFromFirestore(branchId: scoped);
      if (getAllDevices().isNotEmpty) {
        await flags?.put(flagKey, DateTime.now().toIso8601String());
      }
    } catch (e) {
      debugPrint('[ZkTecoNetworkService] Startup cloud refresh notice: $e');
    }
  }

  /// Stops the server listeners
  static Future<void> stopServer() async {
    _isListening = false;
    isServerRunningNotifier.value = false;
    _activePollingTimer?.cancel();
    _activePollingTimer = null;
    _firestorePunchesSub?.cancel();
    _firestorePunchesSub = null;
    await _httpServer?.close(force: true);
    _httpServer = null;
    _udpSocket?.close();
    _udpSocket = null;
    debugPrint('[ZkTecoNetworkService] Server stopped');
  }

  // ── HTTP ADMS PUSH Request Handler ────────────────────────────────────────

  static void _handleHttpRequest(HttpRequest request) async {
    final uri = request.uri;
    final path = uri.path;
    final clientIp = request.connectionInfo?.remoteAddress.address ?? '';
    final queryParams = uri.queryParameters;

    debugPrint('[ZkTecoNetworkService] Request from $clientIp: ${request.method} $path');

    // Register / Update device heartbeat
    final sn = queryParams['SN'] ?? queryParams['sn'] ?? 'UNKNOWN_DEVICE';
    _registerDeviceHeartbeat(sn, clientIp);

    if (request.method == 'GET') {
      // ADMS Handshake / Heartbeat request: ZKTeco devices request commands or handshake via GET /iclock/cdata or /iclock/getrequest
      request.response.headers.contentType = ContentType.text;

      if (path.contains('/iclock/cdata') || path.contains('/cdata') || queryParams.containsKey('SN') || queryParams.containsKey('sn')) {
        // Standard ADMS Handshake Response required by ZKTeco firmware to initiate log push
        final responseBody = 'GET OPTION FROM: $sn\r\n'
            'Stamp=9999\r\n'
            'OpStamp=9999\r\n'
            'PhotoStamp=9999\r\n'
            'ErrorDelay=30\r\n'
            'Delay=10\r\n'
            'TransTimes=00:00;14:00\r\n'
            'TransInterval=1\r\n'
            'TransFlag=1111000000\r\n'
            'PushProtVer=2.4.1\r\n';
        request.response.write(responseBody);
        await request.response.close();
        debugPrint('[ZkTecoNetworkService] Sent ADMS Handshake options to $clientIp ($sn)');
        return;
      }

      if (path.contains('/iclock/getrequest') || path.contains('/getrequest')) {
        // [PERF-FIX] Do NOT dispatch DATA QUERY ATTLOG on routine heartbeats.
        // Doing so forces the device to dump its entire historical memory (thousands of punches)
        // on every single poll, overwhelming the server and freezing clients.
        // ZKTeco devices push new punches naturally to /iclock/cdata as they happen.
        request.response.headers.contentType = ContentType.text;
        request.response.write('OK\n');
        await request.response.close();
        return;
      }
    } else if (request.method == 'POST') {
      // ADMS Log Data Push: ZKTeco sends attendance records via POST /iclock/cdata or /iclock/devicecmd
      try {
        final bodyText = await utf8.decoder.bind(request).join();
        debugPrint('[ZkTecoNetworkService] Raw PUSH Payload from $clientIp ($path):\n$bodyText');
        _parseAndProcessAdmsPayload(bodyText, clientIp, sn);

        request.response.headers.contentType = ContentType.text;
        request.response.write('OK\n');
        await request.response.close();
        return;
      } catch (e) {
        debugPrint('[ZkTecoNetworkService] Error parsing POST body: $e');
      }
    }

    request.response.statusCode = HttpStatus.ok;
    request.response.headers.contentType = ContentType.text;
    request.response.write('OK\n');
    await request.response.close();
  }


  static void _handleUdpPacket(Datagram dg) {
    try {
      final data = dg.data;
      final ip = dg.address.address;

      debugPrint('[ZkTecoNetworkService] UDP Packet (${data.length} bytes) from $ip');

      // 1. Check if packet is ZKTeco protocol binary packet (starts with magic 0x50, 0x50, 0x82, 0x7D)
      if (data.length >= 8 && data[0] == 0x50 && data[1] == 0x50 && data[2] == 0x82 && data[3] == 0x7D) {
        final body = data.sublist(4);
        _handleZkBinaryUdpPacket(body, ip, 'UDP_DEVICE', dg);
        return;
      }

      // 2. Plaintext ADMS / push format
      final text = utf8.decode(data, allowMalformed: true);
      debugPrint('[ZkTecoNetworkService] UDP Plaintext Packet from $ip: $text');
      _parseAndProcessAdmsPayload(text, ip, 'UDP_DEVICE');
    } catch (e) {
      debugPrint('[ZkTecoNetworkService] UDP error: $e');
    }
  }

  static void _handleZkBinaryUdpPacket(Uint8List body, String deviceIp, String deviceSn, Datagram dg) {
    if (body.length < 8) return;
    final cmd = body[0] | (body[1] << 8);
    final sessionId = body[4] | (body[5] << 8);
    final replyId = body[6] | (body[7] << 8);

    debugPrint('[ZkTecoNetworkService] ZK UDP Binary CMD: 0x${cmd.toRadixString(16)}, Session: $sessionId, Reply: $replyId');

    // Send ACK (CMD_ACK_OK = 0x07D0) back to device so device knows punch was received
    try {
      final ack = _buildZkPacket(command: 0x07D0, sessionId: sessionId, replyId: replyId);
      _udpSocket?.send(ack, dg.address, dg.port);
    } catch (e) {
      debugPrint('[ZkTecoNetworkService] ACK send error: $e');
    }

    // Payload starts after 8-byte header
    if (body.length > 8) {
      final payload = body.sublist(8);
      _parseZkAttendanceData(payload, deviceIp, deviceSn);
    }
  }

  // ── ADMS Data Payload Parser ──────────────────────────────────────────────

  /// Parses ZKTeco ADMS log entries in various formats:
  /// - Tab separated: `101\t2026-08-21 12:09:00\t0\t0\t0\t0`
  /// - Space separated: `101 2026-08-21 12:09:00 0 0`
  /// - Comma separated: `101,2026-08-21 12:09:00,0,0`
  /// - Key-value: `PIN=101\tTIME=2026-08-21 12:09:00`
  static void _parseAndProcessAdmsPayload(String payload, String clientIp, String deviceSn) {
    final lines = payload.split(RegExp(r'[\r\n]+'));
    for (var line in lines) {
      line = line.trim();
      if (line.isEmpty || line.startsWith('table=') || line.startsWith('ATTLOG') || line.startsWith('OPERLOG')) continue;

      String pin = '';
      DateTime? timestamp;

      if (line.contains('\t')) {
        final parts = line.split('\t');
        if (parts.isNotEmpty) pin = parts[0].trim();
        if (parts.length > 1) timestamp = DateTime.tryParse(parts[1].trim());
      } else if (line.contains(',')) {
        final parts = line.split(',');
        if (parts.isNotEmpty) pin = parts[0].trim();
        if (parts.length > 1) timestamp = DateTime.tryParse(parts[1].trim());
      } else {
        // Space separated: e.g. "101 2026-08-21 12:09:00 0 0"
        final match = RegExp(r'^(\w+)\s+(\d{4}-\d{2}-\d{2}\s+\d{2}:\d{2}:\d{2})').firstMatch(line);
        if (match != null) {
          pin = match.group(1) ?? '';
          timestamp = DateTime.tryParse(match.group(2) ?? '');
        } else {
          final parts = line.split(RegExp(r'\s+'));
          if (parts.isNotEmpty) pin = parts[0].trim();
          if (parts.length >= 3) {
            timestamp = DateTime.tryParse('${parts[1]} ${parts[2]}');
          }
        }
      }

      // Check key-value format (PIN=101\tTIME=...)
      if (line.contains('PIN=') || line.contains('USERID=') || line.contains('CardNo=')) {
        final pinMatch = RegExp(r'(?:PIN|USERID|CardNo)=(\w+)', caseSensitive: false).firstMatch(line);
        if (pinMatch != null) pin = pinMatch.group(1) ?? pin;
        final timeMatch = RegExp(r'(?:TIME|Date|Timestamp)=([\d\-\s:]+)', caseSensitive: false).firstMatch(line);
        if (timeMatch != null) timestamp = DateTime.tryParse(timeMatch.group(1) ?? '') ?? timestamp;
      }

      final cleanPin = pin.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '').trim();
      if (cleanPin.isNotEmpty && !cleanPin.startsWith('PP')) {
        timestamp ??= DateTime.now();

        // Ignore historical punches older than 3 days to avoid reprocessing stale memory dumps
        if (DateTime.now().difference(timestamp).inDays.abs() > 3) {
          continue;
        }

        final dedupKey = buildCanonicalDedupKey(cleanPin, timestamp, clientIp);
        if (isPunchDuplicate(dedupKey, pin: cleanPin, deviceIp: clientIp, timestamp: timestamp)) {
          continue;
        }

        processIncomingPunch(
          pin: cleanPin,
          timestamp: timestamp,
          deviceIp: clientIp,
          deviceSn: deviceSn,
          source: 'zkteco',
        );
      }
    }
  }

  // ── Processing Incoming Punch & Module Routing ─────────────────────────────

  /// Processes punch from ZKTeco device or Mobile App
  static Future<void> _punchChain = Future.value();

  static Future<void> processIncomingPunch({
    required String pin,
    required DateTime timestamp,
    required String deviceIp,
    String deviceSn = '',
    required String source,
    bool enqueueForSync = true,
    bool broadcastLan = false,
  }) {
    // One punch at a time: the readers start a punch per log line without waiting, and two
    // punches of one person read-modify-write the same day record.
    final run = _punchChain.then((_) => _processIncomingPunchNow(
          pin: pin,
          timestamp: timestamp,
          deviceIp: deviceIp,
          deviceSn: deviceSn,
          source: source,
          enqueueForSync: enqueueForSync,
          broadcastLan: broadcastLan,
        ));
    _punchChain = run.catchError((_) {});
    return run;
  }

  static Future<void> _processIncomingPunchNow({
    required String pin,
    required DateTime timestamp,
    required String deviceIp,
    String deviceSn = '',
    required String source,
    bool enqueueForSync = true,
    bool broadcastLan = false,
  }) async {
    // The one place a device punch is marked as seen. The live-push and poll readers used to
    // mark it before calling this, so this check then dropped every one of them (since
    // 53e07aa): device punches were never recorded or uploaded.
    final dedupKey = buildCanonicalDedupKey(pin, timestamp, deviceIp);
    if (isPunchDuplicate(dedupKey, pin: pin, deviceIp: deviceIp, timestamp: timestamp)) {
      debugPrint('[ZkTecoNetworkService] Skipping duplicate/debounced punch for PIN $pin at $timestamp ($deviceIp)');
      return;
    }
    // The punch is marked as seen only once it has been recorded (or saved as unlinked) —
    // see markSeen() below. It used to be marked here, first: a punch that was then dropped
    // (unlinked PIN) or failed was suppressed for 24 h and, with the short poll window, lost.
    void markSeen() => recordPunchDedupKey(dedupKey, pin: pin, deviceIp: deviceIp, timestamp: timestamp);

    final bool isFromCloud = (source == 'firestore_sync' || source == 'firestore_listener');
    final bool shouldEnqueue = enqueueForSync && !isFromCloud;
    // Attendance punches must NOT be broadcasted over LAN; they upload directly to Firestore.
    const bool shouldBroadcast = false;

    // Each PC keeps only its role's boxes open (LocalStorageService.roleUsesBox). A punch from
    // the cloud is recorded here only when this PC shows attendance; a device punch always is,
    // and resolving its PIN needs the credential and employee lists (closed, it would be filed
    // as unmapped).
    if (isFromCloud &&
        !LocalStorageService.roleUsesBox(LocalStorageService.attendanceBox) &&
        !LocalStorageService.roleUsesBox(LocalStorageService.madrassaLogsBox) &&
        !LocalStorageService.roleUsesBox(LocalStorageService.schoolLogsBox)) {
      markSeen();
      return;
    }
    for (final name in const [LocalStorageService.biometricCredentialsBox, LocalStorageService.employeesBox]) {
      try {
        await LocalStorageService.ensureBoxOpen(name);
      } catch (e) {
        debugPrint('[ZkTecoNetworkService] Could not open "$name" for punch $pin: $e');
      }
    }

    totalPunchesReceivedNotifier.value++;

    // 1. Resolve physical building location and branch from device config
    final device = getDeviceByIpOrSn(deviceIp, deviceSn);
    final buildingLocation = device?.buildingLocation ?? 'Office';
    final deviceBranch = device?.branchId ?? '';

    // 2. Lookup Biometric Credential mapping
    final credential = getCredentialByPin(pin);

    // 3. Check for Cross-Branch mismatch
    final bool isCrossBranch = credential != null &&
        _isCrossBranchMismatch(credential.branchId, deviceBranch, credential.entityId);

    // 2. Audit: Calculate time drift between Biometric Device clock and Server PC clock
    final serverTime = DateTime.now();
    final deviceTime = timestamp;
    final int rawDifference = serverTime.difference(deviceTime).inSeconds;

    // Clock drift alerts only apply to live real-time hardware events (< 10m old).
    // Historical pulls from device memory or Firestore backfills are past events, NOT clock drift.
    final bool isLiveEvent = (source == 'zkteco_udp_realtime' || source == 'zkteco_hardware' || source == 'zkteco') &&
        rawDifference.abs() <= 600;

    final int timeDriftSeconds = isLiveEvent ? rawDifference : 0;
    final bool hasSignificantDrift = isLiveEvent && timeDriftSeconds.abs() > 180; // > 3 minutes drift on live punch
    // Remembered for the attendance self-check (a device whose clock is a day off files every
    // punch under the wrong date). Only live punches measure it; one small local write.
    if (isLiveEvent && Hive.isBoxOpen('app_flags')) {
      final f = Hive.box('app_flags');
      if (f.get('zk_last_drift_$deviceIp') != timeDriftSeconds) {
        unawaited(f.put('zk_last_drift_$deviceIp', timeDriftSeconds));
      }
    }

    String formatDrift(int sec, bool isLive) {
      if (!isLive) return 'Historical Sync';
      if (sec.abs() < 10) return 'In Sync (±0s)';
      final sign = sec >= 0 ? '+' : '-';
      final absSec = sec.abs();
      if (absSec < 60) return '$sign${absSec}s';
      final m = absSec ~/ 60;
      final s = absSec % 60;
      return '$sign${m}m ${s}s';
    }

    final punchRecord = {
      'id': _uuid.v4(),
      'pin': pin,
      'timestamp': timestamp.toIso8601String(),
      'deviceTimestamp': deviceTime.toIso8601String(),
      'serverTimestamp': serverTime.toIso8601String(),
      'timeDriftSeconds': timeDriftSeconds,
      'timeDriftFormatted': formatDrift(timeDriftSeconds, isLiveEvent),
      'hasTimeDriftAlert': hasSignificantDrift,
      'deviceIp': deviceIp,
      'deviceSn': deviceSn,
      'deviceName': device?.deviceName ?? 'ZKTeco Device ($deviceIp)',
      'buildingLocation': buildingLocation,
      'deviceBranchId': deviceBranch,
      'deviceBranchName': LocalStorageService.getBranchName(deviceBranch),
      'source': source,
      'isMapped': credential != null,
      'entityId': credential?.entityId,
      'entityName': credential?.entityName ?? 'Unknown User (PIN $pin)',
      'entityType': credential?.entityType ?? 'unmapped',
      'entityBranchId': credential?.branchId,
      'entityBranchName': credential != null ? LocalStorageService.getBranchName(credential.branchId) : '',
      'isCrossBranchPending': isCrossBranch,
    };

    // Short line (the whole record was printed for every punch: thousands of long console lines
    // on Windows during a catch-up, which is slow).
    debugPrint('[ZkTecoNetworkService] Punch PIN $pin $timestamp ($deviceIp, $source, ${punchRecord['timeDriftFormatted']})');

    if (credential == null) {
      debugPrint('[ZkTecoNetworkService] Unassigned biometric key detected for PIN $pin at $buildingLocation ($deviceIp)');
      // Broadcast unassigned biometric key to UI & Server Log if recent (< 24h)
      if (isLiveEvent || rawDifference.abs() <= 86400) {
        _punchStreamController.add(punchRecord);
      }
      // Kept until the PIN is linked to someone; processPendingUnmappedPunches() then records
      // it. It used to be dropped here, so everyone's punches from before their PIN was set up
      // (or from a mistyped PIN) were lost. Cloud copies are not kept (they stay in the cloud).
      if (!isFromCloud) {
        try {
          if (await _saveUnmappedPunch(punchRecord, timestamp)) markSeen();
        } catch (e) {
          debugPrint('[ZkTecoNetworkService] Could not keep unlinked punch $pin: $e');
        }
      } else {
        markSeen();
      }
      return;
    }

    if (isCrossBranch) {
      // Cross-branch punch detected -> Auto-approve and log for audit
      final crossBranchRecord = {
        'id': _uuid.v4(),
        'punchId': punchRecord['id'],
        'pin': pin,
        'entityId': credential.entityId,
        'entityName': credential.entityName,
        'entityType': credential.entityType,
        'employeeBranchId': credential.branchId,
        'employeeBranchName': LocalStorageService.getBranchName(credential.branchId),
        'punchBranchId': deviceBranch,
        'punchBranchName': LocalStorageService.getBranchName(deviceBranch),
        'deviceIp': deviceIp,
        'deviceSn': deviceSn,
        'deviceName': device?.deviceName ?? 'ZKTeco Device ($deviceIp)',
        'buildingLocation': buildingLocation,
        'timestamp': timestamp.toIso8601String(),
        'status': 'approved',
        'reviewedBy': 'Auto-Approved (Policy)',
        'reviewedAt': DateTime.now().toIso8601String(),
        'rejectReason': null,
        'source': source,
      };
      await _saveCrossBranchPendingPunch(crossBranchRecord);
      punchRecord['crossBranchInfo'] = crossBranchRecord;

      // Auto-route to attendance module immediately without requiring manual approval
      final punchBranchName = LocalStorageService.getBranchName(deviceBranch);
      final locationNote = '$buildingLocation ($punchBranchName - Auto-Approved)';
      await _routePunchToModule(
        credential,
        timestamp,
        locationNote,
        source,
        deviceBranch: deviceBranch,
        deviceSn: deviceSn,
        enqueueForSync: shouldEnqueue,
      );

      if (shouldBroadcast) {
        try {
          RealtimeManager().sendMessage({
            'event_type': 'cross_branch_punch_alert',
            'data': crossBranchRecord,
          });
        } catch (e) {
          debugPrint('[ZkTecoNetworkService] Realtime alert broadcast error: $e');
        }
      }
    } else {
      // Auto-route to specific entity attendance module
      await _routePunchToModule(
        credential,
        timestamp,
        buildingLocation,
        source,
        deviceBranch: deviceBranch,
        deviceSn: deviceSn,
        enqueueForSync: shouldEnqueue,
      );
    }

    markSeen();

    // Broadcast live or recent (< 24h) mapped punches to UI & Live Server Log
    final bool isRecentOrLive = isLiveEvent || (rawDifference >= 0 && rawDifference <= 86400);
    if (isRecentOrLive) {
      _punchStreamController.add(punchRecord);
    }

    if (shouldBroadcast) {
      try {
        RealtimeManager().sendMessage({
          'event_type': RealtimeEvents.saveBiometricLog,
          'data': punchRecord,
        });
      } catch (e) {
        debugPrint('[ZkTecoNetworkService] Realtime broadcast notice: $e');
      }
    }
  }

  static Future<void> _routePunchToModule(
    BiometricCredential credential,
    DateTime timestamp,
    String location,
    String source, {
    String deviceBranch = '',
    String deviceSn = '',
    bool enqueueForSync = true,
  }) async {
    final type = credential.entityType.toLowerCase();
    final dateStr = DateFormat('yyyy-MM-dd').format(timestamp);
    final timeStr = DateFormat('hh:mm a').format(timestamp);

    debugPrint('[ZkTecoNetworkService] Routing punch for ${credential.entityName} ($type) to module...');

    if (type == 'teacher') {
      // Record in BOTH Office Employee Box AND School Teacher Log Box
      await _recordEmployeeAttendance(
        credential,
        timestamp,
        dateStr,
        timeStr,
        source,
        location,
        deviceBranch: deviceBranch,
        deviceSn: deviceSn,
        enqueueForSync: enqueueForSync,
      );
      await _recordSchoolTeacherAttendance(credential, dateStr, timeStr, source, enqueueForSync: enqueueForSync);
    } else if (type == 'madrassa_student' || type == 'madrassa') {
      // Record in Madrassa Student Log Box
      await _recordMadrassaStudentAttendance(credential, dateStr, timeStr, source, enqueueForSync: enqueueForSync);
    } else if (type == 'school_student' || type == 'school') {
      // Record in School Daily Attendance Box
      await _recordSchoolStudentAttendance(credential, dateStr, timeStr, source, enqueueForSync: enqueueForSync);
    } else {
      // Record in Office / Department / Dispensary Staff Employee Attendance Box
      await _recordEmployeeAttendance(
        credential,
        timestamp,
        dateStr,
        timeStr,
        source,
        location,
        deviceBranch: deviceBranch,
        deviceSn: deviceSn,
        enqueueForSync: enqueueForSync,
      );
    }
  }

  static Future<void> _recordEmployeeAttendance(
    BiometricCredential credential,
    DateTime punchTimestamp,
    String dateStr,
    String timeStr,
    String source,
    String location, {
    String deviceBranch = '',
    String deviceSn = '',
    bool enqueueForSync = true,
  }) async {
    try {
      if (!Hive.isBoxOpen(LocalStorageService.attendanceBox)) {
        await LocalStorageService.openBoxSafe(LocalStorageService.attendanceBox);
      }
      final box = Hive.box(LocalStorageService.attendanceBox);
      
      final key = '${credential.entityId}_$dateStr';
      final existing = box.get(key);

      // Resolve effective branch accurately:
      String effectiveBranch = '';
      if (deviceBranch.isNotEmpty && deviceBranch != 'all' && deviceBranch != 'main') {
        effectiveBranch = deviceBranch.toLowerCase().trim();
      } else if (credential.branchId.isNotEmpty && credential.branchId != 'all' && credential.branchId != 'main') {
        effectiveBranch = credential.branchId.toLowerCase().trim();
      } else if (Hive.isBoxOpen(LocalStorageService.employeesBox)) {
        final empRaw = Hive.box(LocalStorageService.employeesBox).get(credential.entityId);
        if (empRaw is Map && empRaw['branchId'] != null) {
          final b = empRaw['branchId'].toString().trim().toLowerCase();
          if (b.isNotEmpty && b != 'all' && b != 'main') effectiveBranch = b;
        }
      }
      if (effectiveBranch.isEmpty) {
        effectiveBranch = 'karachi';
      }

      final record = existing is Map ? Map<String, dynamic>.from(existing) : <String, dynamic>{};

      // Debounce duplicate punch within 30 seconds
      final lastPunchTimeStr = record['lastPunchTime']?.toString();
      if (lastPunchTimeStr != null) {
        final lastPunch = DateTime.tryParse(lastPunchTimeStr);
        if (lastPunch != null && punchTimestamp.difference(lastPunch).inSeconds.abs() < 30) {
          debugPrint('[ZkTecoNetworkService] Duplicate punch ignored (< 30s) for ${credential.entityName}');
          return;
        }
      }

      final punches = (record['punches'] is List)
          ? List<dynamic>.from(record['punches'] as List)
          : <dynamic>[];
      // A punch the record already holds (each poll re-reads the device's log): nothing
      // changes and nothing is queued again. Re-applying it overwrote the check-out time.
      final alreadyHeld = punches.any((p) {
        final t = p is Map ? DateTime.tryParse(p['timestamp']?.toString() ?? '') : null;
        return t != null && t.difference(punchTimestamp).inSeconds.abs() < 30;
      });
      if (alreadyHeld) return;
      punches.add({
        'time': timeStr,
        'timestamp': punchTimestamp.toIso8601String(),
        'source': '$source ($location)',
        'deviceBranch': effectiveBranch,
        'deviceSn': deviceSn,
      });

      record['id'] ??= _uuid.v4();
      record['employeeId'] = credential.entityId;
      record['employeeName'] = credential.entityName;
      record['branchId'] = effectiveBranch;
      record['date'] = dateStr;
      record['dateKey'] = dateStr;
      record['time'] = timeStr;
      record['timestamp'] = punchTimestamp.toIso8601String();
      record['lastPunchTime'] = punchTimestamp.toIso8601String();
      record['punches'] = punches;
      record['pin'] = credential.biometricPin;
      record['biometricPin'] = credential.biometricPin;
      record['source'] = '$source ($location)';

      // Lookup employee profile to check for multi-shift/camp sessions
      Map<String, dynamic>? emp;
      if (Hive.isBoxOpen(LocalStorageService.employeesBox)) {
        final raw = Hive.box(LocalStorageService.employeesBox).get(credential.entityId);
        if (raw is Map) emp = Map<String, dynamic>.from(raw);
      }

      // Resolve multi-shift / camp session
      final sessName = CampSessionService.getCurrentSession(punchTimestamp, effectiveBranch).toLowerCase();
      final shifts = record['shifts'] is Map ? Map<String, dynamic>.from(record['shifts'] as Map) : <String, dynamic>{};

      String targetShiftKey = sessName;
      String? matchedCamp;
      if (emp != null && emp['sessions'] is List) {
        final sessList = emp['sessions'] as List;
        for (final s in sessList) {
          if (s is Map) {
            final sCamp = (s['camp'] ?? s['location'] ?? s['branchName'] ?? '').toString().toLowerCase();
            final sSess = (s['session'] ?? '').toString().toLowerCase();
            final locMatch = sCamp.isNotEmpty && (location.toLowerCase().contains(sCamp) || effectiveBranch.toLowerCase().contains(sCamp));
            if (locMatch || sSess == sessName) {
              targetShiftKey = sSess.isNotEmpty ? sSess : sessName;
              matchedCamp = s['camp']?.toString() ?? s['location']?.toString();
              break;
            }
          }
        }
      }

      final curShift = shifts[targetShiftKey] is Map ? Map<String, dynamic>.from(shifts[targetShiftKey] as Map) : <String, dynamic>{};
      curShift['session'] = targetShiftKey;
      curShift['location'] = matchedCamp ?? (curShift['location'] ?? (location.isNotEmpty ? location : effectiveBranch));
      curShift['branchId'] = effectiveBranch;
      curShift['status'] = 'present';

      // Check-in is the earliest punch, check-out the latest. Punches can arrive out of order
      // (a poll catching up on missed ones after live punches): taking "first seen" as check-in
      // and "last seen" as check-out turned an old morning punch into the day's check-out.
      void applyPunch(Map<String, dynamic> m) {
        final inAt = DateTime.tryParse(m['checkInTimestamp']?.toString() ?? '');
        final outAt = DateTime.tryParse(m['checkOutTimestamp']?.toString() ?? '');
        void setOut(Object? time, Object? at) {
          m['checkOutTime'] = time;
          m['departureTime'] = time;
          m['checkOutTimestamp'] = at;
        }
        if (m['checkInTime'] == null || inAt == null) {
          m['checkInTime'] = timeStr;
          m['arrivalTime'] = timeStr;
          m['checkInTimestamp'] = punchTimestamp.toIso8601String();
        } else if (punchTimestamp.isBefore(inAt)) {
          if (outAt == null) setOut(m['checkInTime'], m['checkInTimestamp']);
          m['checkInTime'] = timeStr;
          m['arrivalTime'] = timeStr;
          m['checkInTimestamp'] = punchTimestamp.toIso8601String();
        } else if (outAt == null || punchTimestamp.isAfter(outAt)) {
          setOut(timeStr, punchTimestamp.toIso8601String());
        }
      }

      applyPunch(curShift);
      shifts[targetShiftKey] = curShift;
      record['shifts'] = shifts;

      // Keep first punch as checkIn and latest punch as checkOut for direct availability
      applyPunch(record);
      record['status'] = 'present';
      record['synced'] = false;
      record['syncStatus'] = 'pending';
      record['pendingSync'] = true;

      await box.put(key, record);

      // Invalidate app_flags sync markers so new punch/checkout is enqueued and uploaded
      if (Hive.isBoxOpen('app_flags')) {
        final flags = Hive.box('app_flags');
        await flags.delete('attendance_synced_$key');
        await flags.delete('attendance_synced_${credential.entityId}_$dateStr');
      }

      if (enqueueForSync) {
        await LocalStorageService.enqueueSync({
          'type': 'save_attendance_record',
          'branchId': effectiveBranch,
          'date': dateStr,
          'employeeId': credential.entityId,
          'localKey': key,
          'data': record,
          'pendingSync': true,
          'forceUpload': true,
        });
        unawaited(SyncService().triggerUpload(urgent: true));
      }

      debugPrint('[ZkTecoNetworkService] Recorded attendance punch for ${credential.entityName} at $dateStr $timeStr (Direct Firestore Upload)');
    } catch (e) {
      debugPrint('[ZkTecoNetworkService] Error recording employee attendance: $e');
    }
  }

  static Future<void> _recordSchoolTeacherAttendance(
    BiometricCredential credential,
    String dateStr,
    String timeStr,
    String source, {
    bool enqueueForSync = true,
  }) async {
    try {
      if (!Hive.isBoxOpen(LocalStorageService.schoolLogsBox)) {
        await LocalStorageService.openBoxSafe(LocalStorageService.schoolLogsBox);
      }
      final box = Hive.box(LocalStorageService.schoolLogsBox);
      final branchId = credential.branchId.toLowerCase().trim();
      final logKey = '${branchId}__tchlog__$dateStr';
      final rawLog = box.get(logKey);
      final logMap = rawLog is Map ? Map<String, dynamic>.from(rawLog) : <String, dynamic>{
        'date': dateStr,
        'entries': <String, dynamic>{},
      };
      final entries = Map<String, dynamic>.from((logMap['entries'] as Map?) ?? {});
      final existingEntry = entries[credential.entityId] is Map 
          ? Map<String, dynamic>.from(entries[credential.entityId] as Map)
          : <String, dynamic>{};
      
      existingEntry['status'] = 'present';
      existingEntry['time'] = timeStr;
      existingEntry['source'] = source;
      existingEntry['updatedAt'] = DateTime.now().toIso8601String();
      entries[credential.entityId] = existingEntry;
      logMap['entries'] = entries;
      logMap['lastUpdated'] = DateTime.now().toIso8601String();

      await box.put(logKey, logMap);

      if (enqueueForSync) {
        // Enqueue cloud sync
        await LocalStorageService.enqueueSync({
          'type': 'save_school_teacher_log',
          'branchId': branchId,
          'date': dateStr,
          'entityId': 'tchlog_${branchId}_$dateStr',
          'data': logMap,
        });
      }

      debugPrint('[ZkTecoNetworkService] Recorded School Faculty Attendance in Teacher Log for ${credential.entityName}');
    } catch (e) {
      debugPrint('[ZkTecoNetworkService] Error recording School teacher attendance: $e');
    }
  }

  static Future<void> _recordMadrassaStudentAttendance(
    BiometricCredential credential,
    String dateStr,
    String timeStr,
    String source, {
    bool enqueueForSync = true,
  }) async {
    try {
      if (!Hive.isBoxOpen(LocalStorageService.madrassaLogsBox)) {
        await LocalStorageService.openBoxSafe(LocalStorageService.madrassaLogsBox);
      }
      final box = Hive.box(LocalStorageService.madrassaLogsBox);

      // 1. Update flat record for backward compat
      final key = '${credential.entityId}_$dateStr';
      final existing = box.get(key);

      if (existing != null) {
        final existingMap = Map<String, dynamic>.from(existing as Map);
        if (existingMap['isLockedByAdmin'] == true || existingMap['isManagerLocked'] == true) {
          debugPrint('[ZkTecoNetworkService] Biometric scan BLOCKED for Madrassa Student ${credential.entityName}: Locked by HQ Manager');
          return;
        }
      }

      final record = {
        'id': _uuid.v4(),
        'studentId': credential.entityId,
        'studentName': credential.entityName,
        'branchId': credential.branchId,
        'date': dateStr,
        'time': timeStr,
        'attendance': 'present',
        'status': 'P', // Present
        'source': source,
        'updatedAt': DateTime.now().toIso8601String(),
      };
      await box.put(key, record);

      // 2. ALSO update the Madrassa daily log document: ${branchId}__log__$dateStr
      final branchId = credential.branchId.toLowerCase().trim();
      final logKey = '${branchId}__log__$dateStr';
      final rawLog = box.get(logKey);
      final logMap = rawLog is Map ? Map<String, dynamic>.from(rawLog) : <String, dynamic>{};
      
      final existingStudentLog = logMap[credential.entityId] is Map 
          ? Map<String, dynamic>.from(logMap[credential.entityId] as Map)
          : <String, dynamic>{};
      
      existingStudentLog['attendance'] = 'present';
      existingStudentLog['status'] = 'P';
      existingStudentLog['time'] = timeStr;
      existingStudentLog['source'] = source;
      existingStudentLog['lastEditedAt'] = DateTime.now().toIso8601String();
      existingStudentLog['lastEditedBy'] = 'Biometric Punch';

      logMap[credential.entityId] = existingStudentLog;
      await box.put(logKey, logMap);

      if (enqueueForSync) {
        // Enqueue cloud sync
        await LocalStorageService.enqueueSync({
          'type': 'save_madrassa_daily_log',
          'branchId': branchId,
          'date': dateStr,
          'entityId': 'madlog_${branchId}_$dateStr',
          'data': logMap,
        });
      }

      debugPrint('[ZkTecoNetworkService] Recorded Madrassa Student Attendance in Daily Log for ${credential.entityName}');
    } catch (e) {
      debugPrint('[ZkTecoNetworkService] Error recording Madrassa student attendance: $e');
    }
  }

  static Future<void> _recordSchoolStudentAttendance(
    BiometricCredential credential,
    String dateStr,
    String timeStr,
    String source, {
    bool enqueueForSync = true,
  }) async {
    try {
      if (!Hive.isBoxOpen(LocalStorageService.schoolLogsBox)) {
        await LocalStorageService.openBoxSafe(LocalStorageService.schoolLogsBox);
      }
      final box = Hive.box(LocalStorageService.schoolLogsBox);

      // 1. Update flat record for direct lookup
      final key = '${credential.entityId}_$dateStr';
      final existing = box.get(key);

      if (existing != null) {
        final existingMap = Map<String, dynamic>.from(existing as Map);
        if (existingMap['isLockedByAdmin'] == true || existingMap['isManagerLocked'] == true) {
          debugPrint('[ZkTecoNetworkService] Biometric scan BLOCKED for School Student ${credential.entityName}: Locked by HQ Manager');
          return;
        }
      }

      final record = {
        'id': _uuid.v4(),
        'studentId': credential.entityId,
        'studentName': credential.entityName,
        'branchId': credential.branchId,
        'date': dateStr,
        'time': timeStr,
        'status': 'present',
        'source': source,
        'updatedAt': DateTime.now().toIso8601String(),
      };
      await box.put(key, record);

      // 2. ALSO update the daily log document: ${branchId}__log__$dateStr
      final branchId = credential.branchId.toLowerCase().trim();
      final logKey = '${branchId}__log__$dateStr';
      final rawLog = box.get(logKey);
      final logMap = rawLog is Map ? Map<String, dynamic>.from(rawLog) : <String, dynamic>{
        'date': dateStr,
        'entries': <String, dynamic>{},
      };
      final entries = Map<String, dynamic>.from((logMap['entries'] as Map?) ?? {});
      final existingStudentEntry = entries[credential.entityId] is Map 
          ? Map<String, dynamic>.from(entries[credential.entityId] as Map)
          : <String, dynamic>{};
      
      existingStudentEntry['status'] = 'present';
      existingStudentEntry['time'] = timeStr;
      existingStudentEntry['source'] = source;
      existingStudentEntry['updatedAt'] = DateTime.now().toIso8601String();
      entries[credential.entityId] = existingStudentEntry;
      logMap['entries'] = entries;
      logMap['lastUpdated'] = DateTime.now().toIso8601String();

      await box.put(logKey, logMap);

      if (enqueueForSync) {
        // Enqueue cloud sync
        await LocalStorageService.enqueueSync({
          'type': 'save_school_daily_log',
          'branchId': branchId,
          'date': dateStr,
          'entityId': 'schlog_${branchId}_$dateStr',
          'data': logMap,
        });
      }

      debugPrint('[ZkTecoNetworkService] Recorded School Student Attendance in Daily Log for ${credential.entityName}');
    } catch (e) {
      debugPrint('[ZkTecoNetworkService] Error recording School student attendance: $e');
    }
  }

  // ── Device Registration & Heartbeat Management ────────────────────────────

  static void _registerDeviceHeartbeat(String sn, String ip) async {
    try {
      if (isDeviceDeleted(sn) || isDeviceDeleted(ip)) return;

      if (!Hive.isBoxOpen(LocalStorageService.biometricDevicesBox)) {
        await LocalStorageService.openBoxSafe(LocalStorageService.biometricDevicesBox);
      }
      final box = Hive.box(LocalStorageService.biometricDevicesBox);

      BiometricDeviceConfig? existingDevice;
      String? matchedKey;

      for (var key in box.keys) {
        final val = box.get(key);
        if (val != null) {
          final cfg = BiometricDeviceConfig.fromMap(Map<String, dynamic>.from(val as Map));
          if (isDeviceDeleted(cfg.deviceId) || isDeviceDeleted(cfg.deviceName)) continue;
          if (cfg.serialNumber == sn || cfg.ipAddress == ip) {
            existingDevice = cfg;
            matchedKey = key.toString();
            break;
          }
        }
      }

      if (existingDevice != null &&
          (isDeviceDeleted(existingDevice.deviceId) || isDeviceDeleted(existingDevice.deviceName))) {
        return;
      }

      final now = DateTime.now();
      final deviceKey = matchedKey ?? _uuid.v4();
      if (isDeviceDeleted(deviceKey)) return;

      final updated = (existingDevice ??
              BiometricDeviceConfig(
                deviceId: deviceKey,
                deviceName: 'ZKTeco Device ($sn)',
                buildingLocation: 'Office',
                ipAddress: ip,
                serialNumber: sn,
              ))
          .copyWith(
        status: 'Online',
        lastHeartbeat: now,
        ipAddress: ip,
        serialNumber: sn.isNotEmpty ? sn : existingDevice?.serialNumber,
      );

      await box.put(deviceKey, updated.toMap());
    } catch (e) {
      debugPrint('[ZkTecoNetworkService] Error registering device heartbeat: $e');
    }
  }

  static BiometricDeviceConfig? getDeviceByIpOrSn(String ip, String sn) {
    if (!Hive.isBoxOpen(LocalStorageService.biometricDevicesBox)) return null;
    final box = Hive.box(LocalStorageService.biometricDevicesBox);
    // Serial first (it is the device itself), then an active record with that IP. Retired /
    // merged duplicates are only a last resort, so a punch gets the kept record's branch.
    BiometricDeviceConfig? byIp, retiredMatch;
    for (var val in box.values) {
      if (val is! Map) continue;
      final cfg = BiometricDeviceConfig.fromMap(Map<String, dynamic>.from(val));
      if (isDeviceDeleted(cfg.deviceId) || isDeviceDeleted(cfg.deviceName)) continue;
      final snMatch = sn.isNotEmpty && cfg.serialNumber == sn;
      final ipMatch = ip.isNotEmpty && cfg.ipAddress == ip;
      if (!snMatch && !ipMatch) continue;
      if (cfg.retired) {
        retiredMatch ??= cfg;
        continue;
      }
      if (snMatch) return cfg;
      byIp ??= cfg;
    }
    return byIp ?? retiredMatch;
  }

  static List<BiometricDeviceConfig> getAllDevices() {
    if (!Hive.isBoxOpen(LocalStorageService.biometricDevicesBox)) return [];
    final box = Hive.box(LocalStorageService.biometricDevicesBox);
    final now = DateTime.now();
    final List<BiometricDeviceConfig> result = [];
    final keysToPrune = <dynamic>[];

    for (var entry in box.toMap().entries) {
      final key = entry.key;
      final v = entry.value;
      if (v is Map) {
        try {
          final cfg = BiometricDeviceConfig.fromMap(Map<String, dynamic>.from(v));
          if (isDeviceDeleted(cfg.deviceId) || isDeviceDeleted(cfg.deviceName) || isDeviceDeleted(key.toString())) {
            keysToPrune.add(key);
            continue;
          }
          final isRecentlyActive = cfg.lastHeartbeat != null &&
              now.difference(cfg.lastHeartbeat!).inSeconds < 600;
          result.add(cfg.copyWith(status: isRecentlyActive ? 'Online' : 'Offline'));
        } catch (e, st) { logQuiet(e, st, 'zkteco_network_service#2'); }
      }
    }

    for (final k in keysToPrune) {
      box.delete(k).ignore();
    }

    return result;
  }

  static Future<void> saveDeviceConfig(BiometricDeviceConfig config, {String? oldBranchId, bool localOnly = false}) async {
    if (!Hive.isBoxOpen(LocalStorageService.biometricDevicesBox)) {
      await LocalStorageService.openBoxSafe(LocalStorageService.biometricDevicesBox);
    }
    final box = Hive.box(LocalStorageService.biometricDevicesBox);

    final existing = box.get(config.deviceId);
    bool hasChanged = true;
    // Settings that people change (not the status the engine refreshes every minute).
    const settingKeys = [
      'ipAddress', 'port', 'commKey', 'branchId', 'campId', 'purpose', 'deviceName', 'enabled',
      'buildingLocation', 'serialNumber', 'retired', 'retiredReason', 'mergedInto',
    ];
    if (existing is Map) {
      final next = config.toMap();
      hasChanged = settingKeys.any((k) => (existing[k]?.toString().trim() ?? '') != (next[k]?.toString().trim() ?? ''));
    }
    if (hasChanged) config = config.copyWith(updatedAt: DateTime.now());

    await box.put(config.deviceId, config.toMap());
    // The engine reads devices.json each cycle: a new / changed device is picked up at once.
    unawaited(BiometricEngine.instance.writeDeviceList());

    if (localOnly || !hasChanged) {
      // Configuration is already current in local storage — do not bloat queue or spam network
      return;
    }

    // Clear from tombstone if previously deleted
    await removeDeletedDeviceTombstone(config.deviceId);
    if (config.deviceName.isNotEmpty) {
      await removeDeletedDeviceTombstone(config.deviceName);
    }

    // Sync to Cloud Firestore across branches and globally
    bool directSucceeded = false;
    try {
      final targetBranch = LocalStorageService.sanitizeBranchId(config.branchId, fallback: 'karachi');
      final data = config.toMap()..['updatedAt'] = FieldValue.serverTimestamp();

      final batch = CloudDb.instance.batch();
      final devDocRef = CloudDb.instance
          .collection('branches')
          .doc(targetBranch)
          .collection('biometric_devices')
          .doc(config.deviceId);
      batch.set(devDocRef, data, SetOptions(merge: true));

      // If branch changed, delete from old branch so no duplicate resurrects
      if (oldBranchId != null && oldBranchId.isNotEmpty && oldBranchId != targetBranch) {
        final oldDevDocRef = CloudDb.instance
            .collection('branches')
            .doc(oldBranchId)
            .collection('biometric_devices')
            .doc(config.deviceId);
        batch.delete(oldDevDocRef);
      }

      await batch.commit();
      directSucceeded = true;
      debugPrint('[ZkTecoNetworkService] Saved device config to Firestore branch: $targetBranch/${config.deviceName}');
    } catch (e) {
      debugPrint('[ZkTecoNetworkService] Firestore device save notice: $e');
    }

    // Enqueue for durable cloud sync only if direct write failed
    if (!directSucceeded) {
      await LocalStorageService.enqueueSync({
        'type': 'save_biometric_device',
        'deviceId': config.deviceId,
        'branchId': config.branchId,
        'data': config.toMap(),
      });
    }

    // Broadcast over LAN so other machines update immediately
    try {
      RealtimeManager().sendMessage(RealtimeEvents.payload(
        type: RealtimeEvents.saveBiometricDevice,
        branchId: config.branchId,
        data: {'deviceId': config.deviceId, 'data': config.toMap()},
      ));
    } catch (e, st) { logQuiet(e, st, 'zkteco_network_service#3'); }

    SyncService().triggerUpload();
  }

  // ── Deleted Device Tombstone Helpers ───────────────────────────────────────
  static Set<String> _getDeletedDeviceIds() {
    try {
      if (Hive.isBoxOpen('app_settings')) {
        final box = Hive.box('app_settings');
        final list = box.get('deleted_biometric_device_ids');
        if (list is List) {
          return list.map((e) => e.toString().trim().toLowerCase()).where((e) => e.isNotEmpty).toSet();
        }
      }
    } catch (e, st) { logQuiet(e, st, 'zkteco_network_service#4'); }
    return <String>{};
  }

  static Future<void> addDeletedDeviceTombstone(String identifier) async {
    try {
      final clean = identifier.trim().toLowerCase();
      if (clean.isEmpty) return;
      final box = await LocalStorageService.ensureBoxOpen('app_settings');
      final set = _getDeletedDeviceIds();
      set.add(clean);
      await box.put('deleted_biometric_device_ids', set.toList());
      await box.flush();
    } catch (e, st) { logQuiet(e, st, 'zkteco_network_service#5'); }
  }

  static Future<void> removeDeletedDeviceTombstone(String identifier) async {
    try {
      final clean = identifier.trim().toLowerCase();
      if (clean.isEmpty) return;
      final box = await LocalStorageService.ensureBoxOpen('app_settings');
      final set = _getDeletedDeviceIds();
      set.remove(clean);
      await box.put('deleted_biometric_device_ids', set.toList());
      await box.flush();
    } catch (e, st) { logQuiet(e, st, 'zkteco_network_service#6'); }
  }

  static bool isDeviceDeleted(String? identifier) {
    if (identifier == null) return false;
    final clean = identifier.trim().toLowerCase();
    if (clean.isEmpty) return false;
    return _getDeletedDeviceIds().contains(clean);
  }

  static Future<void> deleteDeviceConfig(String deviceId, {String? branchId, String? deviceName, String? ipAddress}) async {
    final cleanId = deviceId.trim();
    await addDeletedDeviceTombstone(cleanId);
    if (deviceName != null && deviceName.trim().isNotEmpty) {
      await addDeletedDeviceTombstone(deviceName.trim());
    }

    if (Hive.isBoxOpen(LocalStorageService.biometricDevicesBox)) {
      final box = Hive.box(LocalStorageService.biometricDevicesBox);
      final keysToDelete = <dynamic>[];
      for (final key in box.keys) {
        if (key.toString().toLowerCase() == cleanId.toLowerCase()) {
          keysToDelete.add(key);
          continue;
        }
        final val = box.get(key);
        if (val is Map) {
          final dId = (val['deviceId'] ?? '').toString().trim().toLowerCase();
          final dName = (val['deviceName'] ?? '').toString().trim().toLowerCase();
          final dIp = (val['ipAddress'] ?? '').toString().trim().toLowerCase();
          if (dId == cleanId.toLowerCase() ||
              (deviceName != null && dName == deviceName.trim().toLowerCase()) ||
              (ipAddress != null && dIp == ipAddress.trim().toLowerCase())) {
            keysToDelete.add(key);
          }
        }
      }
      for (final k in keysToDelete) {
        await box.delete(k);
      }
      await box.flush();
    }

    try {
      final targetBranch = LocalStorageService.sanitizeBranchId(branchId, fallback: 'karachi');
      final candBranches = <String>{targetBranch, 'karachi', 'saddar', 'haji_camp', 'main'};
      for (final cand in candBranches) {
        FirebaseFirestore.instance
            .collection('branches')
            .doc(cand)
            .collection('biometric_devices')
            .doc(cleanId)
            .delete()
            .catchError((_) {});
      }
      FirebaseFirestore.instance
          .collection('biometric_devices')
          .doc(cleanId)
          .delete()
          .catchError((_) {});

      // Delete any matching docs via collectionGroup
      FirebaseFirestore.instance
          .collectionGroup('biometric_devices')
          .get()
          .then((snap) {
            for (final doc in snap.docs) {
              final d = doc.data();
              final dId = (d['deviceId'] ?? doc.id).toString();
              final dName = (d['deviceName'] ?? '').toString();
              if (doc.id == cleanId || dId == cleanId ||
                  (deviceName != null && dName.toLowerCase() == deviceName.trim().toLowerCase())) {
                doc.reference.delete().ignore();
              }
            }
          })
          .catchError((_) {});

      debugPrint('[ZkTecoNetworkService] Deleted device config across candidate branches: $cleanId');
    } catch (e) {
      debugPrint('[ZkTecoNetworkService] Firestore device delete notice: $e');
    }

    // Enqueue for durable cloud sync
    await LocalStorageService.enqueueSync({
      'type': 'delete_biometric_device',
      'deviceId': cleanId,
      'branchId': branchId ?? 'karachi',
    });

    // Broadcast over LAN so other machines remove it immediately
    try {
      RealtimeManager().sendMessage(RealtimeEvents.payload(
        type: RealtimeEvents.deleteBiometricDevice,
        branchId: branchId ?? 'karachi',
        data: {'deviceId': cleanId},
      ));
    } catch (e, st) { logQuiet(e, st, 'zkteco_network_service#7'); }

    SyncService().triggerUpload();
  }

  /// Syncs all biometric devices from Cloud Firestore down to local Hive
  static Future<void> syncBiometricDevicesFromFirestore({String? branchId}) async {
    try {
      if (!Hive.isBoxOpen(LocalStorageService.biometricDevicesBox)) {
        await LocalStorageService.openBoxSafe(LocalStorageService.biometricDevicesBox);
      }
      final box = Hive.box(LocalStorageService.biometricDevicesBox);

      final query = (branchId != null && branchId.isNotEmpty && branchId != 'all')
          ? FirebaseFirestore.instance.collection('branches').doc(branchId.toLowerCase().trim()).collection('biometric_devices')
          : FirebaseFirestore.instance.collectionGroup('biometric_devices');

      final snap = await query.get(const GetOptions(source: Source.serverAndCache));
      for (final doc in snap.docs) {
        final docId = doc.id;
        final data = doc.data();
        final devId = (data['deviceId'] ?? docId).toString();
        final devName = (data['deviceName'] ?? '').toString();
        if (isDeviceDeleted(docId) || isDeviceDeleted(devId) || isDeviceDeleted(devName)) {
          doc.reference.delete().ignore();
          box.delete(docId).ignore();
          box.delete(devId).ignore();
          continue;
        }
        final cfg = BiometricDeviceConfig.fromMap(Map<String, dynamic>.from(data));
        await box.put(devId, cfg.toMap());
      }
      debugPrint('[ZkTecoNetworkService] Synced ${snap.docs.length} biometric devices from Firestore');
    } catch (e) {
      debugPrint('[ZkTecoNetworkService] Error syncing biometric devices from Firestore: $e');
    }
  }

  /// Sync biometric devices from Firestore once on demand without realtime stream.
  static void listenToBiometricDevicesFromFirestore({String? branchId}) {
    _remoteDevicesSub?.cancel();
    _remoteDevicesSub = null;
    final normalized = (branchId ?? '').trim().toLowerCase();
    if (normalized.isNotEmpty && normalized != 'all' && normalized != 'global') {
      syncBiometricDevicesFromFirestore(branchId: normalized);
    }
  }

  /// Pings a ZKTeco device over LAN and waits for genuine network socket response
  static Future<bool> pingDevice(String ipAddress, {int port = 4370}) async {
    if (kIsWeb) return false;
    final effectivePort = (port == 8088 || port <= 0) ? 4370 : port;
    debugPrint('[ZkTecoNetworkService] Pinging device at $ipAddress:$effectivePort...');

    // 1. Try TCP handshake (ADMS Web Push 8088 / ZKTeco TCP 4370)
    try {
      final socket = await Socket.connect(ipAddress, effectivePort, timeout: const Duration(seconds: 2));
      socket.destroy();
      debugPrint('[ZkTecoNetworkService] TCP ping successful for $ipAddress:$effectivePort');
      await _updateDeviceOnlineStatus(ipAddress);
      return true;
    } catch (e) {
      debugPrint('[ZkTecoNetworkService] TCP connection to $ipAddress:$effectivePort failed: $e. Falling back to ZK UDP protocol handshake...');
    }

    // 2. Try ZKTeco UDP Datagram handshake with strict response wait
    try {
      final udp = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      
      // Send proper ZKTeco CMD_CONNECT packet with checksum
      final command = _buildZkPacket(command: 0x03E8, sessionId: 0, replyId: 0);

      udp.send(command, InternetAddress(ipAddress), effectivePort);

      Completer<bool> completer = Completer<bool>();
      Timer timer = Timer(const Duration(seconds: 2), () {
        if (!completer.isCompleted) {
          debugPrint('[ZkTecoNetworkService] UDP connect handshake timed out (2s) for $ipAddress:$effectivePort');
          udp.close();
          completer.complete(false);
        }
      });

      udp.listen((event) {
        if (event == RawSocketEvent.read) {
          final dg = udp.receive();
          if (dg != null && dg.data.isNotEmpty) {
            timer.cancel();
            udp.close();
            if (!completer.isCompleted) {
              debugPrint('[ZkTecoNetworkService] ZK UDP protocol handshake acknowledged by $ipAddress:$effectivePort');
              completer.complete(true);
            }
          }
        }
      }, onError: (e) {
        debugPrint('[ZkTecoNetworkService] UDP Socket error for $ipAddress:$effectivePort: $e');
      });

      final result = await completer.future;
      if (result) {
        await _updateDeviceOnlineStatus(ipAddress);
        return true;
      }
    } catch (e) {
      debugPrint('[ZkTecoNetworkService] Socket exception during UDP ping to $ipAddress:$effectivePort: $e');
    }

    // 3. Fallback to native OS ICMP Ping (checks if hardware is active on LAN)
    if (!kIsWeb && Platform.isWindows) {
      try {
        final pingResult = await Process.run('ping', ['-n', '1', '-w', '1200', ipAddress]);
        final out = pingResult.stdout.toString();
        if (pingResult.exitCode == 0 && (out.contains('Reply from') || out.contains('TTL=')) && !out.contains('Destination host unreachable')) {
          debugPrint('[ZkTecoNetworkService] ICMP Ping successful for $ipAddress (device is reachable on LAN)');
          await _updateDeviceOnlineStatus(ipAddress);
          return true;
        }
      } catch (e) {
        debugPrint('[ZkTecoNetworkService] ICMP Ping error for $ipAddress: $e');
      }
    }

    await _markDeviceOffline(ipAddress);
    return false;
  }

  /// Updates the online/heartbeat status locally in Hive only.
  /// Does NOT enqueue a cloud sync — status flips are ephemeral and would
  /// flood the sync queue if cloud-synced on every 5-minute ping cycle.
  static Future<void> _updateDeviceOnlineStatus(String ipAddress) async {
    if (!Hive.isBoxOpen(LocalStorageService.biometricDevicesBox)) return;
    final box = Hive.box(LocalStorageService.biometricDevicesBox);
    for (final dev in getAllDevices()) {
      if (dev.ipAddress == ipAddress) {
        final updated = dev.copyWith(
          lastHeartbeat: DateTime.now(),
          status: 'Online',
        );
        await box.put(updated.deviceId, updated.toMap());
        debugPrint('[ZkTecoNetworkService] [Local] Status → Online for ${updated.deviceName} ($ipAddress)');
      }
    }
  }

  /// Marks device offline locally in Hive only (no cloud sync enqueue).
  static Future<void> _markDeviceOffline(String ipAddress) async {
    if (!Hive.isBoxOpen(LocalStorageService.biometricDevicesBox)) return;
    final box = Hive.box(LocalStorageService.biometricDevicesBox);
    for (final dev in getAllDevices()) {
      if (dev.ipAddress == ipAddress) {
        // If the device had a heartbeat via ADMS push in the last 90 seconds, do not override it to Offline.
        if (dev.lastHeartbeat != null &&
            DateTime.now().difference(dev.lastHeartbeat!).inSeconds < 90) {
          debugPrint('[ZkTecoNetworkService] Retaining ONLINE status for $ipAddress (ADMS push is active)');
          continue;
        }
        final updated = dev.copyWith(status: 'Offline');
        await box.put(updated.deviceId, updated.toMap());
        debugPrint('[ZkTecoNetworkService] [Local] Status → Offline for ${updated.deviceName} ($ipAddress)');
      }
    }
  }

  // ── Firestore Snapshot Listener ─────────────────────────────────────────────

  /// Fetches historical and recent biometric punches from Cloud Firestore (e.g. pushed by python daemon or other scanners)
  /// and processes them into local attendance records.
  static Future<int> syncBiometricPunchesFromFirestore({int daysBack = 30, DateTime? specificDate, DateTime? since}) async {
    if (kIsWeb) return 0;
    try {
      debugPrint('[ZkTecoNetworkService] Fetching biometric punches from Cloud Firestore...');
      Query<Map<String, dynamic>> query = FirebaseFirestore.instance.collection('biometric_punches');

      if (specificDate != null) {
        final startOfDay = DateTime(specificDate.year, specificDate.month, specificDate.day).toIso8601String();
        final endOfDay = DateTime(specificDate.year, specificDate.month, specificDate.day, 23, 59, 59).toIso8601String();
        query = query
            .where('timestamp', isGreaterThanOrEqualTo: startOfDay)
            .where('timestamp', isLessThanOrEqualTo: endOfDay);
      } else {
        // Incremental when [since] is given: only punches newer than the last sync (each
        // document read counts against the free daily Firestore quota).
        final cutoff = (since ?? DateTime.now().subtract(Duration(days: daysBack))).toIso8601String();
        query = query.where('timestamp', isGreaterThanOrEqualTo: cutoff);
      }

      final snap = await query.limit(2000).get();
      debugPrint('[ZkTecoNetworkService] Found ${snap.docs.length} punches in Cloud Firestore');

      int processedCount = 0;
      // Sort chronologically ascending so check-in and check-out occur in order
      final docs = snap.docs.toList()
        ..sort((a, b) {
          final tA = a.data()['timestamp']?.toString() ?? '';
          final tB = b.data()['timestamp']?.toString() ?? '';
          return tA.compareTo(tB);
        });

      var replayed = 0;
      for (final doc in docs) {
        // A short pause every 50 punches lets the screen draw (up to 2,000 ran back to back).
        if (++replayed % 50 == 0) await Future.delayed(const Duration(milliseconds: 16));
        final data = doc.data();
        final pin = (data['pin'] ?? data['userId'] ?? data['biometricPin'])?.toString() ?? '';
        final timeStr = data['timestamp']?.toString() ?? '';
        final deviceIp = data['deviceIp']?.toString() ?? '192.168.1.100';
        final deviceSn = data['deviceSn']?.toString() ?? '';
        final source = data['source']?.toString() ?? 'firestore_sync';

        if (pin.isNotEmpty && timeStr.isNotEmpty) {
          // An unreadable time is skipped, not filed as "now" (that put it on today's attendance).
          final timestamp = DateTime.tryParse(timeStr);
          if (timestamp == null) continue;
          final dedupKey = '${deviceIp}_${pin}_$timeStr';
          if (!isPunchDuplicate(dedupKey)) {
            recordPunchDedupKey(dedupKey);
            await processIncomingPunch(
              pin: pin,
              timestamp: timestamp,
              deviceIp: deviceIp,
              deviceSn: deviceSn,
              source: source,
              enqueueForSync: false,
              broadcastLan: false,
            );
            processedCount++;
          }
        }
      }

      debugPrint('[ZkTecoNetworkService] Successfully processed $processedCount new biometric punches from Firestore');
      return processedCount;
    } catch (e) {
      debugPrint('[ZkTecoNetworkService] Error syncing biometric punches from Firestore: $e');
      return -1; // failed: callers must not record this as a successful sync
    }
  }

  /// One-time sync of Cloud Firestore biometric punches (zero continuous Firestore snapshots).
  static void listenToFirestorePunches() {
    _firestorePunchesSub?.cancel();
    try {
      // Incremental: every app start used to re-read the last 7 days (up to 2,000
      // documents) — a big share of the free daily read quota. Now: at most once an
      // hour, and only punches since the last successful sync (10-min overlap).
      const key = 'zk_punch_cloud_sync_at';
      final flags = Hive.isBoxOpen('app_flags') ? Hive.box('app_flags') : null;
      final last = DateTime.tryParse((flags?.get(key) ?? '').toString());
      final now = DateTime.now();
      if (last != null && now.difference(last) < const Duration(hours: 1)) return;
      syncBiometricPunchesFromFirestore(
        daysBack: 7,
        since: last?.subtract(const Duration(minutes: 10)),
      ).then((processed) {
        if (processed >= 0) flags?.put(key, now.toIso8601String());
      });
    } catch (e) {
      debugPrint('[ZkTecoNetworkService] Firestore sync notice: $e');
    }
  }

  /// Synchronizes today's biometric punches, unmapped scans, and employee attendance from Cloud Firestore.
  /// Allows client machines, web dashboards, and dev PCs to immediately display server-collected punches.
  static Future<Map<String, dynamic>> syncTodayPunchesFromFirestore({String? branchId}) async {
    try {
      final now = DateTime.now();
      final todayStr = DateFormat('yyyy-MM-dd').format(now);
      final startOfDay = '${todayStr}T00:00:00';
      final endOfDay = '${todayStr}T23:59:59';

      debugPrint('[ZkTecoNetworkService] Syncing today\'s ($todayStr) punches and attendance from Firestore...');

      // 1. Download attendance records for today from all branches
      final branchList = <String>[];
      if (branchId != null && branchId.isNotEmpty && branchId != 'all' && branchId != 'global') {
        branchList.add(branchId.toLowerCase().trim());
      } else {
        try {
          final allBranches = FinanceLocalStorage.getAllBranches([]);
          for (final b in allBranches) {
            final id = b['id']?.toString().toLowerCase().trim();
            if (id != null && id.isNotEmpty && !branchList.contains(id)) {
              branchList.add(id);
            }
          }
        } catch (e, st) { logQuiet(e, st, 'zkteco_network_service#8'); }
      }
      if (!branchList.contains('karachi')) branchList.add('karachi');
      if (!branchList.contains('gujrat')) branchList.add('gujrat');
      if (!branchList.contains('main')) branchList.add('main');

      for (final b in branchList) {
        try {
          await FinanceLocalStorage.downloadAttendance(b, force: true, specificDateStr: todayStr);
        } catch (be) {
          debugPrint('[ZkTecoNetworkService] Branch $b attendance sync note: $be');
        }
      }

      // 2. Query root biometric_punches for today
      try {
        final snap = await FirebaseFirestore.instance
            .collection('biometric_punches')
            .where('timestamp', isGreaterThanOrEqualTo: startOfDay)
            .where('timestamp', isLessThanOrEqualTo: endOfDay)
            .get();

        var replayed = 0;
        for (final doc in snap.docs) {
          if (++replayed % 50 == 0) await Future.delayed(const Duration(milliseconds: 16));
          final data = doc.data();
          final pin = (data['pin'] ?? data['userId'] ?? data['biometricPin'])?.toString() ?? '';
          final timeStr = data['timestamp']?.toString() ?? '';
          final deviceIp = data['deviceIp']?.toString() ?? '192.168.1.100';
          final deviceSn = data['deviceSn']?.toString() ?? '';
          final source = data['source']?.toString() ?? 'firestore_sync';

          if (pin.isNotEmpty && timeStr.isNotEmpty) {
            final timestamp = DateTime.tryParse(timeStr);
            if (timestamp == null) continue;
            final dedupKey = '${deviceIp}_${pin}_$timeStr';
            if (!isPunchDuplicate(dedupKey)) {
              recordPunchDedupKey(dedupKey);
              // Downloaded from Firestore: already in the cloud. The stored source
              // (e.g. 'zkteco') used to make it look local, so every PC re-uploaded it.
              await processIncomingPunch(
                pin: pin,
                timestamp: timestamp,
                deviceIp: deviceIp,
                deviceSn: deviceSn,
                source: source,
                enqueueForSync: false,
                broadcastLan: false,
              );
            }
          }
        }
      } catch (pe) {
        debugPrint('[ZkTecoNetworkService] Root biometric_punches query note: $pe');
      }

      // 3. Update today's punch diagnostic counters
      final diag = getTodayPunchDiagnostics(branchId);
      totalPunchesReceivedNotifier.value = diag['total'] ?? 0;

      debugPrint('[ZkTecoNetworkService] Firestore sync complete for today: $diag');
      return diag;
    } catch (e) {
      debugPrint('[ZkTecoNetworkService] Error in syncTodayPunchesFromFirestore: $e');
      return getTodayPunchDiagnostics(branchId);
    }
  }

  // ── Active ZKTeco Device Polling & Keep-Alive (Pull-Based) ─────────────────────────────

  /// Starts a periodic timer that actively connects to each online ZKTeco device
  /// and pulls new attendance log records using the ZK UDP protocol.
  static void _startActivePolling() {
    _activePollingTimer?.cancel();
    // Poll every 5 minutes (Live events are pushed in real-time via UDP/HTTP; polling is for background reconciliation)
    _activePollingTimer = Timer.periodic(const Duration(minutes: 5), (_) {
      syncAllDevices();
    });
    // First poll after 15 s so devices are detected promptly after boot while still letting
    // LAN clients connect to the server first.
    Timer(const Duration(seconds: 15), syncAllDevices);
  }

  /// Manually or periodically triggers UDP hardware polling across all configured devices
  static Future<void> syncAllDevices() async {
    // Redesign 2026-12-01: devices are read by the Python engine only. "Sync now" asks the
    // engine to read at once (and ingests what it already wrote).
    if (kIsWeb) return;
    await BiometricEngine.instance.readNow();
    await BiometricEngine.instance.ingestOutbox();
  }

  /// Old in-app (Dart) reader, no longer called. Kept until the redesign is checked on site.
  // ignore: unused_element
  static Future<void> _legacyDartPollAllDevices() async {
    UiStallMonitor.mark('zkteco: poll devices');
    if (kIsWeb) return;
    // One poller per LAN. Every PC used to poll every device every 5 min, and each poll
    // disables the device and downloads its ENTIRE log (parsed on the UI thread), so N PCs
    // meant N full downloads. A client connected to the LAN server leaves it to the server,
    // which shares the punches over LAN; a standalone PC (no server) still polls.
    if (!LanServer.isRunning && RealtimeManager().isConnected) return;
    final devices = getAllDevices();
    for (final device in devices) {
      if (device.ipAddress.isNotEmpty) {
        // [FIX-1.4] Skip Dart polling if polling ownership is assigned to external Python daemon
        if (device.pollingOwner == 'python') {
          debugPrint('[ZkTecoNetworkService] Active UDP polling skipped for ${device.ipAddress} (pollingOwner is python)');
          continue;
        }
        if (!isDartPollingEnabledForDevice(device.ipAddress)) {
          debugPrint('[ZkTecoNetworkService] Active UDP hardware polling disabled for ${device.ipAddress} (pilot site)');
          continue;
        }
        try {
          // Automatic Keep-Alive Ping: Keeps status Online continuously without manual checking!
          final isReachable = await pingDevice(device.ipAddress, port: device.port);
          if (isReachable) {
            await _pullAttendanceLogsFromDevice(device);
          }
        } catch (e) {
          debugPrint('[ZkTecoNetworkService] Poll error for ${device.ipAddress}: $e');
        }
      }
    }
  }

  /// Connects to a ZKTeco device via TCP (preferred) or UDP on port 4370 and requests attendance logs.
  /// ZK Protocol flow: CMD_CONNECT → get session → CMD_ATTLOG_RRQ → read log data → CMD_FREE_DATA → CMD_EXIT
  static Future<void> _pullAttendanceLogsFromDevice(BiometricDeviceConfig device) async {
    final ip = device.ipAddress;
    final port = (device.port == 8088 || device.port <= 0) ? 4370 : device.port;
    _ZkSession? session;

    try {
      // ── Step 1: CMD_CONNECT (0x03E8) — try TCP 4370 first, then fall back to UDP 4370 ──
      final connectPacket = _buildZkPacket(command: 0x03E8, sessionId: 0, replyId: 0);
      Uint8List? connectReply;

      try {
        final tcp = await _ZkTcpSession.connect(ip, port, timeout: const Duration(seconds: 2));
        if (tcp != null) {
          tcp.send(connectPacket, ip, port);
          connectReply = await tcp.waitForReply(timeout: const Duration(seconds: 3));
          if (connectReply != null && connectReply.length >= 8) {
            session = tcp;
          } else {
            tcp.close();
          }
        }
      } catch (e, st) { logQuiet(e, st, 'zkteco_network_service#9'); }

      if (session == null) {
        final udp = await _ZkUdpSession.create();
        udp.send(connectPacket, ip, port);
        connectReply = await udp.waitForReply(timeout: const Duration(seconds: 3));
        if (connectReply != null && connectReply.length >= 8) {
          session = udp;
        } else {
          udp.close();
          return; // Device didn't respond on TCP or UDP
        }
      }
      if (connectReply == null || connectReply.length < 8) {
        session.close();
        return;
      }

      // Parse session ID from connect reply (bytes 4-5, little-endian)
      final replyCommand = connectReply[0] | (connectReply[1] << 8);
      if (replyCommand != 0x07D0) {
        // 0x07D0 = CMD_ACK_OK
        debugPrint('[ZkTecoNetworkService] CMD_CONNECT rejected by $ip (reply: 0x${replyCommand.toRadixString(16)})');
        session.close();
        return;
      }

      final sessionId = connectReply[4] | (connectReply[5] << 8);
      int replyId = 1;

      // Update device online status
      await _updateDeviceOnlineStatus(ip);

      // ── Step 2: CMD_DISABLEDEVICE (0x003C) – prevent concurrent operations ──
      final disablePacket = _buildZkPacket(command: 0x003C, sessionId: sessionId, replyId: replyId++);
      session.send(disablePacket, ip, port);
      await session.waitForReply(timeout: const Duration(seconds: 2)); // ACK

      // ── Step 3: CMD_ATTLOG_RRQ (0x000D) – request attendance log records ──
      final attlogPacket = _buildZkPacket(command: 0x000D, sessionId: sessionId, replyId: replyId++);
      session.send(attlogPacket, ip, port);

      // Collect all data chunks (device may send multiple packets)
      final allData = BytesBuilder();
      bool receivedPrepare = false;

      // Wait for CMD_PREPARE_DATA (0x05DC) or CMD_DATA (0x05DD) or direct ACK
      while (true) {
        final chunk = await session.waitForReply(timeout: const Duration(seconds: 3));
        if (chunk == null) break;

        final cmd = chunk[0] | (chunk[1] << 8);

        if (cmd == 0x05DC) {
          // CMD_PREPARE_DATA – device is preparing to send data
          receivedPrepare = true;
          continue;
        } else if (cmd == 0x05DD) {
          // CMD_DATA – actual attendance data chunk
          if (chunk.length > 8) {
            allData.add(chunk.sublist(8));
          }
          continue;
        } else if (cmd == 0x07D0) {
          // CMD_ACK_OK – done sending
          break;
        } else {
          break;
        }
      }

      // ── Step 4: CMD_FREE_DATA (0x000C) – acknowledge receipt ──
      final freeDataPacket = _buildZkPacket(command: 0x000C, sessionId: sessionId, replyId: replyId++);
      session.send(freeDataPacket, ip, port);
      await session.waitForReply(timeout: const Duration(seconds: 1));

      // ── Step 5: CMD_ENABLEDEVICE (0x003D) – re-enable the device ──
      final enablePacket = _buildZkPacket(command: 0x003D, sessionId: sessionId, replyId: replyId++);
      session.send(enablePacket, ip, port);
      await session.waitForReply(timeout: const Duration(seconds: 1));

      // ── Step 6: CMD_EXIT (0x03E9) – disconnect session ──
      final exitPacket = _buildZkPacket(command: 0x03E9, sessionId: sessionId, replyId: replyId++);
      session.send(exitPacket, ip, port);

      session.close();
      session = null;

      // ── Parse attendance records ──
      if (allData.length > 0) {
        // A full device log holds every punch since the device was installed (tens of
        // thousands of records). Dropping everything older than 24 h happens in a background
        // isolate; the parser below then only sees the recent records, in the same format.
        // Only what is new since the last successful poll of this device (one day of overlap;
        // the day record ignores punches it already holds). Re-reading 90 days every 5 minutes
        // put the same punches through again all day. The first poll goes back 90 days, which
        // also recovers punches that were never recorded.
        final pollKey = 'zk_last_poll_$ip';
        final flags = Hive.isBoxOpen('app_flags') ? Hive.box('app_flags') : null;
        final lastPoll = DateTime.tryParse(flags?.get(pollKey)?.toString() ?? '');
        var since = lastPoll != null
            ? lastPoll.subtract(const Duration(days: 1))
            : DateTime.now().subtract(const Duration(days: 90));

        // One-time catch-up (per device): punches missed since unlinked-PIN punches stopped
        // being kept (12 Sep 2026) are read once more. Only on this poller PC, never in the
        // first minutes after start, and not for months whose payroll is locked. Re-reading is
        // safe: a day record ignores a punch it already holds, and each employee-day is one
        // queue item. See [_catchUpSince].
        final catchUpKey = 'zk_catchup_v1_$ip';
        final catchUpSince = flags?.get(catchUpKey) == true ? null : await _catchUpSince();
        final isCatchUp = catchUpSince != null && catchUpSince.isBefore(since);
        if (isCatchUp) since = catchUpSince;

        final pollStarted = DateTime.now();
        final recent = await compute(keepZkRecordsSince, [allData.toBytes(), since.millisecondsSinceEpoch]);
        final before = totalPunchesReceivedNotifier.value;
        _parseZkAttendanceData(recent, ip, device.serialNumber);
        // Wait until every punch read above has been processed (they run one after another)
        // before moving this device's "read up to" mark: it used to move first, so punches
        // still waiting when the app closed were never read again.
        await _punchChain;
        await flags?.put(pollKey, pollStarted.toIso8601String());
        if (isCatchUp) {
          await flags?.put(catchUpKey, true);
          SyncLog.write('🔁 Punch catch-up for ${device.deviceName} ($ip): read back to '
              '${DateFormat('yyyy-MM-dd').format(since)}, ${totalPunchesReceivedNotifier.value - before} '
              'punch(es) processed (punches already held are ignored).');
        }
      } else if (!receivedPrepare) {
        debugPrint('[ZkTecoNetworkService] No attendance data from $ip (may be empty or unsupported)');
      }
    } catch (e) {
      debugPrint('[ZkTecoNetworkService] Error polling device at $ip: $e');
    } finally {
      session?.close();
    }
  }

  /// Start of the one-time punch catch-up, or null if it should not run yet.
  /// From 12 Sep 2026 (when unlinked-PIN punches stopped being kept), skipping whole months at
  /// the start whose payroll is locked (their check-in/out must not change after payout).
  /// Waits until the app has been running 4 minutes, so it never adds to start-up work.
  static Future<DateTime?> _catchUpSince() async {
    final started = _serviceStartedAt;
    if (started == null || DateTime.now().difference(started) < const Duration(minutes: 4)) return null;
    var since = DateTime(2026, 9, 12);
    try {
      final fin = await LocalStorageService.ensureBoxOpen(LocalStorageService.financeSettingsBox);
      final fmt = DateFormat('yyyy-MM');
      final now = DateTime.now();
      while (since.isBefore(now) && fin.get('month_lock_${fmt.format(since)}') == true) {
        since = DateTime(since.year, since.month + 1, 1);
      }
    } catch (_) {
      return null; // payroll locks unknown: don't risk changing a paid month; try next poll
    }
    return since;
  }

  static DateTime? _serviceStartedAt;

  static DateTime? _lastFullAttendanceSweepAt;

  /// Queues every local attendance record that is not in the cloud yet.
  ///
  /// It runs on its own (app start, Attendance / Employee Management tab, PIN remap) at most
  /// once every 30 minutes; [manual] (the server's sync button) always runs. It used to run
  /// on every tab open, re-queue every record that didn't look "synced" (which included every
  /// record downloaded from the cloud), bypass the queue's checks (forceUpload) and force an
  /// upload that ignored the backlog budget — the queue flood.
  static Future<int> syncAllRecordedAttendanceToFirestore({bool manual = false}) async {
    int syncedCount = 0;
    final last = _lastFullAttendanceSweepAt;
    if (!manual && last != null && DateTime.now().difference(last) < const Duration(minutes: 30)) {
      return 0;
    }
    _lastFullAttendanceSweepAt = DateTime.now();
    try {
      if (!Hive.isBoxOpen(LocalStorageService.attendanceBox)) {
        await LocalStorageService.openBoxSafe(LocalStorageService.attendanceBox);
      }
      final box = Hive.box(LocalStorageService.attendanceBox);
      final todayStr = DateFormat('yyyy-MM-dd').format(DateTime.now());

      var scanned = 0;
      for (final key in box.keys.toList()) {
        // Breathe every 200 records: a full scan of a big box on the UI thread froze screens.
        if (++scanned % 200 == 0) await Future.delayed(Duration.zero);
        final val = box.get(key);
        if (val is! Map) continue;
        final record = Map<String, dynamic>.from(val);

        final employeeId = (record['employeeId'] ?? record['id'] ?? (key.toString().contains('_') ? key.toString().split('_')[0] : '')).toString().trim();
        final dateStr = (record['date'] ?? (key.toString().contains('_') ? key.toString().split('_')[1] : '')).toString().trim();
        final branchId = (record['branchId'] ?? '').toString().trim().toLowerCase();
        final effectiveBranch = (branchId.isNotEmpty && branchId != 'all' && branchId != 'main')
            ? branchId
            : 'karachi';

        if (employeeId.isEmpty || dateStr.isEmpty) continue;
        // One shared "already in the cloud" test (downloaded records count as uploaded), and
        // extra copies filed under a PIN are not uploaded on their own.
        if (LocalStorageService.isAttendanceUploaded(record)) continue;
        if (LocalStorageService.isAttendanceAliasKey(key, record, box)) continue;

        try {
          // Through the queue's checks (no forceUpload). Past days are backlog: they use the
          // backlog share of the daily quota and are skipped if already queued.
          await LocalStorageService.enqueueSync({
            'type': 'save_attendance_record',
            'branchId': effectiveBranch,
            'date': dateStr,
            'employeeId': employeeId,
            'localKey': key,
            'data': record,
            'pendingSync': true,
            if (dateStr != todayStr) 'backlog': true,
          });
          syncedCount++;
        } catch (e) {
          debugPrint('[ZkTecoNetworkService] Error enqueuing attendance record $key: $e');
        }
      }
      if (syncedCount > 0) {
        // Normal upload (not forced): a forced pass ignored the backlog budget.
        unawaited(SyncService().triggerUpload());
        SyncLog.write('📋 Attendance sweep: $syncedCount day record(s) not in the cloud were queued'
            '${manual ? ' (manual)' : ''}');
      }
    } catch (e) {
      debugPrint('[ZkTecoNetworkService] syncAllRecordedAttendanceToFirestore error: $e');
    }
    return syncedCount;
  }

  /// Builds a minimal ZKTeco UDP packet.
  /// ZK Protocol header: [0x50, 0x50, 0x82, 0x7D, CMD_LO, CMD_HI, 0x00, 0x00, SESSION_LO, SESSION_HI, REPLY_LO, REPLY_HI]
  static Uint8List _buildZkPacket({required int command, required int sessionId, required int replyId, List<int>? data}) {
    final dataBytes = data ?? [];

    final buf = ByteData(8 + dataBytes.length);

    // Command (2 bytes LE)
    buf.setUint16(0, command, Endian.little);
    // Checksum placeholder (2 bytes) – will be filled
    buf.setUint16(2, 0, Endian.little);
    // Session ID (2 bytes LE)
    buf.setUint16(4, sessionId, Endian.little);
    // Reply ID (2 bytes LE)
    buf.setUint16(6, replyId, Endian.little);

    // Data payload
    for (int i = 0; i < dataBytes.length; i++) {
      buf.setUint8(8 + i, dataBytes[i]);
    }

    final bytes = Uint8List.view(buf.buffer);

    // Calculate checksum over entire packet body
    int chksum = 0;
    for (int i = 0; i < bytes.length; i += 2) {
      if (i == 2) continue; // skip checksum field
      int word = bytes[i];
      if (i + 1 < bytes.length) word |= bytes[i + 1] << 8;
      chksum += word;
    }
    chksum = (chksum ^ 0xFFFF) + 1;
    chksum &= 0xFFFF;
    bytes[2] = chksum & 0xFF;
    bytes[3] = (chksum >> 8) & 0xFF;

    // Wrap with ZK transport header: magic (0x5050827D) + length
    final fullPacket = Uint8List(4 + bytes.length);
    fullPacket[0] = 0x50;
    fullPacket[1] = 0x50;
    fullPacket[2] = 0x82;
    fullPacket[3] = 0x7D;
    fullPacket.setRange(4, fullPacket.length, bytes);

    return fullPacket;
  }

  /// Parses binary ZKTeco attendance log data.
  /// Each record is typically 40 bytes (newer firmware), 24 bytes (legacy firmware), or variable-length text.
  static void _parseZkAttendanceData(Uint8List data, String deviceIp, String deviceSn) {
    if (data.isEmpty) return;

    // 1. Try text-based parsing first (some firmware returns tab/comma separated text)
    final textData = utf8.decode(data, allowMalformed: true);

    if (textData.contains('\t') || textData.contains('\n') || textData.contains(',')) {
      final lines = textData.split(RegExp(r'[\r\n]+'));
      for (var line in lines) {
        line = line.trim();
        if (line.isEmpty || line.startsWith('table=') || line.startsWith('ATTLOG')) continue;

        final parts = line.split(RegExp(r'[\t,]+'));
        if (parts.length >= 2) {
          final rawPin = parts[0].trim();
          final cleanPin = rawPin.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '').trim();
          final timeStr = parts[1].trim();
          // An unreadable time is skipped: filed as "now", a bad log line became a punch today.
          final timestamp = DateTime.tryParse(timeStr);
          if (timestamp == null) continue;

          // Retention: Process records up to 90 days old so failed or offline historical punches are preserved
          if (DateTime.now().difference(timestamp).inDays.abs() > 90) {
            continue;
          }

          if (cleanPin.isNotEmpty && !cleanPin.startsWith('PP')) {
            final dedupKey = buildCanonicalDedupKey(cleanPin, timestamp, deviceIp);
            if (isPunchDuplicate(dedupKey, pin: cleanPin, deviceIp: deviceIp, timestamp: timestamp)) {
              continue;
            }
            processIncomingPunch(
              pin: cleanPin,
              timestamp: timestamp,
              deviceIp: deviceIp,
              deviceSn: deviceSn,
              source: 'zkteco_pull',
              broadcastLan: false,
              enqueueForSync: true,
            );
          }
        }
      }
      return;
    }

    // 2. Binary-format parsing (40-byte fixed-length records)
    const recordSize40 = 40;
    if (data.length >= recordSize40) {
      final recordCount = data.length ~/ recordSize40;
      debugPrint('[ZkTecoNetworkService] Parsing $recordCount binary attendance records (40-byte) from $deviceIp');

      for (int i = 0; i < recordCount; i++) {
        final offset = i * recordSize40;
        try {
          // Bytes 0-23: User ID string (null-terminated)
          final userIdBytes = data.sublist(offset, offset + 24);
          final nullIdx = userIdBytes.indexOf(0);
          final rawPin = utf8.decode(userIdBytes.sublist(0, nullIdx > 0 ? nullIdx : 24), allowMalformed: true).trim();
          final cleanPin = rawPin.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '').trim();

          // Bytes 24-27: Timestamp (encoded as seconds since 2000-01-01)
          if (offset + 27 < data.length) {
            final timeEncoded = data[offset + 24] |
                (data[offset + 25] << 8) |
                (data[offset + 26] << 16) |
                (data[offset + 27] << 24);

            final timestamp = _decodeZkTime(timeEncoded);

            // Retention: Process records up to 90 days old so failed or offline historical punches are preserved
            if (DateTime.now().difference(timestamp).inDays.abs() > 90) {
              continue;
            }

            if (cleanPin.isNotEmpty && !cleanPin.startsWith('PP')) {
              final dedupKey = buildCanonicalDedupKey(cleanPin, timestamp, deviceIp);
              if (isPunchDuplicate(dedupKey, pin: cleanPin, deviceIp: deviceIp, timestamp: timestamp)) {
                continue;
              }
              processIncomingPunch(
                pin: cleanPin,
                timestamp: timestamp,
                deviceIp: deviceIp,
                deviceSn: deviceSn,
                source: 'zkteco_pull',
                broadcastLan: false,
                enqueueForSync: true,
              );
            }
          }
        } catch (e) {
          debugPrint('[ZkTecoNetworkService] Error parsing 40-byte record $i: $e');
        }
      }
      return;
    }

    // 3. Legacy 24-byte fixed-length records (bytes 0-1: 16-bit integer PIN, bytes 2-5: timestamp)
    const recordSize24 = 24;
    if (data.length >= recordSize24) {
      final recordCount = data.length ~/ recordSize24;
      debugPrint('[ZkTecoNetworkService] Parsing $recordCount binary attendance records (24-byte) from $deviceIp');

      for (int i = 0; i < recordCount; i++) {
        final offset = i * recordSize24;
        try {
          final pinNum = data[offset] | (data[offset + 1] << 8);
          final timeEncoded = data[offset + 2] |
              (data[offset + 3] << 8) |
              (data[offset + 4] << 16) |
              (data[offset + 5] << 24);

          final timestamp = _decodeZkTime(timeEncoded);

          // Retention: Process records up to 90 days old so failed or offline historical punches are preserved
          if (DateTime.now().difference(timestamp).inDays.abs() > 90) {
            continue;
          }

          final cleanPin = pinNum > 0 && pinNum < 65535 ? pinNum.toString() : '';

          if (cleanPin.isNotEmpty && !cleanPin.startsWith('PP')) {
            final dedupKey = buildCanonicalDedupKey(cleanPin, timestamp, deviceIp);
            if (isPunchDuplicate(dedupKey, pin: cleanPin, deviceIp: deviceIp, timestamp: timestamp)) {
              continue;
            }
            processIncomingPunch(
              pin: cleanPin,
              timestamp: timestamp,
              deviceIp: deviceIp,
              deviceSn: deviceSn,
              source: 'zkteco_pull',
              broadcastLan: false,
              enqueueForSync: true,
            );
          }
        } catch (e) {
          debugPrint('[ZkTecoNetworkService] Error parsing 24-byte record $i: $e');
        }
      }
      return;
    }

    // 4. Compact Realtime UDP Event Payload (8-23 bytes)
    if (data.length >= 8 && data.length < 24) {
      try {
        int pinNum = data[0] | (data[1] << 8);
        int timeOffset = 2;
        if (pinNum == 1 || pinNum == 0) {
          pinNum = data[2] | (data[3] << 8);
          timeOffset = 4;
        }

        DateTime timestamp = DateTime.now();
        if (data.length >= timeOffset + 4) {
          final timeEncoded = data[timeOffset] |
              (data[timeOffset + 1] << 8) |
              (data[timeOffset + 2] << 16) |
              (data[timeOffset + 3] << 24);
          if (timeEncoded > 0 && timeEncoded < 0x7FFFFFFF) {
            final decoded = _decodeZkTime(timeEncoded);
            if (decoded.year >= 2020 && decoded.year <= 2035) {
              timestamp = decoded;
            }
          }
        }

        final cleanPin = (pinNum > 0 && pinNum < 65535) ? pinNum.toString() : '';
        if (cleanPin.isNotEmpty && !cleanPin.startsWith('PP')) {
          final dedupKey = '${deviceIp}_${cleanPin}_${timestamp.toIso8601String()}';
          if (!isPunchDuplicate(dedupKey)) {
            recordPunchDedupKey(dedupKey);
            processIncomingPunch(
              pin: cleanPin,
              timestamp: timestamp,
              deviceIp: deviceIp,
              deviceSn: deviceSn,
              source: 'zkteco_udp_realtime',
            );
            return;
          }
        }
      } catch (e) {
        debugPrint('[ZkTecoNetworkService] Error parsing compact realtime event: $e');
      }
    }

    // 5. Fallback for single realtime plaintext event payload (explicit ASCII PIN)
    if (data.length >= 2) {
      final raw = utf8.decode(data, allowMalformed: true).trim();
      // Ensure the payload looks like a genuine text event (e.g. "PIN=101" or pure numeric string) rather than random binary control bytes
      if (raw.isNotEmpty && RegExp(r'^(PIN=\d+|\d{1,10})$').hasMatch(raw)) {
        final cleanPin = raw.replaceAll(RegExp(r'[^0-9]'), '').trim();
        if (!cleanPin.startsWith('PP') && cleanPin.isNotEmpty) {
          processIncomingPunch(
            pin: cleanPin,
            timestamp: DateTime.now(),
            deviceIp: deviceIp,
            deviceSn: deviceSn,
            source: 'zkteco_hardware',
          );
        }
      }
    }
  }

  /// Decodes ZKTeco encoded timestamp (seconds since 2000-01-01 00:00:00)
  /// Keeps records of a downloaded attendance log within the past 90 days.
  @visibleForTesting
  /// [args]: the raw log bytes and the cutoff (ms since epoch); keeps records from then on.
  static Uint8List keepZkRecordsSince(List<Object> args) =>
      keepRecentZkRecords(args[0] as Uint8List, since: DateTime.fromMillisecondsSinceEpoch(args[1] as int));

  static Uint8List keepRecentZkRecords(Uint8List data, {DateTime? since}) {
    if (data.isEmpty) return data;
    bool recent(DateTime t) => since != null
        ? !t.isBefore(since) && t.isBefore(DateTime.now().add(const Duration(days: 1)))
        : DateTime.now().difference(t).inDays.abs() <= 90;

    final textData = utf8.decode(data, allowMalformed: true);
    if (textData.contains('\t') || textData.contains('\n') || textData.contains(',')) {
      final kept = <String>[];
      for (var line in textData.split(RegExp(r'[\r\n]+'))) {
        line = line.trim();
        if (line.isEmpty || line.startsWith('table=') || line.startsWith('ATTLOG')) continue;
        final parts = line.split(RegExp(r'[\t,]+'));
        if (parts.length < 2) continue;
        final ts = DateTime.tryParse(parts[1].trim());
        // An unparseable time is treated as "now" by the parser, so it is kept.
        if (ts == null || recent(ts)) kept.add(line);
      }
      return kept.isEmpty ? Uint8List(0) : Uint8List.fromList(utf8.encode(kept.join('\n')));
    }

    const recordSize40 = 40;
    if (data.length < recordSize40) return data; // small payloads are parsed as they are
    final out = BytesBuilder(copy: false);
    final count = data.length ~/ recordSize40;
    for (var i = 0; i < count; i++) {
      final o = i * recordSize40;
      if (o + 27 >= data.length) break;
      final enc = data[o + 24] | (data[o + 25] << 8) | (data[o + 26] << 16) | (data[o + 27] << 24);
      if (recent(_decodeZkTime(enc))) out.add(Uint8List.sublistView(data, o, o + recordSize40));
    }
    return out.takeBytes();
  }

  static DateTime _decodeZkTime(int encoded) {
    final second = encoded % 60;
    encoded ~/= 60;
    final minute = encoded % 60;
    encoded ~/= 60;
    final hour = encoded % 24;
    encoded ~/= 24;
    final day = (encoded % 31) + 1;
    encoded ~/= 31;
    final month = (encoded % 12) + 1;
    encoded ~/= 12;
    final year = encoded + 2000;
    return DateTime(year, month, day, hour, minute, second);
  }

  // ── Credential & PIN Registry Management ────────────────────────────────────

  static BiometricCredential? getCredentialByPin(String pin) {
    final cleanPin = pin.trim();
    if (cleanPin.isEmpty) return null;

    // 1. Check biometricCredentialsBox
    if (Hive.isBoxOpen(LocalStorageService.biometricCredentialsBox)) {
      final box = Hive.box(LocalStorageService.biometricCredentialsBox);
      for (var val in box.values) {
        if (val is Map) {
          try {
            final cred = BiometricCredential.fromMap(val);
            final credPin = cred.biometricPin.trim();
            final isMatch = credPin == cleanPin || (int.tryParse(credPin) != null && int.tryParse(credPin) == int.tryParse(cleanPin));

            // Strict exclusivity: match ONLY active current PIN to prevent attendance sharing
            if (cred.active && isMatch) {
              return cred;
            }
          } catch (e, st) { logQuiet(e, st, 'zkteco_network_service#10'); }
        }
      }
    }

    // 2. Check employeesBox directly
    if (Hive.isBoxOpen(LocalStorageService.employeesBox)) {
      final box = Hive.box(LocalStorageService.employeesBox);
      for (var key in box.keys) {
        final raw = box.get(key);
        if (raw is Map) {
          final map = Map<String, dynamic>.from(raw);
          final empId = (map['localId'] ?? map['id'] ?? key).toString();
          final empPin = (map['biometricPin'] ?? map['pin'] ?? '').toString().trim();
          final empName = map['name']?.toString() ?? 'Employee';
          final branchId = map['branchId']?.toString() ?? '';

          if (empPin.isNotEmpty && (empPin == cleanPin || (int.tryParse(empPin) != null && int.tryParse(empPin) == int.tryParse(cleanPin)))) {
            final cred = BiometricCredential(
              id: empId,
              biometricPin: cleanPin,
              entityId: empId,
              entityName: empName,
              entityType: 'employee',
              branchId: branchId,
              enrolledAt: DateTime.now(),
            );
            registerBiometricCredential(cred);
            return cred;
          }
          // Also match if empId itself matches the PIN (e.g. employee ID "1" or "1111")
          if (empId == cleanPin || (int.tryParse(empId) != null && int.tryParse(empId) == int.tryParse(cleanPin))) {
            final cred = BiometricCredential(
              id: empId,
              biometricPin: cleanPin,
              entityId: empId,
              entityName: empName,
              entityType: 'employee',
              branchId: branchId,
              enrolledAt: DateTime.now(),
            );
            registerBiometricCredential(cred);
            return cred;
          }
        }
      }
    }

    // 3. Check schoolStudentsBox
    if (Hive.isBoxOpen(LocalStorageService.schoolStudentsBox)) {
      final box = Hive.box(LocalStorageService.schoolStudentsBox);
      for (var key in box.keys) {
        final raw = box.get(key);
        if (raw is Map) {
          final map = Map<String, dynamic>.from(raw);
          final stId = (map['id'] ?? key).toString();
          final stPin = (map['biometricPin'] ?? map['pin'] ?? '').toString().trim();
          final stName = map['name']?.toString() ?? 'School Student';
          final branchId = map['branchId']?.toString() ?? '';

          if ((stPin.isNotEmpty && (stPin == cleanPin || int.tryParse(stPin) == int.tryParse(cleanPin))) ||
              (stId == cleanPin || (int.tryParse(stId) != null && int.tryParse(stId) == int.tryParse(cleanPin)))) {
            final cred = BiometricCredential(
              id: stId,
              biometricPin: cleanPin,
              entityId: stId,
              entityName: stName,
              entityType: 'school_student',
              branchId: branchId,
              enrolledAt: DateTime.now(),
            );
            registerBiometricCredential(cred);
            return cred;
          }
        }
      }
    }

    // 4. Check madrassaStudentsBox
    if (Hive.isBoxOpen(LocalStorageService.madrassaStudentsBox)) {
      final box = Hive.box(LocalStorageService.madrassaStudentsBox);
      for (var key in box.keys) {
        final raw = box.get(key);
        if (raw is Map) {
          final map = Map<String, dynamic>.from(raw);
          final stId = (map['id'] ?? key).toString();
          final stPin = (map['biometricPin'] ?? map['pin'] ?? '').toString().trim();
          final stName = map['name']?.toString() ?? 'Madrassa Student';
          final branchId = map['branchId']?.toString() ?? '';

          if ((stPin.isNotEmpty && (stPin == cleanPin || int.tryParse(stPin) == int.tryParse(cleanPin))) ||
              (stId == cleanPin || (int.tryParse(stId) != null && int.tryParse(stId) == int.tryParse(cleanPin)))) {
            final cred = BiometricCredential(
              id: stId,
              biometricPin: cleanPin,
              entityId: stId,
              entityName: stName,
              entityType: 'madrassa_student',
              branchId: branchId,
              enrolledAt: DateTime.now(),
            );
            registerBiometricCredential(cred);
            return cred;
          }
        }
      }
    }

    // 5. Check usersBox directly (fallback for user accounts: doctor, dispenser, admin, etc.)
    if (Hive.isBoxOpen(LocalStorageService.usersBox)) {
      final box = Hive.box(LocalStorageService.usersBox);
      for (var key in box.keys) {
        final raw = box.get(key);
        if (raw is Map) {
          final map = Map<String, dynamic>.from(raw);
          final uId = (map['userId'] ?? map['id'] ?? key).toString();
          final uPin = (map['biometricPin'] ?? map['pin'] ?? '').toString().trim();
          final uName = map['name']?.toString() ?? map['username']?.toString() ?? 'Staff';
          final branchId = map['branchId']?.toString() ?? '';
          final role = map['role']?.toString() ?? 'Staff';

          if ((uPin.isNotEmpty && (uPin == cleanPin || (int.tryParse(uPin) != null && int.tryParse(uPin) == int.tryParse(cleanPin)))) ||
              (uId == cleanPin || (int.tryParse(uId) != null && int.tryParse(uId) == int.tryParse(cleanPin)))) {
            final cred = BiometricCredential(
              id: uId,
              biometricPin: cleanPin,
              entityId: uId,
              entityName: uName,
              entityType: role.toLowerCase().contains('teacher') ? 'teacher' : 'employee',
              branchId: branchId,
              enrolledAt: DateTime.now(),
            );
            registerBiometricCredential(cred);
            return cred;
          }
        }
      }
    }

    return null;
  }

  static BiometricCredential? getCredentialByEntityId(String entityId) {
    if (entityId.trim().isEmpty) return null;
    final cleanEntityId = entityId.trim();

    if (Hive.isBoxOpen(LocalStorageService.biometricCredentialsBox)) {
      final box = Hive.box(LocalStorageService.biometricCredentialsBox);
      for (var val in box.values) {
        if (val is Map) {
          try {
            final cred = BiometricCredential.fromMap(val);
            if (cred.entityId.trim() == cleanEntityId && cred.active) {
              return cred;
            }
          } catch (e, st) { logQuiet(e, st, 'zkteco_network_service#11'); }
        }
      }
    }

    // Check employeesBox fallback
    if (Hive.isBoxOpen(LocalStorageService.employeesBox)) {
      final box = Hive.box(LocalStorageService.employeesBox);
      for (var key in box.keys) {
        final raw = box.get(key);
        if (raw is Map) {
          final map = Map<String, dynamic>.from(raw);
          final empId = (map['localId'] ?? map['id'] ?? key).toString().trim();
          if (empId == cleanEntityId) {
            final pin = (map['biometricPin'] ?? map['pin'] ?? '').toString().trim();
            if (pin.isNotEmpty) {
              return BiometricCredential(
                id: empId,
                biometricPin: pin,
                entityId: empId,
                entityName: map['name']?.toString() ?? 'Employee',
                entityType: 'employee',
                branchId: map['branchId']?.toString() ?? '',
                enrolledAt: DateTime.now(),
              );
            }
          }
        }
      }
    }
    return null;
  }

  /// Explicitly maps a Biometric PIN to an entity and automatically re-routes any previous unmapped scans for that PIN
  static Future<int> mapPinToEntity({
    required String pin,
    required String entityId,
    required String entityName,
    required String entityType,
    required String branchId,
  }) async {
    final cleanPin = pin.trim();
    if (cleanPin.isEmpty) return 0;

    // 0. Remove this PIN from any conflicting employee/credential to guarantee 100% uniqueness
    await unassignPinFromOtherEntities(cleanPin, targetEntityId: entityId);

    // 1. Save / Update in biometricCredentialsBox
    // Do NOT retain old PIN in active matching history — the new PIN is the single reality
    final cred = BiometricCredential(
      id: entityId,
      biometricPin: cleanPin,
      pinHistory: const [], // Clean slate: single true active PIN
      entityId: entityId,
      entityName: entityName,
      entityType: entityType,
      branchId: branchId,
      enrolledAt: DateTime.now(),
    );
    await registerBiometricCredential(cred);

    // 2. If employee, also update employeesBox and Firestore document
    if (entityType.toLowerCase() == 'employee' || entityType.toLowerCase() == 'teacher') {
      if (Hive.isBoxOpen(LocalStorageService.employeesBox)) {
        final empBox = Hive.box(LocalStorageService.employeesBox);
        for (var key in empBox.keys) {
          final raw = empBox.get(key);
          if (raw is Map) {
            final map = Map<String, dynamic>.from(raw);
            final eId = (map['localId'] ?? map['id'] ?? key).toString();
            if (eId == entityId) {
              map['biometricPin'] = cleanPin;
              map['pin'] = cleanPin;
              map['updatedAt'] = DateTime.now().toUtc().toIso8601String();
              map['syncStatus'] = 'pending';
              await empBox.put(key, map);
              await empBox.flush();

              await LocalStorageService.enqueueSync({
                'type': 'save_employee',
                'branchId': map['branchId']?.toString() ?? branchId,
                'localId': eId,
                'data': map,
              });
              break;
            }
          }
        }
      }

      // No direct cloud write here (removed 2026-12-03): the queued save_employee above
      // uploads the PIN with the whole record. The direct write stamped a NEW updatedAt on
      // the cloud copy while its other fields were still old (the full upload waits in the
      // queue, e.g. for the daily quota), so other PCs took the old details as the newest
      // and an edit "reverted". It could also create a stub under the device's branch.
    }

    // 3. Auto-route all unmapped punches for this PIN to this entity
    final remapped = await processPendingUnmappedPunches();
    debugPrint('[ZkTecoNetworkService] Mapped PIN $cleanPin to $entityName ($entityType). Remapped $remapped punches.');
    return remapped;
  }

  /// Removes a PIN assignment from any entity except the targetEntityId to prevent duplicate PIN conflicts
  static Future<void> unassignPinFromOtherEntities(String pin, {required String targetEntityId}) async {
    final cleanPin = pin.trim();
    if (cleanPin.isEmpty) return;

    if (Hive.isBoxOpen(LocalStorageService.biometricCredentialsBox)) {
      final credBox = Hive.box(LocalStorageService.biometricCredentialsBox);
      final keysToRemove = <dynamic>[];
      final credsToUpdate = <dynamic, Map<String, dynamic>>{};
      for (final key in credBox.keys) {
        final val = credBox.get(key);
        if (val is Map) {
          try {
            final cred = BiometricCredential.fromMap(val);
            if (cred.entityId.trim() != targetEntityId.trim()) {
              if (cred.biometricPin.trim() == cleanPin) {
                keysToRemove.add(key);
              } else if (cred.pinHistory.contains(cleanPin)) {
                final newHistory = cred.pinHistory.where((p) => p.trim() != cleanPin).toList();
                final updatedCred = cred.copyWith(pinHistory: newHistory);
                credsToUpdate[key] = updatedCred.toMap();
              }
            }
          } catch (e, st) { logQuiet(e, st, 'zkteco_network_service#12'); }
        }
      }
      for (final k in keysToRemove) {
        await credBox.delete(k);
      }
      for (final entry in credsToUpdate.entries) {
        await credBox.put(entry.key, entry.value);
      }
    }

    if (Hive.isBoxOpen(LocalStorageService.employeesBox)) {
      final empBox = Hive.box(LocalStorageService.employeesBox);
      for (final key in empBox.keys) {
        final raw = empBox.get(key);
        if (raw is Map) {
          final map = Map<String, dynamic>.from(raw);
          final eId = (map['localId'] ?? map['id'] ?? key).toString().trim();
          final empPin = (map['biometricPin'] ?? map['pin'] ?? '').toString().trim();
          if (empPin == cleanPin && eId != targetEntityId.trim()) {
            map.remove('biometricPin');
            map.remove('pin');
            await empBox.put(key, map);
          }
        }
      }
    }
  }

  static List<BiometricCredential> getAllCredentials() {
    if (!Hive.isBoxOpen(LocalStorageService.biometricCredentialsBox)) return [];
    final box = Hive.box(LocalStorageService.biometricCredentialsBox);
    final Map<String, BiometricCredential> byEntityId = {};
    final Set<String> seenPins = {};

    for (var v in box.values) {
      if (v is Map) {
        try {
          final cred = BiometricCredential.fromMap(v);
          final cleanEntityId = cred.entityId.trim();
          final cleanPin = cred.biometricPin.trim();

          if (cleanEntityId.isEmpty || !cred.active) continue;

          // If entityId or PIN is already seen, prioritize the latest enrolled credential
          if (!byEntityId.containsKey(cleanEntityId) && !seenPins.contains(cleanPin)) {
            byEntityId[cleanEntityId] = cred;
            if (cleanPin.isNotEmpty) seenPins.add(cleanPin);
          }
        } catch (e, st) { logQuiet(e, st, 'zkteco_network_service#13'); }
      }
    }
    return byEntityId.values.toList();
  }

  static Future<void> registerBiometricCredential(BiometricCredential credential) async {
    if (!Hive.isBoxOpen(LocalStorageService.biometricCredentialsBox)) {
      await LocalStorageService.openBoxSafe(LocalStorageService.biometricCredentialsBox);
    }
    final cleanEntityId = credential.entityId.trim();
    final cleanPin = credential.biometricPin.trim();
    if (cleanEntityId.isEmpty) return;

    await unassignPinFromOtherEntities(cleanPin, targetEntityId: cleanEntityId);
    final box = Hive.box(LocalStorageService.biometricCredentialsBox);

    // Delete any previous credentials for this same entityId or same pin to prevent duplicates
    final keysToDelete = <dynamic>[];
    for (final key in box.keys) {
      final val = box.get(key);
      if (val is Map) {
        try {
          final existing = BiometricCredential.fromMap(val);
          if (existing.entityId.trim() == cleanEntityId || (cleanPin.isNotEmpty && existing.biometricPin.trim() == cleanPin)) {
            keysToDelete.add(key);
          }
        } catch (e, st) { logQuiet(e, st, 'zkteco_network_service#14'); }
      }
    }
    for (final k in keysToDelete) {
      await box.delete(k);
    }

    // Save with clean entityId as the primary key
    await box.put(cleanEntityId, credential.toMap());

    // Sync to Cloud Firestore (Non-blocking background)
    unawaited(() async {
      try {
        final targetBranch = LocalStorageService.sanitizeBranchId(credential.branchId, fallback: 'karachi');
        final credData = credential.toMap()
          ..['updatedAt'] = FieldValue.serverTimestamp();

        await FirebaseFirestore.instance
            .collection('branches')
            .doc(targetBranch)
            .collection('biometric_credentials')
            .doc(cleanEntityId)
            .set(credData, SetOptions(merge: true))
            .timeout(const Duration(seconds: 5))
            .catchError((_) {});
      } catch (e) {
        debugPrint('[ZkTecoNetworkService] Credential Firestore sync notice: $e');
      }
    }());
  }

  static Future<void> deleteBiometricCredential(String entityId, {String? branchId}) async {
    final cleanEntityId = entityId.trim();
    if (cleanEntityId.isEmpty) return;

    if (Hive.isBoxOpen(LocalStorageService.biometricCredentialsBox)) {
      final box = Hive.box(LocalStorageService.biometricCredentialsBox);
      await box.delete(cleanEntityId);
      // Also delete any other keys mapped to this entityId
      final otherKeys = <dynamic>[];
      for (final k in box.keys) {
        final val = box.get(k);
        if (val is Map && (val['entityId']?.toString().trim() == cleanEntityId)) {
          otherKeys.add(k);
        }
      }
      for (final k in otherKeys) {
        await box.delete(k);
      }
    }

    // Unassign biometricPin and pin from employee profile in employeesBox
    if (Hive.isBoxOpen(LocalStorageService.employeesBox)) {
      final empBox = Hive.box(LocalStorageService.employeesBox);
      for (final key in empBox.keys) {
        final raw = empBox.get(key);
        if (raw is Map) {
          final id = (raw['localId'] ?? raw['id'] ?? key).toString().trim();
          if (id == cleanEntityId) {
            final updated = Map<String, dynamic>.from(raw);
            updated.remove('biometricPin');
            updated.remove('pin');
            await empBox.put(key, updated);
            break;
          }
        }
      }
    }

    // Also remove from madrassa students if entity is student
    if (Hive.isBoxOpen(LocalStorageService.madrassaStudentsBox)) {
      final mBox = Hive.box(LocalStorageService.madrassaStudentsBox);
      for (final key in mBox.keys) {
        final raw = mBox.get(key);
        if (raw is Map) {
          final id = (raw['id'] ?? key).toString().trim();
          if (id == cleanEntityId || key.toString().endsWith('__std__$cleanEntityId')) {
            final updated = Map<String, dynamic>.from(raw);
            updated.remove('biometricPin');
            updated.remove('pin');
            await mBox.put(key, updated);
            break;
          }
        }
      }
    }

    // Cloud Firestore delete (Non-blocking background)
    unawaited(() async {
      try {
        final targetBranch = LocalStorageService.sanitizeBranchId(branchId, fallback: 'karachi');
        await FirebaseFirestore.instance
            .collection('branches')
            .doc(targetBranch)
            .collection('biometric_credentials')
            .doc(cleanEntityId)
            .delete()
            .timeout(const Duration(seconds: 5))
            .catchError((_) {});
      } catch (e) {
        debugPrint('[ZkTecoNetworkService] Credential delete notice: $e');
      }
    }());
  }

  /// Removes only employee credentials for a branch (or globally), preserving Madrassa students.
  static Future<int> clearEmployeeBiometricCredentials({String? branchId}) {
    return clearAllBiometricCredentials(branchId: branchId, targetEntityType: 'employee');
  }

  /// Removes biometric credentials for a branch (or globally), clearing PINs so they can be manually assigned.
  /// If [targetEntityType] is 'employee', preserves Madrassa students.
  static Future<int> clearAllBiometricCredentials({String? branchId, String? targetEntityType}) async {
    int count = 0;
    if (!Hive.isBoxOpen(LocalStorageService.biometricCredentialsBox)) {
      await LocalStorageService.openBoxSafe(LocalStorageService.biometricCredentialsBox);
    }
    final credBox = Hive.box(LocalStorageService.biometricCredentialsBox);

    final cleanBranch = (branchId ?? '').toLowerCase().trim();
    final isAll = cleanBranch.isEmpty || cleanBranch == 'all' || cleanBranch == 'main' || cleanBranch == 'global';

    final keysToDelete = <dynamic>[];
    final unlinkedEntityIds = <String>{};

    for (final key in credBox.keys) {
      final val = credBox.get(key);
      if (val is Map) {
        final b = (val['branchId'] ?? '').toString().toLowerCase().trim();
        final entityId = (val['entityId'] ?? '').toString().trim();
        final eType = (val['entityType'] ?? '').toString().toLowerCase().trim();

        if (targetEntityType != null && targetEntityType.isNotEmpty) {
          if (targetEntityType == 'employee') {
            if (eType == 'madrassa_student' || eType == 'school_student' || eType == 'student') {
              continue; // PRESERVE Madrassa students!
            }
          } else if (eType != targetEntityType) {
            continue;
          }
        }

        if (isAll || b.isEmpty || b == cleanBranch || b.contains(cleanBranch) || cleanBranch.contains(b)) {
          keysToDelete.add(key);
          if (entityId.isNotEmpty) unlinkedEntityIds.add(entityId);
        }
      } else {
        if (isAll && targetEntityType == null) keysToDelete.add(key);
      }
    }

    for (final k in keysToDelete) {
      await credBox.delete(k);
      count++;
    }

    // Clear biometricPin and pin from employee profiles in employeesBox
    if (Hive.isBoxOpen(LocalStorageService.employeesBox)) {
      final empBox = Hive.box(LocalStorageService.employeesBox);
      for (final key in empBox.keys) {
        final raw = empBox.get(key);
        if (raw is Map) {
          final empId = (raw['localId'] ?? raw['id'] ?? key).toString().trim();
          final empBranch = (raw['branchId'] ?? '').toString().toLowerCase().trim();
          if (isAll || unlinkedEntityIds.contains(empId) || empBranch == cleanBranch || empBranch.contains(cleanBranch)) {
            if (raw['biometricPin'] != null || raw['pin'] != null) {
              final updated = Map<String, dynamic>.from(raw);
              updated.remove('biometricPin');
              updated.remove('pin');
              await empBox.put(key, updated);
            }
          }
        }
      }
    }

    // Cloud Firestore delete (batched)
    unawaited(() async {
      try {
        final List<DocumentSnapshot> docs;
        if (isAll) {
          final snap = await FirebaseFirestore.instance.collectionGroup('biometric_credentials').get();
          docs = snap.docs;
        } else {
          final targetBranch = LocalStorageService.sanitizeBranchId(branchId, fallback: 'karachi');
          final snap = await FirebaseFirestore.instance
              .collection('branches')
              .doc(targetBranch)
              .collection('biometric_credentials')
              .get();
          docs = snap.docs;
        }

        // Batch deletes in chunks of 450
        for (var i = 0; i < docs.length; i += 450) {
          final chunk = docs.sublist(i, (i + 450 < docs.length) ? i + 450 : docs.length);
          final batch = FirebaseFirestore.instance.batch();
          for (final doc in chunk) {
            batch.delete(doc.reference);
          }
          await batch.commit();
        }
      } catch (e) {
        debugPrint('[ZkTecoNetworkService] Firestore credentials clear notice: $e');
      }
    }());

    debugPrint('[ZkTecoNetworkService] Cleared $count credentials for branch: $branchId');
    return count;
  }

  /// Syncs all biometric credentials from Cloud Firestore down to local Hive
  static Future<void> syncBiometricCredentialsFromFirestore({String? branchId}) async {
    try {
      if (!Hive.isBoxOpen(LocalStorageService.biometricCredentialsBox)) {
        await LocalStorageService.openBoxSafe(LocalStorageService.biometricCredentialsBox);
      }
      final box = Hive.box(LocalStorageService.biometricCredentialsBox);

      final query = (branchId != null && branchId.isNotEmpty && branchId != 'all')
          ? FirebaseFirestore.instance.collection('branches').doc(branchId.toLowerCase().trim()).collection('biometric_credentials')
          : FirebaseFirestore.instance.collectionGroup('biometric_credentials');

      final snap = await query.get(const GetOptions(source: Source.serverAndCache));
      for (final doc in snap.docs) {
        final data = doc.data();
        final cred = BiometricCredential.fromMap(Map<String, dynamic>.from(data));
        if (cred.entityId.isNotEmpty) {
          await box.put(cred.entityId.trim(), cred.toMap());
        }
      }
      debugPrint('[ZkTecoNetworkService] Synced ${snap.docs.length} biometric credentials from Firestore');
    } catch (e) {
      debugPrint('[ZkTecoNetworkService] Error syncing biometric credentials from Firestore: $e');
    }
  }

  /// Sync biometric credentials from Firestore once on demand without realtime stream.
  static void listenToBiometricCredentialsFromFirestore({String? branchId}) {
    _remoteCredsSub?.cancel();
    _remoteCredsSub = null;
    final normalized = (branchId ?? '').trim().toLowerCase();
    if (normalized.isNotEmpty && normalized != 'all' && normalized != 'global') {
      syncBiometricCredentialsFromFirestore(branchId: normalized);
    }
  }

  /// Checks if a PIN is already assigned to another entity (Employee, Student, or User).
  /// Returns the conflicting BiometricCredential if taken, or null if available.
  static BiometricCredential? findPinConflict(String pin, {String? excludeEntityId}) {
    final cleanPin = pin.trim();
    if (cleanPin.isEmpty) return null;

    final allCreds = getAllCredentials();
    for (final cred in allCreds) {
      if (cred.active && cred.biometricPin.trim() == cleanPin) {
        if (excludeEntityId != null && cred.entityId.trim() == excludeEntityId.trim()) {
          continue; // Same person updating their own profile
        }
        return cred;
      }
    }

    // Also check local employee records in Hive
    if (Hive.isBoxOpen(LocalStorageService.employeesBox)) {
      final empBox = Hive.box(LocalStorageService.employeesBox);
      for (final raw in empBox.values) {
        if (raw is! Map) continue;
        final emp = Map<String, dynamic>.from(raw);
        final empId = emp['localId']?.toString() ?? emp['id']?.toString() ?? '';
        if (excludeEntityId != null && empId.trim() == excludeEntityId.trim()) continue;
        final empPin = emp['biometricPin']?.toString().trim() ?? '';
        if (empPin.isNotEmpty && empPin == cleanPin && emp['isActive'] != false) {
          return BiometricCredential(
            id: empId,
            biometricPin: empPin,
            entityId: empId,
            entityName: emp['name']?.toString() ?? 'Employee',
            entityType: 'employee',
            branchId: emp['branchId']?.toString() ?? 'Unknown',
            enrolledAt: DateTime.now(),
            active: true,
          );
        }
      }
    }

    return null;
  }

  /// Generates suggested unused biometric PINs based on department/role pattern.
  /// - Madrassa: 3001+
  /// - School: 5001+
  /// - Dispensary / Health: 2001+
  /// - Kitchen / Food: 1001+
  /// - Office / General: 101+
  static List<String> getSuggestedPinsForDepartment(String? department, {int count = 3, String? excludeEntityId}) {
    final d = (department ?? '').toLowerCase();
    int startPin = 101;
    if (d.contains('madrassa') || d.contains('islamic') || d.contains('quran') || d.contains('hifz')) {
      startPin = 3001;
    } else if (d.contains('school') || d.contains('education') || d.contains('teacher')) {
      startPin = 5001;
    } else if (d.contains('dispensary') || d.contains('health') || d.contains('medical') || d.contains('clinic')) {
      startPin = 2001;
    } else if (d.contains('kitchen') || d.contains('dasterkhwaan') || d.contains('food')) {
      startPin = 1001;
    }

    final Set<String> takenPins = {};
    if (Hive.isBoxOpen(LocalStorageService.biometricCredentialsBox)) {
      final box = Hive.box(LocalStorageService.biometricCredentialsBox);
      for (final v in box.values) {
        if (v is Map) {
          final credEntityId = (v['entityId'] ?? '').toString().trim();
          if (excludeEntityId != null && credEntityId == excludeEntityId.trim()) continue;
          final p = (v['biometricPin'] ?? v['pin'])?.toString().trim();
          if (p != null && p.isNotEmpty) takenPins.add(p);
        }
      }
    }
    if (Hive.isBoxOpen(LocalStorageService.employeesBox)) {
      final box = Hive.box(LocalStorageService.employeesBox);
      for (final v in box.values) {
        if (v is Map) {
          final eId = (v['localId'] ?? v['id'])?.toString().trim();
          if (excludeEntityId != null && eId == excludeEntityId.trim()) continue;
          final p = (v['biometricPin'] ?? v['pin'])?.toString().trim();
          if (p != null && p.isNotEmpty) takenPins.add(p);
        }
      }
    }
    if (Hive.isBoxOpen(LocalStorageService.madrassaStudentsBox)) {
      final box = Hive.box(LocalStorageService.madrassaStudentsBox);
      for (final v in box.values) {
        if (v is Map) {
          final sId = v['id']?.toString().trim();
          if (excludeEntityId != null && sId == excludeEntityId.trim()) continue;
          final p = (v['biometricPin'] ?? v['pin'])?.toString().trim();
          if (p != null && p.isNotEmpty) takenPins.add(p);
        }
      }
    }
    if (Hive.isBoxOpen(LocalStorageService.schoolStudentsBox)) {
      final box = Hive.box(LocalStorageService.schoolStudentsBox);
      for (final v in box.values) {
        if (v is Map) {
          final sId = v['id']?.toString().trim();
          if (excludeEntityId != null && sId == excludeEntityId.trim()) continue;
          final p = (v['biometricPin'] ?? v['pin'])?.toString().trim();
          if (p != null && p.isNotEmpty) takenPins.add(p);
        }
      }
    }

    final suggestions = <String>[];
    int candidate = startPin;
    while (suggestions.length < count && candidate < 99999) {
      final pinStr = candidate.toString();
      if (!takenPins.contains(pinStr)) {
        suggestions.add(pinStr);
      }
      candidate++;
    }
    return suggestions;
  }

  /// Assigns or updates a numeric PIN for a specific user (Employee/Student).
  static Future<String> assignPinToEntity({
    required String entityId,
    required String entityName,
    required String entityType,
    required String branchId,
    String? customPin,
  }) async {
    final existingCreds = getAllCredentials();
    final usedPins = existingCreds.where((c) => c.entityId != entityId).map((c) => c.biometricPin.trim()).toSet();

    String finalPin = customPin?.trim() ?? '';
    if (finalPin.isEmpty) {
      int nextPin = entityType.toLowerCase().contains('madrassa') ? 3001 : (entityType.toLowerCase().contains('school') ? 5001 : 101);
      while (usedPins.contains(nextPin.toString())) {
        nextPin++;
      }
      finalPin = nextPin.toString();
    }

    // Check if user already had a credential
    final existing = existingCreds.where((c) => c.entityId == entityId).firstOrNull;

    final cred = BiometricCredential(
      id: existing?.id ?? _uuid.v4(),
      biometricPin: finalPin,
      pinHistory: const [], // Strict exclusivity: do not retain old PINs for active punches
      entityId: entityId,
      entityName: entityName,
      entityType: entityType,
      branchId: branchId,
      enrolledAt: DateTime.now(),
      active: true,
    );

    await registerBiometricCredential(cred);

    // Synchronize to employeesBox and Cloud Firestore so PIN is permanently saved across all devices & syncs
    final lowerType = entityType.toLowerCase();
    if (lowerType == 'employee' || lowerType == 'teacher' || lowerType == 'staff') {
      try {
        if (Hive.isBoxOpen(LocalStorageService.employeesBox)) {
          final empBox = Hive.box(LocalStorageService.employeesBox);
          for (final key in empBox.keys) {
            final raw = empBox.get(key);
            if (raw is Map) {
              final map = Map<String, dynamic>.from(raw);
              final eId = (map['localId'] ?? map['id'] ?? key).toString().trim();
              if (eId == entityId.trim()) {
                map['biometricPin'] = finalPin;
                map['pin'] = finalPin;
                map['updatedAt'] = DateTime.now().toUtc().toIso8601String();
                map['syncStatus'] = 'pending';
                await empBox.put(key, map);
                await empBox.flush();

                await LocalStorageService.enqueueSync({
                  'type': 'save_employee',
                  'branchId': map['branchId']?.toString() ?? branchId,
                  'localId': eId,
                  'data': map,
                });
                break;
              }
            }
          }
        }

        // No direct cloud write (see mapPinToEntity): the queued save_employee uploads it.
      } catch (e) {
        debugPrint('[ZkTecoNetworkService] Employee PIN sync notice: $e');
      }
    }

    unawaited(processPendingUnmappedPunches().catchError((e) {
      debugPrint('[ZkTecoNetworkService] Background unmapped punches notice: $e');
      return 0;
    }));
    return finalPin;
  }

  // ── Cross-Branch Punch Management ──────────────────────────────────────────

  static bool _isCrossBranchMismatch(String employeeBranchId, String deviceBranchId, [String? entityId]) {
    final cleanEmp = employeeBranchId.trim().toLowerCase().replaceAll('branch_', '');
    final cleanDev = deviceBranchId.trim().toLowerCase().replaceAll('branch_', '');
    if (cleanEmp.isEmpty || cleanDev.isEmpty) return false;
    if (cleanEmp == 'all' || cleanDev == 'all' || cleanEmp == 'global' || cleanDev == 'global') return false;

    final empCanonical = LocalStorageService.getBranchName(cleanEmp).toLowerCase();
    final devCanonical = LocalStorageService.getBranchName(cleanDev).toLowerCase();
    if (empCanonical == devCanonical || cleanEmp == cleanDev) return false;

    // Multi-camp Karachi branch family (Saddar, Haji Camp, Kapaya, Karachi)
    bool isKarachiFamily(String b) => b.contains('karachi') || b.contains('saddar') || b.contains('haji') || b.contains('kapaya');
    if (isKarachiFamily(cleanEmp) && isKarachiFamily(cleanDev)) {
      return false; // Authorized multi-camp / split-shift Karachi employee
    }

    // Check if employee profile has multiple assigned branches or multi-camp schedules
    if (entityId != null && entityId.isNotEmpty && Hive.isBoxOpen(LocalStorageService.employeesBox)) {
      try {
        final empRaw = Hive.box(LocalStorageService.employeesBox).get(entityId);
        if (empRaw is Map) {
          final empMap = Map<String, dynamic>.from(empRaw);
          for (final k in ['assignedBranches', 'allowedBranches', 'branches', 'branchIds']) {
            if (empMap[k] is List) {
              final list = (empMap[k] as List).map((e) => e.toString().toLowerCase().replaceAll('branch_', '').trim()).toList();
              if (list.contains(cleanDev) || list.contains(devCanonical) || list.contains('all')) {
                return false; // Authorized multi-branch staff
              }
            }
          }
          if (empMap['campSchedule'] is List) {
            for (final s in (empMap['campSchedule'] as List)) {
              if (s is Map) {
                final b = (s['branchId'] ?? s['branch'])?.toString().toLowerCase().replaceAll('branch_', '').trim();
                if (b == cleanDev || b == devCanonical) return false;
              }
            }
          }
        }
      } catch (e, st) { logQuiet(e, st, 'zkteco_network_service#15'); }
    }

    return true;
  }

  static Future<void> _saveCrossBranchPendingPunch(Map<String, dynamic> pendingRecord) async {
    try {
      if (!Hive.isBoxOpen(LocalStorageService.crossBranchPunchesBox)) {
        await LocalStorageService.openBoxSafe(LocalStorageService.crossBranchPunchesBox);
      }
      final box = Hive.box(LocalStorageService.crossBranchPunchesBox);
      await box.put(pendingRecord['id'], pendingRecord);
    } catch (e) {
      debugPrint('[ZkTecoNetworkService] Error saving cross-branch pending punch: $e');
    }
  }

  /// Retrieves all pending cross-branch punches requiring HQ Manager decision.
  static List<Map<String, dynamic>> getPendingCrossBranchPunches({String? branchId, String? dateStr}) {
    if (!Hive.isBoxOpen(LocalStorageService.crossBranchPunchesBox)) return [];
    final box = Hive.box(LocalStorageService.crossBranchPunchesBox);
    final results = <Map<String, dynamic>>[];
    for (final v in box.values) {
      if (v is Map) {
        final map = Map<String, dynamic>.from(v);
        if (map['status'] == 'pending') {
          if (dateStr != null && dateStr.isNotEmpty) {
            final ts = map['timestamp']?.toString() ?? '';
            if (!ts.startsWith(dateStr)) continue;
          }
          if (branchId != null && branchId.isNotEmpty && branchId.toLowerCase() != 'all') {
            final empB = (map['employeeBranchId']?.toString() ?? '').toLowerCase();
            final punchB = (map['punchBranchId']?.toString() ?? '').toLowerCase();
            final curB = branchId.toLowerCase();
            if (empB != curB && punchB != curB &&
                LocalStorageService.getBranchName(empB).toLowerCase() != LocalStorageService.getBranchName(curB).toLowerCase()) {
              continue;
            }
          }
          results.add(map);
        }
      }
    }
    results.sort((a, b) => (b['timestamp']?.toString() ?? '').compareTo(a['timestamp']?.toString() ?? ''));
    return results;
  }

  /// Retrieves all cross-branch punches (pending, approved, rejected) for audit.
  static List<Map<String, dynamic>> getAllCrossBranchPunches() {
    if (!Hive.isBoxOpen(LocalStorageService.crossBranchPunchesBox)) return [];
    final box = Hive.box(LocalStorageService.crossBranchPunchesBox);
    final results = <Map<String, dynamic>>[];
    for (final v in box.values) {
      if (v is Map) {
        results.add(Map<String, dynamic>.from(v));
      }
    }
    results.sort((a, b) => (b['timestamp']?.toString() ?? '').compareTo(a['timestamp']?.toString() ?? ''));
    return results;
  }

  /// HQ Manager approves a cross-branch punch -> marks employee Present with authorization audit note.
  static Future<bool> approveCrossBranchPunch({
    required String pendingId,
    required String reviewerName,
  }) async {
    try {
      if (!Hive.isBoxOpen(LocalStorageService.crossBranchPunchesBox)) {
        await LocalStorageService.openBoxSafe(LocalStorageService.crossBranchPunchesBox);
      }
      final box = Hive.box(LocalStorageService.crossBranchPunchesBox);
      final raw = box.get(pendingId);
      if (raw == null || raw is! Map) return false;

      final record = Map<String, dynamic>.from(raw);
      record['status'] = 'approved';
      record['reviewedBy'] = reviewerName;
      record['reviewedAt'] = DateTime.now().toIso8601String();
      await box.put(pendingId, record);
      await box.flush();

      // Retrieve credential to route
      final pin = record['pin']?.toString() ?? '';
      final cred = getCredentialByPin(pin) ?? getCredentialByEntityId(record['entityId']?.toString() ?? '');
      if (cred != null) {
        final timestamp = DateTime.tryParse(record['timestamp']?.toString() ?? '') ?? DateTime.now();
        final punchBranch = record['punchBranchName'] ?? 'Remote Branch';
        final locationNote = '${record['buildingLocation']} ($punchBranch - Approved by $reviewerName)';
        await _routePunchToModule(cred, timestamp, locationNote, record['source']?.toString() ?? 'zkteco');
      }

      try {
        RealtimeManager().sendMessage({
          'event_type': 'cross_branch_punch_status_update',
          'data': record,
        });
      } catch (e, st) { logQuiet(e, st, 'zkteco_network_service#16'); }

      debugPrint('[ZkTecoNetworkService] Cross-branch punch $pendingId APPROVED by $reviewerName');
      return true;
    } catch (e) {
      debugPrint('[ZkTecoNetworkService] Error approving cross-branch punch: $e');
      return false;
    }
  }

  /// HQ Manager rejects a cross-branch punch -> keeps/marks Absent.
  static Future<bool> rejectCrossBranchPunch({
    required String pendingId,
    required String reviewerName,
    String reason = 'Rejected by HQ Manager',
  }) async {
    try {
      if (!Hive.isBoxOpen(LocalStorageService.crossBranchPunchesBox)) {
        await LocalStorageService.openBoxSafe(LocalStorageService.crossBranchPunchesBox);
      }
      final box = Hive.box(LocalStorageService.crossBranchPunchesBox);
      final raw = box.get(pendingId);
      if (raw == null || raw is! Map) return false;

      final record = Map<String, dynamic>.from(raw);
      record['status'] = 'rejected';
      record['reviewedBy'] = reviewerName;
      record['reviewedAt'] = DateTime.now().toIso8601String();
      record['rejectReason'] = reason;
      await box.put(pendingId, record);
      await box.flush();

      try {
        RealtimeManager().sendMessage({
          'event_type': 'cross_branch_punch_status_update',
          'data': record,
        });
      } catch (e, st) { logQuiet(e, st, 'zkteco_network_service#17'); }

      debugPrint('[ZkTecoNetworkService] Cross-branch punch $pendingId REJECTED by $reviewerName');
      return true;
    } catch (e) {
      debugPrint('[ZkTecoNetworkService] Error rejecting cross-branch punch: $e');
      return false;
    }
  }

  // ── Bulk Auto-Assign Biometric PINs to Existing Users ─────────────────────

  static bool _isAutoAssignRunning = false;

  /// Scans all existing Employees and Students in local storage and assigns
  /// unique clean numeric Biometric PINs (e.g. 101, 102...) to any unassigned profiles.
  /// 1. Uses mutex lock to guarantee zero race conditions on rapid/concurrent triggers.
  /// 2. Pre-scans ALL existing valid PINs across Staff, Madrassa Students, and School Students.
  /// 3. Preserves existing valid unique PINs without overwriting them.
  /// 4. Resolves duplicate PINs and assigns clean sequential PINs to unassigned entities.
  /// 5. Synchronizes assignments to Hive boxes and Cloud Firestore across all branches.
  static Future<int> bulkAutoAssignBiometricPins({String? branchId}) async {
    if (_isAutoAssignRunning) {
      debugPrint('[ZkTecoNetworkService] bulkAutoAssignBiometricPins already in progress, skipping concurrent run.');
      return 0;
    }
    _isAutoAssignRunning = true;

    try {
      if (!Hive.isBoxOpen(LocalStorageService.biometricCredentialsBox)) {
        await LocalStorageService.openBoxSafe(LocalStorageService.biometricCredentialsBox);
      }
      if (!Hive.isBoxOpen(LocalStorageService.employeesBox)) {
        await LocalStorageService.openBoxSafe(LocalStorageService.employeesBox);
      }
      if (!Hive.isBoxOpen(LocalStorageService.madrassaStudentsBox)) {
        await LocalStorageService.openBoxSafe(LocalStorageService.madrassaStudentsBox);
      }
      if (!Hive.isBoxOpen(LocalStorageService.schoolStudentsBox)) {
        await LocalStorageService.openBoxSafe(LocalStorageService.schoolStudentsBox);
      }

      int assignedCount = 0;
      int currentStaffPin = 101;
      int currentMadrassaPin = 3001;
      int currentSchoolPin = 5001;

      bool matchesBranch(String? entityBranch, String? targetBranch) {
        if (targetBranch == null || targetBranch.isEmpty || targetBranch == 'all' || targetBranch == 'global' || targetBranch == 'main') {
          return true;
        }
        if (entityBranch == null || entityBranch.isEmpty) return true;
        final b1 = entityBranch.toLowerCase().replaceAll('branch_', '').replaceAll('_', ' ').trim();
        final b2 = targetBranch.toLowerCase().replaceAll('branch_', '').replaceAll('_', ' ').trim();
        return b1 == b2 || b1.contains(b2) || b2.contains(b1);
      }

      // Step 1: Comprehensive pre-scan of ALL existing PINs across all entities
      // pinOwner: PIN -> entityId (first one to claim keeps it)
      final Map<String, String> pinOwner = {};
      // entityAssignedPin: entityId -> unique valid PIN
      final Map<String, String> entityAssignedPin = {};

      // 1a. Inspect existing BiometricCredential entries
      final credBox = Hive.box(LocalStorageService.biometricCredentialsBox);
      for (final v in credBox.values) {
        if (v is Map) {
          try {
            final cred = BiometricCredential.fromMap(v);
            final cleanEntityId = cred.entityId.trim();
            final cleanPin = cred.biometricPin.trim();
            if (cleanEntityId.isNotEmpty && cleanPin.isNotEmpty && cred.active) {
              if (!pinOwner.containsKey(cleanPin)) {
                pinOwner[cleanPin] = cleanEntityId;
                entityAssignedPin[cleanEntityId] = cleanPin;
              }
            }
          } catch (e, st) { logQuiet(e, st, 'zkteco_network_service#18'); }
        }
      }

      // 1b. Inspect existing employee records
      final empBox = Hive.box(LocalStorageService.employeesBox);
      for (final key in empBox.keys) {
        final raw = empBox.get(key);
        if (raw is Map) {
          final emp = Map<String, dynamic>.from(raw);
          final empId = (emp['localId'] ?? emp['id'] ?? key).toString().trim();
          final existingPin = (emp['biometricPin'] ?? emp['pin'] ?? '').toString().trim();
          if (empId.isNotEmpty && existingPin.isNotEmpty && emp['isActive'] != false) {
            if (!pinOwner.containsKey(existingPin)) {
              pinOwner[existingPin] = empId;
              entityAssignedPin[empId] = existingPin;
            }
          }
        }
      }

      // 1c. Inspect existing Madrassa students
      final mBox = Hive.box(LocalStorageService.madrassaStudentsBox);
      for (final key in mBox.keys) {
        final raw = mBox.get(key);
        if (raw is Map) {
          final st = Map<String, dynamic>.from(raw);
          final stId = (st['id'] ?? key).toString().trim();
          final existingPin = (st['biometricPin'] ?? st['pin'] ?? '').toString().trim();
          if (stId.isNotEmpty && existingPin.isNotEmpty) {
            if (!pinOwner.containsKey(existingPin)) {
              pinOwner[existingPin] = stId;
              entityAssignedPin[stId] = existingPin;
            }
          }
        }
      }

      // 1d. Inspect existing School students
      final sBox = Hive.box(LocalStorageService.schoolStudentsBox);
      for (final key in sBox.keys) {
        final raw = sBox.get(key);
        if (raw is Map) {
          final st = Map<String, dynamic>.from(raw);
          final stId = (st['id'] ?? key).toString().trim();
          final existingPin = (st['biometricPin'] ?? st['pin'] ?? '').toString().trim();
          if (stId.isNotEmpty && existingPin.isNotEmpty) {
            if (!pinOwner.containsKey(existingPin)) {
              pinOwner[existingPin] = stId;
              entityAssignedPin[stId] = existingPin;
            }
          }
        }
      }

      // Step 2: Process Employees
      for (final key in empBox.keys) {
        final raw = empBox.get(key);
        if (raw is Map) {
          final empMap = Map<String, dynamic>.from(raw);
          if (empMap['isActive'] == false || empMap['isDeleted'] == true) continue;

          final empId = (empMap['localId'] ?? empMap['id'] ?? key).toString().trim();
          final name = empMap['name']?.toString() ?? 'Employee';
          final empBranch = (empMap['branchId'] ?? '').toString().trim();

          if (!matchesBranch(empBranch, branchId)) {
            continue;
          }

          String assignedPin = entityAssignedPin[empId] ?? '';

          if (assignedPin.isEmpty) {
            while (pinOwner.containsKey(currentStaffPin.toString())) {
              currentStaffPin++;
            }
            assignedPin = currentStaffPin.toString();
            currentStaffPin++;
            pinOwner[assignedPin] = empId;
            entityAssignedPin[empId] = assignedPin;
            assignedCount++;
          }

          final targetBranch = empBranch.isNotEmpty ? empBranch.toLowerCase().trim() : ((branchId != null && branchId.isNotEmpty && branchId != 'all') ? branchId.toLowerCase().trim() : 'karachi');
          final existingPin = (empMap['biometricPin'] ?? empMap['pin'])?.toString().trim() ?? '';
          final pinChanged = (existingPin != assignedPin);

          if (pinChanged) {
            // Register BiometricCredential
            final cred = BiometricCredential(
              id: empId,
              biometricPin: assignedPin,
              entityId: empId,
              entityName: name,
              entityType: 'employee',
              branchId: targetBranch,
              enrolledAt: DateTime.now(),
            );
            await registerBiometricCredential(cred);

            // Update employee record in local storage & Cloud Firestore
            final rawEmpExisting = empBox.get(key);
            final mergedEmp = <String, dynamic>{
              if (rawEmpExisting is Map) ...Map<String, dynamic>.from(rawEmpExisting),
              ...empMap,
              'biometricPin': assignedPin,
              'pin': assignedPin,
            };
            await empBox.put(key, mergedEmp);

            try {
              FirebaseFirestore.instance
                  .collection('branches')
                  .doc(targetBranch)
                  .collection('employees')
                  .doc(empId)
                  .set({'biometricPin': assignedPin, 'pin': assignedPin}, SetOptions(merge: true))
                  .catchError((_) {});
            } catch (e, st) { logQuiet(e, st, 'zkteco_network_service#19'); }
          }
        }
      }

      // Step 3: Process Madrassa Students
      for (final key in mBox.keys) {
        final raw = mBox.get(key);
        if (raw is Map) {
          final map = Map<String, dynamic>.from(raw);
          final stId = (map['id'] ?? key).toString().trim();
          final name = map['name']?.toString() ?? 'Madrassa Student';
          final stBranch = (map['branchId'] ?? '').toString().trim();

          if (!matchesBranch(stBranch, branchId)) {
            continue;
          }

          String assignedPin = entityAssignedPin[stId] ?? '';
          if (assignedPin.isEmpty) {
            while (pinOwner.containsKey(currentMadrassaPin.toString())) {
              currentMadrassaPin++;
            }
            assignedPin = currentMadrassaPin.toString();
            currentMadrassaPin++;
            pinOwner[assignedPin] = stId;
            entityAssignedPin[stId] = assignedPin;
            assignedCount++;
          }

          final targetBranch = stBranch.isNotEmpty ? stBranch.toLowerCase().trim() : ((branchId != null && branchId.isNotEmpty && branchId != 'all') ? branchId.toLowerCase().trim() : 'karachi');
          final existingPin = (map['biometricPin'] ?? map['pin'])?.toString().trim() ?? '';
          final pinChanged = (existingPin != assignedPin);

          if (pinChanged) {
            final cred = BiometricCredential(
              id: stId,
              biometricPin: assignedPin,
              entityId: stId,
              entityName: name,
              entityType: 'madrassa_student',
              branchId: targetBranch,
              enrolledAt: DateTime.now(),
            );
            await registerBiometricCredential(cred);

            // Update student record in Hive & Cloud Firestore
            final rawMadrassaExisting = mBox.get(key);
            final mergedMadrassa = <String, dynamic>{
              if (rawMadrassaExisting is Map) ...Map<String, dynamic>.from(rawMadrassaExisting),
              ...map,
              'biometricPin': assignedPin,
              'pin': assignedPin,
            };
            await mBox.put(key, mergedMadrassa);

            try {
              FirebaseFirestore.instance
                  .collection('branches')
                  .doc(targetBranch)
                  .collection('madrassa_students')
                  .doc(stId)
                  .set({'biometricPin': assignedPin, 'pin': assignedPin}, SetOptions(merge: true))
                  .catchError((_) {});
            } catch (e, st) { logQuiet(e, st, 'zkteco_network_service#20'); }
          }
        }
      }

      // Step 4: Process School Students
      for (final key in sBox.keys) {
        final raw = sBox.get(key);
        if (raw is Map) {
          final map = Map<String, dynamic>.from(raw);
          final stId = (map['id'] ?? key).toString().trim();
          final name = map['name']?.toString() ?? 'School Student';
          final stBranch = (map['branchId'] ?? '').toString().trim();

          if (!matchesBranch(stBranch, branchId)) {
            continue;
          }

          String assignedPin = entityAssignedPin[stId] ?? '';
          if (assignedPin.isEmpty) {
            while (pinOwner.containsKey(currentSchoolPin.toString())) {
              currentSchoolPin++;
            }
            assignedPin = currentSchoolPin.toString();
            currentSchoolPin++;
            pinOwner[assignedPin] = stId;
            entityAssignedPin[stId] = assignedPin;
            assignedCount++;
          }

          final targetBranch = stBranch.isNotEmpty ? stBranch.toLowerCase().trim() : ((branchId != null && branchId.isNotEmpty && branchId != 'all') ? branchId.toLowerCase().trim() : 'karachi');
          final existingPin = (map['biometricPin'] ?? map['pin'])?.toString().trim() ?? '';
          final pinChanged = (existingPin != assignedPin);

          if (pinChanged) {
            final cred = BiometricCredential(
              id: stId,
              biometricPin: assignedPin,
              entityId: stId,
              entityName: name,
              entityType: 'school_student',
              branchId: targetBranch,
              enrolledAt: DateTime.now(),
            );
            await registerBiometricCredential(cred);

            // Update student record in Hive & Cloud Firestore
            final rawSchoolExisting = sBox.get(key);
            final mergedSchool = <String, dynamic>{
              if (rawSchoolExisting is Map) ...Map<String, dynamic>.from(rawSchoolExisting),
              ...map,
              'biometricPin': assignedPin,
              'pin': assignedPin,
            };
            await sBox.put(key, mergedSchool);

            try {
              FirebaseFirestore.instance
                  .collection('branches')
                  .doc(targetBranch)
                  .collection('school_students')
                  .doc(stId)
                  .set({'biometricPin': assignedPin, 'pin': assignedPin}, SetOptions(merge: true))
                  .catchError((_) {});
            } catch (e, st) { logQuiet(e, st, 'zkteco_network_service#21'); }
          }
        }
      }

      await empBox.flush();
      await credBox.flush();
      await mBox.flush();
      await sBox.flush();

      // Auto-process unmapped punches now that new credentials are registered
      await processPendingUnmappedPunches();

      debugPrint('[ZkTecoNetworkService] Bulk auto-assigned $assignedCount unique biometric PINs successfully.');
      return assignedCount;
    } finally {
      _isAutoAssignRunning = false;
    }
  }

  /// Iterates through all unmapped punches and auto-routes any punch whose PIN has since been registered.
  /// Unlinked punches older than this are not kept (a device holds months of punches from
  /// PINs that were never set up or belong to people who left).
  static const Duration _unmappedKeepFor = Duration(days: 60);
  static const int _unmappedMaxKept = 20000;

  /// Keeps a punch whose PIN is not linked to anyone yet, under a fixed key (device + PIN +
  /// time), so reading the same punch again changes nothing. Returns true when it is kept
  /// (or was already), false when it is too old to keep.
  static Future<bool> _saveUnmappedPunch(Map<String, dynamic> punchRecord, DateTime timestamp) async {
    if (DateTime.now().difference(timestamp) > _unmappedKeepFor) return true; // too old: let it go
    final box = await LocalStorageService.ensureBoxOpen(LocalStorageService.unmappedPunchesBox);
    final dev = (punchRecord['deviceSn']?.toString().isNotEmpty == true
            ? punchRecord['deviceSn']
            : punchRecord['deviceIp'])
        .toString();
    final key = '${dev}_${punchRecord['pin']}_${DateFormat('yyyyMMddHHmmss').format(timestamp)}';
    if (box.containsKey(key)) return true;
    await box.put(key, punchRecord);
    // Bounded: drop the oldest entries past the limit (rare; one pass per 500 extra).
    if (box.length > _unmappedMaxKept + 500) {
      final entries = <MapEntry<dynamic, DateTime>>[];
      for (final k in box.keys) {
        final v = box.get(k);
        final t = v is Map ? DateTime.tryParse(v['timestamp']?.toString() ?? '') : null;
        entries.add(MapEntry(k, t ?? DateTime(2000)));
      }
      entries.sort((a, b) => a.value.compareTo(b.value));
      await box.deleteAll(entries.take(box.length - _unmappedMaxKept).map((e) => e.key));
    }
    return true;
  }

  static Future<int> processPendingUnmappedPunches() async {
    try {
      int remappedCount = 0;

      // 1. Process unmappedPunchesBox
      if (Hive.isBoxOpen(LocalStorageService.unmappedPunchesBox)) {
        final box = Hive.box(LocalStorageService.unmappedPunchesBox);
        final keys = List.from(box.keys);
        var n = 0;
        for (var k in keys) {
          if (++n % 100 == 0) await Future.delayed(Duration.zero); // keep the screen responsive
          final item = box.get(k);
          if (item is Map) {
            final map = Map<String, dynamic>.from(item);
            final pin = map['pin']?.toString() ?? '';
            final tsStr = map['timestamp']?.toString();
            // A kept punch without a usable time is not filed under "now" (that put old
            // punches on today's attendance); it stays until it can be read.
            final ts = tsStr != null ? DateTime.tryParse(tsStr) : null;
            if (ts == null) continue;
            final cred = getCredentialByPin(pin);
            if (cred != null) {
              final src = map['source']?.toString() ?? 'zkteco';
              final loc = map['buildingLocation']?.toString() ?? 'Office';
              // With the device's branch and serial, as a live punch would be recorded.
              await _routePunchToModule(
                cred, ts, loc, src,
                deviceBranch: map['deviceBranchId']?.toString() ?? '',
                deviceSn: map['deviceSn']?.toString() ?? '',
              );
              await box.delete(k);
              remappedCount++;
            }
          }
        }
      }

      // 2. Process any legacy unmapped records in attendanceBox
      if (Hive.isBoxOpen(LocalStorageService.attendanceBox)) {
        final attBox = Hive.box(LocalStorageService.attendanceBox);
        final attKeys = List.from(attBox.keys);
        for (var k in attKeys) {
          final item = attBox.get(k);
          if (item is Map) {
            final map = Map<String, dynamic>.from(item);
            final isUnmapped = map['isMapped'] == false || map['entityType'] == 'unmapped' || map['employeeId'] == null || map['employeeId'] == '';
            if (isUnmapped) {
              final pin = map['pin']?.toString() ?? '';
              final tsStr = (map['timestamp'] ?? map['lastPunchTime'] ?? map['date'])?.toString();
              final ts = tsStr != null ? (DateTime.tryParse(tsStr) ?? DateTime.now()) : DateTime.now();
              final cred = getCredentialByPin(pin);
              if (cred != null) {
                final src = map['source']?.toString() ?? 'zkteco';
                final loc = map['buildingLocation']?.toString() ?? 'Office';
                await _routePunchToModule(cred, ts, loc, src);
                await attBox.delete(k);
                remappedCount++;
              }
            }
          }
        }
      }

      if (remappedCount > 0) {
        debugPrint('[ZkTecoNetworkService] Auto-remapped $remappedCount pending unmapped punches to users');
        await syncAllRecordedAttendanceToFirestore();
      }
      return remappedCount;
    } catch (e) {
      debugPrint('[ZkTecoNetworkService] Error processing unmapped punches: $e');
      return 0;
    }
  }

  /// Retrieves all unmapped punches currently pending assignment.
  static List<Map<String, dynamic>> getUnmappedPunches() {
    if (!Hive.isBoxOpen(LocalStorageService.unmappedPunchesBox)) return [];
    final box = Hive.box(LocalStorageService.unmappedPunchesBox);
    final results = <Map<String, dynamic>>[];
    for (var v in box.values) {
      if (v is Map) {
        results.add(Map<String, dynamic>.from(v));
      }
    }
    return results;
  }

  /// Loads today's punch records from all local boxes (Attendance, Cross-Branch, Unmapped)
  /// so the Live Logs UI displays all recent activity immediately upon opening.
  static List<Map<String, dynamic>> getRecentPunchesToday() {
    final list = <Map<String, dynamic>>[];
    final todayStr = DateFormat('yyyy-MM-dd').format(DateTime.now());

    // 1. Cross-branch punches
    if (Hive.isBoxOpen(LocalStorageService.crossBranchPunchesBox)) {
      final box = Hive.box(LocalStorageService.crossBranchPunchesBox);
      for (final v in box.values) {
        if (v is Map) {
          final m = Map<String, dynamic>.from(v);
          final ts = m['timestamp']?.toString() ?? '';
          if (ts.startsWith(todayStr)) {
            list.add({
              'id': m['id'] ?? m['punchId'],
              'pin': m['pin'] ?? '---',
              'timestamp': ts,
              'deviceIp': m['deviceIp'] ?? '192.168.1.150',
              'deviceSn': m['deviceSn'] ?? '',
              'deviceName': m['deviceName'] ?? 'ZKTeco Scanner',
              'buildingLocation': m['buildingLocation'] ?? 'Office',
              'source': m['source'] ?? 'zkteco',
              'isMapped': true,
              'entityId': m['entityId'],
              'entityName': m['entityName'] ?? 'Employee',
              'entityType': m['entityType'] ?? 'employee',
              'entityBranchName': m['employeeBranchName'] ?? '',
              'deviceBranchName': m['punchBranchName'] ?? '',
              'isCrossBranchPending': m['status'] == 'pending',
              'crossBranchInfo': m,
            });
          }
        }
      }
    }

    // 2. Employee attendance punches from today
    if (Hive.isBoxOpen(LocalStorageService.attendanceBox)) {
      final box = Hive.box(LocalStorageService.attendanceBox);
      for (final v in box.values) {
        if (v is Map) {
          final m = Map<String, dynamic>.from(v);
          final date = m['date']?.toString() ?? '';
          if (date == todayStr) {
            final checkInTs = m['checkInTimestamp']?.toString() ?? m['lastPunchTime']?.toString() ?? '${todayStr}T08:30:00';
            final empName = m['employeeName']?.toString() ?? m['name']?.toString() ?? 'Employee';
            final empId = m['employeeId']?.toString() ?? '';
            final cred = getCredentialByEntityId(empId);

            list.add({
              'id': m['id'] ?? empId,
              'pin': cred?.biometricPin ?? m['pin'] ?? '---',
              'timestamp': checkInTs,
              'deviceIp': '192.168.1.150',
              'deviceName': 'ZKTeco Biometric Scanner',
              'buildingLocation': m['source']?.toString() ?? 'Office',
              'source': m['source']?.toString() ?? 'Biometric Scan',
              'isMapped': true,
              'entityId': empId,
              'entityName': empName,
              'entityType': 'employee',
              'entityBranchId': m['branchId']?.toString() ?? '',
              'entityBranchName': LocalStorageService.getBranchName(m['branchId']?.toString() ?? ''),
              'isCrossBranchPending': false,
              'statusMessage': 'Attendance recorded (${m['status'] ?? 'present'})',
            });
          }
        }
      }
    }

    list.sort((a, b) => (b['timestamp']?.toString() ?? '').compareTo(a['timestamp']?.toString() ?? ''));
    return list;
  }

  /// Calculates today's biometric diagnostics summary (Total Scans, Mapped to Staff, Unmapped)
  static Map<String, dynamic> getTodayPunchDiagnostics([String? branchId]) {
    final punches = getRecentPunchesToday();
    final cleanBranch = (branchId ?? '').toLowerCase().trim();
    
    final filtered = (cleanBranch.isEmpty || cleanBranch == 'all')
        ? punches
        : punches.where((p) {
            final eBranch = (p['entityBranchId'] ?? p['branchId'] ?? '').toString().toLowerCase();
            final dBranch = (p['deviceBranchId'] ?? '').toString().toLowerCase();
            return eBranch.contains(cleanBranch) || dBranch.contains(cleanBranch);
          }).toList();

    int total = filtered.length;
    int mapped = 0;
    int unmapped = 0;
    int crossBranch = 0;

    for (final p in filtered) {
      if (p['isMapped'] == true) {
        mapped++;
      } else {
        unmapped++;
      }
      if (p['isCrossBranchPending'] == true) {
        crossBranch++;
      }
    }

    return {
      'total': total,
      'mapped': mapped,
      'unmapped': unmapped,
      'crossBranch': crossBranch,
      'punches': filtered,
    };
  }

  /// Actively scans local /24 LAN subnets on port 4370 (TCP & UDP ZK handshake)
  /// to detect ZKTeco biometric devices and register or update their Online status.
  static Future<List<BiometricDeviceConfig>> discoverDevicesOnLan({String? branchId}) async {
    if (kIsWeb) return [];
    final effectiveBranch = LocalStorageService.sanitizeBranchId(
      branchId ?? LocalStorageService.getActiveBranchId(),
      fallback: 'karachi',
    );
    final foundIps = <String>{};

    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      final subnets = <String>{};
      for (final iface in interfaces) {
        for (final addr in iface.addresses) {
          final parts = addr.address.split('.');
          if (parts.length == 4 && !addr.address.startsWith('169.254.')) {
            subnets.add('${parts[0]}.${parts[1]}.${parts[2]}');
          }
        }
      }

      final connectPacket = _buildZkPacket(command: 0x03E8, sessionId: 0, replyId: 0);

      Future<void> probeHost(String ip) async {
        // 1. Fast TCP 4370 check
        try {
          final s = await Socket.connect(ip, defaultSocketPort, timeout: const Duration(milliseconds: 350));
          s.destroy();
          foundIps.add(ip);
          return;
        } catch (e, st) { logQuiet(e, st, 'zkteco_network_service#22'); }

        // 2. Fast UDP 4370 ZK handshake check
        _ZkUdpSession? udp;
        try {
          udp = await _ZkUdpSession.create();
          udp.send(connectPacket, ip, defaultSocketPort);
          final reply = await udp.waitForReply(timeout: const Duration(milliseconds: 450));
          if (reply != null && reply.length >= 8) {
            foundIps.add(ip);
          }
        } catch (e, st) { logQuiet(e, st, 'zkteco_network_service#23'); } finally {
          udp?.close();
        }
      }

      for (final subnet in subnets) {
        for (var start = 1; start <= 254; start += 32) {
          final end = (start + 31 > 254) ? 254 : start + 31;
          final batch = <Future<void>>[];
          for (var host = start; host <= end; host++) {
            batch.add(probeHost('$subnet.$host'));
          }
          await Future.wait(batch);
        }
      }
    } catch (e) {
      debugPrint('[ZkTecoNetworkService] LAN scan error: $e');
    }

    final existing = getAllDevices();
    final updatedOrAdded = <BiometricDeviceConfig>[];
    for (final ip in foundIps) {
      final match = existing.where((d) => d.ipAddress == ip).toList();
      if (match.isNotEmpty) {
        await _updateDeviceOnlineStatus(ip);
        updatedOrAdded.add(match.first.copyWith(status: 'Online', lastHeartbeat: DateTime.now()));
      } else {
        final cfg = BiometricDeviceConfig(
          deviceId: 'zk_${ip.replaceAll('.', '_')}',
          deviceName: 'ZKTeco Scanner ($ip)',
          ipAddress: ip,
          port: defaultSocketPort,
          buildingLocation: 'Office',
          branchId: effectiveBranch,
          status: 'Online',
          lastHeartbeat: DateTime.now(),
        );
        await saveDeviceConfig(cfg);
        updatedOrAdded.add(cfg);
      }
    }

    if (updatedOrAdded.isNotEmpty) {
      unawaited(syncAllDevices());
    }
    return updatedOrAdded;
  }

  /// Clears all local historical punches and local attendance records across all boxes
  static Future<void> clearAllLocalAttendanceAndPunches() async {
    try {
      if (Hive.isBoxOpen(LocalStorageService.attendanceBox)) {
        await Hive.box(LocalStorageService.attendanceBox).clear();
      }
      if (Hive.isBoxOpen(LocalStorageService.unmappedPunchesBox)) {
        await Hive.box(LocalStorageService.unmappedPunchesBox).clear();
      }
      if (Hive.isBoxOpen(LocalStorageService.crossBranchPunchesBox)) {
        await Hive.box(LocalStorageService.crossBranchPunchesBox).clear();
      }
      if (Hive.isBoxOpen(LocalStorageService.syncBox)) {
        final box = Hive.box(LocalStorageService.syncBox);
        final keysToDelete = <dynamic>[];
        for (final k in box.keys) {
          final val = box.get(k);
          if (val is Map && (val['type']?.toString().contains('attendance') == true || val['type']?.toString().contains('biometric') == true)) {
            keysToDelete.add(k);
          }
        }
        for (final k in keysToDelete) {
          await box.delete(k);
        }
      }
      if (Hive.isBoxOpen('server_sync_queue')) {
        final box = Hive.box('server_sync_queue');
        final keysToDelete = <dynamic>[];
        for (final k in box.keys) {
          final val = box.get(k);
          if (val is Map && (val['type']?.toString().contains('attendance') == true || val['type']?.toString().contains('biometric') == true)) {
            keysToDelete.add(k);
          }
        }
        for (final k in keysToDelete) {
          await box.delete(k);
        }
      }
      totalPunchesReceivedNotifier.value = 0;
      debugPrint('[ZkTecoNetworkService] 🧹 Successfully cleared all local attendance records, pending queues, and biometric cache.');
    } catch (e) {
      debugPrint('[ZkTecoNetworkService] clearAllLocalAttendanceAndPunches error: $e');
    }
  }
}

/// Shared transport interface for ZKTeco TCP and UDP sessions
abstract class _ZkSession {
  void send(Uint8List data, String ip, int port);
  Future<Uint8List?> waitForReply({Duration timeout = const Duration(seconds: 3)});
  void close();
}

/// Helper class for ZKTeco TCP sessions (port 4370 with 8-byte TCP framing)
class _ZkTcpSession implements _ZkSession {
  final Socket socket;
  final StreamSubscription subscription;
  final StreamController<Uint8List> _controller;
  final List<int> _buffer = [];

  _ZkTcpSession._(this.socket, this.subscription, this._controller);

  static Future<_ZkTcpSession?> connect(String ip, int port, {Duration timeout = const Duration(seconds: 2)}) async {
    try {
      final socket = await Socket.connect(ip, port, timeout: timeout);
      final controller = StreamController<Uint8List>.broadcast();
      late _ZkTcpSession session;
      final sub = socket.listen(
        (chunk) => session._onData(chunk),
        onError: (_) {},
        onDone: () {
          if (!controller.isClosed) controller.close();
        },
      );
      session = _ZkTcpSession._(socket, sub, controller);
      return session;
    } catch (_) {
      return null;
    }
  }

  void _onData(Uint8List chunk) {
    _buffer.addAll(chunk);
    while (_buffer.length >= 8) {
      if (_buffer[0] == 0x50 && _buffer[1] == 0x50 && _buffer[2] == 0x82 && _buffer[3] == 0x7D) {
        final payloadLen = _buffer[4] | (_buffer[5] << 8) | (_buffer[6] << 16) | (_buffer[7] << 24);
        if (_buffer.length < 8 + payloadLen) break;
        final payload = Uint8List.fromList(_buffer.sublist(8, 8 + payloadLen));
        _buffer.removeRange(0, 8 + payloadLen);
        if (!_controller.isClosed) _controller.add(payload);
      } else {
        // Fallback if device sent raw packet without TCP header
        final payload = Uint8List.fromList(_buffer);
        _buffer.clear();
        if (!_controller.isClosed) _controller.add(payload);
        break;
      }
    }
  }

  @override
  void send(Uint8List data, String ip, int port) {
    try {
      final len = data.length;
      final framed = Uint8List(8 + len);
      framed[0] = 0x50;
      framed[1] = 0x50;
      framed[2] = 0x82;
      framed[3] = 0x7D;
      framed[4] = len & 0xFF;
      framed[5] = (len >> 8) & 0xFF;
      framed[6] = (len >> 16) & 0xFF;
      framed[7] = (len >> 24) & 0xFF;
      framed.setRange(8, 8 + len, data);
      socket.add(framed);
    } catch (e, st) { logQuiet(e, st, 'zkteco_network_service#24'); }
  }

  @override
  Future<Uint8List?> waitForReply({Duration timeout = const Duration(seconds: 3)}) async {
    try {
      return await _controller.stream.first.timeout(timeout);
    } catch (_) {
      return null;
    }
  }

  @override
  void close() {
    subscription.cancel();
    if (!_controller.isClosed) _controller.close();
    socket.destroy();
  }
}

/// Helper class for reliable, multi-step ZKTeco UDP sessions without socket listener collisions
class _ZkUdpSession implements _ZkSession {
  final RawDatagramSocket socket;
  final StreamSubscription subscription;
  final StreamController<Uint8List> _controller;

  _ZkUdpSession._(this.socket, this.subscription, this._controller);

  static Future<_ZkUdpSession> create() async {
    final socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
    final controller = StreamController<Uint8List>.broadcast();

    final sub = socket.listen((event) {
      if (event == RawSocketEvent.read) {
        final dg = socket.receive();
        if (dg != null && dg.data.isNotEmpty) {
          final raw = dg.data;
          // Strip 4-byte transport header if present
          if (raw.length > 4 && raw[0] == 0x50 && raw[1] == 0x50 && raw[2] == 0x82 && raw[3] == 0x7D) {
            controller.add(Uint8List.fromList(raw.sublist(4)));
          } else {
            controller.add(Uint8List.fromList(raw));
          }
        }
      }
    });

    return _ZkUdpSession._(socket, sub, controller);
  }

  @override
  void send(Uint8List data, String ip, int port) {
    try {
      socket.send(data, InternetAddress(ip), port);
    } catch (e, st) { logQuiet(e, st, 'zkteco_network_service#25'); }
  }

  @override
  Future<Uint8List?> waitForReply({Duration timeout = const Duration(seconds: 3)}) async {
    try {
      return await _controller.stream.first.timeout(timeout);
    } catch (_) {
      return null;
    }
  }

  @override
  void close() {
    subscription.cancel();
    _controller.close();
    socket.close();
  }
}

