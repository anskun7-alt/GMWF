// lib/utils/any_date.dart
//
// A stored date read safely, whatever shape it was saved in.
//
// A date comes from the cloud as a Timestamp, but the same record kept on the PC or sent over
// the LAN holds it as text or as milliseconds. `value as Timestamp?` throws on those, and a
// throw while a screen is being drawn replaces the screen with the "Safe Mode" view
// (Med Inventory › requests, 18 December: 35 times in one day). Read dates with this instead.

import 'package:cloud_firestore/cloud_firestore.dart';

DateTime? anyDate(Object? v) {
  if (v == null) return null;
  if (v is DateTime) return v;
  if (v is Timestamp) return v.toDate();
  if (v is int) return v > 0 ? DateTime.fromMillisecondsSinceEpoch(v) : null;
  if (v is double) return v > 0 ? DateTime.fromMillisecondsSinceEpoch(v.toInt()) : null;
  if (v is String) {
    final s = v.trim();
    if (s.isEmpty) return null;
    final parsed = DateTime.tryParse(s);
    if (parsed != null) return parsed;
    final ms = int.tryParse(s);
    return ms != null && ms > 0 ? DateTime.fromMillisecondsSinceEpoch(ms) : null;
  }
  if (v is Map) {
    final secs = v['_seconds'] ?? v['seconds'];
    if (secs is num) return DateTime.fromMillisecondsSinceEpoch((secs * 1000).toInt());
  }
  return null;
}
