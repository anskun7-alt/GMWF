// lib/realtime/lan_server.dart
//
// CHANGES IN THIS VERSION:
//   1. _handleMessage() now extracts 'username' from identify payload
//      and stores it in _clientInfo.
//   2. getConnectedClients() includes username in returned map.
//   3. onClientConnected callback info map includes username.
//   4. [DEDUP] Server-side _messageId deduplication with 24-hour TTL.
//      Duplicate messages receive an immediate ACK but are NOT processed
//      or broadcast again — eliminates double-processing on reconnect.
//   5. [DEDUP] _purgeOldMessageIds() runs every 10 minutes to keep memory bounded.

import 'package:gmwf/utils/quiet_log.dart';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'dart:async';

import '../config/constants.dart';
import '../services/camp_session_service.dart';
import '../services/local_storage_service.dart';
import '../services/python_runner_service.dart';
import '../utils/network_utils.dart';
import '../services/auto_update_service.dart';
import '../services/cloud/sync_log.dart';
import 'lan_ack_rules.dart';
import 'lan_branch_gate.dart';
import 'lan_old_token_rules.dart';

class LanServer {
  static bool _isRunning = false;
  static bool get isRunning => _isRunning;

  /// Real traffic counters (since process start) used by the server dashboard.
  /// "Out" counts every payload delivered to a device; "in" every message received from one.
  static int trafficMsgsIn = 0;
  static int trafficMsgsOut = 0;
  static int trafficBytesIn = 0;
  static int trafficBytesOut = 0;

  HttpServer? _server;

  final List<WebSocket>                      _clients    = [];
  final Map<String, WebSocket>               _socketById = {};
  final Map<WebSocket, Map<String, dynamic>> _clientInfo = {};
  final Map<WebSocket, String>               _clientIps  = {};

  final int port;
  final String? authToken;

  int _messagesReceived = 0;
  int _messagesSent     = 0;

  RawDatagramSocket? _udpSocket;
  Timer? _udpTimer;

  // ── [DEDUP] Processed message IDs with timestamps for 24-hour TTL ──────────
  // LinkedHashMap preserves insertion order so oldest entries can be purged fast.
  final LinkedHashMap<String, DateTime> _processedMessageIds =
      LinkedHashMap<String, DateTime>();
  static const _dedupTtl       = Duration(hours: 24);
  static const _dedupMaxSize   = 50000; // hard cap to prevent unbounded growth
  Timer? _dedupPurgeTimer;

  /// Messages being saved right now. A resend that arrives meanwhile is ignored without an
  /// ACK: if the save fails, the desk still holds the message and sends it again.
  final Set<String> _inFlightMessageIds = {};

  /// Messages already forwarded, with the desks (clientIds) each one reached. A resend or
  /// duplicate of one goes only to desks that have not had it: forwarding again to all of them
  /// would apply it twice on their screens, and never forwarding again left a token that was
  /// issued while the doctor's desk was reconnecting undelivered until the 5-minute catch-up
  /// (token 01 showing up after 02-04 had been prescribed and dispensed).
  final LinkedHashMap<String, ({Map<String, dynamic> message, Set<String> reached, DateTime at})> _routed =
      LinkedHashMap();
  static const int _maxRoutedTracked = 3000;

  /// Save failures per message id. A message that keeps failing is parked in
  /// [unsavedMessagesBox] after [_maxSaveFailures]; only non-patient events are then ACKed
  /// (see [LanAckRules]). Parked messages are retried every 60 s.
  final Map<String, int> _saveFailures = {};
  static const int _maxSaveFailures = LanAckRules.maxSaveFailures;
  /// Longest a desk message's local save may take before it counts as failed.
  static const Duration _saveTimeout = Duration(seconds: 25);
  static const String unsavedMessagesBox = 'lan_unsaved_messages';

  /// Set by ServerSyncManager once its handler saves incoming messages (to Hive and the cloud
  /// queue). Until then data messages are not ACKed or processed: desks reconnect within
  /// seconds of a server restart, and messages ACKed before the handler existed were lost.
  bool persistenceReady = false;

  // ── [FIX 5] In-memory & disk persisted record version arbiter map ──────────
  final Map<String, int> _recordVersionMap = {};

  // ── Persistent event log (non-token events) ──────────────────────────────────
  // Tokens and stock have their own catch-ups. Everything else a desk can miss while it is
  // off or reconnecting — patient edits, deletes, restrictions lifted, requests approved,
  // users, attendance — used to reach it only through the 10-minute in-memory replay or the
  // 30-minute full resync. Each such event now gets a sequence number and is kept on disk for
  // 7 days; a desk reports the last number it applied when it connects and receives exactly
  // what it missed (also after a server restart). '_logEpoch' identifies this log, so a desk
  // that knew another (reinstalled) server's log starts over instead of skipping events.
  static const String eventLogBox = 'lan_event_log';
  static const Duration _eventLogKeep = Duration(days: 7);
  static const int _maxReplay = 3000;
  Box? _eventLog;
  int _eventSeq = 0;
  String _logEpoch = '';

  static bool isLoggedEventType(String? t) {
    if (t == null || t.isEmpty) return false;
    const tokenOrStock = {
      'save_entry', 'token_created', 'save_prescription', 'prescription_created',
      'dispense_completed', 'update_serial_status', 'save_stock_item', 'delete_stock_item',
      'medicine_registered', 'add_stock', 'add_proforma_stock', 'save_dispensary_charge',
      'save_dispensary_record',
    };
    if (tokenOrStock.contains(t) || t.startsWith('stress_')) return false;
    return t.startsWith('save_') || t.startsWith('delete_') || t.startsWith('request_') ||
        t.startsWith('token_exception') || t.startsWith('token_reversal') ||
        t.startsWith('approve_') || t.startsWith('reject_') || t.startsWith('migrate_') ||
        t.startsWith('restriction') || t.startsWith('workflow_') || t.startsWith('offboard_') ||
        // Restock alerts and their dismissals and supervisor-approved patient edits:
        // a desk that was off when they were sent gets them on reconnect.
        // 'stock_wipe' is NOT logged (2026-12-04): an old wipe re-sent on reconnect would
        // wipe a pool again after it was recounted.
        t.startsWith('restock_') || t == 'patient_edit_approved';
  }

  Future<void> _openEventLog() async {
    try {
      final box = await LocalStorageService.ensureBoxOpen(eventLogBox);
      _eventLog = box;
      var epoch = box.get('_epoch')?.toString() ?? '';
      if (epoch.isEmpty) {
        epoch = '${DateTime.now().microsecondsSinceEpoch}';
        await box.put('_epoch', epoch);
      }
      _logEpoch = epoch;
      final cutoff = DateTime.now().subtract(_eventLogKeep).millisecondsSinceEpoch;
      final old = <dynamic>[];
      var maxSeq = 0;
      for (final k in box.keys) {
        if (k is! int) continue;
        if (k > maxSeq) maxSeq = k;
        final v = box.get(k);
        if (v is Map && (v['at'] as num? ?? 0) < cutoff) old.add(k);
      }
      if (old.isNotEmpty) await box.deleteAll(old);
      _eventSeq = maxSeq;
    } catch (e) {
      vprint('[LanServer] Event log unavailable: $e');
    }
  }

  /// Records [enhanced] in the log and stamps it with its sequence number (before forwarding).
  void _logEvent(Map<String, dynamic> enhanced, String? eventType, String branch) {
    final box = _eventLog;
    if (box == null || !box.isOpen || !isLoggedEventType(eventType)) return;
    final seq = ++_eventSeq;
    enhanced['_logSeq'] = seq;
    enhanced['_logEpoch'] = _logEpoch;
    final copy = Map<String, dynamic>.from(enhanced)..remove('_socketId');
    try {
      box.put(seq, {
        'at': DateTime.now().millisecondsSinceEpoch,
        'branch': branch,
        'from': enhanced['_clientId']?.toString() ?? '',
        'msg': jsonEncode(copy),
      });
    } catch (e, st) { logQuiet(e, st, 'lan_server#1'); }
  }

