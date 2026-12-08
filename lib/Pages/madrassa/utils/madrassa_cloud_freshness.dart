import 'package:gmwf/utils/quiet_log.dart';
import 'dart:async';
import 'dart:io' show SocketException;

import 'package:firebase_core/firebase_core.dart' show FirebaseException;
import 'package:flutter/foundation.dart';
import 'package:hive/hive.dart';
import 'package:intl/intl.dart';

/// Why the last cloud read for a branch did not bring fresh data.
enum MadrassaCloudProblem {
  /// The last read worked.
  none,

  /// The phone has no internet (or the read came back from the phone's own old copy).
  offline,

  /// The cloud refused: its free daily limit is used up (resets about 1 pm Pakistan time).
  quota,

  /// The cloud did not answer in time, or answered with another error.
  unreachable,
}

/// When this device last read a branch's madrassa day logs from the CLOUD itself (not from
/// the phone's own copy), and why the latest read failed, if it did.
///
/// Guardian phones use only the internet (user, 2026-12-05: parents said their child's data
/// was "not showing properly" while the desk PC showed it). Reads failed silently and the
/// portal kept showing old data with nothing on screen to say so; the portal now shows
/// "Last updated hh:mm" and a plain message when the phone is offline or the cloud is busy.
class MadrassaCloudFreshness {
  MadrassaCloudFreshness._();

  /// Bumped on every change, so screens can rebuild.
  static final ValueNotifier<int> revision = ValueNotifier<int>(0);

  static final Map<String, DateTime> _lastOk = {};
  static final Map<String, MadrassaCloudProblem> _problem = {};
  static final Map<String, DateTime> _persistedAt = {};

  static String _flagKey(String branch) => 'madrassa_cloud_ok|$branch';

  /// Last successful cloud read for [branch] on this device (kept across restarts).
  static DateTime? lastSuccess(String branch) {
    final b = branch.toLowerCase().trim();
    final mem = _lastOk[b];
    if (mem != null) return mem;
    try {
      if (Hive.isBoxOpen('app_flags')) {
        final raw = Hive.box('app_flags').get(_flagKey(b));
        final at = raw is String ? DateTime.tryParse(raw) : null;
        if (at != null) _lastOk[b] = at;
        return at;
      }
    } catch (e, st) { logQuiet(e, st, 'madrassa_cloud_freshness#1'); }
    return null;
  }

  /// Problem of the latest read for [branch] ([MadrassaCloudProblem.none] when it worked).
  static MadrassaCloudProblem problemFor(String branch) =>
      _problem[branch.toLowerCase().trim()] ?? MadrassaCloudProblem.none;

  /// A read came back from the cloud itself.
  static void recordSuccess(String branch, {DateTime? at}) {
    final b = branch.toLowerCase().trim();
    if (b.isEmpty) return;
    final when = at ?? DateTime.now();
    final hadProblem = _problem.remove(b) != null;
    final prev = _lastOk[b];
    _lastOk[b] = when;
    // Written to disk at most once a minute (live listeners can fire often).
    final last = _persistedAt[b];
    if (last == null || when.difference(last) >= const Duration(minutes: 1)) {
      _persistedAt[b] = when;
      try {
        if (Hive.isBoxOpen('app_flags')) Hive.box('app_flags').put(_flagKey(b), when.toIso8601String());
      } catch (e, st) { logQuiet(e, st, 'madrassa_cloud_freshness#2'); }
    }
    if (hadProblem || prev == null || when.difference(prev) >= const Duration(seconds: 30)) {
      revision.value++;
    }
  }

  /// A read failed (or came back from the phone's own copy: pass [MadrassaCloudProblem.offline]).
  static void recordProblem(String branch, MadrassaCloudProblem problem) {
    final b = branch.toLowerCase().trim();
    if (b.isEmpty || problem == MadrassaCloudProblem.none) return;
    if (_problem[b] == problem) return;
    _problem[b] = problem;
    revision.value++;
  }

