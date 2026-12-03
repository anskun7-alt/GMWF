// lib/services/branch_desk_settings.dart
//
// Branch settings the desks must follow (2026-12-03). For now: the dual-token switch
// ("Dual vitals tokens", field `allowVitalsToken`).
//
// The bug: the switch was saved on the PC that changed it and in the cloud document
// `branches/<id>`, but nothing ever brought a branch's settings down to its desks. A
// reception desk only holds a {id, name} stub of its branch, so it always fell back to
// "allowed" and kept showing the vitals token button.
//
// Travel now:
//   • saved in Hive at once (every stored copy of the branch record), with its own time
//     `allowVitalsTokenAt`; the newest change wins;
//   • written to `branches/<id>` (nested fields merged properly);
//   • a PC that talks to Firestore follows its own branch document;
//   • the LAN server passes the value to its desks (when a desk connects and on every
//     change) as ONE new server → desk event, `branch_settings_changed`. Older builds
//     ignore an event they do not know; desks never send it.
// Screens listen to [revision], so the button appears / disappears without a restart.

import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'cloud/cloud_db.dart';
import 'local_storage_service.dart';

class BranchDeskSettings {
  BranchDeskSettings._();

  /// LAN event, server → desks only.
  static const String changedEvent = 'branch_settings_changed';

  static const String _field = 'allowVitalsToken';
  static const String _stamp = 'allowVitalsTokenAt';

  /// Tests: no LAN, no cloud (temp-dir Hive only).
  @visibleForTesting
  static bool offlineForTests = false;

  /// Bumped whenever a branch setting changes on this PC.
  static final ValueNotifier<int> revision = ValueNotifier<int>(0);

  /// Set by the LAN server (server.dart): sends a payload to every connected desk.
  static void Function(Map<String, dynamic> payload)? serverBroadcast;

  static final Map<String, StreamSubscription> _cloudSubs = {};

  // ── The rule ───────────────────────────────────────────────────────────────

  static bool _truthy(Object? v) => v == true || v == 'true' || v == 1;

  /// The value a branch record states for the dual-token switch, or null when it
  /// states nothing (a {id, name} stub, an unknown branch).
  static bool? explicitVitalsToken(Map? record) {
    if (record == null) return null;
    for (final k in const [_field, 'vitalsTokenEnabled', 'sessionsConfig.dispensary.allowVitalsToken', 'sessionsConfig.allowVitalsToken']) {
      if (record[k] != null) return _truthy(record[k]);
    }
    final s = record['sessionsConfig'];
    if (s is Map) {
      final d = s['dispensary'];
      if (d is Map) {
        if (d[_field] != null) return _truthy(d[_field]);
        if (d['vitalsTokenEnabled'] != null) return _truthy(d['vitalsTokenEnabled']);
      }
      if (s[_field] != null) return _truthy(s[_field]);
      if (s['vitalsTokenEnabled'] != null) return _truthy(s['vitalsTokenEnabled']);
    }
    return null;
  }

  /// Whether the desks of a branch show the vitals token button ("Issue Vitals Only
  /// Token"). Allowed unless the branch record says otherwise.
  static bool vitalsTokenAllowedIn(Map? record) => explicitVitalsToken(record) ?? true;

  /// Whether an incoming value replaces the local one. The newest change wins; a value
  /// with no time (saved by an older build) only fills in where this PC has no dated
  /// change of its own.
  static bool incomingWins({required String localAt, required String incomingAt}) {
    if (localAt.isEmpty) return true;
    if (incomingAt.isEmpty) return false;
    return incomingAt.compareTo(localAt) > 0;
  }

  // ── Local record ───────────────────────────────────────────────────────────

  static String _clean(String branchId) => branchId.toLowerCase().trim();

  static bool _isRealBranch(String b) => b.isNotEmpty && b != 'all' && b != 'global';

  /// Keys a branch record is stored under (all three are in use).
  static List<String> _keys(String b) => ['branch:$b', b, 'branch_$b'];

  /// The stored record of a branch (the same lookup the desks always used), or null.
  static Map? recordOf(String branchId) {
    final b = _clean(branchId);
    if (!_isRealBranch(b) || !Hive.isBoxOpen(LocalStorageService.branchesBox)) return null;
    final box = Hive.box(LocalStorageService.branchesBox);
    final direct = box.get('branch:$b') ?? box.get(b);
    if (direct is Map) return direct;
    for (final val in box.values) {
      if (val is Map && _clean((val['id'] ?? val['branchId'] ?? '').toString()) == b) return val;
    }
    return null;
  }

  /// Whether the desks of [branchId] may issue a vitals-only token.
  static bool isVitalsTokenAllowed(String branchId) {
    final b = _clean(branchId);
    if (!_isRealBranch(b)) return true;
    return vitalsTokenAllowedIn(recordOf(b));
  }

  /// [record] with the switch set everywhere it is read from. Nothing else changes.
  static Map<String, dynamic> withVitalsToken(Map record, bool allowed, String at) {
    final map = Map<String, dynamic>.from(record);
    map[_field] = allowed;
    map[_stamp] = at;
    for (final k in const ['vitalsTokenEnabled', 'sessionsConfig.dispensary.allowVitalsToken', 'sessionsConfig.allowVitalsToken']) {
      if (map.containsKey(k)) map[k] = allowed;
    }
    if (map['sessionsConfig'] is Map) {
      final s = Map<String, dynamic>.from(map['sessionsConfig'] as Map);
      if (s['dispensary'] is Map) {
        final d = Map<String, dynamic>.from(s['dispensary'] as Map);
        d[_field] = allowed;
        if (d.containsKey('vitalsTokenEnabled')) d['vitalsTokenEnabled'] = allowed;
        s['dispensary'] = d;
      }
      s[_field] = allowed;
      if (s.containsKey('vitalsTokenEnabled')) s['vitalsTokenEnabled'] = allowed;
      map['sessionsConfig'] = s;
    }
    return map;
  }

