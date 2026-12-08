// lib/services/app_updater.dart
//
// The app update, from start to end (user, 2026-12-07: "it downloads in the
// background and when downloaded automatically trigger the installation and
// guide the user through it").
//
//   check  →  download in the background (the user keeps working; a dropped
//             connection or a closed app continues where it stopped)
//          →  ready: the "Update ready" dialog opens by itself and starts the
//             installer after a short countdown (it can be put off 30 minutes,
//             at most 3 times; never when the update is required)
//          →  installing: the installer closes GMWF, installs, opens it again
//          →  next start: "GMWF was updated" (or "did not finish — try again").
//
// A server PC installs without any window as soon as the download is done.
// On Android the download starts by itself on Wi-Fi only; on mobile data the
// user is asked first.
//
// This class holds no widgets. The screens are in widgets/update_dialog_widget.dart
// (UpdateStatusHost listens to [state] and [installPrompt]).

import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:hive/hive.dart';

import 'auto_update_service.dart';
import 'cloud/sync_log.dart';

enum UpdateStage { idle, checking, available, downloading, ready, installing, failed }

@immutable
class UpdateState {
  const UpdateState({
    this.stage = UpdateStage.idle,
    this.info,
    this.received = 0,
    this.total = 0,
    this.message,
    this.filePath,
    this.retryAt,
  });

  final UpdateStage stage;
  final UpdateInfo? info;

  /// Bytes downloaded / size of the installer (0 = not known yet).
  final int received;
  final int total;

  /// A plain sentence for the user: why the download waits, or why the install did not start.
  final String? message;

  /// The downloaded installer (stage ready / installing).
  final String? filePath;

  /// When the download tries again by itself (stage downloading, after a failed try).
  final DateTime? retryAt;

  String get version => info?.latestVersion ?? '';
  double? get fraction => total > 0 ? (received / total).clamp(0.0, 1.0) : null;
  bool get waitingToRetry => stage == UpdateStage.downloading && retryAt != null;

  /// "86 of 201 MB", "86 MB" when the size is not known, '' before the first byte.
  String get sizeText {
    final big = (total > 0 ? total : received) >= 100 * 1024 * 1024;
    String mb(int b) => (b / (1024 * 1024)).toStringAsFixed(big ? 0 : 1);
    if (total > 0) return '${mb(received)} of ${mb(total)} MB';
    if (received > 0) return '${mb(received)} MB';
    return '';
  }
}

typedef UpdateNotice = void Function(String title, String message, {bool success});

class AppUpdater {
  AppUpdater._();
  static final AppUpdater instance = AppUpdater._();

  @visibleForTesting
  AppUpdater.forTest();

  static const Duration postponeFor = Duration(minutes: 30);
  static const int maxPostpones = 3;
  static const Duration minCheckGap = Duration(minutes: 30);
  static const Duration installCountdown = Duration(seconds: 60);
  static const List<Duration> retryDelays = [
    Duration(seconds: 20),
    Duration(minutes: 1),
    Duration(minutes: 3),
    Duration(minutes: 10),
    Duration(minutes: 30),
  ];

  final ValueNotifier<UpdateState> state = ValueNotifier(const UpdateState());

  /// Goes up by one whenever the "Update ready" dialog should open.
  final ValueNotifier<int> installPrompt = ValueNotifier(0);

  /// Whether the dialog asked for by the last [installPrompt] starts the installer by
  /// itself after [installCountdown] (true when the app opened it, false when the user did).
  bool promptCountsDown = true;

  /// Short messages for the user ("GMWF is up to date"); set by the screen layer.
  UpdateNotice? onNotice;

  // Replaceable parts (tests).
  @visibleForTesting
  Future<UpdateInfo?> Function() checker = AutoUpdateService.checkForUpdates;
  @visibleForTesting
  Future<String> Function() installedVersion = AutoUpdateService.getAppVersion;
  @visibleForTesting
  Future<String> Function(String version) pathFor = AutoUpdateService.installerPathFor;
  @visibleForTesting
  Future<void> Function({String? keepVersion}) cleaner = AutoUpdateService.cleanOldInstallers;
  @visibleForTesting
  Future<UpdateDownloadResult> Function(
    String url,
    String targetPath, {
    int? expectedSize,
    String? sha256Hex,
    required void Function(int received, int total) onProgress,
  }) downloader = _defaultDownloader;
  @visibleForTesting
  Future<String?> Function(String filePath, {bool unattended}) launcher = AutoUpdateService.launchInstaller;
  @visibleForTesting
  Future<bool> Function() mayDownloadNow = _defaultMayDownloadNow;
  @visibleForTesting
  Map<String, dynamic>? settingsForTest;
  @visibleForTesting
  DateTime Function() now = DateTime.now;