  /// Sends a (re)connecting desk every logged event after [lastSeq] for its branch.
  Future<void> _replayEventLog(WebSocket socket, int lastSeq, String lastEpoch) async {
    final box = _eventLog;
    if (box == null || !box.isOpen) return;
    final info = _clientInfo[socket];
    if (info == null) return;
    final from = lastEpoch == _logEpoch ? lastSeq : 0;
    if (from >= _eventSeq) return;
    final myBranch = LocalStorageService.sanitizeBranchId((info['branchId'] ?? '').toString(), fallback: '');
    final me = (info['clientId'] ?? '').toString();
    final keys = box.keys.whereType<int>().where((k) => k > from).toList()..sort();
    final start = keys.length > _maxReplay ? keys.length - _maxReplay : 0;
    var sent = 0;
    for (var i = start; i < keys.length; i++) {
      if (socket.readyState != WebSocket.open) return;
      final v = box.get(keys[i]);
      if (v is! Map) continue;
      final b = LocalStorageService.sanitizeBranchId((v['branch'] ?? '').toString(), fallback: '');
      if (b.isNotEmpty && b != 'all' && myBranch.isNotEmpty && b != myBranch) continue;
      if (me.isNotEmpty && v['from'] == me) continue; // its own event
      try {
        final m = jsonDecode(v['msg'].toString());
        if (m is Map<String, dynamic>) {
          m['isCatchUp'] = true;
          m['_eventLogReplay'] = true;
          socket.add(jsonEncode(m));
          countTraffic('out event-log replay');
          sent++;
        }
      } catch (e, st) { logQuiet(e, st, 'lan_server#2'); }
      if (sent % 100 == 0) await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    // Tell the desk where the log stands, so it can record it even if nothing was for it.
    try {
      socket.add(jsonEncode({'event_type': 'event_log_position', '_logSeq': _eventSeq, '_logEpoch': _logEpoch}));
    } catch (e, st) { logQuiet(e, st, 'lan_server#3'); }
    if (sent > 0) vprint('[LanServer] 📜 Replayed $sent missed event(s) to ${info['username']} (after #$from)');
  }

  /// Client -> server control messages that no other device needs (see _handleMessage).
  static const Set<String> _serverOnlyEventTypes = {
    'ack_serials', 'ack_stock_items', 'message_ack', 'request_catch_up', 'request_full_lan_sync',
  };

  // ── Token number issuer ───────────────────────────────────────────────────
  // Each desk used to number tokens from its own records (highest it had seen + 1). Two desks
  // issuing before they had received each other's token gave two patients the same number,
  // and their records then merged: the dispenser saw one patient's medicines for the other.
  // Desks now ask here first, so numbers are handed out one at a time for the whole LAN.

  /// Highest sequence issued per serial prefix ('301026M-HAJI').
  final Map<String, int> _lastIssuedSeq = {};

  /// This server's branch, added to the UDP beacon ("…I_AM:<ip>:<port>:<branch>"; older
  /// desks read only ip:port), so a desk never joins another branch's server on a shared LAN.
  String? branchId;
  /// requestId → number already given, so a desk's retry gets the same number (insertion
  /// ordered; oldest dropped past 2000).
  final Map<String, int> _reservedByRequest = {};

  /// socketId → today's tokens that desk has not confirmed (set by the server's catch-up pass
  /// every few seconds, sent back with each pong).
  final Map<String, int> _unconfirmedBySocket = {};
  void reportUnconfirmedTokens(String socketId, int count) {
    _unconfirmedBySocket[socketId] = count;
    if (_unconfirmedBySocket.length > 200) _unconfirmedBySocket.remove(_unconfirmedBySocket.keys.first);
  }

  static final RegExp _serialParts = RegExp(r'^(\d{6}[A-Z]?-[A-Z0-9_]+)-(\d{1,4})$');

  void _noteIssuedSerial(String? serial) {
    final m = _serialParts.firstMatch((serial ?? '').trim().toUpperCase());
    if (m == null) return;
    final prefix = m.group(1)!;
    final seq = int.parse(m.group(2)!);
    // Ignore legacy test tokens > 999 so today's sequence stays strictly 001..999
    if (seq > 999) return;
    if (seq > (_lastIssuedSeq[prefix] ?? 0)) _lastIssuedSeq[prefix] = seq;
  }

  /// First request for a prefix since this server started: also count the tokens already
  /// stored on this PC, so a restart never hands out a number again.
  void _seedIssuedSeq(String prefix) {
    if (_lastIssuedSeq.containsKey(prefix)) return;
    _lastIssuedSeq[prefix] = 0;
    try {
      if (!Hive.isBoxOpen(LocalStorageService.entriesBox)) return;
      for (final v in Hive.box(LocalStorageService.entriesBox).values) {
        if (v is Map) _noteIssuedSerial(v['serial']?.toString());
      }
    } catch (e, st) { logQuiet(e, st, 'lan_server#4'); }
    // A reversed token's number is not free again (it is gone from the entries above).
    try {
      for (final s in LocalStorageService.reversedSerials()) {
        _noteIssuedSerial(s);
      }
    } catch (e, st) { logQuiet(e, st, 'lan_server#5'); }
  }

  void _reserveSerial(WebSocket socket, Map<String, dynamic> data) {
    final prefix = (data['prefix'] ?? '').toString().trim().toUpperCase();
    final requestId = data['requestId']?.toString();
    if (prefix.isEmpty || requestId == null || requestId.isEmpty) return;
    _seedIssuedSeq(prefix);
    // A desk re-sends the same request while it waits; answer it with the same number.
    final int seq;
    final repeated = _reservedByRequest[requestId];
    if (repeated != null) {
      seq = repeated;
    } else {
      var proposed = (data['proposed'] as num?)?.toInt() ?? 0;
      if (proposed > 999) proposed = 0;
      final last = _lastIssuedSeq[prefix] ?? 0;
      var candidate = proposed > last ? proposed : last + 1;
      if (candidate > 999) candidate = 999;
      seq = candidate;
      _lastIssuedSeq[prefix] = seq;
      _reservedByRequest[requestId] = seq;
      if (_reservedByRequest.length > 2000) {
        _reservedByRequest.remove(_reservedByRequest.keys.first);
      }
    }
    try {
      socket.add(jsonEncode({
        'event_type': 'serial_reserved',
        'requestId':  requestId,
        'prefix':     prefix,
        'seq':        seq,
      }));
    } catch (e, st) { logQuiet(e, st, 'lan_server#6'); }
  }

  // ── Dispense approval: one counter per token ──────────────────────────────
  // Two counters clicking "Dispense" within a second both passed their own local check (each
  // PC reads its own copy) and both dispensed and deducted stock. Now the dispensing desk asks
  // this server first; the server is the single place that decides. A lock lasts until the
  // dispense_completed arrives (the token is then dispensed and every later request is refused)
  // or 90 s pass (the desk gave up or crashed).
  final Map<String, ({String holder, String holderName, DateTime at})> _dispenseLocks = {};
  static const Duration _dispenseLockTtl = Duration(seconds: 90);

  static String _dispenseKey(String serial) {
    var s = serial.trim().toUpperCase();
    final m = RegExp(r'(\d{6}[A-Z]?-[A-Z0-9_]+-\d{1,4})$').firstMatch(s);
    if (m != null) s = m.group(1)!;
    return s;
  }

  bool _isDispensedHere(String branch, String serial) {
    try {
      if (!Hive.isBoxOpen(LocalStorageService.entriesBox)) return false;
      final box = Hive.box(LocalStorageService.entriesBox);
      final b = branch.toLowerCase().trim();
      for (final k in ['$b-$serial', '${LocalStorageService.sanitizeBranchId(b)}-$serial', serial]) {
        final v = box.get(k);
        if (v is Map && (v['dispenseStatus'] ?? '').toString().toLowerCase() == 'dispensed') return true;
      }
    } catch (e, st) { logQuiet(e, st, 'lan_server#7'); }
    return false;
  }

  void _beginDispense(WebSocket socket, String socketId, Map<String, dynamic> data) {
    final requestId = data['requestId']?.toString();
    final serialRaw = (data['serial'] ?? '').toString();
    if (requestId == null || requestId.isEmpty || serialRaw.trim().isEmpty) return;
    final key = _dispenseKey(serialRaw);
    final branch = (data['branchId'] ?? _clientInfo[socket]?['branchId'] ?? '').toString();
    final me = (_clientInfo[socket]?['clientId'] ?? data['_clientId'] ?? socketId).toString();
    final myName = (_clientInfo[socket]?['username'] ?? '').toString();
    final now = DateTime.now();

    String result;
    String? holderName;
    if (_isDispensedHere(branch, key)) {
      result = 'already_dispensed';
    } else {
      final held = _dispenseLocks[key];
      if (held == null || held.holder == me || now.difference(held.at) > _dispenseLockTtl) {
        _dispenseLocks[key] = (holder: me, holderName: myName, at: now);
        result = 'granted';
      } else {
        result = 'held';
        holderName = held.holderName;
      }
    }
    if (_dispenseLocks.length > 500) {
      _dispenseLocks.removeWhere((_, v) => now.difference(v.at) > _dispenseLockTtl);
    }
    try {
      socket.add(jsonEncode({
        'event_type': 'dispense_lock',
        'requestId': requestId,
        'serial': key,
        'result': result,
        if (holderName != null && holderName.isNotEmpty) 'holder': holderName,
      }));
    } catch (e, st) { logQuiet(e, st, 'lan_server#8'); }
  }

  // ── [LIVENESS] Track last active timestamp for each socket to evict silent/dead sockets ──
  final Map<WebSocket, DateTime> _lastActiveTimes = {};
  Timer? _heartbeatTimer;

  // Staged messages received before client completed 'identify' handshake
  final Map<WebSocket, List<String>> _stagedPreHandshakeMessages = {};
  String? _serverIp;
  String? get serverIp => _serverIp;

  // ── Callbacks ──────────────────────────────────────────────────────────────
  Function(String socketId, Map<String, dynamic> info)? onClientConnected;
  Function(String socketId)?                             onClientDisconnected;
  Function(Map<String, dynamic>)?                        onMessageReceived;
  Function(String socketId)?                             onClientActivity;

  LanServer({this.port = AppNetwork.websocketPort, this.authToken});

  int get clientCount      => _clientInfo.length;
  int get messagesReceived => _messagesReceived;
  int get messagesSent     => _messagesSent;

  // ── Start ──────────────────────────────────────────────────────────────────
  Future<void> start(String? forcedIp) async {
    try {
      await _openEventLog();
      _server = await HttpServer.bind(
          InternetAddress.anyIPv4, port, shared: true);
      _isRunning = true;

      final ipShown = forcedIp ?? 'your-LAN-IP';
      _serverIp = ipShown;
      vprint('╔════════════════════════════════════════════════════════════╗');
      vprint('║ LAN WebSocket Server STARTED                               ║');
      vprint('║ Listening: 0.0.0.0:$port  (share $ipShown:$port)          ║');
      vprint('╚════════════════════════════════════════════════════════════╝');

      _server!.listen((HttpRequest request) async {
        // Handle preflight requests for Chrome/Edge Private Network Access (PNA)
        if (request.method == 'OPTIONS') {
          request.response
            ..headers.add('Access-Control-Allow-Origin', '*')
            ..headers.add('Access-Control-Allow-Methods', 'GET, POST, OPTIONS')
            ..headers.add('Access-Control-Allow-Headers', 'Origin, Content-Type, Accept')
            ..headers.add('Access-Control-Allow-Private-Network', 'true')
            ..statusCode = HttpStatus.noContent
            ..close();
          return;
        }

        if (WebSocketTransformer.isUpgradeRequest(request)) {
          try {
            final clientIp = request.connectionInfo?.remoteAddress.address ?? '';
            final socket = await WebSocketTransformer.upgrade(request);
            _addClient(socket, clientIp);
          } catch (e) {
            vprint('WebSocket upgrade failed: $e');
            request.response
              ..statusCode = HttpStatus.internalServerError
              ..write('WebSocket upgrade failed')
              ..close();
          }
        } else {
          // Serve Flutter Web static files if build/web exists, or return health check
          final pathStr = request.uri.path == '/' ? '/index.html' : request.uri.path;
          final webDir  = Directory('build/web');
          final webFile = File('${webDir.path}$pathStr');

          if (await webDir.exists() && await webFile.exists()) {
            try {
              request.response.headers
                ..add('Access-Control-Allow-Origin', '*')
                ..add('Access-Control-Allow-Private-Network', 'true')
                ..contentType = _getContentType(pathStr);
              await webFile.openRead().pipe(request.response);
              return;
            } catch (e, st) { logQuiet(e, st, 'lan_server#9'); }
          }

          // HTTP endpoint: return connected client details
          if (request.uri.path == '/api/clients' || request.uri.path == '/clients') {
            request.response
              ..headers.add('Access-Control-Allow-Origin', '*')
              ..headers.add('Access-Control-Allow-Private-Network', 'true')
              ..headers.contentType = ContentType.json
              ..statusCode = HttpStatus.ok
              ..write(jsonEncode({
                'serverIp': _serverIp ?? ipShown,
                'port': port,
                'clientsCount': _clientInfo.length,
                'clients': getConnectedClients(),
                'timestamp': DateTime.now().toIso8601String(),
              }))
              ..close();
            return;
          }

          // HTTP health-check — LanDiscovery._verify() looks for 'GMWF'.
          request.response
            ..headers.add('Access-Control-Allow-Origin', '*')
            ..headers.add('Access-Control-Allow-Private-Network', 'true')
            ..statusCode = HttpStatus.ok
            ..write('GMWF LAN Token Server — ws://$ipShown:$port')
            ..close();
        }
      });

      _startUdpBroadcast(ipShown);
      _startDedupPurgeTimer();
      _startHeartbeatChecker();

      if (!kIsWeb) {
        if (!PythonRunnerService.instance.isRunning) {
          unawaited(PythonRunnerService.instance.initAutoStart().catchError((e) {
            if (kDebugMode) vprint('[LanServer] Auto-start Python daemon warning: $e');
            return false;
          }));
        }
      }

    } catch (e) {
      vprint('╔════════════════════════════════════════════════════════════╗');
      vprint('║ FAILED TO START LAN SERVER on port $port                   ║');
      vprint('║ Error: $e');
      vprint('╚════════════════════════════════════════════════════════════╝');
      rethrow;
    }
  }

  // ── [LIVENESS] Evict dead sockets that have gone silent ─────────────────────
  void _startHeartbeatChecker() {
    _heartbeatTimer?.cancel();
    var lastTick = DateTime.now();
    _heartbeatTimer = Timer.periodic(const Duration(seconds: 10), (_) {
      final now = DateTime.now();
      // A late tick means this server's UI thread was frozen: the desks' pings from that time
      // are still queued, so silence is not evidence of a dead desk. Evict on the next tick.
      final lateTick = now.difference(lastTick) > const Duration(seconds: 20);
      lastTick = now;
      final deadSockets = <WebSocket>[];
      for (final client in List<WebSocket>.from(_clients)) {
        if (client.readyState != WebSocket.open) {
          deadSockets.add(client);
          continue;
        }
        final lastActive = _lastActiveTimes[client];
        if (lastActive != null) {
          if (now.difference(lastActive) > const Duration(seconds: 15)) {
            try {
              client.add(jsonEncode({
                'type': 'ping',
                'event_type': 'ping',
                'serverEpoch': now.millisecondsSinceEpoch,
              }));
            } catch (_) {
              deadSockets.add(client);
            }
          }
          // Desks ping every 5 s. Only evict sockets truly silent for >60 s so normal
          // Wi-Fi jitter or busy Flutter renders never cause false disconnects.
          if (!lateTick && now.difference(lastActive) > const Duration(seconds: 60)) {
            deadSockets.add(client);
          }
        }
      }
      for (final dead in deadSockets) {
        final sid = dead.hashCode.toString();
        vprint('[LanServer] ⏱️ Client $sid closed/timed out — evicting');
        // dart:io rejects 1001 ("close code must be 1000 or in the range 3000-4999", seen in
        // gmwf_crash.log), so the dead socket was never closed.
        try { dead.close(4000, 'Liveness timeout'); } catch (e, st) { logQuiet(e, st, 'lan_server#10'); }
        _removeClient(dead);
      }
    });
  }

  void updateServerIp(String newIp) {
    if (newIp.isNotEmpty && newIp != _serverIp) {
      if (kDebugMode) vprint('[LanServer] 🔄 Updating server IP from $_serverIp to $newIp');
      _serverIp = newIp;
    }
  }

  // ── Second-server detection ────────────────────────────────────────────────
  // Two PCs running GMWF as server on one network split the desks between them (reception on
  // one, doctor on the other): tokens "never arrived", then came in a burst — including ones
  // already prescribed or dispensed on the other server — and both servers issued the same
  // token numbers. Every server now listens for other servers' beacons so the dashboard can
  // say which PC to stop.
  RawDatagramSocket? _peerWatchSocket;

  /// Other GMWF servers heard on this network: IP -> (branch they announce, last heard).
  static final ValueNotifier<Map<String, ({String branch, DateTime at})>> otherServers =
      ValueNotifier(const {});

  /// Other servers heard in the last 30 s.
  static Map<String, ({String branch, DateTime at})> get activeOtherServers {
    final cutoff = DateTime.now().subtract(const Duration(seconds: 30));
    return Map.fromEntries(otherServers.value.entries.where((e) => e.value.at.isAfter(cutoff)));
  }

  Future<void> _startPeerServerWatch() async {
    if (_peerWatchSocket != null) return;
    try {
      final sock = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        AppNetwork.udpBroadcastPort,
        reuseAddress: true,
        reusePort: !Platform.isWindows,
      );
      _peerWatchSocket = sock;
      sock.listen((ev) {
        if (ev != RawSocketEvent.read) return;
        final dg = sock.receive();
        if (dg == null) return;
        final msg = utf8.decode(dg.data, allowMalformed: true).trim();
        if (!msg.startsWith(AppNetwork.udpMessagePrefix)) return;
        final parts = msg.substring(AppNetwork.udpMessagePrefix.length).split(':');
        final ip = parts.isNotEmpty ? parts[0].trim() : '';
        if (ip.isEmpty || ip == _serverIp || ip == '127.0.0.1') return;
        // A beacon sent from this same PC (another adapter) is not another server.
        if (dg.address.address == _serverIp) return;
        final br = parts.length > 2 ? parts[2].trim() : '';
        final isNew = !otherServers.value.containsKey(ip);
        otherServers.value = {...otherServers.value, ip: (branch: br, at: DateTime.now())};
        if (isNew) {
          vprint('[LanServer] ⚠️ ANOTHER GMWF SERVER is running on this network at $ip '
              '(branch "${br.isEmpty ? '?' : br}"). Desks will split between the two servers — stop one of them.');
        }
      });
    } catch (e) {
      vprint('[LanServer] Could not watch for other servers: $e');
    }
  }

