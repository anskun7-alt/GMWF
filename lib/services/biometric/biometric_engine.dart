// lib/services/biometric/biometric_engine.dart
//
// The app side of the Python biometric reader (decision D1, 2026-12-01):
//   1. writes devices.json — this PC's branch's active devices — for the engine;
//   2. starts / stops scripts/zkteco_sync_service.py with explicit paths;
//   3. picks up the engine's outbox files and records each punch with
//      ZkTecoNetworkService.processIncomingPunch (the normal attendance + upload path);
//   4. reads status.json and keeps each device's Online / serial / clock / last error.
//
// Only the reader PC runs it: the branch's LAN server, or a PC an admin marked as the
// device PC (Settings → Biometric devices → "This PC reads the devices").
//
// Exchange folder: %APPDATA%\GMWF\biometric  (devices.json, status.json, read_marks.json,
// outbox\punches_*.jsonl, outbox\done\…). Files in done\ are kept 60 days.

import 'package:gmwf/utils/quiet_log.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart' show SetOptions;
import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:path/path.dart' as p;

import '../../models/biometric_device_config.dart';
import '../../realtime/lan_server.dart';
import '../branch_directory.dart';
import '../cloud/cloud_db.dart';
import '../local_storage_service.dart';
import '../python_runner_service.dart';
import '../quota_service.dart';
import '../zkteco_network_service.dart';
import 'biometric_device_rules.dart';

class BiometricProbeResult {
  final bool ok;
  final String error;
  final String serial;
  final String model;
  final String firmware;
  final String platform;
  final int? driftSeconds;
  final int? users;
  final int? records;
  final String transport;
  const BiometricProbeResult({
    required this.ok,
    this.error = '',
    this.serial = '',
    this.model = '',
    this.firmware = '',
    this.platform = '',
    this.driftSeconds,
    this.users,
    this.records,
    this.transport = '',
  });

  factory BiometricProbeResult.fromJson(Map<String, dynamic> m) => BiometricProbeResult(
        ok: m['ok'] == true,
        error: (m['error'] ?? '').toString(),
        serial: (m['serial'] ?? '').toString(),
        model: (m['model'] ?? '').toString(),
        firmware: (m['firmware'] ?? '').toString(),
        platform: (m['platform'] ?? '').toString(),
        driftSeconds: int.tryParse('${m['driftSeconds'] ?? ''}'),
        users: int.tryParse('${m['users'] ?? ''}'),
        records: int.tryParse('${m['records'] ?? ''}'),
        transport: (m['transport'] ?? '').toString(),
      );

  /// Plain-language reason for a failed test.
  String get friendlyError {
    final e = error.toLowerCase();
    if (e.contains('pyzk')) return 'The device reader is not installed on this PC. Use "Install packages" on the Engine tab.';
    if (e.contains('timed out') || e.contains('timeout')) {
      return 'No reply. Check the device is on, the cable is in, the IP is right, and this PC is on the same network.';
    }
    if (e.contains('unauth') || e.contains('password')) return 'The device refused the Comm Key. Enter the Comm Key set on the device.';
    if (e.contains('refused')) return 'The device refused the connection. Check the port (normally 4370).';
    if (e.contains('python')) return 'Python was not found on this PC. Reinstall GMWF (it includes Python).';
    return error.isEmpty ? 'Could not reach the device.' : error;
  }
}

class BiometricEngine extends ChangeNotifier {
  BiometricEngine._();
  static final BiometricEngine instance = BiometricEngine._();

  static const scriptName = 'zkteco_sync_service.py';
  static const _readerFlag = 'biometric_reader_pc'; // app_settings: true / false / unset (auto)
  static const _readerBranchFlag = 'biometric_reader_branch';
  static const _intervalSeconds = 120;

  String? _lastDeviceListBody;
  Timer? _ingestTimer;
  Timer? _statusTimer;
  bool _ingesting = false;
  Map<String, dynamic> _status = const {};
  DateTime? _lastCloudStatusAt;
  int punchesIngested = 0;
  String lastIngestError = '';

  /// The engine's last status.json (devices → ok/error/serial/drift…).
  Map<String, dynamic> get status => _status;

  bool get running => PythonRunnerService.instance.isRunning && PythonRunnerService.instance.currentScript == scriptName;

  // ── who reads ────────────────────────────────────────────────────────────

