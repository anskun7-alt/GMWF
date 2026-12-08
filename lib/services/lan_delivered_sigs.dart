// lib/services/lan_delivered_sigs.dart
//
// Which local tokens a LAN desk already delivered to its LAN server, and in which state
// (LocalStorageService.lanPushSignature). The desk never gets cloud proof for records
// the server uploads, so without this it re-sent all of today's records on every pass
// and every reconnect (Gujrat server froze 15–75 s during those bursts, 2026-12-04).
//
// Delivered = sent, and the server ACKed every message of it (the server ACKs only after
// saving, lan_ack_rules.dart). A record whose state changes (new signature) is sent again.
// Kept in app_settings (local only, never sent anywhere).

import 'package:gmwf/utils/quiet_log.dart';
import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';

class LanDeliveredSigs {
  LanDeliveredSigs({this.maxEntries = 4000});

  static const String settingsKey = 'lan_delivered_sigs_v1';
  final int maxEntries;

  /// Event types the desk push loop sends per token (see SyncService._pushUnsyncedEntriesToLanServer).
  static const List<String> eventTypes = ['save_entry', 'save_prescription', 'dispense_completed'];

  final Map<String, String> _sigs = {};
  bool _loaded = false;
  bool _dirty = false;

  void _load() {
    if (_loaded) return;
    _loaded = true;
    try {
      if (!Hive.isBoxOpen('app_settings')) return;
      final raw = Hive.box('app_settings').get(settingsKey);
      if (raw is Map) {
        raw.forEach((k, v) => _sigs[k.toString()] = v.toString());
      }
    } catch (e, st) { logQuiet(e, st, 'lan_delivered_sigs#1'); }
  }

  bool isDelivered(String recordKey, String sig) {
    _load();
    return _sigs[recordKey] == sig;
  }

  void markDelivered(String recordKey, String sig) {
    _load();
    _sigs.remove(recordKey); // re-insert at the end (newest)
    _sigs[recordKey] = sig;
    while (_sigs.length > maxEntries) {
      _sigs.remove(_sigs.keys.first);
    }
    _dirty = true;
  }

  /// True while any message of this token is still waiting for the server's ACK.
  bool anyUnacked(String serial, bool Function(String logicalKey) isUnacked) {
    for (final t in eventTypes) {
      if (isUnacked('$t|$serial')) return true;
    }
    return false;
  }

  /// Writes the list once per push pass (not once per record).
  Future<void> saveIfChanged() async {
    if (!_dirty) return;
    _dirty = false;
    try {
      if (!Hive.isBoxOpen('app_settings')) return;
      await Hive.box('app_settings').put(settingsKey, Map<String, String>.from(_sigs));
    } catch (e, st) { logQuiet(e, st, 'lan_delivered_sigs#2'); }
  }

  @visibleForTesting
  int get length => _sigs.length;
}
