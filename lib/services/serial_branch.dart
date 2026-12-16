// Which branch a token belongs to, read from its own number (151226E-GRT-017 = Gujrat).
//
// Why (user, 2026-12-16: "make sure Jalal Pur or other branches' data do not get mixed up"):
// 1,868 records of Karachi / Jalal Pur Jattan patients were stored under Gujrat in the cloud,
// and 772 of Gujrat / Karachi under Jalal Pur Jattan. A screen saved every token message it saw
// under the branch that was OPEN, and `updateDispenseStatus` made a new token under it, so the
// record's `branchId` was already wrong when the branch guards compared it. The number never is.
//
// Rule: a token record is never stored, queued, forwarded or uploaded under a branch its number
// does not belong to. Unknown tags and old numbers without a tag always pass (never block a
// token that only might be wrong).

import 'cloud/sync_log.dart';

class SerialBranch {
  SerialBranch._();

  static const Map<String, String> _tagOwner = {
    'GRT': 'gujrat', 'GJT': 'gujrat', 'SKT': 'sialkot', 'RWP': 'rawalpindi', 'PND': 'rawalpindi',
    'LHR': 'lahore', 'JLJ': 'jalalpurjattan', 'JPJ': 'jalalpurjattan', 'SADD': 'karachi', 'HAJI': 'karachi',
  };

  static final RegExp _number = RegExp(r'(?:^|-)(\d{6}[A-Z]?)-([A-Z]+)-', caseSensitive: false);

  /// The branch a token number belongs to, or null when the number does not say.
  static String? ownerOf(Object? serial) {
    final m = _number.firstMatch((serial ?? '').toString());
    return m == null ? null : _tagOwner[m.group(2)!.toUpperCase()];
  }

  /// The branch family of a branch id (all spellings and camps), or null when not known.
  static String? _family(String branchId) {
    final b = branchId.toLowerCase().trim();
    if (b.contains('karachi') || b.contains('saddar') || b.contains('haji') || b.contains('kapay') || b == 'khi') return 'karachi';
    if (b.contains('gujrat') || b == 'grt' || b == 'gjt') return 'gujrat';
    if (b.contains('sialkot') || b == 'skt') return 'sialkot';
    if (b.contains('jalal') || b.contains('jattan') || b == 'jlj' || b == 'jpj') return 'jalalpurjattan';
    if (b.contains('pindi') || b == 'rwp' || b == 'pnd') return 'rawalpindi';
    if (b.contains('lahore') || b == 'lhr') return 'lahore';
    return null;
  }

  /// False only when the number certainly belongs to another branch than [branchId].
  static bool fits(Object? serial, Object? branchId) {
    final owner = ownerOf(serial);
    if (owner == null) return true;
    final family = _family((branchId ?? '').toString());
    return family == null || family == owner;
  }

  static Object? _serialIn(Map m) => m['serial'] ?? m['tokenSerial'];

  /// [fits] for a stored record: its own branch, else [branchId].
  static bool recordFits(Map record, [String? branchId]) {
    final own = (record['branchId'] ?? '').toString().trim();
    return fits(_serialIn(record) ?? record['id'], own.isEmpty ? branchId : own) &&
        (branchId == null || fits(_serialIn(record) ?? record['id'], branchId));
  }

  /// Whether a queue item or LAN message files a token under a branch it does not belong to.
  static bool isMisfiled(Map item) {
    final d = item['data'] is Map ? item['data'] as Map : const {};
    // Removing a wrongly filed copy is always allowed.
    if ('${item['type'] ?? item['event_type'] ?? ''}'.toLowerCase().startsWith('delete')) return false;
    final serial = _serialIn(item) ?? _serialIn(d);
    if (ownerOf(serial) == null) return false;
    return !fits(serial, item['branchId']) || !fits(serial, d['branchId']);
  }

  static final Map<String, DateTime> _loggedAt = {};

  /// One line per place and branch pair every 30 minutes.
  static void note(String where, Object? serial, Object? branchId) {
    final k = '$where|${ownerOf(serial)}|$branchId';
    final last = _loggedAt[k];
    if (last != null && DateTime.now().difference(last) < const Duration(minutes: 30)) return;
    _loggedAt[k] = DateTime.now();
    SyncLog.write('[SerialBranch] $where: token $serial belongs to ${ownerOf(serial)}, not "$branchId": not used');
  }

  /// True (and logged) when the record must not be used under [branchId].
  static bool refuse(String where, Object? serial, Object? branchId) {
    if (fits(serial, branchId)) return false;
    note(where, serial, branchId);
    return true;
  }
}
