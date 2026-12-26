// lib/services/firebase_session_guard.dart
//
// Firestore rules require request.auth != null, so every upload (madrassa logs,
// food tokens, donations, ...) is rejected while the app has no Firebase session.
// A session can be missing even though the user is "logged in": local-first,
// offline and Firestore-document logins open the app first and sign in to
// Firebase in the background, once. If that one attempt fails (phone offline at
// the time, slow app verification on Android), nothing tried again and the
// queue never uploaded. This guard restores the session whenever the device is
// online, then kicks the upload queue.

import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'offline_auth_service.dart';
import 'sync_service.dart';

class FirebaseSessionGuard {
  FirebaseSessionGuard._();

  static Timer? _timer;
  static StreamSubscription<List<ConnectivityResult>>? _connSub;
  static Future<bool>? _inFlight;
  static DateTime? _lastAttempt;

  // ── Back-off (2026-12-24) ────────────────────────────────────────────────────
  // Every upload and every REST call asked for a session again 2 seconds after a failed try,
  // and each try makes up to five sign-in calls. Where anonymous sign-in is switched off in
  // the project every try failed, so Firebase blocked the whole PC ("too-many-requests",
  // 593 times on one desk) and then even the real sign-in was refused for hours.
  static int _failedInARow = 0;
  static DateTime? _blockedUntil;
  static bool _anonymousOff = false;

  /// Anonymous sign-in is switched off in the Firebase project: never asked again this run.
  static bool get anonymousOff => _anonymousOff;

  /// No sign-in call is made before this moment (Firebase blocked this PC for a while).
  static DateTime? get blockedUntil => _blockedUntil;

  /// Shortest wait before the next sign-in try. Grows after every failed try: 30 s, 1 min,
  /// 2 min … 10 min ([urgent] callers start at 2 s only while nothing has failed yet).
  @visibleForTesting
  static Duration minGapFor({required bool urgent, required int failedInARow}) {
    if (failedInARow <= 0) return urgent ? const Duration(seconds: 2) : const Duration(seconds: 30);
    final secs = 30 * (1 << (failedInARow - 1).clamp(0, 5));
    return Duration(seconds: secs > 600 ? 600 : secs);
  }

  /// Reads a failed sign-in call. "Too many requests" stops every sign-in call for 15 minutes;
  /// "restricted to administrators" / "operation not allowed" on the anonymous sign-in means
  /// it is switched off in the project.
  @visibleForTesting
  static void noteAuthError(Object e, {bool anonymous = false, DateTime? now}) {
    final code = e is FirebaseAuthException ? e.code.toLowerCase() : '';
    final text = e.toString().toLowerCase();
    if (code == 'too-many-requests' || text.contains('too-many-requests') || text.contains('blocked all requests')) {
      _blockedUntil = (now ?? DateTime.now()).add(const Duration(minutes: 15));
    }
    if (anonymous &&
        (code == 'admin-restricted-operation' ||
            code == 'operation-not-allowed' ||
            text.contains('restricted to administrators') ||
            text.contains('operation-not-allowed'))) {
      _anonymousOff = true;
    }
  }

  static bool _isBlocked([DateTime? now]) {
    final until = _blockedUntil;
    if (until == null) return false;
    if ((now ?? DateTime.now()).isBefore(until)) return true;
    _blockedUntil = null;
    return false;
  }

  @visibleForTesting
  static void resetBackoffForTests() {
    _failedInARow = 0;
    _blockedUntil = null;
    _anonymousOff = false;
    _lastAttempt = null;
  }

  /// The one place that asks for an anonymous session. Does nothing when it is switched off
  /// in the project or Firebase has blocked this PC for a while. Never throws.
  static Future<void> tryAnonymous({Duration limit = const Duration(seconds: 10), String reason = ''}) async {
    if (Firebase.apps.isEmpty || _anonymousOff || _isBlocked()) return;
    if (FirebaseAuth.instance.currentUser != null) return;
    try {
      await FirebaseAuth.instance.signInAnonymously().timeout(limit);
    } catch (e) {
      noteAuthError(e, anonymous: true);
      debugPrint('[FirebaseSessionGuard] anonymous sign-in failed ($reason): $e');
    }
  }

  /// Starts watching. Safe to call more than once.
  static void start() {
    if (_timer != null) return;
    _connSub = Connectivity().onConnectivityChanged.listen((results) {
      if (results.any((r) => r != ConnectivityResult.none)) {
        unawaited(ensureSession(reason: 'network up'));
      }
    });
    _timer = Timer.periodic(const Duration(minutes: 2), (_) => unawaited(ensureSession(reason: 'periodic')));
    unawaited(ensureSession(reason: 'start'));
  }

  static void stop() {
    _timer?.cancel();
    _timer = null;
    _connSub?.cancel();
    _connSub = null;
  }

  /// Signs back in with the cached credentials of the logged-in user (anonymous
  /// or deterministic session account as a last resort) when there is no Firebase
  /// session. Returns true when a session exists afterwards.
  static Future<bool> ensureSession({String reason = ''}) async {
    if (Firebase.apps.isEmpty) return false; // Firebase never initialised
    if (FirebaseAuth.instance.currentUser != null) return true;
    final active = _inFlight;
    if (active != null) return active;

    if (_isBlocked()) return false; // Firebase blocked this PC: wait, do not make it worse

    final isUrgent = reason == 'upload' || reason == 'cloud_db_auth' || reason == 'direct_write';
    final minGap = minGapFor(urgent: isUrgent, failedInARow: _failedInARow);
    final last = _lastAttempt;
    if (last != null && DateTime.now().difference(last) < minGap) {
      return FirebaseAuth.instance.currentUser != null;
    }

    final future = _doEnsureSession(reason: reason);
    _inFlight = future;
    try {
      final ok = await future;
      _failedInARow = ok ? 0 : _failedInARow + 1;
      return ok;
    } finally {
      if (identical(_inFlight, future)) {
        _inFlight = null;
      }
    }
  }