  // ── UDP Broadcast ──────────────────────────────────────────────────────────
  void _startUdpBroadcast(String ipShown) {
    unawaited(_startPeerServerWatch());
    try {
      RawDatagramSocket.bind(InternetAddress.anyIPv4, 0).catchError((Object e) async {
        // No network yet when the server started: the try/catch around this cannot see a
        // failure that comes later, so it went to the crash log and the 5 s beacon never
        // started. One more try shortly after.
        vprint('[LanServer] beacon socket could not open: $e. Trying again in 5 s.');
        await Future<void>.delayed(const Duration(seconds: 5));
        return RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      }).then((socket) {
        if (!_isRunning) {
          socket.close();
          return;
        }
        socket.broadcastEnabled = true;
        _udpSocket = socket;
        
        final broadcastAddr = InternetAddress('255.255.255.255');
        int checkCounter = 0;

        Future<void> sendBeacon() async {
          try {
            // Periodically check primary LAN IP to pick up DHCP changes (e.g. .38 -> .40)
            checkCounter++;
            if (checkCounter % 3 == 0) {
              final liveIp = await getPrimaryLanIp();
              if (liveIp != null && liveIp.isNotEmpty && liveIp != _serverIp) {
                vprint('[LanServer] 🔄 Live IP changed: $_serverIp -> $liveIp. Updating broadcast.');
                _serverIp = liveIp;
              }
            }

            final activeIp = _serverIp ?? ipShown;
            final b = LocalStorageService.sanitizeBranchId(branchId, fallback: '');
            final payload = utf8.encode('${AppNetwork.udpMessagePrefix}$activeIp:$port${b.isNotEmpty ? ':$b' : ''}');

            _udpSocket?.send(payload, broadcastAddr, AppNetwork.udpBroadcastPort);
            final localSubnets = await getAllLanSubnets();
            for (final sub in localSubnets) {
              try {
                _udpSocket?.send(payload, InternetAddress('$sub.255'), AppNetwork.udpBroadcastPort);
              } catch (e, st) { logQuiet(e, st, 'lan_server#11'); }
            }
          } catch (e) {
            if (kDebugMode) vprint('[LanServer] UDP send error: $e');
          }
        }

        // Send immediately when server opens (and a quick startup burst at 1.5s and 3s)
        // so waiting client desks discover a late-starting server within <1 second.
        unawaited(sendBeacon());
        Timer(const Duration(milliseconds: 1500), () {
          if (_isRunning) unawaited(sendBeacon());
        });
        Timer(const Duration(milliseconds: 3000), () {
          if (_isRunning) unawaited(sendBeacon());
        });

        // 5 s steady-state periodic announcement.
        _udpTimer = Timer.periodic(const Duration(seconds: 5), (_) {
          unawaited(sendBeacon());
        });
        vprint('[LanServer] UDP Broadcaster started for $ipShown.');
      }).catchError((Object e) {
        vprint('[LanServer] beacon not started: $e (desks still find the server by scanning)');
      });
    } catch (e) {
      vprint('[LanServer] Failed to start UDP broadcast: $e');
    }
  }