  static Future<UpdateDownloadResult> _defaultDownloader(
    String url,
    String targetPath, {
    int? expectedSize,
    String? sha256Hex,
    required void Function(int received, int total) onProgress,
  }) =>
      AutoUpdateService.downloadResumable(url, targetPath,
          expectedSize: expectedSize, sha256Hex: sha256Hex, onProgress: onProgress);

  /// Desktop: always. Android / iOS: only on Wi-Fi or cable (an update is large).
  static Future<bool> _defaultMayDownloadNow() async {
    if (defaultTargetPlatform != TargetPlatform.android && defaultTargetPlatform != TargetPlatform.iOS) return true;
    try {
      final c = await Connectivity().checkConnectivity();
      return c.any((r) => r == ConnectivityResult.wifi || r == ConnectivityResult.ethernet);
    } catch (_) {
      return false;
    }
  }

  bool _serverMode = false;
  bool _started = false;
  bool _downloading = false;
  int _attempt = 0;
  DateTime? _lastCheck;
  Timer? _retryTimer;
  Timer? _postponeTimer;
  Timer? _watchdog;

  /// True when the last install on this PC was started but the app came back on the old version.
  bool lastInstallDidNotFinish = false;

  // ── Small settings (app_settings box) ─────────────────────────────────────

  static const _kPending = 'update_pending_version';
  static const _kPostponeVersion = 'update_postpone_version';
  static const _kPostponeCount = 'update_postpone_count';
  static const _kPostponeUntil = 'update_postpone_until';

  bool get _settingsOpen => settingsForTest != null || Hive.isBoxOpen('app_settings');

  dynamic _get(String key) {
    if (settingsForTest != null) return settingsForTest![key];
    if (!Hive.isBoxOpen('app_settings')) return null;
    return Hive.box('app_settings').get(key);
  }

  void _put(String key, dynamic value) {
    if (settingsForTest != null) {
      value == null ? settingsForTest!.remove(key) : settingsForTest![key] = value;
      return;
    }
    if (!Hive.isBoxOpen('app_settings')) return;
    final box = Hive.box('app_settings');
    value == null ? box.delete(key) : box.put(key, value);
  }

  // ── After a restart: did the last install work? ───────────────────────────

  /// Call once the settings are open. Safe to call many times.
  Future<void> onAppStart() async {
    if (kIsWeb || _started || !_settingsOpen) return;
    _started = true;
    final pending = (_get(_kPending) ?? '').toString();
    if (pending.isEmpty) return;
    _put(_kPending, null);
    final current = await installedVersion();
    if (AutoUpdateService.compareVersions(current, pending) <= 0) {
      SyncLog.write('Update: now on version $current (installed $pending)');
      _clearPostpone();
      unawaited(cleaner(keepVersion: null));
      onNotice?.call('GMWF was updated', 'This PC now runs version $current.', success: true);
    } else {
      SyncLog.write('Update: install of $pending did not finish (still on $current)');
      lastInstallDidNotFinish = true;
    }
  }

  // ── Check ─────────────────────────────────────────────────────────────────

