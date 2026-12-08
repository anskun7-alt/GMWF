// lib/utils/quiet_log.dart
//
// Console logging that cannot hold the app up.
//
// Why: the app wrote 4–5 console lines for every LAN message (plus ~1,500 debugPrint call
// sites). A console write is a blocking call: when the terminal reading it is slow or stuck
// (an IDE terminal under a flood, a console window with text selected), the app's main thread
// waits inside the write — the window shows "Not Responding" with 0 % CPU. On 2026-12-02 a
// debug run froze for 20+ minutes exactly like that. Release builds have no console, but the
// string building still cost CPU on every message.
//
//   • vprint(...)       — per-message LAN / sync detail. Printed only when the app is built
//                         with --dart-define=GMWF_VERBOSE=true.
//   • limitedDebugPrint — replaces debugPrint in debug / profile runs: at most [maxPerSecond]
//                         lines a second; the rest are counted and reported in one line.
//
// What matters at a clinic is in the log FILES (gmwf_sync.log, gmwf_perf.log, gmwf_crash.log),
// which are written off the console and are not limited here.

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Records an error that the app deliberately carries on from (the body of a
/// `catch` that used to be empty). One line in `gmwf_errors.log`, next to the
/// other logs; never the console, never throws, never changes what the caller does.
///
/// [where] names the place ("patients: load list"). Each place writes at most one
/// line per [QuietErrorLog.perPlace]; repeats in between are counted and shown on
/// the next line as "(+n more)", so a failing loop on a LAN path cannot flood the disk.
///
///   try { ... } catch (e, st) { logQuiet(e, st, 'token screen: read vitals'); }
void logQuiet(Object error, StackTrace? stack, String where) {
  try {
    QuietErrorLog.record(error, stack, where);
  } catch (_) {
    // Logging must never be the thing that breaks the caller.
  }
}

class QuietErrorLog {
  QuietErrorLog._();

  /// One line per place per this long.
  static const Duration perPlace = Duration(seconds: 30);
  static const int _maxPlaces = 400;
  static const int _maxBytes = 1024 * 1024;

  static final Map<String, int> _lastMs = {};
  static final Map<String, int> _skipped = {};
  static final List<String> _buffer = [];
  static Timer? _flushTimer;
  static File? _file;
  static bool _flushing = false;

  /// Tests: receive the lines instead of the file.
  @visibleForTesting
  static void Function(String line)? sink;

  /// Tests: the clock.
  @visibleForTesting
  static int Function() nowMs = _realNow;
  static int _realNow() => DateTime.now().millisecondsSinceEpoch;

  @visibleForTesting
  static void resetForTests() {
    _lastMs.clear();
    _skipped.clear();
    _buffer.clear();
    _flushTimer?.cancel();
    _flushTimer = null;
    sink = null;
    nowMs = _realNow;
  }

  static void record(Object error, StackTrace? stack, String where) {
    final now = nowMs();
    final last = _lastMs[where];
    if (last != null && now - last < perPlace.inMilliseconds) {
      _skipped[where] = (_skipped[where] ?? 0) + 1;
      return;
    }
    if (_lastMs.length >= _maxPlaces && last == null) {
      _lastMs.clear();
      _skipped.clear();
    }
    _lastMs[where] = now;
    final more = _skipped.remove(where) ?? 0;

    var text = error.toString().replaceAll('\n', ' ').trim();
    if (text.length > 300) text = '${text.substring(0, 300)}…';
    final at = _firstAppFrame(stack);
    final line = '[${DateTime.fromMillisecondsSinceEpoch(now).toIso8601String()}] $where: $text'
        '${at == null ? '' : ' @ $at'}${more > 0 ? ' (+$more more)' : ''}';

    final s = sink;
    if (s != null) {
      s(line);
      return;
    }
    if (kIsWeb || _underFlutterTest) return;
    _buffer.add(line);
    if (_buffer.length > 500) _buffer.removeRange(0, _buffer.length - 500);
    // The logger must never be the thing that fails: a timer made here can be refused
    // (for example inside a test zone), so that is swallowed too.
    try {
      _flushTimer ??= Timer(const Duration(seconds: 5), _flush);
    } catch (_) {
      // Nothing to do: the line stays in the buffer for the next flush.
    }
  }

  /// `flutter test` sets FLUTTER_TEST: no file and no timer there (a pending timer fails
  /// widget tests). Tests read lines through [sink].
  static final bool _underFlutterTest = () {
    try {
      return Platform.environment.containsKey('FLUTTER_TEST');
    } catch (_) {
      return false;
    }
  }();

  /// The first stack line inside this app (short), so the place can be found.
  static String? _firstAppFrame(StackTrace? stack) {
    if (stack == null) return null;
    for (final raw in stack.toString().split('\n')) {
      final i = raw.indexOf('package:gmwf/');
      if (i < 0 || raw.contains('quiet_log.dart')) continue;
      var frame = raw.substring(i + 'package:gmwf/'.length).trim();
      if (frame.endsWith(')')) frame = frame.substring(0, frame.length - 1);
      return frame;
    }
    return null;
  }

  static Future<void> _flush() async {
    _flushTimer = null;
    if (_flushing || _buffer.isEmpty) return;
    _flushing = true;
    final lines = List<String>.of(_buffer);
    _buffer.clear();
    try {
      final file = _file ??= File(p.join((await getApplicationSupportDirectory()).path, 'gmwf_errors.log'));
      if (await file.exists() && await file.length() > _maxBytes) {
        final old = File('${file.path}.1');
        if (await old.exists()) await old.delete();
        await file.rename(old.path);
        _file = File(file.path);
      }
      await _file!.writeAsString('${lines.join('\n')}\n', mode: FileMode.append);
    } catch (_) {
      // No file system (tests, web) or the log is locked: nothing else to do.
    } finally {
      _flushing = false;
    }
  }
}

/// Full console detail (every LAN message, every sync step).
const bool kVerboseLog = bool.fromEnvironment('GMWF_VERBOSE');

/// Console line for per-message detail; a no-op unless [kVerboseLog].
void vprint(Object? message) {
  if (!kVerboseLog) return;
  // ignore: avoid_print
  print(message);
}

class QuietLog {
  QuietLog._();

  static const int maxPerSecond = 25;

  static int _windowStartMs = 0;
  static int _inWindow = 0;
  static int _dropped = 0;

  /// Call once at start-up (before runApp).
  static void install() {
    if (kReleaseMode) {
      debugPrint = (String? message, {int? wrapWidth}) {};
    } else if (!kVerboseLog) {
      debugPrint = limitedDebugPrint;
    }
  }

  /// True when one more line may be written now. Exposed for the tests.
  @visibleForTesting
  static bool allow(int nowMs) {
    if (nowMs - _windowStartMs >= 1000) {
      _windowStartMs = nowMs;
      _inWindow = 0;
    }
    if (_inWindow < maxPerSecond) {
      _inWindow++;
      return true;
    }
    _dropped++;
    return false;
  }

  @visibleForTesting
  static int takeDropped() {
    final d = _dropped;
    _dropped = 0;
    return d;
  }

  static void limitedDebugPrint(String? message, {int? wrapWidth}) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final startedNewWindow = now - _windowStartMs >= 1000;
    if (startedNewWindow && _dropped > 0) {
      final d = takeDropped();
      debugPrintThrottled('[log] $d console lines skipped (build with --dart-define=GMWF_VERBOSE=true to see all)');
    }
    if (!allow(now)) return;
    debugPrintThrottled(message, wrapWidth: wrapWidth);
  }
}
