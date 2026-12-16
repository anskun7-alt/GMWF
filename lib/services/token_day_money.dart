// One rule for "how many days does this token count for" and "is this PC's copy of a past day
// complete". Used by the branch summary (serials_service.dart).
//
// Why (Gujrat, 15-12-2026): reception collected Rs 1,040 and the summary card showed Rs 980,
// because two tokens were 3 and 2 days and the card counted every token as one day.

import 'package:cloud_firestore/cloud_firestore.dart' show Timestamp;

import 'local_storage_service.dart';

class TokenDayMoney {
  TokenDayMoney._();

  /// Days of medicine a token is charged for: the token's own figure, else its
  /// prescription's, never below 1.
  static int daysOf(Map token) {
    var d = LocalStorageService.intOf(token['daysOfMedicine']);
    final rx = token['prescription'];
    if (d <= 0 && rx is Map) d = LocalStorageService.intOf(rx['daysOfMedicine']);
    return d < 1 ? 1 : d;
  }

  /// '151226E-GRT-017' for 'gujrat-151226E-GRT-017' and '151226e-grt-017'.
  static String serialKey(String raw) {
    final s = raw.trim().toUpperCase();
    final parts = s.split('-');
    if (parts.length >= 3 && parts[1].length >= 6 && RegExp(r'^\d{6}[A-Z]?$').hasMatch(parts[1])) {
      return parts.sublist(1).join('-');
    }
    return s;
  }

  /// Whether this PC holds every token of the day, judged by the cloud's counts. Days are
  /// compared too: the doctor may have changed a 2-day visit to 1 after this PC got its copy.
  static bool isComplete({
    required int localTokens,
    required int localDays,
    required int cloudTokens,
    required int cloudDays,
  }) {
    if (localTokens == cloudTokens) return localDays == cloudDays;
    // More here than in the cloud: tokens still waiting to upload.
    return localTokens > cloudTokens && localDays >= cloudDays;
  }

  static DateTime? _at(Object? v) {
    if (v is Timestamp) return v.toDate();
    if (v is DateTime) return v;
    return DateTime.tryParse((v ?? '').toString());
  }

  /// Whether the cloud's copy of a token replaces this PC's. A change still waiting to upload
  /// here always stays.
  static bool cloudIsNewer(Map local, Map cloud) {
    if (local['pendingSync'] == true || local['synced'] == false) return false;
    final c = _at(cloud['updatedAt'] ?? cloud['completedAt']);
    if (c == null) return false;
    final l = _at(local['updatedAt'] ?? local['completedAt']);
    return l == null || c.isAfter(l);
  }
}