  Box? get _settings => Hive.isBoxOpen('app_settings') ? Hive.box('app_settings') : null;

  /// null = automatic (LAN server reads), true / false = set by an admin for this PC.
  bool? get readerSetting {
    final v = _settings?.get(_readerFlag);
    return v is bool ? v : null;
  }

  Future<void> setReaderSetting(bool? value) async {
    final s = _settings;
    if (s == null) return;
    if (value == null) {
      await s.delete(_readerFlag);
    } else {
      await s.put(_readerFlag, value);
    }
    notifyListeners();
    await ensureState();
  }

  bool get isReaderPc {
    if (kIsWeb || !Platform.isWindows) return false;
    final set = readerSetting;
    if (set != null) return set;
    return LanServer.isRunning;
  }

  /// The branch whose devices this PC reads.
  String get readerBranch {
    final override = (_settings?.get(_readerBranchFlag) ?? '').toString();
    final raw = override.isNotEmpty ? override : (LocalStorageService.getActiveBranchId() ?? '');
    return BranchDirectory.canonical(raw) ?? '';
  }

  Future<void> setReaderBranch(String branchId) async {
    await _settings?.put(_readerBranchFlag, branchId);
    notifyListeners();
    await writeDeviceList();
  }

  // ── paths ────────────────────────────────────────────────────────────────

  static String get exchangeDir {
    if (kIsWeb) return '%APPDATA%\\GMWF\\biometric';
    final base = Platform.environment['APPDATA'] ?? Platform.environment['USERPROFILE'] ?? Directory.systemTemp.path;
    return p.join(base, 'GMWF', 'biometric');
  }

  static String get devicesPath => p.join(exchangeDir, 'devices.json');
  static String get statusPath => p.join(exchangeDir, 'status.json');
  static String get outboxDir => p.join(exchangeDir, 'outbox');
  static String get doneDir => p.join(outboxDir, 'done');

  // ── device list for the engine ───────────────────────────────────────────

  List<BiometricDeviceConfig> devicesForThisPc() {
    return devicesForBranch(ZkTecoNetworkService.getAllDevices(), readerBranch);
  }

  /// A reader PC reads only its own branch's devices. With no branch known
  /// (HQ / "all" PC with no reader branch picked) it reads none: it used to read
  /// every branch's devices.
  static List<BiometricDeviceConfig> devicesForBranch(List<BiometricDeviceConfig> all, String branch) {
    if (branch.isEmpty) return const [];
    return all
        .where((d) => d.isActive)
        .where((d) => BiometricDeviceRules.placeOf(d).branchId == branch)
        .toList();
  }

  Future<void> writeDeviceList() async {
    if (kIsWeb) return;
    try {
      await Directory(outboxDir).create(recursive: true);
      final list = devicesForThisPc();
      final data = {
        'generatedAt': DateTime.now().toIso8601String(),
        'branch': readerBranch,
        'interval_seconds': _intervalSeconds,
        'clock_fix_seconds': 120,
        'initial_days': 90,
        'overlap_minutes': 60,
        'timeout_seconds': 8,
        'devices': [
          for (final d in list)
            {
              'deviceId': d.deviceId,
              'name': d.deviceName,
              'ip': d.ipAddress.trim(),
              'port': d.port,
              'password': d.commKey,
              'branch': BiometricDeviceRules.placeOf(d).branchId,
              'camp': BiometricDeviceRules.placeOf(d).campId,
              'purpose': d.purpose,
              'enabled': true,
            },
        ],
      };
      final body = const JsonEncoder.withIndent(' ').convert(data['devices']);
      if (body == _lastDeviceListBody && await File(devicesPath).exists()) return;
      final tmp = File('$devicesPath.tmp');
      await tmp.writeAsString(const JsonEncoder.withIndent(' ').convert(data), flush: true);
      await tmp.rename(devicesPath);
      _lastDeviceListBody = body;
    } catch (e) {
      debugPrint('[BiometricEngine] Could not write device list: $e');
    }
  }

  // ── start / stop ─────────────────────────────────────────────────────────

