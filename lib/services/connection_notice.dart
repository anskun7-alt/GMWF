// lib/services/connection_notice.dart
//
// Short, calm notices when the link to the LAN server or the internet is lost or
// comes back (user, 2026-12-05: "notify when we lose the server or reconnect, so the
// user knows we are fine and working or not").
//
// Watches signals that already exist and changes nothing about them:
//   • LAN server: RealtimeManager.isLanHealthyNotifier (3 pongs up / 2 misses down).
//     Only listened to — sending, ACKs and order of LAN messages are untouched.
//   • Internet: NetworkHealthService().onHealthChanged.
//
// Rules (tested in sandbox/connection_notice_test.dart):
//   • A state must hold for [lanHold] / [internetHold] before a notice; a flap shorter
//     than that shows nothing.
//   • At most one notice per real change; nothing for the state found at app start.
//   • "Lost" only after the link was up at least once; "back" only after a "lost"
//     notice was shown (so a desk that is still connecting at start-up says nothing).
//   • LAN notices only on a PC that uses a LAN server (a desk: RealtimeManager has a
//     role). Internet notices are skipped while a desk has a healthy LAN link (the
//     server uploads for it then).
// No console line per event; only `vprint` (off unless GMWF_VERBOSE).

import 'dart:async';

import '../design/components/app_toast.dart';
import '../realtime/realtime_manager.dart';
import '../utils/quiet_log.dart';
import 'network_health_service.dart';

/// Debounced up / down tracker for one link. Pure logic (timers only), so it can be
/// tested with fake time.
class ConnectionNoticeTracker {
  ConnectionNoticeTracker({
    required this.hold,
    required this.onNotice,
    this.grace = Duration.zero,
    bool Function()? enabled,
  }) : enabled = enabled ?? _always;

  static bool _always() => true;

  /// How long a new state must hold before it counts.
  final Duration hold;

  /// After the first report, changes during [grace] only set the baseline.
  final Duration grace;

  /// Called with `false` (lost) or `true` (back). At most once per real change.
  final void Function(bool up) onNotice;

  /// Checked when a notice is due; when false the notice is skipped.
  final bool Function() enabled;

  bool? _current;
  bool _everUp = false;
  bool _lostShown = false;
  bool _graceOver = false;
  Timer? _holdTimer;
  Timer? _graceTimer;

  bool? get current => _current;
  bool get lostShown => _lostShown;

  void report(bool up) {
    if (_current == null) {
      // The state found at start: baseline only, never a notice.
      _current = up;
      _everUp = up;
      if (grace <= Duration.zero) {
        _graceOver = true;
      } else {
        _graceTimer = Timer(grace, () => _graceOver = true);
      }
      return;
    }
    if (!_graceOver) {
      _current = up;
      if (up) _everUp = true;
      return;
    }
    if (up == _current) return;
    _current = up;
    _holdTimer?.cancel();
    _holdTimer = Timer(hold, _settle);
  }

  void _settle() {
    _holdTimer = null;
    final up = _current;
    if (up == null) return;
    if (up) {
      _everUp = true;
      if (!_lostShown) return;
      _lostShown = false;
      if (enabled()) onNotice(true);
    } else {
      if (!_everUp || _lostShown) return;
      if (!enabled()) return; // not shown, so no "back" notice later either
      _lostShown = true;
      onNotice(false);
    }
  }

  void dispose() {
    _holdTimer?.cancel();
    _graceTimer?.cancel();
    _holdTimer = null;
    _graceTimer = null;
  }
}

enum ConnectionNoticeKind { lan, internet }

class ConnectionNotice {
  ConnectionNotice({
    bool Function()? isLanPc,
    bool Function()? lanLinkHealthy,
    void Function(ConnectionNoticeKind kind, bool up)? notify,
    this.lanHold = const Duration(seconds: 5),
    this.internetHold = const Duration(seconds: 15),
    this.internetGrace = const Duration(seconds: 20),
  })  : _isLanPc = isLanPc ?? _defaultIsLanPc,
        _lanLinkHealthy = lanLinkHealthy ?? _defaultLanHealthy,
        _notify = notify ?? showNotice {
    lan = ConnectionNoticeTracker(
      hold: lanHold,
      enabled: () => _isLanPc(),
      onNotice: (up) => _notify(ConnectionNoticeKind.lan, up),
    );
    internet = ConnectionNoticeTracker(
      hold: internetHold,
      grace: internetGrace,
      // A desk linked to its LAN server: the server uploads, so internet changes don't matter here.
      enabled: () => !(_isLanPc() && _lanLinkHealthy()),
      onNotice: (up) => _notify(ConnectionNoticeKind.internet, up),
    );
  }