  /// Writes the switch into every stored copy of the branch record.
  static Future<void> _writeLocal(String b, bool allowed, String at) async {
    if (!Hive.isBoxOpen(LocalStorageService.branchesBox)) return;
    final box = Hive.box(LocalStorageService.branchesBox);
    var written = false;
    for (final key in _keys(b)) {
      final raw = box.get(key);
      if (raw is! Map) continue;
      await box.put(key, withVitalsToken(raw, allowed, at));
      written = true;
    }
    if (!written) {
      await box.put('branch:$b', withVitalsToken({'id': b}, allowed, at));
    }
    revision.value++;
  }

  static String _now() => DateTime.now().toUtc().toIso8601String();

  static String _stampOf(Map? record) {
    final v = record?[_stamp];
    if (v is Timestamp) return v.toDate().toUtc().toIso8601String();
    return (v ?? '').toString();
  }

  /// What the LAN server sends its desks for [branchId], or null when the branch record
  /// states nothing.
  static Map<String, dynamic>? payloadFor(String branchId) {
    final b = _clean(branchId);
    final rec = recordOf(b);
    final value = explicitVitalsToken(rec);
    if (value == null) return null;
    return {
      'event_type': changedEvent,
      'branchId': b,
      'data': {'branchId': b, _field: value, _stamp: _stampOf(rec)},
    };
  }

  // ── Changes ────────────────────────────────────────────────────────────────

  /// Switches dual tokens on / off for a branch (HQ Manager screen).
  static Future<void> setVitalsTokenAllowed(String branchId, bool allowed) async {
    final b = _clean(branchId);
    if (!_isRealBranch(b)) return;
    final at = _now();
    await _writeLocal(b, allowed, at);
    _tellDesks(b);
    if (offlineForTests) return;

    final data = <String, dynamic>{
      _field: allowed,
      _stamp: at,
      'sessionsConfig': {
        _field: allowed,
        'dispensary': {_field: allowed},
      },
    };
    try {
      // A cloud write only answers once the server has it: never wait on it for long.
      await FirebaseFirestore.instance
          .collection('branches')
          .doc(b)
          .set({...data, 'updatedAt': FieldValue.serverTimestamp()}, SetOptions(merge: true))
          .timeout(const Duration(seconds: 6));
    } catch (e) {
      debugPrint('[BranchDeskSettings] cloud write waits: $e');
      try {
        await LocalStorageService.enqueueSync({
          'type': 'update_branch',
          'collection': 'branches',
          'docId': b,
          'branchId': b,
          'data': data,
          'timestamp': DateTime.now().toIso8601String(),
        });
      } catch (_) {}
    }
  }

  /// Takes a value from the cloud document or from the LAN server. Returns true when
  /// this PC's value changed.
  static Future<bool> applyRemote(String branchId, Map incoming, {bool fromCloud = false}) async {
    final b = _clean(branchId);
    if (!_isRealBranch(b)) return false;
    final value = explicitVitalsToken(incoming);
    if (value == null) return false;
    final incomingAt = _stampOf(incoming);
    final local = recordOf(b);
    final localValue = explicitVitalsToken(local);
    final localAt = _stampOf(local);
    if (localValue != null && !incomingWins(localAt: localAt, incomingAt: incomingAt)) return false;
    if (localValue == value && localAt == incomingAt) return false;
    await _writeLocal(b, value, incomingAt);
    if (fromCloud) _tellDesks(b);
    return true;
  }

  static void _tellDesks(String b) {
    final send = serverBroadcast;
    if (send == null) return;
    try {
      final p = payloadFor(b);
      if (p != null) send(p);
    } catch (_) {}
  }

  /// A LAN message from the server (realtime_router).
  static Future<void> handleLanMessage(Map data) async {
    final b = (data['branchId'] ?? '').toString();
    if (b.isEmpty) return;
    await applyRemote(b, data);
  }

  /// Follows the cloud document of [branchId] (once per branch). On a LAN desk the SDK
  /// is offline, so this stays quiet and the desk hears from its LAN server instead.
  static void follow(String branchId) {
    final b = _clean(branchId);
    if (offlineForTests || !_isRealBranch(b) || _cloudSubs.containsKey(b)) return;
    try {
      _cloudSubs[b] = CloudDb.instance.doc('branches/$b').sdkRef.snapshots().listen((snap) {
        final data = snap.data();
        if (data != null && !snap.metadata.hasPendingWrites) {
          unawaited(applyRemote(b, data, fromCloud: true));
        }
      }, onError: (Object e) => debugPrint('[BranchDeskSettings] cloud listener: $e'));
    } catch (e) {
      debugPrint('[BranchDeskSettings] cloud listener not started: $e');
    }
  }

  @visibleForTesting
  static void resetForTest() {
    for (final s in _cloudSubs.values) {
      s.cancel();
    }
    _cloudSubs.clear();
    serverBroadcast = null;
  }
}