  // ── [DEDUP] Purge processed-ID map every 10 minutes ───────────────────────
  void _startDedupPurgeTimer() {
    _dedupPurgeTimer?.cancel();
    _dedupPurgeTimer = Timer.periodic(const Duration(minutes: 10), (_) {
      _purgeOldMessageIds();
    });
    _unsavedRetryTimer?.cancel();
    _unsavedRetryTimer = Timer.periodic(const Duration(seconds: 60), (_) {
      unawaited(_retryUnsavedMessages());
    });
  }

  Timer? _unsavedRetryTimer;
  bool _retryingUnsaved = false;

  /// Replays parked messages ([unsavedMessagesBox]) through the normal handler; each one
  /// that saves is removed. Runs every 60 s while the server runs.
  Future<void> _retryUnsavedMessages() async {
    if (_retryingUnsaved || !persistenceReady || onMessageReceived == null) return;
    _retryingUnsaved = true;
    try {
      final box = Hive.isBoxOpen(unsavedMessagesBox)
          ? Hive.box(unsavedMessagesBox)
          : await Hive.openBox(unsavedMessagesBox);
      if (box.isEmpty) return;
      var saved = 0, failed = 0;
      for (final key in box.keys.toList()) {
        if (_inFlightMessageIds.contains(key.toString())) continue;
        final raw = box.get(key);
        final msg = raw is Map ? raw['message'] : null;
        if (msg is! Map) continue;
        try {
          final message = Map<String, dynamic>.from(jsonDecode(jsonEncode(msg)) as Map);
          final pending = onMessageReceived?.call(message);
          if (pending is Future) await pending.timeout(_saveTimeout);
          await box.delete(key);
          _saveFailures.remove(key.toString());
          saved++;
        } catch (e) {
          failed++;
        }
        await Future<void>.delayed(Duration.zero);
      }
      if (saved > 0 || failed > 0) {
        SyncLog.write('LAN server: retried parked messages — $saved saved, $failed still failing, '
            '${box.length} left in $unsavedMessagesBox');
      }
    } catch (e) {
      SyncLog.write('LAN server: parked-message retry error: $e');
    } finally {
      _retryingUnsaved = false;
    }
  }

  void _purgeOldMessageIds() {
    final cutoff = DateTime.now().subtract(_dedupTtl);
    // Remove entries older than TTL (LinkedHashMap is insertion-ordered).
    _processedMessageIds.removeWhere((_, ts) => ts.isBefore(cutoff));

    // Hard cap — remove oldest entries first if still over size limit.
    if (_processedMessageIds.length > _dedupMaxSize) {
      final overflow = _processedMessageIds.length - _dedupMaxSize;
      final keysToRemove = _processedMessageIds.keys.take(overflow).toList();
      for (final k in keysToRemove) {
        _processedMessageIds.remove(k);
      }
    }
    vprint('[LanServer] Dedup purge: ${_processedMessageIds.length} IDs retained');
  }

  // ── Add client ─────────────────────────────────────────────────────────────
  void _addClient(WebSocket socket, [String ipAddress = '']) {
    final socketId = socket.hashCode.toString();
    _clients.add(socket);
    _socketById[socketId] = socket;
    _lastActiveTimes[socket] = DateTime.now();
    if (ipAddress.isNotEmpty) {
      _clientIps[socket] = ipAddress;
    }

    vprint('╔════════════════════════════════════════════════════════════╗');
    vprint('║ NEW CLIENT CONNECTED  Socket: $socketId IP: ${ipAddress.isEmpty ? 'Unknown' : ipAddress} '
        'Total: ${_clients.length}');
    vprint('╚════════════════════════════════════════════════════════════╝');

    // Ask the new client to identify itself.
    socket.add(jsonEncode({
      'event_type': 'identify_request',
      'timestamp':  DateTime.now().toIso8601String(),
      'message':    'Please identify your role and branch',
    }));

    socket.listen(
      (message) => _handleMessage(socket, socketId, message),
      onDone:  () => _removeClient(socket),
      onError: (_) => _removeClient(socket),
    );
  }

  // ── Stress-test support (used by StressTestEngine) ───────────────────────────
  /// Set by the engine while a test runs; receives every `stress_*` message from a device.
  void Function(String socketId, Map<String, dynamic> message)? onStressMessage;

  /// Identified, open client connections right now.
  List<Map<String, dynamic>> stressClientSnapshot() {
    final out = <Map<String, dynamic>>[];
    _clientInfo.forEach((ws, info) {
      if (info['identified'] != true || ws.readyState != WebSocket.open) return;
      out.add({
        'socketId': ws.hashCode.toString(),
        'role': info['role'],
        'username': info['username'],
        'clientId': info['clientId'],
        'ip': info['ipAddress'],
        'branchId': info['branchId'],
      });
    });
    return out;
  }