  static final ConnectionNotice instance = ConnectionNotice();

  final Duration lanHold;
  final Duration internetHold;
  final Duration internetGrace;
  final bool Function() _isLanPc;
  final bool Function() _lanLinkHealthy;
  final void Function(ConnectionNoticeKind kind, bool up) _notify;

  late final ConnectionNoticeTracker lan;
  late final ConnectionNoticeTracker internet;

  bool _started = false;
  StreamSubscription<NetworkQualityState>? _netSub;
  Timer? _recheckTimer;

  static bool _defaultIsLanPc() {
    try {
      return (RealtimeManager().role ?? '').isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  static bool _defaultLanHealthy() => RealtimeManager.isLanHealthyNotifier.value;

  /// Feeds a LAN health value (from the notifier, or a test).
  void onLanHealth(bool healthy) => lan.report(healthy);

  /// Feeds an internet value (from NetworkHealthService, or a test).
  void onInternet(bool online) => internet.report(online);

  /// Starts watching once per app run. Safe to call many times.
  void start() {
    if (_started) return;
    _started = true;
    try {
      final notifier = RealtimeManager.isLanHealthyNotifier;
      lan.report(notifier.value);
      notifier.addListener(_lanListener);
    } catch (e) {
      vprint('[ConnectionNotice] LAN watch not started: $e');
    }
    try {
      final net = NetworkHealthService();
      internet.report(net.currentState != NetworkQualityState.offline);
      _netSub = net.onHealthChanged.listen((state) {
        final online = state != NetworkQualityState.offline;
        internet.report(online);
        if (!online) {
          // One quick re-check: a single slow probe marks "offline" until the next
          // 90 s check; this lets it come back inside the hold time instead.
          _recheckTimer?.cancel();
          _recheckTimer = Timer(const Duration(seconds: 3), () => unawaited(net.checkHealthNow()));
        }
      });
    } catch (e) {
      vprint('[ConnectionNotice] internet watch not started: $e');
    }
  }

  void _lanListener() => lan.report(RealtimeManager.isLanHealthyNotifier.value);

  /// Stops watching (tests; the app keeps it for the whole run).
  void stop() {
    _started = false;
    try {
      RealtimeManager.isLanHealthyNotifier.removeListener(_lanListener);
    } catch (e, st) { logQuiet(e, st, 'connection_notice#1'); }
    _netSub?.cancel();
    _netSub = null;
    _recheckTimer?.cancel();
    lan.dispose();
    internet.dispose();
  }

  // ── Wording (plain, calm; the toast's own icon carries the meaning) ───────────
  static const lanLostTitle = 'Lost the connection to the server';
  static const lanLostMessage =
      'You can keep working — everything is saved on this PC and will be sent when it is back.';
  static const lanBackTitle = 'Connected to the server again';
  static const lanBackMessage = 'Sending what was saved on this PC.';
  static const netLostTitle = 'Internet connection lost';
  static const netLostMessage =
      'You can keep working — everything is saved on this PC and goes to the cloud when the internet is back.';
  static const netBackTitle = 'Internet is back';
  static const netBackMessage = 'Sending saved work to the cloud.';

  static void showNotice(ConnectionNoticeKind kind, bool up) {
    vprint('[ConnectionNotice] ${kind.name} ${up ? 'back' : 'lost'}');
    final lanKind = kind == ConnectionNoticeKind.lan;
    unawaited(AppToast.show(
      title: lanKind ? (up ? lanBackTitle : lanLostTitle) : (up ? netBackTitle : netLostTitle),
      message: lanKind ? (up ? lanBackMessage : lanLostMessage) : (up ? netBackMessage : netLostMessage),
      kind: up ? GToastKind.success : GToastKind.warning,
      duration: Duration(seconds: up ? 5 : 8),
    ));
  }
}