  /// Starts or stops the engine to match this PC's role. Safe to call often.
  Future<void> ensureState() async {
    if (kIsWeb || !Platform.isWindows) return;
    if (!isReaderPc) {
      _stopTimers();
      if (running) await PythonRunnerService.instance.stopProcess();
      notifyListeners();
      return;
    }
    await writeDeviceList();
    if (!running) {
      await PythonRunnerService.instance.startScript(
        scriptName,
        args: ['--devices', devicesPath, '--outbox', outboxDir, '--state', exchangeDir],
        forceRestart: PythonRunnerService.instance.isRunning,
      );
    }
    _ingestTimer ??= Timer.periodic(const Duration(seconds: 15), (_) => ingestOutbox());
    _statusTimer ??= Timer.periodic(const Duration(seconds: 20), (_) {
      // Devices changed on another PC (LAN / cloud) reach the engine within 20 s.
      unawaited(writeDeviceList());
      unawaited(refreshStatus());
    });
    unawaited(ingestOutbox());
    unawaited(refreshStatus());
    notifyListeners();
  }

  Future<void> stop() async {
    _stopTimers();
    if (running) await PythonRunnerService.instance.stopProcess();
    notifyListeners();
  }

  void _stopTimers() {
    _ingestTimer?.cancel();
    _ingestTimer = null;
    _statusTimer?.cancel();
    _statusTimer = null;
  }

  /// Asks the running engine to read all devices now.
  Future<void> readNow() async {
    try {
      await Directory(exchangeDir).create(recursive: true);
      await File(p.join(exchangeDir, 'read_now.flag')).writeAsString('1');
    } catch (e, st) { logQuiet(e, st, 'biometric_engine#1'); }
    if (!running) await ensureState();
  }

  // ── outbox → attendance ──────────────────────────────────────────────────

  /// Records every punch file the engine wrote. A file moves to done\ only after all its
  /// punches went through processIncomingPunch (which skips ones already recorded), so a
  /// crash half-way just replays the file.
  Future<int> ingestOutbox() async {
    if (_ingesting || kIsWeb) return 0;
    _ingesting = true;
    var count = 0;
    try {
      final dir = Directory(outboxDir);
      if (!await dir.exists()) return 0;
      final files = await dir
          .list()
          .where((e) => e is File && p.basename(e.path).startsWith('punches_') && e.path.endsWith('.jsonl'))
          .cast<File>()
          .toList();
      files.sort((a, b) => a.path.compareTo(b.path));
      if (files.isEmpty) return 0;
      await Directory(doneDir).create(recursive: true);
      final touched = <String, DateTime>{};

      for (final f in files) {
        final lines = await f.readAsLines(encoding: utf8);
        for (final line in lines) {
          if (line.trim().isEmpty) continue;
          final Map<String, dynamic> row;
          try {
            row = Map<String, dynamic>.from(jsonDecode(line) as Map);
          } catch (_) {
            continue;
          }
          final pin = (row['pin'] ?? '').toString().trim();
          final ts = DateTime.tryParse((row['time'] ?? '').toString());
          if (pin.isEmpty || ts == null) continue;
          await ZkTecoNetworkService.processIncomingPunch(
            pin: pin,
            timestamp: ts,
            deviceIp: (row['ip'] ?? '').toString(),
            deviceSn: (row['serial'] ?? '').toString(),
            source: 'zkteco_python',
          );
          count++;
          final id = (row['deviceId'] ?? '').toString();
          if (id.isNotEmpty && (touched[id] == null || ts.isAfter(touched[id]!))) touched[id] = ts;
        }
        await f.rename(p.join(doneDir, p.basename(f.path)));
      }

      for (final e in touched.entries) {
        await _updateDevice(e.key, (d) => d.copyWith(
              lastPunchAt: d.lastPunchAt == null || e.value.isAfter(d.lastPunchAt!) ? e.value : d.lastPunchAt,
              lastSyncTimestamp: DateTime.now(),
            ));
      }
      punchesIngested += count;
      lastIngestError = '';
      unawaited(_pruneDone());
    } catch (e) {
      lastIngestError = e.toString();
      debugPrint('[BiometricEngine] Outbox read failed: $e');
    } finally {
      _ingesting = false;
      if (count > 0) notifyListeners();
    }
    return count;
  }

  Future<void> _pruneDone() async {
    try {
      final cutoff = DateTime.now().subtract(const Duration(days: 60));
      await for (final e in Directory(doneDir).list()) {
        if (e is File && (await e.lastModified()).isBefore(cutoff)) await e.delete();
      }
    } catch (e, st) { logQuiet(e, st, 'biometric_engine#2'); }
  }