  // ── Handle message ─────────────────────────────────────────────────────────
  void _handleMessage(WebSocket socket, String socketId, dynamic message) {
    _lastActiveTimes[socket] = DateTime.now();
    onClientActivity?.call(socketId);
    if (message is! String) return;
    trafficMsgsIn++;
    trafficBytesIn += message.length;
    final trimmed = message.trim();

    // Ping / pong keep-alive.
    if (trimmed == 'ping' || trimmed == '{"type":"ping"}') {
      socket.add(jsonEncode({
        'type': 'pong',
        'event_type': 'pong',
        'serverEpoch': DateTime.now().millisecondsSinceEpoch,
      }));
      return;
    }
    if (trimmed == 'pong' || trimmed == '{"type":"pong"}') return;

    try {
      final data      = jsonDecode(message) as Map<String, dynamic>;
      final eventType = (data['event_type'] ?? data['type']) as String?;
      _messagesReceived++;

      // ── Ping / Pong keep-alive inside JSON payload ────────────────────────
      if (eventType == 'ping' || data['type'] == 'ping') {
        socket.add(jsonEncode({
          'type': 'pong',
          'event_type': 'pong',
          'serverEpoch': DateTime.now().millisecondsSinceEpoch,
          // Today's tokens this desk has not confirmed yet (see reportUnconfirmedTokens).
          if (_unconfirmedBySocket.containsKey(socketId))
            'unconfirmedTokens': _unconfirmedBySocket[socketId],
        }));
        return;
      }
      if (eventType == 'pong' || data['type'] == 'pong') return;

      // ── Auth handshake ───────────────────────────────────────────────────
      if (eventType == 'auth_handshake' || data['type'] == 'auth_handshake') {
        final clientToken = (data['authToken'] ?? data['token'])?.toString();
        if (authToken != null && authToken!.isNotEmpty && clientToken != authToken) {
          vprint('[LanServer] ❌ Auth handshake failed for client $socketId — invalid token');
          socket.add(jsonEncode({'type': 'error', 'message': 'Auth Failed: Invalid token'}));
          socket.close(4001, 'Auth Failed'); // dart:io allows 1000 or 3000-4999 only
          return;
        }
        socket.add(jsonEncode({'type': 'auth_ack', 'status': 'authenticated'}));
        return;
      }

      // Traffic breakdown (see takeTrafficSummary): which desk sends what, how often.
      final who = (_clientInfo[socket]?['username'] ?? data['_clientId'] ?? socketId).toString();
      countTraffic('in ${eventType ?? '?'} from $who');

      // ── Stress-test replies (probe / token / cleanup acks) ───────────────────
      // Handled by StressTestEngine only: never saved, routed to other devices, or queued.
      if (eventType != null && eventType.startsWith('stress_')) {
        onStressMessage?.call(socketId, data);
        return;
      }
      // A stress-test token sent back as a real event (a device still holding leftovers from
      // an interrupted test) is dropped: never saved, broadcast to other devices or queued.
      if (LocalStorageService.isStressTestMessage(data)) {
        return;
      }

      // ── Connected clients query ──────────────────────────────────────────
      if (eventType == 'get_connected_clients' || data['type'] == 'get_connected_clients') {
        socket.add(jsonEncode({
          'event_type': 'connected_clients_response',
          'serverIp': _serverIp ?? '',
          'port': port,
          'clientsCount': _clientInfo.length,
          'clients': getConnectedClients(),
          'timestamp': DateTime.now().toIso8601String(),
        }));
        return;
      }

      // ── Identify handshake ────────────────────────────────────────────────
      if (eventType == 'identify') {
        final clientProtocol = (data['protocolVersion'] as num?)?.toInt() ?? 1;
        if (clientProtocol < AutoUpdateService.minProtocolVersion) {
          vprint('[LanServer] ❌ Protocol version mismatch for client $socketId (protocol v$clientProtocol < ${AutoUpdateService.minProtocolVersion}). Rejecting connection.');
          socket.add(jsonEncode({
            'type': 'error',
            'event_type': 'version_mismatch',
            'code': 'VERSION_MISMATCH_REJECTED',
            'message': 'This PC runs an older GMWF version than the server '
                '(server ${AutoUpdateService.currentVersion}). Update GMWF on this PC to connect.',
          }));
          socket.close(4008, 'VERSION_MISMATCH_REJECTED'); // dart:io allows 1000 or 3000-4999 only
          return;
        }

        final role     = data['role']     as String?;
        final branchId = data['branchId'] as String?;
        final clientId = data['_clientId'] as String?;
        // Extract username sent by client; fall back to role label.
        final username = (data['username'] as String?)?.trim().isNotEmpty == true
            ? data['username'] as String
            : role ?? 'unknown';

        final socketIp = _clientIps[socket] ?? '';
        final payloadIp = (data['ipAddress'] ?? data['ip'] ?? data['deviceIp'] ?? '').toString().trim();
        final ipAddress = socketIp.isNotEmpty
            ? socketIp
            : (payloadIp.isNotEmpty ? payloadIp : '127.0.0.1');

        if (role != null && branchId != null) {
          final normRole = role.toLowerCase().trim();
          final normBranch = branchId.toLowerCase().trim();

          // Own branch only (user, 2026-12-09): a desk logged in to another branch is turned
          // away (HQ Manager / Chairman / CEO excepted). It then works through the cloud as a
          // PC with no LAN server, under its own branch.
          if (!LanBranchGate.deskMayConnect(serverBranch: this.branchId, deskBranch: normBranch, role: normRole)) {
            final who = '$normBranch/$normRole/${(data['username'] ?? '').toString()}';
            final last = _refusedLoggedAt[who];
            if (last == null || DateTime.now().difference(last) > const Duration(minutes: 30)) {
              _refusedLoggedAt[who] = DateTime.now();
              SyncLog.write('[LanServer] refused desk of branch "$normBranch" (role $normRole, '
                  '${(data['username'] ?? '').toString()}) on the ${this.branchId} server');
            }
            try {
              socket.add(jsonEncode({
                'event_type': LanBranchGate.deskRefusedEvent,
                'serverBranch': this.branchId,
                'deskBranch': normBranch,
                'message': 'This LAN server is for ${this.branchId} only. This PC is signed in to '
                    '$normBranch, so it works through the internet instead.',
              }));
            } catch (e, st) { logQuiet(e, st, 'lan_server#branch_refused'); }
            socket.close(LanBranchGate.deskRefusedCloseCode, 'BRANCH_REFUSED');
            return;
          }
          final platform = (data['platform'] as String?)?.trim().toLowerCase() ?? 'unknown';

          // DEDUPLICATION: Remove any stale socket ONLY if the exact same clientId is reconnecting
          final staleSockets = <WebSocket>[];
          _clientInfo.forEach((ws, oldInfo) {
            if (ws != socket) {
              final sameClient = clientId != null && clientId.isNotEmpty && oldInfo['clientId'] == clientId;
              if (sameClient) {
                staleSockets.add(ws);
              }
            }
          });

          for (final oldWs in staleSockets) {
            try { oldWs.close(); } catch (e, st) { logQuiet(e, st, 'lan_server#12'); }
            _clients.remove(oldWs);
            _socketById.remove(oldWs.hashCode.toString());
            _clientInfo.remove(oldWs);
            _clientIps.remove(oldWs);
            onClientDisconnected?.call(oldWs.hashCode.toString());
          }

          // Desks send identify again on the live socket whenever a screen starts the
          // connection. Treating that as a new client reset the server's per-socket "seen" set
          // and pushed the whole day again each time.
          final effectiveClientBranch = (this.branchId != null && this.branchId!.trim().isNotEmpty)
              ? this.branchId!.toLowerCase().trim()
              : normBranch;

          final prevInfo = _clientInfo[socket];
          final reIdentify = prevInfo != null &&
              prevInfo['identified'] == true &&
              prevInfo['role'] == normRole &&
              prevInfo['branchId'] == effectiveClientBranch;

          final info = {
            'role':        normRole,
            'branchId':    effectiveClientBranch,
            // The branch the desk itself is logged in to (branchId above is the server's).
            // The catch-up must look up THIS branch's tokens: with a server whose branch was
            // set wrong it searched the server's branch and never re-sent the desk's tokens.
            'deskBranch':  normBranch,
            'username':    username,
            'clientId':    clientId,
            'platform':    platform,
            'ipAddress':   ipAddress,
            'identified':  true,
            'connectedAt': DateTime.now().toIso8601String(),
          };
          _clientInfo[socket] = info;

          vprint('╔════════════════════════════════════════════════════════════╗');
          vprint('║ CLIENT IDENTIFIED  Socket: $socketId  IP: $ipAddress');
          vprint('║ Role: $role  Branch: $effectiveClientBranch  Username: $username');
          vprint('║ Total identified: ${_clientInfo.length}');
          vprint('╚════════════════════════════════════════════════════════════╝');

          // Confirm identification to client.
          socket.add(jsonEncode({
            'event_type':   'identified',
            'role':         role,
            'branchId':     effectiveClientBranch,
            'serverBranch': this.branchId ?? effectiveClientBranch,
            'username':     username,
            'clientId':     clientId,
            'timestamp':    DateTime.now().toIso8601String(),
            'serverEpoch':  DateTime.now().millisecondsSinceEpoch,
          }));

          if (!reIdentify) onClientConnected?.call(socketId, info);
          _broadcastClientCount();
          if (!reIdentify) _forwardMissedTo(socket);
          // Every logged (non-token) event this desk missed since its last applied number.
          if (!reIdentify) {
            unawaited(_replayEventLog(
              socket,
              (data['lastEventSeq'] as num?)?.toInt() ?? 0,
              (data['lastEventEpoch'] ?? '').toString(),
            ));
          }

          // Safely drain any messages the client sent before identify was acknowledged
          final pending = _stagedPreHandshakeMessages.remove(socket);
          if (pending != null && pending.isNotEmpty) {
            vprint('[LanServer] 🚀 Draining ${pending.length} staged pre-handshake message(s) for client $socketId');
            for (final m in pending) {
              _handleMessage(socket, socketId, m);
            }
          }
        } else {
          vprint('⚠️ Incomplete identification: role=$role branch=$branchId');
        }
        return;
      }

      // ── Stage or reject unidentified clients ──────────────────────────────
      if (_clientInfo[socket]?['identified'] != true) {
        final staged = _stagedPreHandshakeMessages.putIfAbsent(socket, () => []);
        if (staged.length < 100) {
          staged.add(message);
          vprint('[LanServer] ⏳ Staged pre-handshake message for client $socketId (queue: ${staged.length})');
        } else {
          vprint('❌ Message from UNIDENTIFIED client $socketId dropped — staging buffer full');
        }
        return;
      }

      // ── Token numbers: one issuer for every desk ──────────────────────────
      if (eventType == 'reserve_serial') {
        _reserveSerial(socket, data);
        return;
      }
      if (eventType == 'begin_dispense') {
        _beginDispense(socket, socketId, data);
        return;
      }
      if (eventType == 'end_dispense') {
        final k = _dispenseKey((data['serial'] ?? '').toString());
        final me = (_clientInfo[socket]?['clientId'] ?? data['_clientId'] ?? socketId).toString();
        if (_dispenseLocks[k]?.holder == me) _dispenseLocks.remove(k);
        return;
      }
      // (dispense_completed does not release the lock: until this server has saved the dispense,
      // a released lock would let a second counter in; it simply expires.)
      if (eventType == 'save_entry' || eventType == 'token_created') {
        final inner = data['data'] is Map ? data['data'] as Map : data;
        _noteIssuedSerial((inner['serial'] ?? data['serial'])?.toString());
      }

      // ── [DEDUP] Server-side deduplication ─────────────────────────────────
      final messageId = (data['_messageId'] ?? data['messageId'])?.toString();
      if (messageId != null && messageId.isNotEmpty) {
        if (_inFlightMessageIds.contains(messageId)) {
          // Still being saved here, so no ACK yet. But a desk that missed the first forward
          // (reconnecting doctor) must still get it now: returning silently left the token
          // stuck until the save finished — forever if the save hung.
          final previous = _routed[messageId];
          if (previous != null && !_serverOnlyEventTypes.contains(eventType)) {
            previous.reached.addAll(_routeMessage(socket, previous.message, skip: previous.reached));
          }
          return;
        }
        if (_processedMessageIds.containsKey(messageId)) {
          // Already processed — send immediate ACK so client removes from outbox
          // but do NOT process or broadcast.
          vprint('[LanServer] ⚠️ Duplicate messageId=$messageId from $socketId — ACK & ignore');
          // Not processed again, but desks that missed the first forward (they were
          // reconnecting) get it now instead of at the next catch-up.
          final previous = _routed[messageId];
          if (previous != null && !_serverOnlyEventTypes.contains(eventType)) {
            previous.reached.addAll(_routeMessage(socket, previous.message, skip: previous.reached));
          }
          socket.add(jsonEncode({
            'event_type': 'message_ack',
            'messageId':  messageId,
            'duplicate':  true,
          }));
          return;
        }
        // Mark as processed with current timestamp.
        _processedMessageIds[messageId] = DateTime.now();
      }

      // ── Own branch only (user, 2026-12-09) ───────────────────────────────
      // A record of another branch, or one whose branch is not certain, is held here (kept,
      // logged, ACKed), never saved into this branch's data, forwarded or uploaded.
      final gate = LanBranchGate.decide(
        serverBranch: this.branchId,
        eventType: eventType,
        message: data,
        deskBranch: _clientInfo[socket]?['deskBranch']?.toString(),
        role: _clientInfo[socket]?['role']?.toString(),
      );
      if (gate.held) {
        unawaited(_holdOtherBranch(socket, data, eventType, gate, messageId));
        return;
      }

      // The ACK is sent once the handler has saved the message (_deliverAndAck): the desk
      // deletes it from its outbox on the ACK, so an ACK before the save lost it whenever the
      // save failed.

      // ── [FIX 5] Server Authoritative Version Check with Disk Persistence & Tie-Breaker ──
      // 'version' is the sending PC's own clock. Comparing it across PCs dropped real updates
      // (already ACKed, so lost): a doctor PC whose clock ran behind the receptionist PC had
      // its prescription discarded as "older" than the token, and every PC sends the same
      // deviceId ('device_local'). Offline, Windows cannot correct the drift, so this is what
      // broke routing without internet. Versions are now only compared for the same event
      // type from the same client (a genuinely re-ordered or repeated send).
      final innerData = (data['data'] as Map?)?.cast<String, dynamic>() ?? data;
      final recordId = (innerData['serial'] ?? innerData['patientId'] ?? innerData['userId'])?.toString();
      final incomingVersion = (data['version'] is int)
          ? (data['version'] as int)
          : (int.tryParse(data['version']?.toString() ?? '') ?? 0);
      final senderClientId = (_clientInfo[socket]?['clientId'] ?? data['_clientId'] ?? socketId).toString();

      if (recordId != null && recordId.isNotEmpty && incomingVersion > 0) {
        final versionKey = '$recordId|${eventType ?? ''}|$senderClientId';
        final knownVersion = _recordVersionMap[versionKey] ?? 0;
        if (incomingVersion < knownVersion) {
          vprint('[LanServer] 🛑 Out-of-order update for $versionKey ($incomingVersion < $knownVersion) — dropping');
          if (messageId != null && messageId.isNotEmpty) _sendAck(socket, messageId); // superseded
          return;
        }
        _recordVersionMap[versionKey] = incomingVersion;
        if (_recordVersionMap.length > 20000) _recordVersionMap.clear(); // bounded; per-run ordering only
      }

            // ── Enrich and route ──────────────────────────────────────────────────
      final enhanced = Map<String, dynamic>.from(data);
      enhanced['_serverTimestamp']  = DateTime.now().toIso8601String();
      enhanced['_senderRole']       = _clientInfo[socket]!['role'];
      enhanced['_senderBranch']     = _clientInfo[socket]!['branchId'];
      enhanced['_senderUsername']   = _clientInfo[socket]!['username'];
      enhanced['_clientId']       ??= _clientInfo[socket]!['clientId'];
      // Attach socket ID so SSM can correctly credit the right connected user
      enhanced['_socketId']         = socketId;

      // [FIX-ROUTE-ISOLATION] Route to LAN peers FIRST and unconditionally.
      // Previously onMessageReceived?.call(enhanced) ran before _routeMessage()
      // inside the same try block — if the local handler (server dashboard's
      // onMessageReceived) threw for any reason (e.g. a Hive box not open on
      // this device), the whole _handleMessage call aborted and _routeMessage()
      // never executed. That meant NO connected peer received the broadcast,
      // even though the message was valid. Peer routing must never depend on
      // whether the server's own local bookkeeping succeeds.
      // Acknowledgements and catch-up requests are for the server only. Forwarding them made
      // every catch-up cost (PCs x tokens x PCs) frames: each client ACKs every token it is
      // sent, and each ACK went to every other client, keeping the LAN busy all the time.
      // Tokens more than 2 days old (a desk's backlog re-sent) are saved, ACKed and uploaded
      // here, but not forwarded: forwarding a year of re-sent tokens to every desk froze all
      // PCs on 2026-12-04. Messages that carry stock movements are always forwarded.
      if (gate.forward &&
          !_serverOnlyEventTypes.contains(eventType) &&
          LanOldTokenRules.serverForwards(eventType, data)) {
        final tracked = messageId != null && messageId.isNotEmpty;
        final previous = tracked ? _routed[messageId] : null;
        // First time this message is forwarded: give it its event-log number (non-token events).
        if (previous == null) {
          final logBranch = (enhanced['branchId'] ??
                  (enhanced['data'] is Map ? (enhanced['data'] as Map)['branchId'] : null) ??
                  _clientInfo[socket]?['branchId'] ??
                  '')
              .toString();
          _logEvent(enhanced, eventType, logBranch);
        }
        if (previous != null) {
          previous.reached.addAll(_routeMessage(socket, previous.message, skip: previous.reached));
        } else {
          final reached = _routeMessage(socket, enhanced);
          if (tracked) {
            _routed[messageId] = (message: enhanced, reached: reached, at: DateTime.now());
            if (_routed.length > _maxRoutedTracked) _routed.remove(_routed.keys.first);
          }
        }
      }
      unawaited(_deliverAndAck(socket, enhanced, messageId));
    } catch (e) {
      vprint('❌ Error processing message from $socketId: $e');
    }
  }