  /// Looks for a newer version and, when there is one, starts the background download.
  /// [manual] = the user pressed "Check for updates": always checks and always answers.
  Future<void> check({bool manual = false, bool serverMode = false}) async {
    if (kIsWeb) return;
    if (!manual) _serverMode = serverMode;
    await onAppStart();

    final s = state.value;
    switch (s.stage) {
      case UpdateStage.installing:
      case UpdateStage.checking:
        return;
      case UpdateStage.downloading:
        if (manual) {
          final pct = s.fraction == null ? '' : ' (${(s.fraction! * 100).round()}%)';
          onNotice?.call('The update is downloading$pct', 'You can keep working. It installs when the download is done.',
              success: true);
        }
        return;
      case UpdateStage.ready:
        _offerInstall(manual: manual);
        return;
      case UpdateStage.idle:
      case UpdateStage.available:
      case UpdateStage.failed:
        break;
    }

    final t = now();
    if (!manual && _lastCheck != null && t.difference(_lastCheck!) < minCheckGap) return;
    _lastCheck = t;

    if (manual) state.value = const UpdateState(stage: UpdateStage.checking);
    UpdateInfo? info;
    try {
      info = await checker();
    } catch (e) {
      debugPrint('[AppUpdater] check failed: $e');
    }

    if (info == null || !info.hasUpdate || info.downloadUrl.isEmpty) {
      // A failed check never hides an update already found.
      state.value = (info == null && s.info != null) ? s : const UpdateState();
      if (manual) {
        if (info == null) {
          onNotice?.call('Could not check for updates', 'Check the internet connection and try again.', success: false);
        } else {
          onNotice?.call('GMWF is up to date', 'This is the newest version (${await installedVersion()}).', success: true);
        }
      }
      if (info != null) unawaited(cleaner(keepVersion: null));
      return;
    }

    _attempt = 0;
    _retryTimer?.cancel();
    if (manual || _serverMode || await mayDownloadNow()) {
      unawaited(_download(info));
    } else {
      state.value = UpdateState(stage: UpdateStage.available, info: info, total: info.assetSize ?? 0);
    }
  }

  // ── Download ──────────────────────────────────────────────────────────────

  /// Starts (or restarts) the download of the update already found. For the
  /// "Download" / "Try again" buttons.
  Future<void> startDownload() async {
    final info = state.value.info;
    if (info == null) return;
    _attempt = 0;
    _retryTimer?.cancel();
    await _download(info);
  }

  Future<void> _download(UpdateInfo info) async {
    if (_downloading) return;
    _downloading = true;
    try {
      final target = await pathFor(info.latestVersion);
      await cleaner(keepVersion: info.latestVersion);
      var received = state.value.info?.latestVersion == info.latestVersion ? state.value.received : 0;
      var total = info.assetSize ?? 0;
      state.value = UpdateState(stage: UpdateStage.downloading, info: info, received: received, total: total);
      SyncLog.write('Update: downloading ${info.latestVersion}');

      final result = await downloader(
        info.downloadUrl,
        target,
        expectedSize: info.assetSize,
        sha256Hex: info.sha256,
        onProgress: (r, t) {
          received = r;
          if (t > 0) total = t;
          state.value = UpdateState(stage: UpdateStage.downloading, info: info, received: r, total: total);
        },
      );

      if (result.ok) {
        _attempt = 0;
        SyncLog.write('Update: ${info.latestVersion} downloaded');
        state.value = UpdateState(
            stage: UpdateStage.ready, info: info, filePath: target, received: received, total: total);
        _onReady();
        return;
      }

      SyncLog.write('Update: download of ${info.latestVersion} stopped: ${result.error}');
      if (result.retryable && _attempt < retryDelays.length) {
        final wait = retryDelays[_attempt++];
        state.value = UpdateState(
          stage: UpdateStage.downloading,
          info: info,
          received: received,
          total: total,
          message: result.error,
          retryAt: now().add(wait),
        );
        _retryTimer?.cancel();
        _retryTimer = Timer(wait, () => unawaited(_download(info)));
      } else {
        state.value = UpdateState(
            stage: UpdateStage.failed, info: info, received: received, total: total, message: result.error);
      }
    } catch (e) {
      debugPrint('[AppUpdater] download error: $e');
      state.value = UpdateState(stage: UpdateStage.failed, info: info, message: 'The download stopped unexpectedly.');
    } finally {
      _downloading = false;
    }
  }

  // ── Ready → install ───────────────────────────────────────────────────────

  void _onReady() {
    if (_serverMode) {
      unawaited(install(unattended: true));
    } else {
      _offerInstall(manual: false);
    }
  }

  int get _postponeCount {
    if ((_get(_kPostponeVersion) ?? '').toString() != state.value.version) return 0;
    final n = _get(_kPostponeCount);
    return n is int ? n : 0;
  }