  /// Files still waiting to be recorded (shown on the Sync tab).
  Future<int> pendingOutboxFiles() async {
    try {
      final dir = Directory(outboxDir);
      if (!await dir.exists()) return 0;
      return await dir.list().where((e) => e is File && e.path.endsWith('.jsonl')).length;
    } catch (_) {
      return 0;
    }
  }

  // ── status.json → device records ─────────────────────────────────────────

  Future<void> refreshStatus() async {
    try {
      final f = File(statusPath);
      if (!await f.exists()) return;
      final data = jsonDecode(await f.readAsString()) as Map;
      _status = Map<String, dynamic>.from(data);
      final list = (data['devices'] as List?) ?? const [];
      var anyCloud = false;
      for (final raw in list) {
        if (raw is! Map) continue;
        final s = Map<String, dynamic>.from(raw);
        final id = (s['deviceId'] ?? '').toString();
        if (id.isEmpty) continue;
        final ok = s['ok'] == true;
        await _updateDevice(id, (d) {
          final serial = (s['serial'] ?? '').toString().trim();
          final changedSerial = serial.isNotEmpty && serial != d.serialNumber;
          if (changedSerial) anyCloud = true;
          return d.copyWith(
            lastHeartbeat: ok ? DateTime.tryParse((s['lastContact'] ?? '').toString()) ?? DateTime.now() : d.lastHeartbeat,
            lastError: ok ? '' : (s['error'] ?? '').toString(),
            serialNumber: serial.isNotEmpty ? serial : d.serialNumber,
            model: (s['model'] ?? '').toString().isNotEmpty ? s['model'].toString() : d.model,
            firmware: (s['firmware'] ?? '').toString().isNotEmpty ? s['firmware'].toString() : d.firmware,
            driftSeconds: int.tryParse('${s['driftSeconds'] ?? ''}') ?? d.driftSeconds,
            clockFixedAt: DateTime.tryParse('${s['clockFixedAt'] ?? ''}') ?? d.clockFixedAt,
          );
        });
      }
      notifyListeners();
      final due = _lastCloudStatusAt == null || DateTime.now().difference(_lastCloudStatusAt!) > const Duration(minutes: 15);
      if (anyCloud || due) unawaited(_uploadStatus());
    } catch (e) {
      debugPrint('[BiometricEngine] status.json read failed: $e');
    }
  }

  Future<void> _updateDevice(String deviceId, BiometricDeviceConfig Function(BiometricDeviceConfig) change) async {
    if (!Hive.isBoxOpen(LocalStorageService.biometricDevicesBox)) return;
    final box = Hive.box(LocalStorageService.biometricDevicesBox);
    final raw = box.get(deviceId);
    if (raw is! Map) return;
    final next = change(BiometricDeviceConfig.fromMap(raw));
    await box.put(deviceId, next.toMap());
  }

  /// Status fields only (so HQ sees Online / serial / clock). Merge write, every 15 min.
  /// deviceId → (status signature, when uploaded). A device is written only when
  /// its status changed, and at most every [statusHeartbeatEvery] otherwise (was 1 write /
  /// device / 15 min, then hourly).
  final Map<String, (String, DateTime)> _uploadedStatus = {};

  /// The fields whose change is worth a cloud write (not heartbeat times).
  static String statusSignature(BiometricDeviceConfig d) => [
        d.lastError.isEmpty ? 'ok' : 'err:${d.lastError}',
        d.serialNumber,
        d.model,
        d.firmware,
        d.clockFixedAt?.toIso8601String() ?? '',
      ].join('|');

  /// Unchanged status: one write every 3 hours (was hourly; 2026-12-05 quota work). A change
  /// (error / back to ok, serial, model, firmware, clock fixed) is still written at once.
  static const Duration statusHeartbeatEvery = Duration(hours: 3);

  static bool statusUploadDue(String signature, (String, DateTime)? last, DateTime now) =>
      last == null || last.$1 != signature || now.difference(last.$2) >= statusHeartbeatEvery;