  Future<void> _saveChain = Future<void>.value();
  final Stopwatch _saveBusy = Stopwatch();

  /// Server freeze, 2026-12-04 (gmwf_perf.log: 3–14 s blocks, each during a burst of
  /// hundreds of save_entry / save_prescription / dispense_completed from desks): every
  /// incoming message started its save at once, so a burst ran back to back and the window
  /// got no turn until all were done. Saves now run one after another (as on the desks,
  /// RealtimeManager._breatheBetweenMessages), with one real event-loop turn after every
  /// ~12 ms of work. The save time limit starts when the save starts, not while it waits
  /// its turn, so a long burst is not treated as failed (and resent).
  Future<void> _saveInTurn(Map<String, dynamic> message) {
    final done = Completer<void>();
    _saveChain = _saveChain.then((_) async {
      if (!_saveBusy.isRunning) _saveBusy.start();
      if (_saveBusy.elapsedMilliseconds >= 12) {
        await Future<void>.delayed(Duration.zero);
        _saveBusy
          ..reset()
          ..start();
      }
      try {
        final pending = onMessageReceived?.call(message);
        if (pending is Future) await pending.timeout(_saveTimeout);
        done.complete();
      } catch (e, st) {
        done.completeError(e, st);
      }
    });
    return done.future;
  }

