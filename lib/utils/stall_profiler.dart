// lib/utils/stall_profiler.dart
//
// "Black box" for freezes, for debug / profile runs only (a release build has no Dart VM
// service, so this does nothing there).
//
// UiStallMonitor knows THAT the main thread was blocked and for how long, but only names the
// last step that started before it. After a block of a second or more this asks the Dart VM
// (over its own local service) for the CPU samples of that window and writes into
// gmwf_perf.log which app functions were actually running:
//
//   [StallProfile] 3400 ms block, 3120 samples. In app code: 91% _getDailySerialsSummary
//   (serials_service.dart) · 88% ... | On top: 40% _LinkedHashMapMixin.[]= ...
//
// "In app code" = share of samples with that function anywhere on the stack (what to fix);
// "On top" = the function executing at that instant.

import 'package:gmwf/utils/quiet_log.dart';
import 'dart:async';

import 'dart:convert';
import 'dart:developer' as dev;
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'perf_log.dart';

class StallProfiler {
  StallProfiler._();

  static Uri? _wsUri;
  static bool _starting = false;
  static bool _capturing = false;
  static DateTime _lastCapture = DateTime.fromMillisecondsSinceEpoch(0);

  static bool get _supported => !kIsWeb && !kReleaseMode;

  /// Finds this app's own VM service. Safe to call more than once.
  static Future<void> start() async {
    if (!_supported || _wsUri != null || _starting) return;
    _starting = true;
    try {
      var info = await dev.Service.getInfo();
      if (info.serverWebSocketUri == null) {
        info = await dev.Service.controlWebServer(enable: true, silenceOutput: true);
      }
      _wsUri = info.serverWebSocketUri;
      if (_wsUri != null) PerfLog.write('[StallProfile] ready (freezes of 1 s or more will list the running functions)');
    } catch (_) {
      // No service: stay silent, the stall lines still work.
    } finally {
      _starting = false;
    }
  }

  /// Monotonic clock of the VM, in microseconds (the clock CPU samples are stamped with).
  static int nowMicros() => dev.Timeline.now;

  /// Called right after a block ended. [blockedMs] long, ending at [endMicros].
  static void capture({required int blockedMs, required int endMicros}) {
    if (!_supported || _capturing || blockedMs < 1000) return;
    if (_wsUri == null) {
      // Not started yet (e.g. the code arrived by hot reload): start now, and read this very
      // block once the service address is known.
      unawaited(start().then((_) {
        if (_wsUri != null) capture(blockedMs: blockedMs, endMicros: endMicros);
      }));
      return;
    }
    // At most one report every 10 s: reading samples is itself work on this thread.
    if (DateTime.now().difference(_lastCapture) < const Duration(seconds: 10)) return;
    _lastCapture = DateTime.now();
    _capturing = true;
    unawaited(_capture(blockedMs, endMicros).whenComplete(() => _capturing = false));
  }