  /// How many more times "Later" may be pressed for this version.
  int get postponesLeft {
    if (state.value.info?.forceUpdate == true) return 0;
    return (maxPostpones - _postponeCount).clamp(0, maxPostpones);
  }

  DateTime? get _postponedUntil {
    if ((_get(_kPostponeVersion) ?? '').toString() != state.value.version) return null;
    return DateTime.tryParse((_get(_kPostponeUntil) ?? '').toString());
  }

  void _clearPostpone() {
    _put(_kPostponeVersion, null);
    _put(_kPostponeCount, null);
    _put(_kPostponeUntil, null);
  }

  void _offerInstall({required bool manual}) {
    if (state.value.stage != UpdateStage.ready) return;
    if (!manual) {
      final until = _postponedUntil;
      final t = now();
      if (until != null && t.isBefore(until)) {
        _postponeTimer?.cancel();
        _postponeTimer = Timer(until.difference(t), () => _offerInstall(manual: false));
        return;
      }
    }
    promptCountsDown = !manual;
    installPrompt.value++;
  }

  /// The user opens the "Update ready" dialog himself (from the small status card).
  void openInstallDialog() => _offerInstall(manual: true);

  /// "Later": the dialog comes back in [postponeFor].
  void postpone() {
    if (postponesLeft <= 0) return;
    final v = state.value.version;
    final count = _postponeCount + 1;
    _put(_kPostponeVersion, v);
    _put(_kPostponeCount, count);
    _put(_kPostponeUntil, now().add(postponeFor).toIso8601String());
    SyncLog.write('Update: $v put off ($count of $maxPostpones)');
    _postponeTimer?.cancel();
    _postponeTimer = Timer(postponeFor, () => _offerInstall(manual: false));
  }

  /// Starts the installer. On Windows the installer then closes GMWF, installs and
  /// opens it again; on Android the system asks the user to confirm.
  Future<void> install({bool unattended = false}) async {
    final s = state.value;
    if (s.stage != UpdateStage.ready || s.filePath == null || s.info == null) return;
    final info = s.info!;
    final file = s.filePath!;
    state.value = UpdateState(stage: UpdateStage.installing, info: info, filePath: file, received: s.received, total: s.total);
    _put(_kPending, info.latestVersion);
    SyncLog.write('Update: starting the installer for ${info.latestVersion}${unattended ? ' (no window)' : ''}');
    try {
      await SyncLog.flushNow();
    } catch (_) {}

    final problem = await launcher(file, unattended: unattended);
    if (problem != null) {
      _put(_kPending, null);
      SyncLog.write('Update: installer did not start: $problem');
      var fileThere = true;
      try {
        fileThere = await File(file).exists();
      } catch (_) {}
      if (!fileThere) {
        state.value = UpdateState(stage: UpdateStage.idle, info: info);
        unawaited(startDownload());
      } else {
        state.value = UpdateState(
            stage: UpdateStage.ready, info: info, filePath: file, received: s.received, total: s.total, message: problem);
      }
      return;
    }

    // Normally the installer closes this app within a minute. Still here after four:
    // it was cancelled or failed, so offer it again.
    _watchdog?.cancel();
    _watchdog = Timer(const Duration(minutes: 4), () {
      if (state.value.stage != UpdateStage.installing) return;
      _put(_kPending, null);
      state.value = UpdateState(
        stage: UpdateStage.ready,
        info: info,
        filePath: file,
        received: s.received,
        total: s.total,
        message: 'The update did not finish. Press "Install now" to try again.',
      );
    });
  }

  /// The installer window was closed or cancelled: back to "ready" so it can be started again.
  void installWasCancelled() {
    final s = state.value;
    if (s.stage != UpdateStage.installing) return;
    _watchdog?.cancel();
    _put(_kPending, null);
    state.value = UpdateState(stage: UpdateStage.ready, info: s.info, filePath: s.filePath, received: s.received, total: s.total);
  }

  @visibleForTesting
  void disposeTimers() {
    _retryTimer?.cancel();
    _postponeTimer?.cancel();
    _watchdog?.cancel();
  }
}