  /// Runs the server's handler (local save + cloud queue) and ACKs the message only after it
  /// finished. On failure the id is forgotten and no ACK is sent, so the desk resends it.
  Future<void> _deliverAndAck(WebSocket socket, Map<String, dynamic> message, String? messageId) async {
    final tracked = messageId != null && messageId.isNotEmpty;
    if (tracked) _inFlightMessageIds.add(messageId);
    try {
      // If persistence/sync manager is warming up, wait briefly for it to be ready
      if (!persistenceReady) {
        for (int i = 0; i < 15; i++) {
          if (persistenceReady) break;
          await Future.delayed(const Duration(milliseconds: 200));
        }
      }
      // Bounded: a save that never finishes (box under repair, a lock chain behind a hung
      // save) kept this id "in flight" forever, so every resend was swallowed and the token
      // never reached the server's store — and the catch-up only sends what is stored.
      // On timeout the message is treated as failed (not ACKed): the desk resends it.
      await _saveInTurn(message);
    } catch (e, st) {
      vprint('❌ onMessageReceived handler threw (peer routing was NOT affected): $e\n$st');
      if (tracked) {
        _inFlightMessageIds.remove(messageId);
        final failures = (_saveFailures[messageId] ?? 0) + 1;
        final eventType = message['event_type']?.toString() ?? message['type']?.toString();
        switch (LanAckRules.onSaveFailed(eventType, failures)) {
          case LanSaveFailureAction.retry:
            _saveFailures[messageId] = failures;
            _processedMessageIds.remove(messageId); // not ACKed: the desk resends it
            return;
          case LanSaveFailureAction.parkNoAck:
            // Patient data: never ACK an unsaved token / prescription / patient / dispense
            // (an ACK makes the desk delete its only copy). Park a copy for the periodic
            // retry and keep waiting for the desk's resends.
            _saveFailures[messageId] = 0;
            _processedMessageIds.remove(messageId);
            await _parkUnsaved(message, e);
            SyncLog.write('LAN server: $eventType $messageId not saved after $failures tries — '
                'NOT acknowledged (desk keeps it), parked for retry');
            return;
          case LanSaveFailureAction.parkAndAck:
            // Keeps failing (bad data, broken box): park a copy for recovery and ACK it, so the
            // desk stops resending it every 30 s. Non-patient events only.
            _saveFailures.remove(messageId);
            await _parkUnsaved(message, e);
            _sendAck(socket, messageId);
        }
      }
      return;
    }
    if (tracked) {
      _inFlightMessageIds.remove(messageId);
      _saveFailures.remove(messageId);
      _sendAck(socket, messageId);
    }
  }

  /// Per "branch/type", how many records were held since start (for the log, one line per
  /// kind per 10 minutes).
  final Map<String, int> heldOtherBranch = {};
  final Map<String, DateTime> _heldLoggedAt = {};
  final Map<String, DateTime> _refusedLoggedAt = {};

  /// Keeps a record this server must not use (another branch, or no certain branch) in
  /// [LanBranchGate.heldBox], logs it and ACKs it: the desk keeps its own copy, and nothing
  /// is lost or uploaded under the wrong branch. Not ACKed when it could not be kept.
  Future<void> _holdOtherBranch(WebSocket socket, Map<String, dynamic> message, String? eventType,
      LanBranchDecision gate, String? messageId) async {
    final kind = '${gate.branch.isEmpty ? 'unknown' : gate.branch}/${eventType ?? '?'}';
    heldOtherBranch[kind] = (heldOtherBranch[kind] ?? 0) + 1;
    try {
      final box = Hive.isBoxOpen(LanBranchGate.heldBox)
          ? Hive.box(LanBranchGate.heldBox)
          : await Hive.openBox(LanBranchGate.heldBox);
      final id = (messageId != null && messageId.isNotEmpty)
          ? messageId
          : '${eventType ?? 'msg'}_${DateTime.now().microsecondsSinceEpoch}';
      final info = _clientInfo[socket];
      await box.put(id, {
        'message': jsonDecode(jsonEncode(message, toEncodable: (o) => o.toString())),
        'eventType': eventType,
        'branch': gate.branch,
        'reason': gate.reason,
        'serverBranch': branchId,
        'deskBranch': info?['deskBranch'],
        'deskRole': info?['role'],
        'deskUser': info?['username'],
        'heldAt': DateTime.now().toIso8601String(),
      });
    } catch (e) {
      vprint('❌ [LanServer] Could not keep held message: $e');
      if (messageId != null) _processedMessageIds.remove(messageId); // not ACKed: desk resends
      return;
    }
    final last = _heldLoggedAt[kind];
    if (last == null || DateTime.now().difference(last) > const Duration(minutes: 10)) {
      _heldLoggedAt[kind] = DateTime.now();
      SyncLog.write('[LanServer] held $kind (${gate.reason}) from '
          '${_clientInfo[socket]?['username'] ?? 'desk'}: not saved, forwarded or uploaded here '
          '(${heldOtherBranch[kind]} so far; kept in ${LanBranchGate.heldBox})');
    }
    if (messageId != null && messageId.isNotEmpty) _sendAck(socket, messageId);
  }

  Future<void> _parkUnsaved(Map<String, dynamic> message, Object error) async {
    try {
      final box = Hive.isBoxOpen(unsavedMessagesBox)
          ? Hive.box(unsavedMessagesBox)
          : await Hive.openBox(unsavedMessagesBox);
      final id = (message['_messageId'] ?? message['messageId'] ?? DateTime.now().microsecondsSinceEpoch).toString();
      await box.put(id, {
        'message': jsonDecode(jsonEncode(message, toEncodable: (o) => o.toString())),
        'error': error.toString(),
        'parkedAt': DateTime.now().toIso8601String(),
      });
      vprint('⚠️ [LanServer] Message $id could not be saved after $_maxSaveFailures tries — parked in $unsavedMessagesBox');
    } catch (e) {
      vprint('❌ [LanServer] Could not park unsaved message: $e');
    }
  }

  void _sendAck(WebSocket socket, String messageId) {
    try {
      socket.add(jsonEncode({'event_type': 'message_ack', 'messageId': messageId, 'duplicate': false}));
    } catch (_) {
      // Socket closed meanwhile: the desk resends and gets the duplicate ACK then.
    }
  }

  // ── Route message to branch peers ──────────────────────────────────────────
  /// Sends a desk that just (re)connected the messages of the last 10 minutes it was not
  /// written: a token issued while the doctor's desk was reconnecting reached nobody and
  /// waited for the 5-minute catch-up (the catch-up on connect reads the server's own store,
  /// which may not have that token saved yet). Same branch only, oldest first.
  void _forwardMissedTo(WebSocket socket) {
    final info = _clientInfo[socket];
    if (info == null) return;
    final desk = _deskKey(socket);
    final clientBranch = (info['branchId'] as String?)?.toLowerCase().trim() ?? '';
    final now = DateTime.now();
    final cutoff = now.subtract(const Duration(minutes: 10));
    // Written to this desk shortly before it reconnected: maybe into a socket that was already
    // dead (Wi-Fi drop). Sent again as a catch-up copy, which the desk's router applies even
    // if it has seen the id, and its screens treat as a replay (no alert).
    final suspect = now.subtract(const Duration(minutes: 2));
    var sent = 0;
    for (final entry in _routed.entries) {
      final r = entry.value;
      if (r.at.isBefore(cutoff)) continue;
      final hadIt = r.reached.contains(desk);
      if (hadIt && r.at.isBefore(suspect)) continue;
      final m = hadIt ? {...r.message, 'isCatchUp': true} : r.message;
      if ((m['_clientId'] ?? '').toString() == info['clientId']?.toString()) continue; // its own
      final msgBranch = ((m['branchId'] ?? (m['data'] is Map ? m['data']['branchId'] : null) ?? m['_senderBranch'] ?? '')
              .toString())
          .toLowerCase()
          .trim();
      final sameBranch = msgBranch.isEmpty || clientBranch.isEmpty || msgBranch == 'all' || clientBranch == 'all' ||
          (this.branchId != null && this.branchId!.trim().isNotEmpty) ||
          CampSessionService.areBranchesMatching(msgBranch, clientBranch);
      if (!sameBranch) continue;
      try {
        socket.add(jsonEncode(m));
        r.reached.add(desk);
        sent++;
      } catch (_) {
        break; // socket gone again
      }
    }
    if (sent > 0) vprint('[LanServer] 📬 Forwarded $sent message(s) desk $desk missed while away');
  }

  /// A desk's identity across reconnects (its clientId), else its socket.
  String _deskKey(WebSocket ws) => (_clientInfo[ws]?['clientId'] ?? ws.hashCode).toString();

  /// Forwards [message] to the identified desks of its branch except [sender] and the desks in
  /// [skip]. Returns the desks it was written to.
  // ── Traffic breakdown ───────────────────────────────────────────────────────
  // Counts per "direction type from/to desk" since the last summary, so a flood names its
  // source in the server log instead of only showing a total msg/min.
  final Map<String, int> _traffic = {};
  void countTraffic(String what, [int n = 1]) {
    _traffic[what] = (_traffic[what] ?? 0) + n;
    if (_traffic.length > 500) _traffic.remove(_traffic.keys.first);
  }

