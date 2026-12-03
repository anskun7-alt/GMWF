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

import 'package:flutter/foundation.dart';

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