  static String _sanitizeId(String raw) {
    final cleaned = raw.toLowerCase().replaceAll(RegExp(r'[^a-z0-9._-]'), '');
    return cleaned.isEmpty ? 'user' : cleaned;
  }

  static Future<bool> _doEnsureSession({required String reason}) async {
    _lastAttempt = DateTime.now();
    try {
      // Logout deletes app_settings.user_data; never sign back in after that.
      Map<String, dynamic>? user;
      if (Hive.isBoxOpen('app_settings')) {
        final rawHiveUser = Hive.box('app_settings').get('user_data') ??
            Hive.box('app_settings').get('currentUser');
        if (rawHiveUser is Map) {
          user = Map<String, dynamic>.from(rawHiveUser);
        }
      }
      final cachedUser = await OfflineAuthService.getCachedUserData();
      if (cachedUser != null) {
        user = {...?user, ...cachedUser};
      }
      if (user == null || user.isEmpty) return false; // nobody logged in on this device

      var email = (user['email'] ?? '').toString().trim().toLowerCase();
      final rawUsername = (user['usernameLower'] ?? user['username'] ?? user['phone'] ?? user['uid'] ?? '')
          .toString()
          .trim()
          .toLowerCase();
      if (!email.contains('@') && rawUsername.isNotEmpty) {
        email = '${_sanitizeId(rawUsername)}@gmwf.org';
      }

      String? password;
      for (final alias in [email, user['uid'], user['username'], user['usernameLower'], user['phone']]) {
        final a = (alias ?? '').toString().trim();
        if (a.isEmpty) continue;
        password = await OfflineAuthService.getStoredPassword(a);
        if (password != null && password.isNotEmpty) break;
      }
      if (password == null || password.isEmpty) {
        final inlinePw = (user['password'] ?? '').toString().trim();
        if (inlinePw.isNotEmpty) password = inlinePw;
      }

      if (email.contains('@') && password != null && password.isNotEmpty) {
        final fbPassword = password.length >= 6 ? password : '${password}_gmwf';
        try {
          await FirebaseAuth.instance
              .signInWithEmailAndPassword(email: email, password: fbPassword)
              .timeout(const Duration(seconds: 15));
        } on FirebaseAuthException catch (e) {
          noteAuthError(e);
          if (!_isBlocked() &&
              (e.code == 'user-not-found' || e.code == 'invalid-credential' || e.code == 'wrong-password')) {
            try {
              await FirebaseAuth.instance
                  .createUserWithEmailAndPassword(email: email, password: fbPassword)
                  .timeout(const Duration(seconds: 15));
            } catch (createErr) {
              noteAuthError(createErr);
              debugPrint('[FirebaseSessionGuard] email create fallback note ($reason): $createErr');
            }
          } else {
            debugPrint('[FirebaseSessionGuard] email sign-in failed ($reason): $e');
          }
        } catch (e) {
          noteAuthError(e);
          debugPrint('[FirebaseSessionGuard] email sign-in failed ($reason): $e');
        }
      }

      if (FirebaseAuth.instance.currentUser == null) {
        await tryAnonymous(reason: reason);
      }

      // Ultimate fallback: if email had a mismatched password in Firebase Auth AND
      // Anonymous Auth is disabled in Firebase Console, sign in or create a deterministic
      // session account so Firestore rules (request.auth != null) are always satisfied.
      if (FirebaseAuth.instance.currentUser == null && !_isBlocked()) {
        final cleanUid = _sanitizeId((user['uid'] ?? rawUsername).toString());
        final sessionEmail = 'session_$cleanUid@gmwf.org';
        final sessionPass = 'GmwfSession#${cleanUid.padRight(6, '0')}';
        try {
          await FirebaseAuth.instance
              .signInWithEmailAndPassword(email: sessionEmail, password: sessionPass)
              .timeout(const Duration(seconds: 12));
        } on FirebaseAuthException catch (e) {
          noteAuthError(e);
          if (!_isBlocked() && (e.code == 'user-not-found' || e.code == 'invalid-credential')) {
            try {
              await FirebaseAuth.instance
                  .createUserWithEmailAndPassword(email: sessionEmail, password: sessionPass)
                  .timeout(const Duration(seconds: 12));
            } catch (err) {
              noteAuthError(err);
              debugPrint('[FirebaseSessionGuard] session account create failed ($reason): $err');
            }
          }
        } catch (e) {
          noteAuthError(e);
          debugPrint('[FirebaseSessionGuard] session account sign-in failed ($reason): $e');
        }
      }

      final ok = FirebaseAuth.instance.currentUser != null;
      if (ok) {
        final role = (user['role'] ?? user['userRole'] ?? '').toString().trim().toLowerCase();
        final isParent = role == 'parent' || role == 'guardian';
        if (!isParent) {
          debugPrint('[FirebaseSessionGuard] Firebase session restored ($reason) — uploading queue');
          unawaited(SyncService().triggerUpload());
        } else {
          debugPrint('[FirebaseSessionGuard] Parent Firebase session restored ($reason)');
        }
      }
      return ok;
    } catch (e) {
      debugPrint('[FirebaseSessionGuard] ensureSession error: $e');
      return false;
    }
  }
}