  /// The [top] busiest entries since the last call (then resets), e.g.
  /// "in save_entry from Kashif ×120 · out save_entry (catch-up) ×300".
  String? takeTrafficSummary({int top = 6}) {
    if (_traffic.isEmpty) return null;
    final total = _traffic.values.fold<int>(0, (a, b) => a + b);
    final sorted = _traffic.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    _traffic.clear();
    return '$total msgs: ' + sorted.take(top).map((e) => '${e.key} ×${e.value}').join(' · ');
  }

  Set<String> _routeMessage(WebSocket sender, Map<String, dynamic> message, {Set<String>? skip}) {
    final reached = <String>{};
    final senderInfo = _clientInfo[sender];
    if (senderInfo == null) return reached;
    countTraffic('fwd ${message['event_type'] ?? '?'}');

    final senderBranch = senderInfo['branchId'] as String;
    final messageBranch =
        (message['branchId'] as String?)?.toLowerCase().trim() ??
        (message['data'] is Map
            ? (message['data']['branchId'] as String?)?.toLowerCase().trim()
            : null) ??
        senderBranch;

    // [FP-3 FIX] Single, clear branch resolution — route to all peers in
    // the same branch as the message (or the sender if message has no branch).
    final targetBranch = messageBranch.isNotEmpty ? messageBranch : senderBranch;

    final messageJson = jsonEncode(message);
    int sentCount = 0;
    int failedCount = 0;

    for (final client in List<WebSocket>.from(_clients)) {
      if (client == sender) continue;
      if (client.readyState != WebSocket.open) continue;

      final info = _clientInfo[client];
      if (info == null || info['identified'] != true) continue;

      final clientBranch = (info['branchId'] as String?)?.toLowerCase().trim() ?? '';
      final isUniversal = targetBranch.isEmpty || targetBranch == 'all' || targetBranch == 'default' ||
          clientBranch.isEmpty || clientBranch == 'all' || clientBranch == 'default' ||
          (this.branchId != null && this.branchId!.trim().isNotEmpty) ||
          CampSessionService.areBranchesMatching(targetBranch, clientBranch);
      if (!isUniversal) {
        continue;
      }
      final desk = _deskKey(client);
      if (skip != null && skip.contains(desk)) continue;

      try {
        client.add(messageJson);
        trafficMsgsOut++;
        trafficBytesOut += messageJson.length;
        sentCount++;
        _messagesSent++;
        reached.add(desk);
      } catch (e) {
        failedCount++;
        final clientSocketId = client.hashCode.toString();
        vprint('❌ ERROR routing to $clientSocketId (${info['role']}): $e');
        // [FP-4 FIX] Mark client as potentially stale; catch-up will recover
        // messages for this client when it reconnects.
      }
    }

    // [FP-5 FIX] Enhanced zero-delivery logging with serial info for diagnostics
    if (sentCount == 0 && skip == null && message['event_type'] != 'identify') {
      final eventType = message['event_type'] ?? 'unknown';
      final serial = message['data'] is Map
          ? (message['data']['serial'] ?? '').toString()
          : (message['serial'] ?? '').toString();
      final serialInfo = serial.isNotEmpty ? ' serial=$serial' : '';
      vprint('⚠️ "$eventType"$serialInfo not delivered to any peer '
          '(${_clientInfo.length} connected, ${failedCount > 0 ? "$failedCount failed" : "no matching peers"}) '
          '— catch-up will recover on next connect');
    }
    return reached;
  }

  // ── Remove client ──────────────────────────────────────────────────────────
  void _removeClient(WebSocket socket) {
    final socketId = socket.hashCode.toString();
    // Already taken out (timed out, or the same PC connected again): its socket closing
    // afterwards reported the same client a second time.
    final wasListed = _clients.contains(socket);
    // Never accepted (turned away, or it never said who it is): nobody was told it had
    // joined, so nobody needs to hear that it left.
    final wasAccepted = _clientInfo.containsKey(socket);
    _clients.remove(socket);
    _socketById.remove(socketId);
    _clientInfo.remove(socket);
    _clientIps.remove(socket);
    _lastActiveTimes.remove(socket);
    _stagedPreHandshakeMessages.remove(socket);

    vprint('╔════════════════════════════════════════════════════════════╗');
    vprint('║ CLIENT DISCONNECTED: $socketId  Remaining: ${_clients.length}');
    vprint('╚════════════════════════════════════════════════════════════╝');

    if (!wasListed || !wasAccepted) return;

    onClientDisconnected?.call(socketId);
    _broadcastClientCount();
  }

  // ── Public send helpers ────────────────────────────────────────────────────

  /// Send to ONE specific client by socketId (used for catch-up push).
  bool sendToSocket(String socketId, String rawMessage) {
    final socket = _socketById[socketId];
    if (socket == null) {
      vprint('⚠️ sendToSocket: socket $socketId not found');
      return false;
    }
    if (socket.readyState != WebSocket.open) {
      vprint('⚠️ sendToSocket: socket $socketId not open');
      return false;
    }
    try {
      socket.add(rawMessage);
      trafficMsgsOut++;
      trafficBytesOut += rawMessage.length;
      _messagesSent++;
      return true;
    } catch (e) {
      vprint('❌ sendToSocket error for $socketId: $e');
      return false;
    }
  }

  /// Broadcast to ALL connected + identified clients.
  void broadcast(String rawMessage, {WebSocket? exclude}) {
    int forwarded = 0;
    for (final client in List<WebSocket>.from(_clients)) {
      if (client == exclude) continue;
      if (client.readyState != WebSocket.open) continue;
      try {
        client.add(rawMessage);
        trafficMsgsOut++;
        trafficBytesOut += rawMessage.length;
        forwarded++;
        _messagesSent++;
      } catch (e, st) { logQuiet(e, st, 'lan_server#13'); }
    }
    if (forwarded > 0) vprint('[LanServer] Broadcast → $forwarded client(s)');
  }

  /// Returns metadata (including username and IP address) for all identified clients.
  List<Map<String, dynamic>> getConnectedClients() {
    return _clientInfo.entries.map((e) {
      final socketId = e.key.hashCode.toString();
      return {
        'socketId':  socketId,
        'role':      e.value['role'],
        'branchId':  e.value['branchId'],
        'deskBranch': e.value['deskBranch'],
        'username':  e.value['username'],
        'clientId':  e.value['clientId'],
        'ipAddress': e.value['ipAddress'] ?? _clientIps[e.key] ?? '127.0.0.1',
        'deviceOs':  e.value['deviceOs'] ?? (kIsWeb ? 'Chrome Web' : 'Windows PC'),
        'lastActive': _lastActiveTimes[e.key] ?? DateTime.now(),
        'appVersion': e.value['appVersion'] ?? 'v${AutoUpdateService.currentVersion}',
      };
    }).toList();
  }

  // ── Broadcast client count ─────────────────────────────────────────────────
  void _broadcastClientCount() {
    final countMsg = jsonEncode({
      'event_type': 'client_count_update',
      'count':      _clientInfo.length,
      'timestamp':  DateTime.now().toIso8601String(),
    });
    for (final client in _clients) {
      if (client.readyState == WebSocket.open &&
          _clientInfo.containsKey(client)) {
        try { client.add(countMsg); } catch (e, st) { logQuiet(e, st, 'lan_server#14'); }
      }
    }
  }

  Future<void> stop() async {
    vprint('[LanServer] Shutting down (${_clients.length} clients)...');
    try { _peerWatchSocket?.close(); } catch (e, st) { logQuiet(e, st, 'lan_server#15'); }
    _peerWatchSocket = null;
    _unsavedRetryTimer?.cancel();
    _unsavedRetryTimer = null;
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    _lastActiveTimes.clear();
    _udpTimer?.cancel();
    _udpTimer = null;
    _udpSocket?.close();
    _udpSocket = null;
    _dedupPurgeTimer?.cancel();
    _dedupPurgeTimer = null;
    _processedMessageIds.clear();
    
    for (final client in _clients) {
      try { client.close(); } catch (e, st) { logQuiet(e, st, 'lan_server#16'); }
    }
    _clients.clear();
    _socketById.clear();
    _clientInfo.clear();
    _clientIps.clear();
    try {
      await _server?.close(force: true);
    } catch (e) {
      vprint('[LanServer] Error closing server socket: $e');
    }
    _server = null;
    _isRunning = false;
    if (!kIsWeb && PythonRunnerService.instance.isRunning) {
      try {
        await PythonRunnerService.instance.stopProcess();
      } catch (e, st) { logQuiet(e, st, 'lan_server#17'); }
    }
    vprint('[LanServer] Fully stopped');
  }

  ContentType _getContentType(String path) {
    if (path.endsWith('.html')) return ContentType.html;
    if (path.endsWith('.js')) return ContentType('application', 'javascript', charset: 'utf-8');
    if (path.endsWith('.css')) return ContentType('text', 'css', charset: 'utf-8');
    if (path.endsWith('.png')) return ContentType('image', 'png');
    if (path.endsWith('.jpg') || path.endsWith('.jpeg')) return ContentType('image', 'jpeg');
    if (path.endsWith('.svg')) return ContentType('image', 'svg+xml');
    if (path.endsWith('.json')) return ContentType.json;
    if (path.endsWith('.wasm')) return ContentType('application', 'wasm');
    return ContentType.binary;
  }
}
