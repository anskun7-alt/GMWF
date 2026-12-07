import 'package:firebase_core/firebase_core.dart';
import 'package:gmwf/services/quota_service.dart';

/// Remembers the answer of a cloud lookup per key, so a screen that re-runs on every
/// LAN message does not ask the cloud the same question again (Firestore quota).
///
///  • A complete answer is kept for the session.
///  • "Not found", an incomplete answer, or a failed read is not asked again for
///    [retryAfter] (30 minutes) — unless the caller's signature for that key changed
///    (e.g. the token went from waiting to prescribed), which allows one new try.
///  • Nothing is asked, and nothing is remembered, while [allowed] says no
///    (no Firebase app, or the daily quota pause is on).
///  • Callers asking for the same key at the same time share one read.
class EnrichLookupCache<T> {
  EnrichLookupCache({
    required this.isComplete,
    this.retryAfter = const Duration(minutes: 30),
    this.maxEntries = 20000,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  /// True when [value] needs no further lookup (kept for the session).
  final bool Function(T value) isComplete;
  final Duration retryAfter;
  final int maxEntries;
  final DateTime Function() _now;

  final Map<String, T> _found = {};
  final Map<String, _Miss<T>> _miss = {};
  final Map<String, Future<T?>> _inflight = {};

  /// Cloud reads are possible: Firebase is started and the daily quota pause is off.
  static bool cloudAllowed() {
    try {
      if (Firebase.apps.isEmpty) return false;
    } catch (_) {
      return false;
    }
    try {
      return !QuotaService.isPausedForDailyReset;
    } catch (_) {
      return true;
    }
  }

  /// [keys]: key → signature (any text; a changed signature allows a new try after a miss).
  /// [fetch] gets only the keys that really need a cloud read and returns what it found.
  /// Returns every known value (complete or partial) for the asked keys.
  Future<Map<String, T>> resolve(
    Map<String, String> keys, {
    required Future<Map<String, T>> Function(List<String> keys) fetch,
    bool Function() allowed = cloudAllowed,
  }) async {
    final out = <String, T>{};
    final waits = <String, Future<T?>>{};
    final toFetch = <String>[];
    final t = _now();
    keys.forEach((key, sig) {
      final hit = _found[key];
      if (hit != null) {
        out[key] = hit;
        return;
      }
      final running = _inflight[key];
      if (running != null) {
        waits[key] = running;
        return;
      }
      final miss = _miss[key];
      if (miss != null && miss.sig == sig && t.difference(miss.at) < retryAfter) {
        final partial = miss.partial;
        if (partial != null) out[key] = partial;
        return;
      }
      toFetch.add(key);
    });

    if (toFetch.isNotEmpty && allowed()) {
      // Started in a microtask so the in-flight entries below exist before it can finish.
      final batch = Future<Map<String, T>>.microtask(() => _run(toFetch, keys, fetch));
      for (final key in toFetch) {
        _inflight[key] = waits[key] = batch.then<T?>((m) => m[key]);
      }
    }

    for (final e in waits.entries) {
      final v = await e.value;
      if (v != null) out[e.key] = v;
    }
    return out;
  }

  Future<Map<String, T>> _run(
    List<String> keys,
    Map<String, String> sigs,
    Future<Map<String, T>> Function(List<String> keys) fetch,
  ) async {
    Map<String, T> got;
    try {
      got = await fetch(keys);
    } catch (_) {
      got = <String, T>{};
    }
    final at = _now();
    if (_found.length > maxEntries) _found.clear();
    if (_miss.length > maxEntries) _miss.clear();
    for (final key in keys) {
      final v = got[key];
      if (v != null && isComplete(v)) {
        _found[key] = v;
        _miss.remove(key);
      } else {
        _miss[key] = _Miss<T>(at, sigs[key] ?? '', v);
      }
      _inflight.remove(key);
    }
    return got;
  }

  void clear() {
    _found.clear();
    _miss.clear();
  }
}

class _Miss<T> {
  const _Miss(this.at, this.sig, this.partial);
  final DateTime at;
  final String sig;
  final T? partial;
}

/// What a prescription / token lookup gives the branch records list.
class EnrichLookupHit {
  const EnrichLookupHit({this.name = '', this.days});
  final String name;
  final int? days;
}