  /// A read threw [error].
  static void recordFailure(String branch, Object error) => recordProblem(branch, classify(error));

  /// What kind of failure [error] is. Firestore says `resource-exhausted` when the daily
  /// free limit is used up (the REST API says HTTP 429 "Quota exceeded").
  static MadrassaCloudProblem classify(Object error) {
    if (error is FirebaseException) {
      switch (error.code) {
        case 'resource-exhausted':
          return MadrassaCloudProblem.quota;
        case 'unavailable':
          return MadrassaCloudProblem.offline;
      }
    }
    if (error is SocketException) return MadrassaCloudProblem.offline;
    final text = error.toString().toLowerCase();
    if (text.contains('resource-exhausted') ||
        text.contains('resource_exhausted') ||
        text.contains('quota') ||
        text.contains('429')) {
      return MadrassaCloudProblem.quota;
    }
    if (error is TimeoutException) return MadrassaCloudProblem.unreachable;
    if (text.contains('unavailable') || text.contains('failed host lookup') || text.contains('network')) {
      return MadrassaCloudProblem.offline;
    }
    return MadrassaCloudProblem.unreachable;
  }

  /// "Last updated 2:05 pm" (today), "Last updated yesterday 6:40 pm", "… 03-12-2026 6:40 pm",
  /// or "Not updated from the internet yet". Urdu when [urdu].
  static String lastUpdatedLine(DateTime? at, {required DateTime now, required bool urdu}) {
    if (at == null) {
      return urdu ? 'ابھی تک انٹرنیٹ سے تازہ معلومات نہیں آئیں' : 'Not updated from the internet yet';
    }
    final time = DateFormat('h:mm a').format(at);
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(at.year, at.month, at.day);
    final daysAgo = today.difference(day).inDays;
    if (urdu) {
      final timeUr = time.replaceAll('AM', 'صبح').replaceAll('PM', 'شام');
      if (daysAgo <= 0) return 'آخری بار تازہ: $timeUr';
      if (daysAgo == 1) return 'آخری بار تازہ: کل $timeUr';
      return 'آخری بار تازہ: ${DateFormat('dd-MM-yyyy').format(at)} $timeUr';
    }
    if (daysAgo <= 0) return 'Last updated $time';
    if (daysAgo == 1) return 'Last updated yesterday $time';
    return 'Last updated ${DateFormat('dd-MM-yyyy').format(at)} $time';
  }

  /// Plain message for [problem], or null when there is none.
  static String? problemMessage(MadrassaCloudProblem problem, {required bool urdu}) {
    switch (problem) {
      case MadrassaCloudProblem.none:
        return null;
      case MadrassaCloudProblem.offline:
        return urdu
            ? 'فون انٹرنیٹ سے جڑا نہیں ہے۔ پرانی معلومات دکھائی جا رہی ہیں۔ انٹرنیٹ آنے پر نیچے کھینچ کر تازہ کریں۔'
            : 'This phone is not connected to the internet. Showing older information. Pull down to refresh when you are online.';
      case MadrassaCloudProblem.quota:
        return urdu
            ? 'آج سرور مصروف ہے، نئی معلومات دوپہر 1 بجے کے بعد آئیں گی۔ آپ کی معلومات محفوظ ہیں۔'
            : 'The server is busy today. New information will arrive after 1 pm. Nothing is lost.';
      case MadrassaCloudProblem.unreachable:
        return urdu
            ? 'سرور سے رابطہ نہیں ہو سکا۔ پرانی معلومات دکھائی جا رہی ہیں۔ تھوڑی دیر بعد نیچے کھینچ کر دوبارہ کوشش کریں۔'
            : 'Could not reach the server. Showing older information. Pull down to try again in a little while.';
    }
  }

  @visibleForTesting
  static void resetForTest() {
    _lastOk.clear();
    _problem.clear();
    _persistedAt.clear();
  }
}
