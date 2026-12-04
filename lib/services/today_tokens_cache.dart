// lib/services/today_tokens_cache.dart
//
// The tokens of the days around today, per branch, shared by the desk queues
// (receptionist list + shift counts, doctor queue, dispenser queue).
//
// Why (perf log 2026-12-03, "receptionist list/summary build (3022 entries)" before many
// freezes): each of those screens read the branch's WHOLE token history on every rebuild
// (after every LAN message) and worked out each token's day again — per screen, per rebuild.
// Here that pass runs once per change of the tokens box and the result is shared.
//
// Never stale: the list is rebuilt when the tokens box changes (its change counter or size),
// when the day changes, and at least every [maxAge].
// Never fewer rows: this is a SUPERSET filter — every token dated within two days of today
// (by the same rule the screens use, CampSessionService.tokenDateKey) or with no date at all.
// Each screen still applies its own exact "is it today" check afterwards, unchanged.

import 'package:hive_flutter/hive_flutter.dart';
import 'package:intl/intl.dart';

import 'camp_session_service.dart';
import 'local_storage_service.dart';

class TodayTokensCache {
  TodayTokensCache._();

  static const Duration maxAge = Duration(seconds: 3);
  static final DateFormat _ddMMyy = DateFormat('ddMMyy');
  static final Map<String, _TodayMemo> _memo = {};

  /// How many times the list was rebuilt (tests).
  static int builds = 0;

  static void clear() => _memo.clear();

  /// The day keys ("ddMMyy") kept: two days either side of today by the app's clock and by
  /// the device clock, plus the branch's current shift date. A shift date is at most one day
  /// from the calendar date, so every token a desk can show as "today" (or as last night's
  /// late token) is inside this set.
  static Set<String> nearDays(String branchId, [DateTime? now]) {
    final clock = now ?? CampSessionService.getAuthoritativeTime();
    final device = now ?? DateTime.now();
    return {
      CampSessionService.resolveShiftAndDateKey(clock, branchId).dateKey,
      for (var d = -2; d <= 2; d++) _ddMMyy.format(clock.add(Duration(days: d))),
      for (var d = -2; d <= 2; d++) _ddMMyy.format(device.add(Duration(days: d))),
    };
  }

  /// True when [e] may be a token of one of [days] (or carries no date at all).
  static bool mayBeNear(Map e, Set<String> days, String branchId) {
    final k = CampSessionService.tokenDateKey(e, branchId);
    return k.isEmpty || days.contains(k);
  }

  /// The branch's tokens near today, as [LocalStorageService.getLocalEntries] gives them (same
  /// de-duplication, same shared maps — callers must copy a map before changing it, as before).
  /// The returned list cannot be changed and is the same object until something changes.
  static List<Map<String, dynamic>> forBranch(String branchId) {
    if (!Hive.isBoxOpen(LocalStorageService.entriesBox)) return const [];
    final norm = branchId.toLowerCase().trim();
    final days = nearDays(branchId);
    final len = Hive.box(LocalStorageService.entriesBox).length;
    final stamp = '${LocalStorageService.entriesGeneration}|$len|${(days.toList()..sort()).join(',')}';
    final now = DateTime.now();
    final hit = _memo[norm];
    if (hit != null && hit.stamp == stamp && now.difference(hit.at) < maxAge) return hit.rows;
    builds++;
    final rows = List<Map<String, dynamic>>.unmodifiable(
      // onlyDateKeys skips old days from the index without touching each record (per LAN message
      // this was a pass over the whole history: ~90 ms at 60,000 tokens). It keeps every token
      // whose dateKey OR serial day is near, or with neither; mayBeNear then applies as before.
      LocalStorageService.getLocalEntries(branchId, onlyDateKeys: days)
          .where((e) => mayBeNear(e, days, branchId)),
    );
    _memo[norm] = _TodayMemo(stamp, now, rows);
    return rows;
  }
}

class _TodayMemo {
  final String stamp;
  final DateTime at;
  final List<Map<String, dynamic>> rows;
  _TodayMemo(this.stamp, this.at, this.rows);
}