  static Future<void> _capture(int blockedMs, int endMicros) async {
    WebSocket? ws;
    try {
      ws = await WebSocket.connect(_wsUri.toString()).timeout(const Duration(seconds: 4));
      final pending = <String, Completer<Map<String, dynamic>>>{};
      var nextId = 0;
      ws.listen((raw) async {
        try {
          // The CPU samples answer can be many MB: reading it here froze the screen for
          // seconds (2026-12-11, 3–10 s "stalls" that were the profiler itself). Read big
          // answers on a background isolate.
          final text = raw as String;
          // compute() with a top-level function: a closure made here also carried the
          // WebSocket of this listener, which cannot be sent to another isolate.
          final m = (text.length > 64 * 1024 ? await compute(_decodeJson, text) : jsonDecode(text))
              as Map<String, dynamic>;
          final c = pending.remove(m['id']?.toString());
          if (c != null) c.complete((m['result'] as Map?)?.cast<String, dynamic>() ?? <String, dynamic>{});
        } catch (e, st) { logQuiet(e, st, 'stall_profiler#1'); }
      }, onError: (_) {}, cancelOnError: true);

      Future<Map<String, dynamic>> call(String method, [Map<String, dynamic>? params]) {
        final id = '${nextId++}';
        final c = Completer<Map<String, dynamic>>();
        pending[id] = c;
        ws!.add(jsonEncode({'jsonrpc': '2.0', 'id': id, 'method': method, 'params': params ?? {}}));
        return c.future.timeout(const Duration(seconds: 20));
      }

      final vm = await call('getVM');
      final isolates = (vm['isolates'] as List? ?? const []).cast<Map>();
      if (isolates.isEmpty) return;
      final main = isolates.firstWhere((i) => i['name'] == 'main', orElse: () => isolates.first);

      // Only the last few seconds of a long block: enough to name the code, small to read.
      final windowMs = blockedMs > 4000 ? 4000 : blockedMs;
      final res = await call('getCpuSamples', {
        'isolateId': main['id'],
        'timeOriginMicros': endMicros - windowMs * 1000,
        'timeExtentMicros': windowMs * 1000,
      });
      final samples = (res['samples'] as List? ?? const []).cast<Map>();
      final functions = (res['functions'] as List? ?? const []).cast<Map>();
      if (samples.isEmpty) {
        PerfLog.write('[StallProfile] $blockedMs ms block: no CPU samples (the thread was waiting, not computing — '
            'e.g. disk, a native call or the debugger).');
        return;
      }

      // The UI thread is the one that was busy: the thread with most samples in the window.
      final perThread = <Object?, int>{};
      for (final s in samples) {
        perThread[s['tid']] = (perThread[s['tid']] ?? 0) + 1;
      }
      final busiest = perThread.entries.reduce((a, b) => a.value >= b.value ? a : b).key;
      final mine = samples.where((s) => s['tid'] == busiest).toList();

      String nameOf(int idx) {
        if (idx < 0 || idx >= functions.length) return '?';
        final f = functions[idx]['function'];
        final url = (functions[idx]['resolvedUrl'] ?? '').toString();
        final file = url.isEmpty ? '' : url.split('/').last;
        if (f is! Map) return '?';
        final owner = f['owner'];
        final ownerName = owner is Map && owner['name'] != null && owner['type'] != '@Library' ? '${owner['name']}.' : '';
        return '$ownerName${f['name']}${file.isEmpty ? '' : ' ($file)'}';
      }

      bool isApp(int idx) =>
          idx >= 0 && idx < functions.length && (functions[idx]['resolvedUrl'] ?? '').toString().contains('package:gmwf/');

      final inclusive = <int, int>{};
      final top = <int, int>{};
      for (final s in mine) {
        final stack = (s['stack'] as List? ?? const []).cast<int>();
        if (stack.isEmpty) continue;
        top[stack.first] = (top[stack.first] ?? 0) + 1;
        for (final idx in stack.toSet()) {
          if (isApp(idx)) inclusive[idx] = (inclusive[idx] ?? 0) + 1;
        }
      }
      String fmt(Map<int, int> m, int take) {
        final list = m.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
        return list.take(take).map((e) => '${(e.value * 100 / mine.length).round()}% ${nameOf(e.key)}').join(' · ');
      }

      PerfLog.write('[StallProfile] $blockedMs ms block, ${mine.length} samples'
          '${blockedMs > windowMs ? ' (last $windowMs ms)' : ''}. In app code: ${fmt(inclusive, 14)} | On top: ${fmt(top, 6)}');
    } catch (e) {
      PerfLog.write('[StallProfile] could not read samples: $e');
    } finally {
      try {
        await ws?.close();
      } catch (e, st) { logQuiet(e, st, 'stall_profiler#2'); }
    }
  }
}

/// Top-level so it can run on a background isolate without carrying anything with it.
Object? _decodeJson(String text) => jsonDecode(text);