  Future<void> _uploadStatus() async {
    _lastCloudStatusAt = DateTime.now();
    if (QuotaService.isPausedForDailyReset) return;
    try {
      for (final d in devicesForThisPc()) {
        final branch = BiometricDeviceRules.placeOf(d).branchId;
        if (branch.isEmpty) continue;
        final sig = statusSignature(d);
        final now = DateTime.now();
        if (!statusUploadDue(sig, _uploadedStatus[d.deviceId], now)) continue;
        _uploadedStatus[d.deviceId] = (sig, now);
        await CloudDb.instance.collection('branches').doc(branch).collection('biometric_devices').doc(d.deviceId).set({
          'deviceId': d.deviceId,
          'serialNumber': d.serialNumber,
          'model': d.model,
          'firmware': d.firmware,
          'lastHeartbeat': d.lastHeartbeat?.toIso8601String(),
          'lastPunchAt': d.lastPunchAt?.toIso8601String(),
          'lastSyncTimestamp': d.lastSyncTimestamp?.toIso8601String(),
          'lastError': d.lastError,
          'driftSeconds': d.driftSeconds,
          'clockFixedAt': d.clockFixedAt?.toIso8601String(),
          'readerPc': Platform.localHostname,
        }, SetOptions(merge: true));
      }
    } catch (e) {
      debugPrint('[BiometricEngine] status upload notice: $e');
    }
  }

  // ── find devices on the network (add wizard) ─────────────────────────────

  /// Addresses on this PC's networks (/24 each) that answer on port 4370. Only finds;
  /// nothing is added (the wizard tests and saves the one the user picks).
  static Future<List<String>> scanLan({int port = 4370, void Function(double)? onProgress}) async {
    if (kIsWeb) return const [];
    final prefixes = <String>{};
    try {
      for (final iface in await NetworkInterface.list(type: InternetAddressType.IPv4, includeLoopback: false)) {
        for (final a in iface.addresses) {
          final ip = a.address;
          if (ip.startsWith('169.254.') || ip.startsWith('127.')) continue;
          prefixes.add(ip.substring(0, ip.lastIndexOf('.')));
        }
      }
    } catch (e, st) { logQuiet(e, st, 'biometric_engine#3'); }
    final targets = [for (final pre in prefixes) for (var i = 1; i < 255; i++) '$pre.$i'];
    final found = <String>[];
    var done = 0;
    const batch = 64;
    for (var i = 0; i < targets.length; i += batch) {
      await Future.wait(targets.skip(i).take(batch).map((ip) async {
        try {
          final s = await Socket.connect(ip, port, timeout: const Duration(milliseconds: 400));
          s.destroy();
          found.add(ip);
        } catch (e, st) { logQuiet(e, st, 'biometric_engine#4'); }
      }));
      done += batch;
      onProgress?.call((done / targets.length).clamp(0, 1).toDouble());
    }
    found.sort((a, b) => int.parse(a.split('.').last).compareTo(int.parse(b.split('.').last)));
    return found;
  }

  // ── probe (Test connection / add wizard) ─────────────────────────────────

  Future<BiometricProbeResult> probe(String ip, {int port = 4370, int commKey = 0}) async {
    if (kIsWeb) return const BiometricProbeResult(ok: false, error: 'Not available on the web');
    final runner = PythonRunnerService.instance;
    final py = await runner.resolvePythonExecutable();
    if (py == null) return const BiometricProbeResult(ok: false, error: 'python not found');
    final dir = await runner.resolveScriptsDirectory();
    try {
      final res = await Process.run(
        py,
        ['-u', p.join(dir, scriptName), '--probe', ip.trim(), '--port', '$port', '--password', '$commKey', '--timeout', '6'],
        workingDirectory: dir,
        environment: const {'PYTHONIOENCODING': 'utf-8'},
        stdoutEncoding: utf8,
      ).timeout(const Duration(seconds: 30));
      final out = res.stdout.toString();
      final line = out.split('\n').lastWhere((l) => l.startsWith('PROBE_RESULT '), orElse: () => '');
      if (line.isEmpty) {
        final err = res.stderr.toString().trim();
        return BiometricProbeResult(ok: false, error: err.isEmpty ? 'No answer from the reader' : err.split('\n').last);
      }
      return BiometricProbeResult.fromJson(Map<String, dynamic>.from(jsonDecode(line.substring(13)) as Map));
    } on TimeoutException {
      return const BiometricProbeResult(ok: false, error: 'timed out');
    } catch (e) {
      return BiometricProbeResult(ok: false, error: e.toString());
    }
  }
}
