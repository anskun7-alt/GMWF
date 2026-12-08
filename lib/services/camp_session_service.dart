import 'package:gmwf/utils/quiet_log.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/widgets.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:gmwf/realtime/realtime_manager.dart';
import 'package:gmwf/realtime/realtime_events.dart';
import 'package:gmwf/services/finance_local_storage.dart';
import 'package:gmwf/services/cloud/lan_firestore_gate.dart';
import 'package:gmwf/services/branch_create_permission.dart';
import 'package:gmwf/services/branch_desk_settings.dart';
import 'package:gmwf/services/branch_records.dart';

class CampSessionService {
  static const String _activeCampKey = 'active_camp_id';

  static const Map<String, String> _knownLabels = {
    'saddar': 'Saddar Dispensary',
    'karachi_saddar': 'Saddar Dispensary',
    'kapayya': 'Saddar Dispensary',
    'kapaya': 'Saddar Dispensary',
    'haji': 'Haji Camp Dispensary',
    'haji_camp': 'Haji Camp Dispensary',
    'karachi_haji': 'Haji Camp Dispensary',
  };

  /// Canonicalizes camp ID aliases into standard known IDs ('haji_camp' or 'saddar').
  static String canonicalizeCampId(String raw) {
    final s = raw.trim().toLowerCase().replaceAll('-', '_').replaceAll(' ', '_');
    if (s.contains('haji') || s == 'hc' || s.contains('hajicamp')) return 'haji_camp';
    if (s.contains('saddar') || s.contains('sadd') || s.contains('kapaya') || s.contains('kapayya')) return 'saddar';
    return s;
  }

  /// Returns user-friendly label for a camp ID, dynamically looking up branch-specific configured camps if available.
  static String getCampLabel(String id, [String? branchId]) {
    final key = id.trim().toLowerCase();
    if (_knownLabels.containsKey(key)) return _knownLabels[key]!;
    final canon = canonicalizeCampId(key);
    if (_knownLabels.containsKey(canon)) return _knownLabels[canon]!;

    if (branchId != null && branchId.trim().isNotEmpty) {
      final camps = getCampsForBranch(branchId, includeClosed: true);
      for (final c in camps) {
        if ((c['id'] ?? '').toString().toLowerCase().trim() == key) {
          final name = (c['name'] ?? '').toString().trim();
          if (name.isNotEmpty) return name;
        }
      }
    }

    // Try all open branches in local cache
    try {
      if (Hive.isBoxOpen('local_branches')) {
        for (final bVal in BranchRecords.all()) {
          if (bVal['camps'] is List) {
            for (final c in bVal['camps']) {
              if (c is Map && (c['id'] ?? '').toString().toLowerCase().trim() == key) {
                final name = (c['name'] ?? '').toString().trim();
                if (name.isNotEmpty) return name;
              }
            }
          }
        }
      }
    } catch (e, st) { logQuiet(e, st, 'camp_session_service#1'); }

    return id.split('_').map((word) => word.isEmpty ? '' : '${word[0].toUpperCase()}${word.substring(1)}').join(' ');
  }

  /// Retrieves all configured camps for a branch from local cache / defaults.
  static List<Map<String, dynamic>> getCampsForBranch(String? branchId, {bool includeClosed = false}) {
    if (branchId == null || branchId.trim().isEmpty) return [];
    final b = branchId.trim().toLowerCase();
    final List<Map<String, dynamic>> result = [];

    try {
      if (Hive.isBoxOpen('local_branches')) {
        final raw = BranchRecords.get(b);
        if (raw is Map) {
          if (raw['camps'] is List && (raw['camps'] as List).isNotEmpty) {
            for (final item in raw['camps'] as List) {
              if (item is Map) {
                final cMap = Map<String, dynamic>.from(item);
                final isClosed = cMap['isClosed'] == true || cMap['status'] == 'closed' || cMap['status'] == 'offboarded';
                cMap['isClosed'] = isClosed;
                cMap['status'] = isClosed ? 'closed' : 'active';
                if (includeClosed || !isClosed) {
                  result.add(cMap);
                }
              }
            }
            if (result.isNotEmpty || (raw['camps'] as List).isNotEmpty) {
              return result;
            }
          }

          // Fallback: Infer from multiple dispensaries if camps not explicitly configured
          if (raw['dispensaries'] is List && (raw['dispensaries'] as List).length > 1) {
            for (final d in raw['dispensaries'] as List) {
              if (d is Map) {
                final dMap = Map<String, dynamic>.from(d);
                final dId = (dMap['id'] ?? '').toString().trim().toLowerCase();
                final dName = (dMap['name'] ?? dId).toString().trim();
                if (dId.isNotEmpty) {
                  result.add({
                    'id': dId,
                    'name': dName.isNotEmpty ? dName : getCampLabel(dId),
                    'status': 'active',
                    'isClosed': false,
                    'departments': ['dispensary'],
                    'sessions': dMap['sessions'] is List ? List<String>.from(dMap['sessions']) : ['morning', 'evening'],
                    'sessionTimings': dMap['sessionTimings'] is Map ? Map<String, dynamic>.from(dMap['sessionTimings']) : {},
                  });
                }
              }
            }
            return result;
          }
        }
      }
    } catch (e, st) { logQuiet(e, st, 'camp_session_service#2'); }

    // Fallback: Default branch facilities
    if (b == 'karachi') {
      final defaultKarachiCamps = <Map<String, dynamic>>[
        <String, dynamic>{
          'id': 'saddar',
          'name': 'Saddar Dispensary',
          'status': 'active',
          'isClosed': false,
          'departments': <String>['dispensary', 'dasterkhwaan'],
          'sessions': <String>['morning', 'evening'],
        },
        <String, dynamic>{
          'id': 'haji_camp',
          'name': 'Haji Camp Dispensary',
          'status': 'active',
          'isClosed': false,
          'departments': <String>['dispensary'],
          'sessions': <String>['morning', 'evening'],
        },
      ];
      return defaultKarachiCamps;
    }

    return result;
  }

  /// Checks if a branch operates multi-camp facility sub-locations.
  static bool hasCampsForBranch(String? branchId) {
    if (branchId == null || branchId.trim().isEmpty) return false;
    final b = branchId.trim().toLowerCase();

    // 1. Dynamic check for configured camps (active or configured)
    final camps = getCampsForBranch(b, includeClosed: true);
    if (camps.isNotEmpty) {
      // If camps exist, check if there is at least 1 active camp or multiple camps
      return true;
    }

    if (b == 'karachi' || isKarachiFamily(b)) return true;

    return false;
  }

  /// Checks if a branch is Karachi or part of Karachi camp sub-facilities.
  static bool isKarachiFamily(String? branchId) {
    if (branchId == null || branchId.trim().isEmpty) return false;
    final b = branchId.toLowerCase().trim();
    return b == 'karachi' ||
        b == 'karachi_saddar' ||
        b == 'karachi_haji' ||
        b == 'saddar' ||
        b == 'haji' ||
        b == 'haji_camp' ||
        b == 'hajicamp' ||
        b == 'kapaya' ||
        b == 'kapayya' ||
        b.contains('karachi') ||
        b.contains('saddar') ||
        b.contains('haji') ||
        b.contains('kapaya') ||
        b.startsWith('karachi_') ||
        b.startsWith('karachi-');
  }

  /// Canonical branch and dynamic camp matching for ANY branch (not just Karachi).
  /// Handles parent branch match, sub-branch match, dynamic camps configured via Branch Management,
  /// and universal prefixes.
  static bool areBranchesMatching(String? branchA, String? branchB) {
    if (branchA == null || branchB == null) return false;
    final a = branchA.toLowerCase().trim();
    final b = branchB.toLowerCase().trim();

    if (a.isEmpty || b.isEmpty) return false;
    if (a == 'all' || b == 'all' || a == 'default' || b == 'default') return true;
    if (a == b) return true;

    // Karachi family check
    if (isKarachiFamily(a) && isKarachiFamily(b)) return true;

    // Direct containment (e.g. 'lahore_camp1' vs 'lahore')
    if (a.contains(b) || b.contains(a)) return true;

    // Dynamic camp check across any branch from local branches box
    try {
      if (Hive.isBoxOpen('local_branches')) {
        for (final rec in BranchRecords.allById().entries) {
          final val = rec.value;
          {
            final parentId = (val['id'] ?? rec.key).toString().toLowerCase().trim();
            final camps = val['camps'] is List ? (val['camps'] as List) : [];
            final campIds = <String>{};
            for (final c in camps) {
              if (c is Map) {
                final cId = (c['id'] ?? '').toString().toLowerCase().trim();
                if (cId.isNotEmpty) {
                  campIds.add(cId);
                  campIds.add('${parentId}_$cId');
                }
              }
            }

            final aMatches = a == parentId || campIds.contains(a) || campIds.any((c) => a.contains(c) || c.contains(a));
            final bMatches = b == parentId || campIds.contains(b) || campIds.any((c) => b.contains(c) || c.contains(b));
            if (aMatches && bMatches) return true;
          }
        }
      }
    } catch (e, st) { logQuiet(e, st, 'camp_session_service#3'); }

    return false;
  }

  /// Saves camps list for a branch locally to Hive and syncs to Firestore asynchronously.
  static Future<void> saveBranchCamps(String branchId, List<Map<String, dynamic>> camps) async {
    final b = branchId.toLowerCase().trim();
    if (b.isEmpty) return;

    // User rule 2026-12-04: a NEW camp only by the Chairman (or an HQ Manager the Chairman
    // allowed). Edits / closing of existing camps are unchanged. Checked against this PC's copy.
    if (!BranchCreatePermission.canCreate()) {
      try {
        if (Hive.isBoxOpen('local_branches')) {
          final raw = BranchRecords.get(b);
          if (raw is Map && raw['camps'] is List) {
            final known = (raw['camps'] as List)
                .whereType<Map>()
                .map((c) => (c['id'] ?? '').toString().toLowerCase().trim())
                .toSet();
            final added = camps.any((c) => !known.contains((c['id'] ?? '').toString().toLowerCase().trim()));
            if (added) throw StateError(BranchCreatePermission.deniedMessage);
          }
        }
      } on StateError {
        rethrow;
      } catch (e, st) { logQuiet(e, st, 'camp_session_service#4'); }
    }

    try {
      if (Hive.isBoxOpen('local_branches')) {
        // Merged into the one branch record (BranchRecords); the camps list is replaced.
        await BranchRecords.update(branchId, {'camps': camps, 'campsCount': camps.length});
      }
    } catch (e) {
      debugPrint('[CampSessionService] Error saving camps to local Hive: $e');
    }

    try {
      await FirebaseFirestore.instance.collection('branches').doc(branchId).set({
        'camps': camps,
        'campsCount': camps.length,
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
    } catch (e) {
      debugPrint('[CampSessionService] Error syncing camps to Firestore: $e');
    }
  }

  /// Closes (archives) or reactivates a camp under a branch, preserving all historic data.
  static Future<void> setCampStatus(
    String branchId,
    String campId, {
    required bool isClosed,
    String? reason,
    String? performedBy,
  }) async {
    final camps = getCampsForBranch(branchId, includeClosed: true);
    final nowIso = getAuthoritativeTime().toIso8601String();
    final user = performedBy ?? 'Admin';

    bool found = false;
    for (int i = 0; i < camps.length; i++) {
      if ((camps[i]['id'] ?? '').toString().toLowerCase().trim() == campId.toLowerCase().trim()) {
        camps[i]['isClosed'] = isClosed;
        camps[i]['status'] = isClosed ? 'closed' : 'active';
        if (isClosed) {
          camps[i]['closedAt'] = nowIso;
          camps[i]['closedBy'] = user;
          camps[i]['closureReason'] = reason ?? '';
          camps[i]['reactivatedAt'] = null;
        } else {
          camps[i]['reactivatedAt'] = nowIso;
          camps[i]['reactivatedBy'] = user;
          camps[i]['reactivationRemarks'] = reason ?? '';
          camps[i]['closedAt'] = null;
        }
        found = true;
        break;
      }
    }

    if (found) {
      await saveBranchCamps(branchId, camps);
    }
  }

  /// Validates if a serial belongs to the specified branch.
  /// Prevents LAN broadcasts or stale Hive entries from other branches (e.g. 'kap')
  /// from leaking into this branch's queue.
  static bool isSerialMatchingBranch(String? serial, String? branchId) {
    if (serial == null || serial.trim().isEmpty) return true;
    if (branchId == null || branchId.trim().isEmpty) return true;
    final b = branchId.toLowerCase().trim();
    final s = serial.toUpperCase().trim();
    final parts = s.split('-');
    if (parts.length >= 2) {
      final tag = parts[1].toLowerCase();
      // Karianwala tag (KAP)
      if (tag == 'kap' && !b.contains('kap') && !b.contains('karianwala') && !isKarachiFamily(b)) return false;
      // Jalalpur Jattan tags (JLJ / JPJ)
      if ((tag == 'jlj' || tag == 'jpj') && !b.contains('jalalpur') && !b.contains('jattan') && !b.contains('temp')) return false;
      // Gujrat tags (GRT / GJT)
      if ((tag == 'grt' || tag == 'gjt') && !b.contains('gujrat')) return false;
      // Sialkot tag (SKT)
      if (tag == 'skt' && !b.contains('sialkot')) return false;
      // Lahore tag (LHR)
      if (tag == 'lhr' && !b.contains('lahore')) return false;
      // Rawalpindi tags (RWP / PND)
      if ((tag == 'rwp' || tag == 'pnd') && !b.contains('rawalpindi') && !b.contains('pindi')) return false;
      // Karachi camp tags (SADD / SADDAR / HAJI / KAPAYYA)
      if ((tag == 'saddar' || tag == 'sadd' || tag == 'haji_camp' || tag == 'haji' || tag == 'kapayya') &&
          !b.contains('karachi') &&
          !isKarachiFamily(b)) {
        return false;
      }
    }
    return true;
  }

  /// Get formatted display string combining Branch Name and Camp Name.
  /// If the branch does NOT operate multi-camp facilities, returns ONLY the branch name.
  static String getBranchAndCampDisplayName({
    required String branchName,
    String? branchId,
    String? campId,
  }) {
    if (branchId != null && !hasCampsForBranch(branchId)) {
      return branchName;
    }

    final effectiveCamp = (campId != null && campId.isNotEmpty && campId != 'all')
        ? campId
        : getActiveCamp(branchId);

    if (effectiveCamp == null || effectiveCamp.isEmpty || effectiveCamp == 'all') {
      return branchName;
    }
    final campName = getCampLabel(effectiveCamp, branchId);
    return '$branchName — $campName';
  }

  static const String _boundCampKey    = 'bound_dispensary_id';
  static const String _serverOffsetKey = 'server_offset_ms';

  /// ValueNotifier exposing detected clock drift between PC clock and authoritative server time.
  static final ValueNotifier<ClockSkewInfo?> clockSkewNotifier = ValueNotifier<ClockSkewInfo?>(null);

  /// Get authoritative time adjusted by server clock offset
  static DateTime getAuthoritativeTime() {
    try {
      if (Hive.isBoxOpen('app_settings')) {
        final offset = Hive.box('app_settings').get(_serverOffsetKey);
        if (offset is int && offset != 0) {
          return DateTime.now().add(Duration(milliseconds: offset));
        }
      }
    } catch (e, st) { logQuiet(e, st, 'camp_session_service#5'); }
    return DateTime.now();
  }

  /// Evaluates whether the local PC clock has drifted significantly from authoritative server time.
  static void checkClockSkew() {
    try {
      final local = DateTime.now();
      final auth = getAuthoritativeTime();
      final diffMinutes = auth.difference(local).inMinutes;
      final localSession = resolveShiftAndDateKey(local).session;
      final authSession = resolveShiftAndDateKey(auth).session;
      final mismatch = localSession != authSession;

      if (diffMinutes.abs() >= 5 || mismatch) {
        clockSkewNotifier.value = ClockSkewInfo(
          localTime: local,
          authoritativeTime: auth,
          offsetMinutes: diffMinutes,
          localSession: localSession,
          authoritativeSession: authSession,
          hasShiftMismatch: mismatch,
        );
      } else {
        clockSkewNotifier.value = null;
      }
    } catch (e) {
      debugPrint('[CampSessionService] checkClockSkew error: $e');
    }
  }

  /// Update server clock offset whenever cloud or LAN sync completes and refresh skew notifier
  static Future<void> updateServerOffset(DateTime serverTime) async {
    try {
      final offset = serverTime.difference(DateTime.now()).inMilliseconds;
      if (Hive.isBoxOpen('app_settings')) {
        await Hive.box('app_settings').put(_serverOffsetKey, offset);
      }
      checkClockSkew();
    } catch (e) {
      debugPrint('[CampSessionService] Error updating server offset: $e');
    }
  }

  /// Clear the saved server offset (resets to local PC clock)
  static Future<void> clearServerOffset() async {
    try {
      if (Hive.isBoxOpen('app_settings')) {
        await Hive.box('app_settings').delete(_serverOffsetKey);
      }
      checkClockSkew();
    } catch (e) {
      debugPrint('[CampSessionService] Error clearing server offset: $e');
    }
  }

  /// Fetches authoritative Date and Time from reliable internet time sources
  /// (HTTP Date header or Time APIs) and synchronizes internal clock offset.
  static Future<DateTime?> syncInternetTime() async {
    DateTime? resolvedTime;

    // Source 1: Standard HTTP Date Header (Ultra fast, zero rate limit, universally available)
    final probeUrls = [
      'https://www.google.com',
      'https://firebase.google.com',
      'https://cloudflare.com',
    ];

    for (final url in probeUrls) {
      try {
        final res = await http.head(Uri.parse(url)).timeout(const Duration(seconds: 3));
        final dateHeader = res.headers['date'];
        if (dateHeader != null && dateHeader.isNotEmpty) {
          final parsed = HttpDate.parse(dateHeader);
          resolvedTime = parsed.toLocal();
          break;
        }
      } catch (e, st) { logQuiet(e, st, 'camp_session_service#6'); }
    }

    // Source 2: TimeAPI fallback
    if (resolvedTime == null) {
      try {
        final res = await http
            .get(Uri.parse('https://timeapi.io/api/time/current/zone?timeZone=Asia/Karachi'))
            .timeout(const Duration(seconds: 4));
        if (res.statusCode == 200) {
          final data = jsonDecode(res.body);
          if (data is Map && data['dateTime'] != null) {
            resolvedTime = DateTime.tryParse(data['dateTime'].toString());
          }
        }
      } catch (e, st) { logQuiet(e, st, 'camp_session_service#7'); }
    }

    if (resolvedTime != null) {
      await updateServerOffset(resolvedTime);
      debugPrint('[CampSessionService] Internet Date & Time synchronized: $resolvedTime (Offset: ${resolvedTime.difference(DateTime.now()).inMinutes} mins)');
      return resolvedTime;
    }

    return null;
  }

  /// Re-aligns tokens created within the last 24 hours
  /// into today's active dateKey and shift so Doctor & Dispenser can process them.
  static Future<int> realignOrphanedTokens({
    required String branchId,
    bool includeCompleted = false,
    String? targetShift,
  }) async {
    int fixedCount = 0;
    try {
      if (!Hive.isBoxOpen('local_entries')) {
        await Hive.openBox('local_entries');
      }
      final box = Hive.box('local_entries');
      final normBranch = branchId.toLowerCase().trim();
      final currentShiftInfo = resolveShiftAndDateKey();
      final activeDateKey = currentShiftInfo.dateKey;
      final activeShift = targetShift ?? currentShiftInfo.session;

      final now = getAuthoritativeTime();

      for (final key in box.keys) {
        final kStr = key.toString().toLowerCase();
        if (!kStr.startsWith('$normBranch-')) continue;

        final raw = box.get(key);
        if (raw is! Map) continue;

        final entry = Map<String, dynamic>.from(raw);
        final status = (entry['status'] as String?)?.toLowerCase().trim() ?? '';
        final hasPrescription = (entry['prescriptionId'] as String?)?.isNotEmpty == true;

        // Realign waiting entries, or completed if includeCompleted is true
        final isEligible = includeCompleted || ((status.isEmpty || status == 'waiting' || status == 'pending') && !hasPrescription);
        if (isEligible) {
          final entryDateKey = (entry['dateKey'] ?? '').toString().trim();
          final entrySession = (entry['session'] ?? '').toString().trim().toLowerCase();

          // Check timestamp age
          final rawTime = entry['timestamp'] ?? entry['createdAt'] ?? entry['date'];
          DateTime? entryTime;
          if (rawTime != null) {
            entryTime = DateTime.tryParse(rawTime.toString());
          }

          final isRecent = entryTime == null || now.difference(entryTime).inHours.abs() <= 24;

          final hasValidSession = entrySession.isNotEmpty && entrySession != 'unknown' && entrySession != 'auto';
          final prevDateKey = DateFormat('ddMMyy').format(now.subtract(const Duration(days: 1)));
          final isAlreadyValidDate = entryDateKey == activeDateKey || entryDateKey == prevDateKey;
          final needsDateFix = entryDateKey.isEmpty || (!isAlreadyValidDate && isRecent);
          final needsSessionFix = !hasValidSession;

          if (isRecent && (needsDateFix || needsSessionFix)) {
            if (needsDateFix) {
              entry['dateKey'] = activeDateKey;
            }
            if (needsSessionFix) {
              final effectiveTime = entryTime ?? now;
              entry['session'] = getCurrentSession(effectiveTime, branchId);
            }
            entry['realignedAt'] = now.toIso8601String();
            await box.put(key, entry);
            fixedCount++;

            // Broadcast via LAN & update Firestore
            try {
              RealtimeManager().sendMessage(RealtimeEvents.payload(
                type: RealtimeEvents.saveEntry,
                branchId: branchId,
                data: entry,
              ));
            } catch (e, st) { logQuiet(e, st, 'camp_session_service#8'); }

            final serial = (entry['serial'] ?? entry['id'])?.toString();
            if (serial != null && serial.isNotEmpty) {
              final queueType = _resolveQueueType(entry['queueType']?.toString() ?? entry['status']?.toString());
              final campDocKey = getCampDateDocId(
                branchId: branchId,
                dateKey: activeDateKey,
                campId: entry['campId']?.toString() ?? entry['dispensaryId']?.toString(),
                dispensaryTag: entry['dispensaryTag']?.toString(),
                serial: serial,
              );
              LanFirestoreGate.writeDoc('branches/$branchId/serials/$campDocKey/$queueType/$serial', {'session': activeShift, 'dateKey': activeDateKey, 'updatedAt': FieldValue.serverTimestamp()});
            }
          }
        }
      }
      debugPrint('[CampSessionService] Re-aligned $fixedCount token(s) into shift: $activeShift, dateKey: $activeDateKey');
    } catch (e) {
      debugPrint('[CampSessionService] Error realigning tokens: $e');
    }
    return fixedCount;
  }

  /// Restores tokens that were accidentally realigned by auto-align
  /// back to their original dateKey and shift extracted from their serial or creation timestamp.
  static Future<int> restoreRealignedTokens({
    required String branchId,
  }) async {
    int restoredCount = 0;
    try {
      if (!Hive.isBoxOpen('local_entries')) {
        await Hive.openBox('local_entries');
      }
      final box = Hive.box('local_entries');
      final normBranch = branchId.toLowerCase().trim();
      final currentShiftInfo = resolveShiftAndDateKey();
      final todayDateKey = currentShiftInfo.dateKey;

      for (final key in box.keys) {
        final kStr = key.toString().toLowerCase();
        if (!kStr.startsWith('$normBranch-') && !kStr.contains(normBranch)) continue;

        final raw = box.get(key);
        if (raw is! Map) continue;

        final entry = Map<String, dynamic>.from(raw);
        final serial = (entry['serial'] ?? entry['id'] ?? '').toString().trim();
        
        // Extract true original dateKey from serial or createdAt
        String? originalDateKey;
        if (serial.isNotEmpty) {
          final sDk = getDateKeyFromSerial(serial);
          if (sDk.length == 6 && int.tryParse(sDk) != null) {
            originalDateKey = sDk;
          }
        }
        
        if (originalDateKey == null) {
          final rawTime = entry['createdAt'] ?? entry['timestamp'] ?? entry['date'];
          if (rawTime != null) {
            final dt = DateTime.tryParse(rawTime.toString());
            if (dt != null) {
              originalDateKey = DateFormat('ddMMyy').format(dt);
            }
          }
        }

        final currentDateKey = (entry['dateKey'] ?? '').toString().trim();
        final wasRealigned = entry.containsKey('realignedAt') || (originalDateKey != null && originalDateKey != currentDateKey);

        if (wasRealigned && originalDateKey != null && originalDateKey.isNotEmpty) {
          // Resolve original session based on creation timestamp
          String originalSession = (entry['originalSession'] ?? entry['session'] ?? 'morning').toString().trim().toLowerCase();
          final rawTime = entry['createdAt'] ?? entry['timestamp'] ?? entry['date'];
          if (rawTime != null) {
            final dt = DateTime.tryParse(rawTime.toString());
            if (dt != null) {
              originalSession = resolveShiftAndDateKey(dt).session;
            }
          }

          entry['dateKey'] = originalDateKey;
          entry['session'] = originalSession;
          entry.remove('realignedAt');
          await box.put(key, entry);
          restoredCount++;

          // Broadcast LAN update
          try {
            RealtimeManager().sendMessage(RealtimeEvents.payload(
              type: RealtimeEvents.saveEntry,
              branchId: branchId,
              data: entry,
            ));
          } catch (e, st) { logQuiet(e, st, 'camp_session_service#9'); }

          // Update Firestore: Delete from today's dateKey collection if moved, and restore under original dateKey
          if (serial.isNotEmpty) {
            final queueType = _resolveQueueType(entry['queueType']?.toString() ?? entry['status']?.toString());
            
            if (currentDateKey == todayDateKey && currentDateKey != originalDateKey) {
              final todayDocKey = getCampDateDocId(
                branchId: branchId,
                dateKey: todayDateKey,
                campId: entry['campId']?.toString() ?? entry['dispensaryId']?.toString(),
                dispensaryTag: entry['dispensaryTag']?.toString(),
                serial: serial,
              );
              LanFirestoreGate.writeDoc('branches/$branchId/serials/$todayDocKey/$queueType/$serial', const {}, delete: true);
            }

            final origDocKey = getCampDateDocId(
              branchId: branchId,
              dateKey: originalDateKey,
              campId: entry['campId']?.toString() ?? entry['dispensaryId']?.toString(),
              dispensaryTag: entry['dispensaryTag']?.toString(),
              serial: serial,
            );
            LanFirestoreGate.writeDoc('branches/$branchId/serials/$origDocKey/$queueType/$serial', {
                  ...entry,
                  'session': originalSession,
                  'dateKey': originalDateKey,
                  'updatedAt': FieldValue.serverTimestamp(),
                });
          }
        }
      }
      debugPrint('[CampSessionService] Restored $restoredCount token(s) back to original dateKey for $branchId');
    } catch (e) {
      debugPrint('[CampSessionService] Error restoring tokens: $e');
    }
    return restoredCount;
  }

  static String _resolveQueueType(String? raw) {
    final s = (raw ?? '').toLowerCase().trim();
    if (s == '20' || s == 'pkr 20' || s == 'pkr20' || s == 'twenty') return 'zakat';
    if (s.contains('non')) return 'non-zakat';
    if (s.contains('gmwf')) return 'gmwf';
    return 'zakat';
  }

  /// Update the session / shift of a single specific token
  static Future<bool> updateTokenSession({
    required String branchId,
    required String serial,
    required String newSession,
  }) async {
    try {
      if (!Hive.isBoxOpen('local_entries')) {
        await Hive.openBox('local_entries');
      }
      final box = Hive.box('local_entries');
      final normBranch = branchId.toLowerCase().trim();
      final normSerial = serial.toLowerCase().trim();
      final cleanSession = newSession.toLowerCase().trim();

      Map<String, dynamic>? updatedEntry;

      for (final key in box.keys) {
        final kStr = key.toString().toLowerCase();
        if (kStr == '$normBranch-$normSerial' || kStr == normSerial || kStr.endsWith('-$normSerial')) {
          final raw = box.get(key);
          if (raw is Map) {
            final entry = Map<String, dynamic>.from(raw);
            entry['session'] = cleanSession;
            entry['sessionUpdatedAt'] = getAuthoritativeTime().toIso8601String();
            await box.put(key, entry);
            updatedEntry = entry;
          }
        }
      }

      if (updatedEntry != null) {
        // Also put canonical key
        await box.put('$normBranch-${serial.toUpperCase()}', updatedEntry);

        // 1. Broadcast via LAN
        try {
          RealtimeManager().sendMessage(RealtimeEvents.payload(
            type: RealtimeEvents.saveEntry,
            branchId: branchId,
            data: updatedEntry,
          ));
        } catch (e, st) { logQuiet(e, st, 'camp_session_service#10'); }

        // 2. Persist to Firestore serials doc
        try {
          final dateKey = getDateKeyFromSerial(serial);
          final queueType = _resolveQueueType(updatedEntry['queueType']?.toString() ?? updatedEntry['status']?.toString());
          final campDocKey = getCampDateDocId(
            branchId: branchId,
            dateKey: dateKey,
            campId: updatedEntry['campId']?.toString() ?? updatedEntry['dispensaryId']?.toString(),
            dispensaryTag: updatedEntry['dispensaryTag']?.toString(),
            serial: serial,
          );
          LanFirestoreGate.writeDoc('branches/$branchId/serials/$campDocKey/$queueType/$serial', {'session': cleanSession, 'updatedAt': FieldValue.serverTimestamp()});
        } catch (e, st) { logQuiet(e, st, 'camp_session_service#11'); }

        return true;
      }
    } catch (e) {
      debugPrint('[CampSessionService] Error updating token session: $e');
    }
    return false;
  }

  /// Get hardware device-desk bound dispensary ID
  static String? getBoundDispensaryId() {
    try {
      if (Hive.isBoxOpen('app_settings')) {
        final val = Hive.box('app_settings').get(_boundCampKey)?.toString().trim().toLowerCase();
        if (val != null && val.isNotEmpty && val != 'all') return val;
      }
    } catch (e, st) { logQuiet(e, st, 'camp_session_service#12'); }
    return null;
  }

  /// Bind hardware device to a specific dispensary desk
  static Future<void> setBoundDispensaryId(String? dispensaryId) async {
    try {
      if (Hive.isBoxOpen('app_settings')) {
        if (dispensaryId == null || dispensaryId.trim().isEmpty) {
          await Hive.box('app_settings').delete(_boundCampKey);
        } else {
          await Hive.box('app_settings').put(_boundCampKey, dispensaryId.trim().toLowerCase());
        }
      }
    } catch (e) {
      debugPrint('[CampSessionService] Error setting bound dispensary: $e');
    }
  }

  /// Write-safe camp resolver. Unlike getActiveCamp(), this NEVER falls back
  /// to the mutable, session-wide active_camp_id — so it can't be silently
  /// changed out from under a write operation by another concurrently-open
  /// tab. Returns null (with a debug warning) if this desk has no hardware
  /// binding, rather than guessing.
  static String? requireBoundDispensaryId(String branchId) {
    final bound = getBoundDispensaryId();
    if (bound != null && bound.isNotEmpty) return bound;
    debugPrint(
      '[CampSessionService] ⚠️ requireBoundDispensaryId: no bound dispensary '
      'set for branch "$branchId". Refusing to fall back to the mutable '
      'session-wide active camp for a write operation.',
    );
    return null;
  }

  /// Default session config fallback if not yet configured in branch settings.
  /// Default session config fallback if not yet configured in branch settings.
  static Map<String, dynamic> getDefaultSessionConfig([String? branchId, String? department]) {
    final b = (branchId ?? '').toLowerCase().trim();
    final dep = (department ?? '').toLowerCase().trim();

    if (dep == 'dasterkhwaan' || dep == 'kitchen' || dep == 'food') {
      return {
        'morning': {'enabled': true, 'openTime': '06:00', 'closeTime': '10:00'},
        'lunch':   {'enabled': true, 'openTime': '12:00', 'closeTime': '16:00'},
        'dinner':  {'enabled': true, 'openTime': '18:00', 'closeTime': '22:00'},
        'night':   {'enabled': false, 'openTime': '22:00', 'closeTime': '04:00'},
      };
    } else if (dep == 'madrassa') {
      return {
        'morning': {'enabled': true, 'openTime': '06:00', 'closeTime': '12:00'},
        'evening': {'enabled': true, 'openTime': '14:00', 'closeTime': '18:00'},
        'night':   {'enabled': false, 'openTime': '19:00', 'closeTime': '22:00'},
      };
    } else if (dep == 'school') {
      return {
        'morning': {'enabled': true, 'openTime': '07:30', 'closeTime': '13:30'},
        'evening': {'enabled': false, 'openTime': '14:00', 'closeTime': '18:00'},
        'night':   {'enabled': false, 'openTime': '18:30', 'closeTime': '21:30'},
      };
    }

    // Default / Dispensary / Overall Branch
    if (b.contains('sialkot')) {
      return {
        'morning': {'enabled': true, 'openTime': '09:00', 'closeTime': '14:00'},
        'evening': {'enabled': true, 'openTime': '17:00', 'closeTime': '21:00'},
        'night': {'enabled': false, 'openTime': '22:00', 'closeTime': '04:00'},
      };
    } else if (b.contains('karachi')) {
      return {
        'morning': {'enabled': true, 'openTime': '08:00', 'closeTime': '14:00'},
        'evening': {'enabled': true, 'openTime': '16:00', 'closeTime': '22:00'},
        'night': {'enabled': false, 'openTime': '22:00', 'closeTime': '04:00'},
      };
    }

    return {
      'morning': {'enabled': true, 'openTime': '08:00', 'closeTime': '14:00'},
      'evening': {'enabled': true, 'openTime': '16:00', 'closeTime': '22:00'},
      'night': {'enabled': false, 'openTime': '22:00', 'closeTime': '04:00'},
    };
  }

  /// Returns the configured operational sessions and timing windows for a branch (and optional department).
  static Map<String, dynamic> getSessionConfig(String? branchId, {String? department, String? facilityId}) {
    final dep = (department ?? '').toLowerCase().trim();
    if (branchId != null && branchId.trim().isNotEmpty && branchId != 'all' && branchId != 'global') {
      final b = branchId.toLowerCase().trim();
      try {
        if (Hive.isBoxOpen('local_branches')) {
          final raw = BranchRecords.get(b);
          if (raw is Map && raw['sessionsConfig'] is Map) {
            final conf = Map<String, dynamic>.from(raw['sessionsConfig'] as Map);
            if (dep.isNotEmpty && conf[dep] is Map) {
              return Map<String, dynamic>.from(conf[dep] as Map);
            }
            return conf;
          }
        }
      } catch (e, st) { logQuiet(e, st, 'camp_session_service#13'); }
      return getDefaultSessionConfig(b, dep);
    }
    return getDefaultSessionConfig('default', dep);
  }

  /// Returns the configured operational sessions and timing windows for Dasterkhwaan.
  /// Converts 24-hour time (e.g. '17:00' or '07:30') or raw string to 12-hour format (e.g. '05:00 PM' or '07:30 AM')
  static String formatTo12Hour(String? timeStr) {
    if (timeStr == null || timeStr.trim().isEmpty) return '';
    final clean = timeStr.trim();
    if (clean.toUpperCase().contains('AM') || clean.toUpperCase().contains('PM')) {
      return clean;
    }
    final parts = clean.split(':');
    if (parts.isEmpty) return clean;
    int hour = int.tryParse(parts[0]) ?? 0;
    int minute = parts.length > 1 ? (int.tryParse(parts[1]) ?? 0) : 0;
    final period = hour >= 12 ? 'PM' : 'AM';
    final h12 = hour == 0 ? 12 : (hour > 12 ? hour - 12 : hour);
    final hStr = h12.toString().padLeft(2, '0');
    final mStr = minute.toString().padLeft(2, '0');
    return '$hStr:$mStr $period';
  }

  /// Returns the configured operational sessions and timing windows for Dasterkhwaan (Breakfast, Lunch, Dinner).
  static Map<String, dynamic> getDasterkhwaanSessionConfig(String? branchId) {
    final conf = getSessionConfig(branchId, department: 'dasterkhwaan');
    
    // Read configured meals or map legacy morning/evening/night to breakfast/lunch/dinner
    final bf = conf['breakfast'];
    final lunch = conf['lunch'] ?? conf['morning'];
    final dinner = conf['dinner'] ?? conf['evening'] ?? conf['night'];

    final res = <String, dynamic>{};

    if (bf is Map) {
      if (bf['enabled'] != false) {
        res['breakfast'] = {
          'enabled': true,
          'openTime': formatTo12Hour(bf['openTime']?.toString() ?? '07:00'),
          'closeTime': formatTo12Hour(bf['closeTime']?.toString() ?? '11:30'),
        };
      }
    }

    if (lunch is Map) {
      if (lunch['enabled'] != false) {
        res['lunch'] = {
          'enabled': true,
          'openTime': formatTo12Hour(lunch['openTime']?.toString() ?? '12:00'),
          'closeTime': formatTo12Hour(lunch['closeTime']?.toString() ?? '16:30'),
        };
      }
    }

    if (dinner is Map) {
      if (dinner['enabled'] != false) {
        res['dinner'] = {
          'enabled': true,
          'openTime': formatTo12Hour(dinner['openTime']?.toString() ?? '17:00'),
          'closeTime': formatTo12Hour(dinner['closeTime']?.toString() ?? '23:59'),
        };
      }
    }

    // Default configuration if none explicitly configured in branch
    if (res.isEmpty) {
      res['breakfast'] = {'enabled': true, 'openTime': '07:00 AM', 'closeTime': '11:30 AM'};
      res['lunch'] = {'enabled': true, 'openTime': '12:00 PM', 'closeTime': '04:30 PM'};
      res['dinner'] = {'enabled': true, 'openTime': '05:00 PM', 'closeTime': '11:59 PM'};
    }

    return res;
  }

  /// Dynamically resolves whether current time belongs to breakfast, lunch, or dinner session for Dasterkhwaan.
  /// Rule:
  /// - Breakfast: Before 12:00 PM
  /// - Lunch: After 12:00 PM (12:00 PM to 5:00 PM)
  /// - Dinner: After 5:00 PM up to 12:00 AM midnight
  static String resolveDasterkhwaanSession([DateTime? time, String? branchId]) {
    final dt = time ?? getAuthoritativeTime();
    final hour = dt.hour; // 0 to 23

    String candidate;
    if (hour < 12) {
      candidate = 'breakfast';
    } else if (hour < 17) {
      candidate = 'lunch';
    } else {
      candidate = 'dinner';
    }

    final config = getDasterkhwaanSessionConfig(branchId);
    if (config.containsKey(candidate) && (config[candidate]['enabled'] == true)) {
      return candidate;
    }

    // If candidate meal is not enabled in this branch, fallback to the first enabled meal
    for (final key in ['breakfast', 'lunch', 'dinner']) {
      if (config.containsKey(key) && config[key]['enabled'] == true) {
        return key;
      }
    }

    return candidate;
  }

  /// Updates Dasterkhwaan session timings locally in Hive and pushes to Firestore
  static Future<void> saveDasterkhwaanSessionConfig(
    String branchId, {
    Map<String, dynamic>? sessionMap,
    String? breakfastOpen,
    String? breakfastClose,
    bool breakfastEnabled = true,
    String? lunchOpen,
    String? lunchClose,
    bool lunchEnabled = true,
    String? dinnerOpen,
    String? dinnerClose,
    bool dinnerEnabled = true,
    String? eveningOpen,
    String? eveningClose,
    String? nightOpen,
    String? nightClose,
  }) async {
    final b = branchId.toLowerCase().trim();
    if (b.isEmpty) return;

    final dasterkhwaanConfig = sessionMap ?? {
      'breakfast': {
        'enabled': breakfastEnabled,
        'openTime': breakfastOpen ?? '07:00 AM',
        'closeTime': breakfastClose ?? '11:30 AM',
      },
      'lunch': {
        'enabled': lunchEnabled,
        'openTime': lunchOpen ?? '12:00 PM',
        'closeTime': lunchClose ?? '04:30 PM',
      },
      'dinner': {
        'enabled': dinnerEnabled,
        'openTime': dinnerOpen ?? eveningOpen ?? '05:00 PM',
        'closeTime': dinnerClose ?? eveningClose ?? '11:59 PM',
      },
    };

    // Session timings reach the branch's desks (2026-12-05): dated, every stored copy of
    // the branch record, the cloud, and from the LAN server to its desks. Only the meal
    // session maps change; the dasterkhwaan rules next to them (food details policy) stay.
    try {
      await BranchDeskSettings.setSessionTimings(b, {'dasterkhwaan': dasterkhwaanConfig});
    } catch (e, st) { logQuiet(e, st, 'camp_session_service#14'); }
  }

  /// Returns the configured sessions for Madrassa in a branch (e.g. ['morning', 'evening'] or ['morning', 'evening', 'night']).
  static List<String> getMadrassaSessions(String? branchId) {
    return getAllowedSessions(branchId, department: 'madrassa');
  }

  /// Returns whether a branch operates in Nazra-Only mode.
  static bool isNazraOnlyBranch(String? branchId) {
    if (branchId == null || branchId.isEmpty) return false;
    final b = branchId.toLowerCase().trim();
    try {
      if (Hive.isBoxOpen('local_branches')) {
        final raw = BranchRecords.get(b);
        if (raw is Map) {
          if (raw['isNazraOnly'] == true || raw['madrassaMode'] == 'nazra_only') return true;
          if (raw['sessionsConfig'] is Map) {
            final s = raw['sessionsConfig'] as Map;
            if (s['madrassa'] is Map) {
              final m = s['madrassa'] as Map;
              if (m['isNazraOnly'] == true || m['madrassaMode'] == 'nazra_only') return true;
            }
            if (s['isNazraOnly'] == true || s['madrassaMode'] == 'nazra_only') return true;
          }
        }
      }
    } catch (e, st) { logQuiet(e, st, 'camp_session_service#15'); }
    return false;
  }

  /// Returns the list of enabled session keys for a branch and optional department/facility/user.
  static List<String> getAllowedSessions(String? branchId, {String? department, String? facilityId, Map<String, dynamic>? userData}) {
    final dep = (department ?? '').toLowerCase().trim();
    final config = getSessionConfig(branchId, department: dep, facilityId: facilityId);
    final List<String> allowed = [];

    // 1. Get enabled sessions from configuration
    final knownSessions = dep == 'dasterkhwaan' || dep == 'kitchen' || dep == 'food'
        ? ['morning', 'lunch', 'dinner', 'night']
        : ['morning', 'evening', 'night'];

    for (final s in knownSessions) {
      final sConf = config[s];
      if (sConf is Map) {
        if (sConf['enabled'] == true) {
          allowed.add(s);
        }
      } else if (s != 'night') {
        allowed.add(s);
      }
    }

    if (allowed.isEmpty) {
      allowed.addAll(dep == 'dasterkhwaan' ? ['lunch', 'dinner'] : ['morning', 'evening']);
    }

    // 2. Facility filter if specified
    if (facilityId != null && facilityId.isNotEmpty) {
      // NOTE: Saddar used to be hard-wired to "morning only" and Haji to "evening only". That made an
      // evening shift at Saddar show "Morning" no matter the time or the user's assignment. Sessions
      // now come from the branch/facility configuration below (if it lists `sessions`) and otherwise
      // follow the clock, like every other facility.
      if (branchId != null) {
        try {
          if (Hive.isBoxOpen('local_branches')) {
            final raw = BranchRecords.get(branchId);
            if (raw is Map) {
              final facCategories = ['dispensaries', 'dasterkhwaans', 'madrassas', 'schools'];
              for (final cat in facCategories) {
                if (raw[cat] is List) {
                  for (final f in raw[cat]) {
                    if (f is Map && (f['id'] == facilityId || f['name'] == facilityId)) {
                      if (f['sessions'] is List) {
                        final fSessions = (f['sessions'] as List).map((e) => e.toString().toLowerCase().trim()).toSet();
                        allowed.removeWhere((s) => !fSessions.contains(s));
                      }
                    }
                  }
                }
              }
            }
          }
        } catch (e, st) { logQuiet(e, st, 'camp_session_service#16'); }
      }
    }

    // 3. User permission filter if specified
    if (userData != null) {
      final userSessions = getUserAllowedSessions(userData);
      if (!userSessions.contains('all') && userSessions.isNotEmpty) {
        allowed.removeWhere((s) => !userSessions.contains(s));
      }
    }

    return allowed.isNotEmpty ? allowed : ['morning', 'evening'];
  }

  /// Checks whether a specific session is allowed for this branch and context.
  static bool isSessionAllowed(String session, String? branchId, {String? department, String? facilityId, Map<String, dynamic>? userData}) {
    final s = session.toLowerCase().trim();
    if (s == 'all' || s == 'auto') return true;
    return getAllowedSessions(branchId, department: department, facilityId: facilityId, userData: userData).contains(s);
  }

  /// Helper to convert "HH:mm" to minutes from midnight
  static int _timeStrToMinutes(String? timeStr, int fallbackMinutes) {
    if (timeStr == null || timeStr.isEmpty) return fallbackMinutes;
    final parts = timeStr.trim().split(':');
    if (parts.length >= 2) {
      final h = int.tryParse(parts[0]) ?? 0;
      final m = int.tryParse(parts[1]) ?? 0;
      return h * 60 + m;
    }
    return fallbackMinutes;
  }

  /// Evaluates whether the given time falls within the open-close operational window of any enabled session.
  static bool isWithinOperationalHours(String? branchId, {String? department, String? facilityId, DateTime? time}) {
    final dt = time ?? getAuthoritativeTime();
    final currentMinutes = dt.hour * 60 + dt.minute;
    final config = getSessionConfig(branchId, department: department, facilityId: facilityId);
    final allowed = getAllowedSessions(branchId, department: department, facilityId: facilityId);

    for (final s in allowed) {
      final sConf = config[s] is Map ? config[s] as Map : null;
      if (sConf == null) continue;

      int openMin = _timeStrToMinutes(sConf['openTime']?.toString(), s == 'morning' ? 480 : (s == 'evening' || s == 'lunch' ? 720 : 1080));
      int closeMin = _timeStrToMinutes(sConf['closeTime']?.toString(), s == 'morning' ? 840 : (s == 'evening' || s == 'dinner' ? 1320 : 240));

      if (openMin < closeMin) {
        if (currentMinutes >= openMin && currentMinutes <= closeMin) return true;
      } else {
        // Crosses midnight (e.g. 22:00 to 04:00)
        if (currentMinutes >= openMin || currentMinutes <= closeMin) return true;
      }
    }
    return false;
  }

  /// Shared formatter: resolveShiftAndDateKey runs for many tokens on every queue refresh.
  static final DateFormat _ddMMyy = DateFormat('ddMMyy');

  /// Formats a DateTime into canonical 'ddMMyy' dateKey string.
  static String formatDateKey(DateTime dt) => _ddMMyy.format(dt);

  /// Canonical single source of truth resolver for Shift and DateKey, factoring in branch-specific session windows.
  static ({String session, String dateKey}) resolveShiftAndDateKey([DateTime? time, String? branchId, String? department, String? facilityId]) {
    final dt = (time != null ? time.toLocal() : getAuthoritativeTime());
    final formatter = _ddMMyy;
    final currentMinutes = dt.hour * 60 + dt.minute;

    final allowed = getAllowedSessions(branchId, department: department, facilityId: facilityId);
    final config = getSessionConfig(branchId, department: department, facilityId: facilityId);

    // If only 1 session is enabled, resolve directly to it
    if (allowed.length == 1) {
      final s = allowed.first;
      if (s == 'night' && dt.hour < 6) {
        return (session: s, dateKey: formatter.format(dt.subtract(const Duration(days: 1))));
      }
      return (session: s, dateKey: formatter.format(dt));
    }

    // Check configured time windows for allowed sessions
    for (final s in allowed) {
      final sConf = config[s] is Map ? config[s] as Map : null;
      if (sConf == null) continue;

      int openMin = _timeStrToMinutes(sConf['openTime']?.toString(), s == 'morning' ? 480 : (s == 'evening' ? 960 : (s == 'lunch' ? 720 : 1080)));
      int closeMin = _timeStrToMinutes(sConf['closeTime']?.toString(), s == 'morning' ? 840 : (s == 'evening' ? 1320 : (s == 'lunch' ? 960 : 1320)));

      if (openMin < closeMin) {
        if (currentMinutes >= openMin && currentMinutes < closeMin) {
          return (session: s, dateKey: formatter.format(dt));
        }
      } else {
        // Crosses midnight
        if (currentMinutes >= openMin || currentMinutes < closeMin) {
          if (dt.hour < 6) {
            return (session: s, dateKey: formatter.format(dt.subtract(const Duration(days: 1))));
          }
          return (session: s, dateKey: formatter.format(dt));
        }
      }
    }

    // Fallback if between windows:
    final hour = dt.hour;
    if (allowed.contains('morning') && (hour >= 6 && hour < 14 || !allowed.contains('evening'))) {
      return (session: 'morning', dateKey: formatter.format(dt));
    } else if (allowed.contains('lunch') && hour >= 11 && hour < 16) {
      return (session: 'lunch', dateKey: formatter.format(dt));
    } else if (allowed.contains('dinner') && hour >= 16 && hour < 23) {
      return (session: 'dinner', dateKey: formatter.format(dt));
    } else if (allowed.contains('evening') && (hour >= 14 && hour < 22 || !allowed.contains('night'))) {
      return (session: 'evening', dateKey: formatter.format(dt));
    } else if (allowed.contains('night')) {
      if (hour < 6) {
        return (session: 'night', dateKey: formatter.format(dt.subtract(const Duration(days: 1))));
      } else {
        return (session: 'night', dateKey: formatter.format(dt));
      }
    }

    final fallback = allowed.isNotEmpty ? allowed.first : 'morning';
    return (session: fallback, dateKey: formatter.format(dt));
  }

  /// Returns 'morning', 'evening', or 'night' for a given DateTime, branch, and optional facility.
  static String getCurrentSession([DateTime? time, String? branchId, String? facilityId]) {
    return resolveShiftAndDateKey(time, branchId, null, facilityId).session;
  }

  /// Suffix of a camp's `serials` date document. Karachi's configured camp ids ('haji_camp',
  /// 'kapayya') map to the suffixes every reader and all older data use ('haji', 'saddar').
  /// v1.6.2 wrote the raw id, so Haji Camp tokens went to `<date>_haji_camp`, a document no
  /// dashboard read - see [getAllCampDateDocIds], which still reads it.
  static String _campDocSuffix(String branchId, String campId) {
    if (isKarachiFamily(branchId)) {
      if (campId.contains('haji') || campId == 'hc') return 'haji';
      if (campId.contains('sadd') || campId.contains('kap')) return 'saddar';
    }
    return campId;
  }

  /// Firestore branch ids holding a branch's data. Jalalpur Jattan was stored as
  /// 'jalalpur_jattan' until 61acae2 renamed it to 'jalalpurjattan'; readers use both.
  static List<String> firestoreBranchIds(String branchId) {
    final b = branchId.toLowerCase().trim();
    if (b.contains('jalal') || b.contains('jattan') || b == 'jlj' || b == 'jpj') {
      return const ['jalalpurjattan', 'jalalpur_jattan'];
    }
    if (b.contains('karachi') || b.contains('khi') || b == 'saddar' || b == 'haji') {
      return const ['karachi', 'karachi_saddar', 'saddar', 'karachi_haji'];
    }
    return [b];
  }

  /// Returns the Firestore `serials` date document ID.
  /// For multi-camp branches like Karachi:
  /// - Saddar: '${dateKey}_saddar'
  /// - Haji Camp: '${dateKey}_haji'
  /// For single-camp branches: '${dateKey}'
  static String getCampDateDocId({
    required String branchId,
    required String dateKey,
    String? campId,
    String? dispensaryTag,
    String? serial,
  }) {
    final b = branchId.toLowerCase().trim();
    if (!hasCampsForBranch(b)) return dateKey;

    final ser = (serial ?? '').toUpperCase();
    final tag = (dispensaryTag ?? '').toUpperCase();
    final c = (campId ?? '').toLowerCase().trim();

    // 1. Immutable Serial / Tag Check (Highest Priority — never overridden by host PC activeCamp)
    if (isKarachiFamily(b)) {
      if (ser.contains('-HAJI-') || ser.contains('-HC-') || tag == 'HAJI' || tag == 'HC' || tag == 'HAJICAMP') {
        return '${dateKey}_haji';
      }
      if (ser.contains('-SADD-') || ser.contains('-KAP-') || tag == 'SADD' || tag == 'KAP' || tag == 'SADDAR') {
        return '${dateKey}_saddar';
      }
    }

    final camps = getCampsForBranch(b, includeClosed: true);

    // 2. Exact Serial / Tag match across dynamically configured camps
    for (final camp in camps) {
      final id = (camp['id'] ?? '').toString().toLowerCase().trim();
      final cTag = (camp['dispensaryTag'] ?? camp['tag'] ?? '').toString().toUpperCase().trim();
      if (id.isEmpty) continue;
      final docId = '${dateKey}_${_campDocSuffix(b, id)}';

      if (cTag.isNotEmpty && (tag == cTag || ser.contains('-$cTag-') || ser.contains('-$cTag'))) {
        return docId;
      }
      if (id.length >= 3 && (ser.contains('-$id-') || ser.contains('-$id') || ser.contains(id.toUpperCase()))) {
        return docId;
      }
    }

    // 3. Fallback: match by explicit campId or camp name
    for (final camp in camps) {
      final id = (camp['id'] ?? '').toString().toLowerCase().trim();
      final name = (camp['name'] ?? '').toString().toLowerCase().trim();
      if (id.isEmpty) continue;
      final docId = '${dateKey}_${_campDocSuffix(b, id)}';

      if (c == id || (c.isNotEmpty && (c.contains(id) || id.contains(c)))) {
        return docId;
      }
      if (name.isNotEmpty && c == name) {
        return docId;
      }
    }

    // 4. Karachi legacy fallback by campId / branch
    if (c.contains('haji')) {
      return '${dateKey}_haji';
    }
    if (isKarachiFamily(b)) {
      return '${dateKey}_saddar';
    }

    // 5. Fallback: if branch has configured camps, pick first active camp
    if (camps.isNotEmpty) {
      final firstId = (camps.first['id'] ?? '').toString().toLowerCase().trim();
      if (firstId.isNotEmpty) return '${dateKey}_${_campDocSuffix(b, firstId)}';
    }

    return dateKey;
  }

  /// Returns all active Firestore date document IDs for a given dateKey.
  /// Dynamically supports ANY branch with configured camps.
  static List<String> getAllCampDateDocIds({
    required String branchId,
    required String dateKey,
    String? selectedCamp,
  }) {
    final b = branchId.toLowerCase().trim();
    if (!hasCampsForBranch(b)) return [dateKey];

    // Closed camps too: getCampDateDocId writes to them, and past days hold their tokens.
    final camps = getCampsForBranch(b, includeClosed: true);
    final sel = (selectedCamp ?? '').toLowerCase().trim();

    // Every document a camp's tokens can be in: the canonical one and, where it differs, the
    // raw camp id that v1.6.2 wrote to (e.g. '<date>_haji_camp').
    List<String> idsFor(String id) => {
          '${dateKey}_${_campDocSuffix(b, id)}',
          '${dateKey}_$id',
        }.toList();

    if (sel.isNotEmpty && sel != 'all') {
      for (final camp in camps) {
        final id = (camp['id'] ?? '').toString().toLowerCase().trim();
        if (id.isNotEmpty && (id == sel || id.contains(sel) || sel.contains(id))) {
          return [...idsFor(id), dateKey];
        }
      }
    }

    // Karachi legacy check
    if (isKarachiFamily(b)) {
      if (sel == 'saddar' || sel == 'kapayya' || sel == 'kap') {
        return ['${dateKey}_saddar', dateKey];
      } else if (sel == 'haji_camp' || sel == 'haji' || sel == 'hc') {
        return ['${dateKey}_haji', '${dateKey}_haji_camp', dateKey];
      }
      final result = <String>{'${dateKey}_saddar', '${dateKey}_haji', '${dateKey}_haji_camp'};
      for (final camp in camps) {
        final id = (camp['id'] ?? '').toString().toLowerCase().trim();
        if (id.isNotEmpty) result.addAll(idsFor(id));
      }
      return [...result, dateKey];
    }

    // Dynamic camps for any branch
    if (camps.isNotEmpty) {
      final result = <String>{};
      for (final camp in camps) {
        final id = (camp['id'] ?? '').toString().toLowerCase().trim();
        if (id.isNotEmpty) result.addAll(idsFor(id));
      }
      return [...result, dateKey];
    }

    return [dateKey];
  }

  /// Returns the Firestore collection name for inventory.
  /// Dynamically supports ANY branch with configured camps ('inventory_${campId}').
  static String getCampInventoryPath({
    required String branchId,
    String? campId,
    String? dispensaryTag,
    String? serial,
  }) {
    final b = branchId.toLowerCase().trim();
    if (!hasCampsForBranch(b)) return 'inventory';

    final ser = (serial ?? '').toUpperCase();
    final tag = (dispensaryTag ?? '').toUpperCase();
    final c = (campId ?? '').toLowerCase().trim();

    // 1. Immutable Serial / Tag Check (Highest Priority)
    if (isKarachiFamily(b)) {
      if (ser.contains('-HAJI-') || ser.contains('-HC-') || tag == 'HAJI' || tag == 'HC' || tag == 'HAJICAMP') {
        return 'inventory_haji';
      }
      if (ser.contains('-SADD-') || ser.contains('-KAP-') || tag == 'SADD' || tag == 'KAP' || tag == 'SADDAR') {
        return 'inventory_saddar';
      }
    }

    final camps = getCampsForBranch(b, includeClosed: true);

    // 2. Exact Serial / Tag match across dynamically configured camps
    for (final camp in camps) {
      final id = (camp['id'] ?? '').toString().toLowerCase().trim();
      final cTag = (camp['dispensaryTag'] ?? camp['tag'] ?? '').toString().toUpperCase().trim();
      if (id.isEmpty) continue;

      if (cTag.isNotEmpty && (tag == cTag || ser.contains('-$cTag-') || ser.contains('-$cTag'))) {
        return 'inventory_$id';
      }
      if (id.length >= 3 && (ser.contains('-$id-') || ser.contains('-$id') || ser.contains(id.toUpperCase()))) {
        return 'inventory_$id';
      }
    }

    // 3. Fallback: match by explicit campId
    for (final camp in camps) {
      final id = (camp['id'] ?? '').toString().toLowerCase().trim();
      if (id.isEmpty) continue;

      if (c == id || (c.isNotEmpty && (c.contains(id) || id.contains(c)))) {
        return 'inventory_$id';
      }
    }

    // 4. Karachi legacy check
    if (c.contains('haji')) {
      return 'inventory_haji';
    }
    if (isKarachiFamily(b)) {
      return 'inventory_saddar';
    }

    // 5. Fallback: first camp if available
    if (camps.isNotEmpty) {
      final firstId = (camps.first['id'] ?? '').toString().toLowerCase().trim();
      if (firstId.isNotEmpty) return 'inventory_$firstId';
    }

    return 'inventory';
  }

  /// Returns all active Firestore inventory collection names for a given branch.
  static List<String> getAllCampInventoryPaths({
    required String branchId,
    String? selectedCamp,
  }) {
    final b = branchId.toLowerCase().trim();
    if (!hasCampsForBranch(b)) return ['inventory'];

    final camps = getCampsForBranch(b, includeClosed: false);
    final sel = (selectedCamp ?? '').toLowerCase().trim();

    if (sel.isNotEmpty && sel != 'all') {
      for (final camp in camps) {
        final id = (camp['id'] ?? '').toString().toLowerCase().trim();
        if (id == sel || id.contains(sel) || sel.contains(id)) {
          return ['inventory_$id'];
        }
      }
    }

    // Karachi legacy check
    if (isKarachiFamily(b)) {
      if (sel == 'saddar' || sel == 'kapayya' || sel == 'kap') {
        return ['inventory_saddar', 'inventory'];
      } else if (sel == 'haji_camp' || sel == 'haji' || sel == 'hc') {
        return ['inventory_haji', 'inventory_haji_camp', 'inventory'];
      }
      return ['inventory_saddar', 'inventory_haji', 'inventory_haji_camp', 'inventory'];
    }

    // Dynamic camps for any branch
    if (camps.isNotEmpty) {
      final list = camps
          .map((c) => (c['id'] ?? '').toString().toLowerCase().trim())
          .where((id) => id.isNotEmpty)
          .map((id) => 'inventory_$id')
          .toList();
      if (list.isNotEmpty) return list;
    }

    return ['inventory'];
  }

  /// Validates keyword tag uniqueness when creating/editing a dispensary.
  static bool validateDispensaryTagUniqueness(
    List<Map<String, dynamic>> existingDispensaries,
    String tag, {
    String? excludeId,
  }) {
    final normNew = tag.trim().toUpperCase();
    if (normNew.isEmpty) return false;
    for (final d in existingDispensaries) {
      final id = d['id']?.toString();
      if (excludeId != null && id == excludeId) continue;
      final existingTag = (d['dispensaryTag'] ?? getDispensaryKeyword(id)).toString().toUpperCase();
      if (existingTag == normNew) return false; // Collision!
    }
    return true;
  }

  /// Returns the currently active selected camp ID for this session from Hive.
  /// Falls back to assigned camp from user profile if active_camp_id is not set.
  /// Returns null for branches that do NOT operate multi-camp facilities.
  static String? getActiveCamp([String? branchId]) {
    try {
      final effBranch = branchId ?? (() {
        if (Hive.isBoxOpen('app_settings')) {
          final box = Hive.box('app_settings');
          final uData = box.get('user_data') ?? box.get('currentUser');
          if (uData is Map) {
            final b = (uData['branchId'] ?? uData['branch'] ?? uData['selectedBranchId'])?.toString();
            if (b != null && b.isNotEmpty) return b;
          }
          final cb = box.get('current_branch_id')?.toString();
          if (cb != null && cb.isNotEmpty) return cb;
        }
        return null;
      })();

      // If branch specifically indicates a sub-camp (e.g. 'karachi_haji' or 'haji_camp'):
      if (effBranch != null) {
        final normB = effBranch.toLowerCase().trim();
        if (normB.contains('haji')) return 'haji_camp';
        if (normB.contains('saddar') || normB.contains('kapaya') || normB.contains('kapayya')) return 'saddar';
      }

      if (effBranch != null && !hasCampsForBranch(effBranch)) {
        return null;
      }

      if (Hive.isBoxOpen('app_settings')) {
        final box = Hive.box('app_settings');
        final uData = box.get('user_data') ?? box.get('currentUser');
        List<String> userAssigned = [];
        if (uData is Map) {
          userAssigned = getAssignedCamps(Map<String, dynamic>.from(uData));
        }
        if (userAssigned.isEmpty) {
          userAssigned = getAssignedCampsFromHive();
        }

        final currentShift = getCurrentSession(null, effBranch);
        final manualVal = box.get(_activeCampKey)?.toString().trim().toLowerCase();
        final manualShift = box.get('active_camp_manual_shift')?.toString().trim().toLowerCase();
        final manualTime = box.get('active_camp_manual_time') as int?;
        final isRecentManual = manualTime != null &&
            DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(manualTime)).inHours < 12;

        final hasManualForCurrentShift = (manualShift == currentShift || isRecentManual) &&
            manualVal != null &&
            manualVal.isNotEmpty;

        if (hasManualForCurrentShift) {
          final canonManual = canonicalizeCampId(manualVal);
          return canonManual;
        }

        // Only enforce sole camp or hardware binding if user has not manually chosen a camp for this shift
        if (userAssigned.length == 1 && !isRecentManual) {
          final soleCamp = userAssigned.first;
          final currentStored = box.get(_activeCampKey)?.toString().trim().toLowerCase();
          if (currentStored != soleCamp) {
            box.put(_activeCampKey, soleCamp);
            if (activeCampNotifier.value != soleCamp) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (activeCampNotifier.value != soleCamp) {
                  activeCampNotifier.value = soleCamp;
                }
              });
            }
          }
          return soleCamp;
        }

        final bound = getBoundDispensaryId();
        if (bound != null && bound.isNotEmpty && !isRecentManual) {
          final canonBound = canonicalizeCampId(bound);
          if (userAssigned.isEmpty || userAssigned.contains(canonBound)) {
            return canonBound; // Hardware desk binding for multi-camp users
          }
        }

        // Automatic Time-Based Detection for Multi-Camp Staff (e.g. Saddar Morning / Haji Camp Evening):
        debugPrint('[CampSessionService] getActiveCamp: shift=$currentShift, assigned=$userAssigned, branch=$effBranch');
        String? scheduledCamp;
        if (uData is Map) {
          final userMap = Map<String, dynamic>.from(uData);
          final matching = getMatchingScheduledCamps(userMap);
          debugPrint('[CampSessionService] getActiveCamp: schedule matching=$matching');
          if (matching.length == 1) {
            scheduledCamp = matching.first;
          } else if (matching.length > 1) {
            debugPrint('[CampSessionService] WARNING: multiple camps match shift $currentShift: $matching — using first');
            scheduledCamp = matching.first;
          }
        }

        // If not found in userMap schedule, only check branch defaults if no active camp is already stored
        final currentStored = box.get(_activeCampKey)?.toString().trim().toLowerCase();
        if (scheduledCamp == null && isKarachiFamily(effBranch ?? '') && (currentStored == null || currentStored.isEmpty)) {
          scheduledCamp = (currentShift == 'morning') ? 'saddar' : 'haji_camp';
          debugPrint('[CampSessionService] getActiveCamp: Karachi fallback -> $scheduledCamp');
        }

        // Auto-detection takes precedence ONLY when there is NO recent manual selection
        if (scheduledCamp != null && !isRecentManual) {
          final canonScheduled = canonicalizeCampId(scheduledCamp);
          final currentStored = box.get(_activeCampKey)?.toString().trim().toLowerCase();
          if (currentStored != canonScheduled) {
            debugPrint('[CampSessionService] getActiveCamp: auto-switching $currentStored -> $canonScheduled');
            box.put(_activeCampKey, canonScheduled);
            box.delete('active_camp_manual_shift');
            if (activeCampNotifier.value != canonScheduled) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (activeCampNotifier.value != canonScheduled) {
                  activeCampNotifier.value = canonScheduled;
                }
              });
            }
          }
          return canonScheduled;
        }

        if (manualVal != null && manualVal.isNotEmpty) {
          final canonManual = canonicalizeCampId(manualVal);
          return canonManual;
        }

        if (userAssigned.isNotEmpty) {
          return userAssigned.first;
        }
      }

      final assigned = getAssignedCampsFromHive();
      if (assigned.isNotEmpty) {
        return assigned.first;
      }
    } catch (e) {
      debugPrint('[CampSessionService] Error getting active camp: $e');
    }
    return null;
  }

  /// Returns single uppercase letter for session ('M' for morning, 'E' for evening, 'N' for night, etc.)
  static String getSessionLetter([String? session]) {
    final s = (session ?? '').toLowerCase().trim();
    if (s == 'morning') return 'M';
    if (s == 'evening') return 'E';
    if (s == 'night') return 'N';
    if (s == 'lunch') return 'L';
    if (s == 'dinner') return 'D';
    if (s.isNotEmpty) return s[0].toUpperCase();
    return 'M';
  }

  /// Extracts session letter from serial (e.g. '141026E-SADD-001' -> 'E')
  static String? getSessionLetterFromSerial(String serial) {
    final s = serial.trim().toUpperCase();
    final parts = s.split('-');
    for (final part in parts) {
      final match = RegExp(r'^\d{6}([A-Z])$').firstMatch(part);
      if (match != null) {
        return match.group(1);
      }
    }
    return null;
  }

  /// Strips branch prefix from serial for robust comparison across doctor, dispenser, and receptionist.
  static String cleanSerial(String serial, [String? branchId]) {
    var s = serial.trim();
    if (branchId != null && branchId.trim().isNotEmpty) {
      final b = branchId.trim().toLowerCase();
      if (s.toLowerCase().startsWith('$b-')) {
        s = s.substring(b.length + 1).trim();
      }
    }
    return s;
  }

  /// Checks if two serial identifiers refer to the same token, agnostic of branch prefix or casing.
  static bool isSameSerial(String? a, String? b, [String? branchId]) {
    if (a == null || b == null) return false;
    final cleanA = cleanSerial(a, branchId).toLowerCase();
    final cleanB = cleanSerial(b, branchId).toLowerCase();
    if (cleanA.isEmpty || cleanB.isEmpty) return false;
    return cleanA == cleanB;
  }

  /// Safely extracts the 6-digit dateKey from any serial format
  /// Supports both standard (141026-SADD-001) and session-tagged (141026E-SADD-001).
  static String getDateKeyFromSerial(String serial) {
    final s = serial.trim();
    if (s.isEmpty) return '';
    final parts = s.split('-');
    if (parts.isEmpty) return '';

    // Search for the 6-digit date part (ddMMyy or ddMMyy[A-Z])
    final dateReg = RegExp(r'^\d{6}[A-Za-z]?$');
    for (final part in parts) {
      if (dateReg.hasMatch(part)) {
        return part.replaceAll(RegExp(r'[^0-9]'), '');
      }
    }

    if (parts[0].toUpperCase() == 'X' && parts.length > 1) {
      final p1 = parts[1].replaceAll(RegExp(r'[^0-9]'), '');
      if (p1.length >= 6) return p1.substring(0, 6);
      return p1;
    }
    final p0 = parts[0].replaceAll(RegExp(r'[^0-9]'), '');
    if (p0.length >= 6) return p0.substring(0, 6);
    return parts[0];
  }

  static bool _isDdMMyy(String s) {
    if (!RegExp(r'^\d{6}$').hasMatch(s)) return false;
    final d = int.parse(s.substring(0, 2));
    final m = int.parse(s.substring(2, 4));
    return d >= 1 && d <= 31 && m >= 1 && m <= 12;
  }

  /// The shift date (ddMMyy) a token belongs to. The date in its serial decides:
  /// 241026M-SADD-005 belongs to 24 Oct 2026 and to no other day, however recently it
  /// was created or replayed. The stored dateKey is used only when the serial has no date,
  /// and the creation time only when neither has one. '' when nothing dates the token.
  static String tokenDateKey(Map e, [String? branchId]) {
    final serialDk = getDateKeyFromSerial((e['serial'] ?? e['id'] ?? '').toString());
    if (_isDdMMyy(serialDk)) return serialDk;
    final dk = (e['dateKey'] ?? '').toString().trim();
    if (_isDdMMyy(dk)) return dk;
    final raw = e['createdAt'] ?? e['timestamp'] ?? e['time'] ?? e['date'];
    final DateTime? dt = raw is Timestamp
        ? raw.toDate()
        : raw is DateTime
            ? raw
            : DateTime.tryParse(raw?.toString() ?? '');
    if (dt == null) return '';
    return resolveShiftAndDateKey(dt, branchId).dateKey;
  }

  /// Whether a token belongs to the shift date [dateKey] (see [tokenDateKey]).
  static bool isTokenOnDate(Map e, String dateKey, [String? branchId]) =>
      tokenDateKey(e, branchId) == dateKey;

  /// How long after its issue a token from yesterday stays visible past midnight.
  static const Duration lateNightCarryOver = Duration(hours: 8);

  /// A session that runs past midnight: between 00:00 and 06:00, a token dated YESTERDAY that
  /// was issued within the last [lateNightCarryOver] still belongs on the queues (it vanished at
  /// 00:00 from the doctor/reception screens). Tokens issued earlier — abandoned morning
  /// tokens, or yesterday's token replayed from an outbox — stay off, so nothing old resurfaces.
  /// The caller decides whether finished tokens are shown.
  static bool isLateNightCarryOver(Map e, [String? branchId, DateTime? now]) {
    final n = now ?? getAuthoritativeTime();
    if (n.hour >= 6) return false;
    final yesterdayKey = _ddMMyy.format(n.subtract(const Duration(days: 1)));
    if (tokenDateKey(e, branchId) != yesterdayKey) return false;
    final issued = _issuedAt(e);
    if (issued == null) return false;
    final age = n.difference(issued);
    return !age.isNegative && age <= lateNightCarryOver;
  }

  static DateTime? _issuedAt(Map e) {
    final ms = e['issuedAtMs'];
    if (ms is num && ms > 0) return DateTime.fromMillisecondsSinceEpoch(ms.toInt());
    final raw = e['createdAt'] ?? e['timestamp'];
    if (raw is Timestamp) return raw.toDate();
    if (raw is DateTime) return raw;
    return DateTime.tryParse(raw?.toString() ?? '');
  }

  /// Returns all date keys active for the current camp session window (including the previous
  /// dateKey if camp operations cross midnight or a shift started within the last 16 hours).
  static List<String> getActiveCampDateKeys([String? branchId]) {
    final now = getAuthoritativeTime();
    final currentInfo = resolveShiftAndDateKey(now, branchId);
    final keys = <String>{currentInfo.dateKey};

    // If early morning (before 06:00), the active night/evening camp started yesterday.
    if (now.hour < 6) {
      final yesterdayKey = _ddMMyy.format(now.subtract(const Duration(days: 1)));
      keys.add(yesterdayKey);
    }

    // Check if an active camp session started on the previous day within last 16 hours
    if (Hive.isBoxOpen('app_settings')) {
      final box = Hive.box('app_settings');
      final manualTime = box.get('active_camp_manual_time') as int?;
      if (manualTime != null) {
        final startDt = DateTime.fromMillisecondsSinceEpoch(manualTime);
        if (now.difference(startDt).inHours < 16) {
          final startDateKey = resolveShiftAndDateKey(startDt, branchId).dateKey;
          keys.add(startDateKey);
        }
      }
    }

    return keys.toList();
  }

  /// Returns a clean short keyword tag for token serial prefixes (e.g. 'SKT', 'LHR', 'RWP', 'GRT', 'JLJ', 'SADD', 'HAJI', 'KAP')
  static String getDispensaryKeyword(String? id, {String? branchId}) {
    final effectiveCamp = (id != null && id.trim().isNotEmpty && id.trim().toLowerCase() != 'all')
        ? id.trim().toLowerCase()
        : getActiveCamp();

    // 1. Camp level checks first (e.g. for Karachi multi-camp)
    if (effectiveCamp != null && effectiveCamp.isNotEmpty) {
      if (effectiveCamp.contains('saddar') || effectiveCamp.contains('sadd') || effectiveCamp.contains('kapayya') || effectiveCamp.contains('kap')) return 'SADD';
      if (effectiveCamp.contains('haji')) return 'HAJI';
    }

    // 2. Branch level tags for single-facility branches or general branch tokens
    final b = (branchId ?? effectiveCamp ?? '').trim().toLowerCase();
    if (b.contains('sialkot') || b == 'skt') return 'SKT';
    if (b.contains('lahore') || b == 'lhr') return 'LHR';
    if (b.contains('rawalpindi') || b.contains('pindi') || b == 'rwp' || b == 'pnd') return 'RWP';
    if (b.contains('gujrat') || b == 'grt' || b == 'gjt') return 'GRT';
    if (b.contains('jalalpur') || b.contains('jattan') || b == 'jlj' || b == 'jpj') return 'JLJ';
    if (b.contains('karianwala') || b == 'kap') return 'KAP';
    if (b.contains('karachi')) return 'SADD';

    if (effectiveCamp != null && effectiveCamp.isNotEmpty) {
      final parts = effectiveCamp.split(RegExp(r'[^a-z0-9]')).where((p) => p.isNotEmpty).toList();
      if (parts.isNotEmpty) {
        if (parts.length == 1) {
          final s = parts.first.toUpperCase();
          return s.length > 4 ? s.substring(0, 4) : s;
        }
        return parts.map((p) => p[0].toUpperCase()).join();
      }
    }

    return 'DISP';
  }

  /// Unified camp matching for filtering tokens, queues, and summaries across the entire app
  static bool matchesCamp({
    required String selectedCamp,
    String? dispensaryId,
    String? campId,
    String? dispensaryTag,
    String? serial,
  }) {
    final sel = selectedCamp.trim().toLowerCase();
    if (sel == 'all' || sel.isEmpty) return true;

    final isSaddar = sel.contains('saddar') || sel.contains('sadd') || sel.contains('kap');
    final isHaji = sel.contains('haji');

    final dId = (dispensaryId ?? '').trim().toLowerCase();
    final cId = (campId ?? '').trim().toLowerCase();
    final tag = (dispensaryTag ?? '').trim().toUpperCase();
    final ser = (serial ?? '').trim().toUpperCase();

    // 1. Immutable Serial / Tag Check (Highest Priority — never overridden by host PC activeCamp)
    // Prefix Check: inventory items explicitly partitioned with HAJICAMP-- or SADDAR--
    final isHajiPrefixed   = ser.startsWith('HAJICAMP--') || ser.startsWith('HAJI--') || ser.startsWith('STOCK:HAJICAMP--') || ser.startsWith('STOCK:HAJI--');
    final isSaddarPrefixed = ser.startsWith('SADDAR--') || ser.startsWith('KAPAYYA--') || ser.startsWith('STOCK:SADDAR--') || ser.startsWith('STOCK:KAPAYYA--');
    if (isHajiPrefixed) return isHaji;
    if (isSaddarPrefixed) return isSaddar;

    final isExplicitSaddar = ser.contains('-SADD-') || ser.contains('-KAP-') || ser.contains('-KAPAYYA-') || ser.contains('KAPAYYA') || ser.contains('SADDAR') || tag == 'SADD' || tag == 'KAP' || tag == 'SADDAR' || tag == 'KAPAYYA';
    final isExplicitHaji   = ser.contains('-HAJI-') || ser.contains('-HAJ-') || ser.contains('-HC-') || ser.contains('HAJI') || tag == 'HAJI' || tag == 'HC' || tag == 'HAJICAMP';

    if (isExplicitSaddar) {
      return isSaddar;
    }
    if (isExplicitHaji) {
      return isHaji;
    }

    // 2. Secondary fallback by dispensaryId / campId
    final isHajiToken = dId.contains('haji') || cId.contains('haji');
    final isSaddarToken = dId.contains('sadd') || dId.contains('kap') || cId.contains('sadd') || cId.contains('kap');
    final hasOtherSpecificCamp = (dId.isNotEmpty && dId != 'all' && dId != 'general' && dId != 'karachi' && !isHajiToken && !isSaddarToken) ||
        (cId.isNotEmpty && cId != 'all' && cId != 'general' && cId != 'karachi' && !isHajiToken && !isSaddarToken);
    final isSharedGeneralStock = (dId == 'all' || cId == 'all' || (dId.isEmpty && cId.isEmpty)) && !isExplicitSaddar && !isExplicitHaji;

    if (isSharedGeneralStock) return true;

    if (isSaddar) {
      if (isHajiToken || hasOtherSpecificCamp) return false;
      return true;
    }

    if (isHaji) {
      if (isSaddarToken || hasOtherSpecificCamp) return false;
      return isHajiToken || dId == 'all' || cId == 'all' || isSharedGeneralStock || (!isSaddarToken && !isExplicitSaddar);
    }

    // Generic future-proof matching for any newly created camp ID in any branch
    final normSel = sel.replaceAll(RegExp(r'[^a-z0-9]'), '');
    final normD = dId.replaceAll(RegExp(r'[^a-z0-9]'), '');
    final normC = cId.replaceAll(RegExp(r'[^a-z0-9]'), '');
    final upperNormSel = normSel.toUpperCase();
    if (upperNormSel.isNotEmpty &&
        (ser.startsWith('$upperNormSel--') || ser.startsWith('STOCK:$upperNormSel--'))) {
      return true;
    }
    if (normD.isNotEmpty && (normD == normSel || normD.contains(normSel) || normSel.contains(normD))) return true;
    if (normC.isNotEmpty && (normC == normSel || normC.contains(normSel) || normSel.contains(normC))) return true;

    // Serial prefix & dispensaryTag fallback for any camp
    final tagFromSel = getDispensaryKeyword(selectedCamp).toUpperCase();
    if (tagFromSel.isNotEmpty && (ser.contains('-$tagFromSel-') || tag == tagFromSel)) return true;

    return false;
  }

  /// List of all known camps in the system.
  static const List<Map<String, String>> allCampsList = [
    {'id': 'saddar', 'label': 'Saddar Dispensary'},
    {'id': 'haji_camp', 'label': 'Haji Camp Dispensary'},
  ];

  /// Returns available camp options for the current user/context.
  /// Higher-level users (Admins, Global Admins, Supervisors, HQ Managers) get all active camps for the branch.
  static List<Map<String, String>> getAvailableCampOptions([Map<String, dynamic>? userData, String? branchId]) {
    final assigned = getAssignedCampsFromHive();

    // Resolve branch
    String? effBranch = branchId;
    if (effBranch == null || effBranch.isEmpty) {
      try {
        if (userData != null) {
          effBranch = (userData['branchId'] ?? userData['branch'] ?? userData['selectedBranchId'])?.toString();
        }
        if ((effBranch == null || effBranch.isEmpty) && Hive.isBoxOpen('app_settings')) {
          final box = Hive.box('app_settings');
          final u = box.get('user_data') ?? box.get('currentUser');
          if (u is Map) {
            effBranch = (u['branchId'] ?? u['branch'] ?? u['selectedBranchId'])?.toString();
          }
          if (effBranch == null || effBranch.isEmpty) {
            effBranch = box.get('current_branch_id')?.toString();
          }
        }
      } catch (e, st) { logQuiet(e, st, 'camp_session_service#17'); }
    }

    final branchCamps = (effBranch != null && effBranch.isNotEmpty)
        ? getCampsForBranch(effBranch, includeClosed: false)
        : <Map<String, dynamic>>[];

    List<Map<String, String>> campList = [];
    if (branchCamps.isNotEmpty) {
      campList = branchCamps.map((c) => {
        'id': (c['id'] ?? '').toString().trim().toLowerCase(),
        'label': (c['name'] ?? c['id'] ?? '').toString().trim(),
      }).toList();
    } else {
      campList = allCampsList;
    }

    bool isHigherLevel = false;
    try {
      if (Hive.isBoxOpen('app_settings')) {
        final box = Hive.box('app_settings');
        final uData = userData ?? box.get('user_data') ?? box.get('currentUser');
        if (uData is Map) {
          final role = (uData['role'] ?? uData['userRole'] ?? '').toString().toLowerCase();
          if (role.contains('admin') || role.contains('supervisor') || role.contains('manager') || role.contains('chairman') || role.contains('ceo')) {
            isHigherLevel = true;
          }
        }
      }
    } catch (e, st) { logQuiet(e, st, 'camp_session_service#18'); }

    if (isHigherLevel || assigned.length > 1 || assigned.isEmpty) {
      return campList;
    }

    final filtered = campList.where((c) => assigned.contains(c['id'])).toList();
    return filtered.isNotEmpty ? filtered : campList;
  }

  /// Returns whether the user has only 1 camp and 1 session (or is single-context),
  /// so they should NEVER be prompted with confirmation dialogs or camp selectors.
  static bool isSingleContextUser({String? branchId}) {
    final effBranch = branchId ?? (() {
      try {
        if (Hive.isBoxOpen('app_settings')) {
          final box = Hive.box('app_settings');
          final uData = box.get('user_data') ?? box.get('currentUser');
          if (uData is Map) {
            final b = (uData['branchId'] ?? uData['branch'] ?? uData['selectedBranchId'])?.toString();
            if (b != null && b.isNotEmpty) return b;
          }
          final cb = box.get('current_branch_id')?.toString();
          if (cb != null && cb.isNotEmpty) return cb;
        }
      } catch (e, st) { logQuiet(e, st, 'camp_session_service#19'); }
      return null;
    })();

    if (effBranch != null && !hasCampsForBranch(effBranch)) {
      return true; // Non-multi-camp branch
    }

    if (getBoundDispensaryId() != null) {
      return true; // Fixed hardware desk binding
    }

    try {
      if (Hive.isBoxOpen('app_settings')) {
        final box = Hive.box('app_settings');
        final uData = box.get('user_data') ?? box.get('currentUser');
        if (uData is Map) {
          final userMap = Map<String, dynamic>.from(uData);
          final assignedCamps = getAssignedCamps(userMap);
          final allowedSessions = getUserAllowedSessions(userMap);

          // If user only has 1 assigned camp
          if (assignedCamps.length == 1) {
            return true;
          }

          // If user has <= 1 assigned camp and <= 1 session
          if (assignedCamps.length <= 1 && allowedSessions.length <= 1) {
            return true;
          }

          // If user's matching scheduled camps is 1 and allowed sessions <= 1
          final matching = getMatchingScheduledCamps(userMap);
          if (matching.length == 1 && allowedSessions.length <= 1) {
            return true;
          }
        }
      }
    } catch (e, st) { logQuiet(e, st, 'camp_session_service#20'); }

    final assigned = getAssignedCampsFromHive();
    if (assigned.length <= 1) {
      return true;
    }

    return false;
  }

  static final ValueNotifier<String?> activeCampNotifier = ValueNotifier<String?>(null);
  static Timer? _autoCampTimer;

  /// Starts a periodic background timer that automatically evaluates the scheduled
  /// dispensary/shift based on current time (e.g. crossing 14:00 boundary between Saddar and Haji Camp).
  static void startAutoCampTimer() {
    _autoCampTimer?.cancel();
    _autoCampTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      try {
        final current = getActiveCamp();
        if (current != null && activeCampNotifier.value != current) {
          debugPrint('[CampSessionService] autoCampTimer: camp changed ${activeCampNotifier.value} -> $current');
          activeCampNotifier.value = current;
        }
      } catch (e) {
        debugPrint('[CampSessionService] autoCampTimer error: $e');
      }
    });
  }

  /// Stops the auto-camp timer. Call on logout or when leaving the dispensary screen.
  static void stopAutoCampTimer() {
    _autoCampTimer?.cancel();
    _autoCampTimer = null;
  }

  /// Store the active camp ID into Hive app_settings for this session.
  static Future<void> setActiveCamp(String campId, {bool isManual = true}) async {
    try {
      final norm = canonicalizeCampId(campId.trim().toLowerCase());

      // Guard: validate the camp is in the user's assigned list (skip for non-manual / auto switches)
      if (isManual) {
        final assigned = getAssignedCampsFromHive();
        if (assigned.isNotEmpty && !assigned.contains(norm)) {
          debugPrint('[CampSessionService] WARNING: manual setActiveCamp($norm) not in assigned $assigned — allowing but logging');
        }
      }

      final box = Hive.isBoxOpen('app_settings')
          ? Hive.box('app_settings')
          : await Hive.openBox('app_settings');
      await box.put(_activeCampKey, norm);
      if (isManual) {
        final currentShift = getCurrentSession();
        await box.put('active_camp_manual_shift', currentShift);
        await box.put('active_camp_manual_time', DateTime.now().millisecondsSinceEpoch);
        debugPrint('[CampSessionService] setActiveCamp: manual=$norm, shift=$currentShift');
      } else {
        debugPrint('[CampSessionService] setActiveCamp: auto=$norm');
      }
      activeCampNotifier.value = norm;
    } catch (e) {
      debugPrint('[CampSessionService] Error setting active camp: $e');
    }
  }

  /// Clear active camp ID on logout or switch.
  static Future<void> clearActiveCamp() async {
    try {
      stopAutoCampTimer();
      if (Hive.isBoxOpen('app_settings')) {
        await Hive.box('app_settings').delete(_activeCampKey);
        await Hive.box('app_settings').delete('active_camp_manual_shift');
        await Hive.box('app_settings').delete('active_camp_manual_time');
      }
      activeCampNotifier.value = null;
      debugPrint('[CampSessionService] clearActiveCamp: timer stopped, notifier reset');
    } catch (e) {
      debugPrint('[CampSessionService] Error clearing active camp: $e');
    }
  }

  /// Extract all assigned dispensary IDs for a given user data map.
  static List<String> getAssignedCamps(Map<String, dynamic> userData) {
    final List<String> result = [];

    void addCandidate(dynamic val) {
      if (val == null) return;
      if (val is List) {
        for (final item in val) {
          addCandidate(item);
        }
        return;
      }
      final raw = val.toString().trim();
      if (raw.isEmpty || raw.toLowerCase() == 'all') return;
      final canon = canonicalizeCampId(raw);
      if (canon.isNotEmpty && canon != 'all' && !result.contains(canon)) {
        result.add(canon);
      }
    }

    // 1. Check dispensaryIds list first
    if (userData['dispensaryIds'] is List) {
      addCandidate(userData['dispensaryIds']);
    }

    // 2. Check legacy single dispensaryId
    if (userData['dispensaryId'] != null) {
      addCandidate(userData['dispensaryId']);
    }

    // 3. Fallback to campSchedule
    if (userData['campSchedule'] is List) {
      final list = userData['campSchedule'] as List;
      for (final item in list) {
        if (item is Map && item['campId'] != null) {
          addCandidate(item['campId']);
        }
      }
    }

    // 4. Fallback to alternate key names
    for (final key in ['dispensary', 'camp', 'camps', 'assignedCamp', 'subDispensary', 'subBranch', 'facility', 'facilityId', 'branchCamp']) {
      if (userData[key] != null) {
        addCandidate(userData[key]);
      }
    }

    // 5. Check branch / branchId / branchName / selectedBranchId
    for (final bKey in ['branch', 'branchId', 'branchName', 'selectedBranchId']) {
      final bVal = userData[bKey]?.toString().trim().toLowerCase() ?? '';
      if (bVal.contains('haji')) {
        addCandidate('haji_camp');
      } else if (bVal.contains('saddar') || bVal.contains('kapaya') || bVal.contains('kapayya')) {
        addCandidate('saddar');
      }
    }

    // 6. Check username or display name (e.g. "Evening haji", "Haji Dispenser", "Saddar Doc")
    final nameOrUser = '${userData['username'] ?? ''} ${userData['name'] ?? ''} ${userData['displayName'] ?? ''}'.toLowerCase();
    if (nameOrUser.contains('haji')) {
      addCandidate('haji_camp');
    } else if (nameOrUser.contains('saddar') || nameOrUser.contains('kapaya') || nameOrUser.contains('kapayya')) {
      addCandidate('saddar');
    }

    // 7. Check linked employee if available
    try {
      final empId = (userData['linkedEmployeeId'] ?? userData['employeeId'])?.toString();
      if (empId != null && empId.isNotEmpty) {
        final emp = FinanceLocalStorage.getEmployee(empId);
        if (emp != null) {
          final empBranch = (emp['branchId'] ?? '').toString().toLowerCase().trim();
          if (empBranch.isEmpty || hasCampsForBranch(empBranch) || isKarachiFamily(empBranch)) {
            final empCamp = emp['camp'] ?? emp['camps'] ?? emp['dispensary'] ?? emp['branch'];
            if (empCamp != null) {
              addCandidate(empCamp);
            }
          }
        }
      }
    } catch (e, st) { logQuiet(e, st, 'camp_session_service#21'); }

    // 8. Check nested updates map if present (e.g. from Firestore sync)
    if (userData['updates'] is Map) {
      final u = userData['updates'] as Map;
      if (u['dispensaryIds'] is List) addCandidate(u['dispensaryIds']);
      if (u['dispensaryId'] != null) addCandidate(u['dispensaryId']);
      if (u['campSchedule'] is List) {
        for (final item in (u['campSchedule'] as List)) {
          if (item is Map && item['campId'] != null) addCandidate(item['campId']);
        }
      }
    }

    // 9. Resilient fallback for known Karachi hybrid staff accounts
    final ident = '${userData['email'] ?? ''} ${userData['username'] ?? ''} ${userData['usernameLower'] ?? ''} ${userData['uid'] ?? ''}'.toLowerCase();
    if (ident.contains('iqra')) {
      addCandidate('saddar');
    } else if (ident.contains('kashif')) {
      addCandidate('saddar');
      addCandidate('haji_camp');
    }

    return result;
  }

  /// Retrieves assigned camps by searching all available Hive storage locations for current session.
  static List<String> getAssignedCampsFromHive([String? targetUserId]) {
    try {
      if (Hive.isBoxOpen('app_settings')) {
        final box = Hive.box('app_settings');
        final uData = box.get('user_data') ?? box.get('currentUser') ?? box.get('active_user');
        if (uData is Map) {
          final assigned = getAssignedCamps(Map<String, dynamic>.from(uData));
          if (assigned.isNotEmpty) return assigned;
        }
      }
    } catch (e) {
      debugPrint('[CampSessionService] app_settings read error: $e');
    }

    try {
      if (Hive.isBoxOpen('local_users')) {
        final box = Hive.box('local_users');
        String? resolvedUid = targetUserId;
        if (resolvedUid == null && Hive.isBoxOpen('app_settings')) {
          final appBox = Hive.box('app_settings');
          resolvedUid = (appBox.get('user_id') ?? appBox.get('uid'))?.toString();
          if (resolvedUid == null) {
            final u = appBox.get('user_data') ?? appBox.get('currentUser');
            if (u is Map) resolvedUid = (u['uid'] ?? u['id'])?.toString();
          }
        }

        if (resolvedUid != null && resolvedUid.isNotEmpty) {
          final val = box.get(resolvedUid) ?? box.get(resolvedUid.toLowerCase());
          if (val is Map) {
            final assigned = getAssignedCamps(Map<String, dynamic>.from(val));
            if (assigned.isNotEmpty) return assigned;
          }
        }
      }
    } catch (e) {
      debugPrint('[CampSessionService] local_users read error: $e');
    }

    return [];
  }

  /// Extracts allowed sessions for a user (defaults to ['all'] for admins/supervisors/unrestricted).
  static List<String> getUserAllowedSessions(Map<String, dynamic> userData) {
    final List<String> sessions = [];

    // Check explicit allowedSessions list
    if (userData['allowedSessions'] is List) {
      for (final item in userData['allowedSessions'] as List) {
        final str = item.toString().trim().toLowerCase();
        if (str.isNotEmpty && !sessions.contains(str)) {
          sessions.add(str);
        }
      }
    }

    // Infer from campSchedule if allowedSessions is not explicitly set
    if (sessions.isEmpty && userData['campSchedule'] is List) {
      for (final item in userData['campSchedule'] as List) {
        if (item is Map && item['session'] != null) {
          final s = item['session'].toString().trim().toLowerCase();
          if (s.isNotEmpty && !sessions.contains(s)) {
            sessions.add(s);
          }
        }
      }
    }

    // Role-based un-restriction
    final role = (userData['role'] ?? userData['userRole'] ?? '').toString().toLowerCase();
    if (sessions.isEmpty || sessions.contains('all') ||
        role.contains('admin') || role.contains('supervisor') || role.contains('manager') || role.contains('chairman')) {
      return ['all'];
    }

    if (sessions.isEmpty) {
      final ident = '${userData['email'] ?? ''} ${userData['username'] ?? ''} ${userData['usernameLower'] ?? ''}'.toLowerCase();
      if (ident.contains('iqra')) {
        return ['all', 'evening'];
      }
      if (ident.contains('kashif')) {
        return ['all', 'morning', 'evening'];
      }
    }

    return sessions;
  }

  /// Get all camps scheduled for the active session (morning, evening, night).
  static List<String> getMatchingScheduledCamps(Map<String, dynamic> userData) {
    final List<String> matching = [];
    try {
      final scheduleRaw = userData['campSchedule'];
      if (scheduleRaw is! List || scheduleRaw.isEmpty) return matching;

      final currentShift = getCurrentSession();

      for (final entry in scheduleRaw) {
        if (entry is! Map) continue;
        final rawCampId = entry['campId']?.toString().trim() ?? '';
        if (rawCampId.isEmpty) continue;
        final campId = canonicalizeCampId(rawCampId);
        if (campId.isEmpty || campId == 'all') continue;

        String session = entry['session']?.toString().trim().toLowerCase() ?? '';
        
        // If session tag is missing, infer session from startTime if present
        if (session.isEmpty) {
          final startStr = entry['startTime']?.toString().trim();
          if (startStr != null) {
            final startMins = _parseMinutes(startStr);
            if (startMins != null) {
              if (startMins < 14 * 60) {
                session = 'morning';
              } else {
                session = 'evening';
              }
            }
          }
        }

        // Priority 1: Direct Session Matching (morning / evening / night / all)
        if (session.isNotEmpty) {
          if ((session == 'all' || session == currentShift) && !matching.contains(campId)) {
            matching.add(campId);
            continue;
          }
        }

        // Priority 2: Legacy fallback to start/end clock times if session not tagged or outside regular shift
        final startStr = entry['startTime']?.toString().trim();
        final endStr   = entry['endTime']?.toString().trim();

        if (startStr != null && endStr != null) {
          final now = getAuthoritativeTime();
          final nowMinutes = now.hour * 60 + now.minute;
          final startMinutes = _parseMinutes(startStr);
          final endMinutes   = _parseMinutes(endStr);

          if (startMinutes != null && endMinutes != null) {
            bool matches = false;
            if (startMinutes <= endMinutes) {
              matches = nowMinutes >= startMinutes && nowMinutes < endMinutes;
            } else {
              matches = nowMinutes >= startMinutes || nowMinutes < endMinutes;
            }

            if (matches && !matching.contains(campId)) {
              matching.add(campId);
            }
          }
        }
      }
    } catch (e) {
      debugPrint('[CampSessionService] Error resolving schedule: $e');
    }

    // Resilient fallback if no matching schedule was parsed but user is known hybrid staff
    if (matching.isEmpty) {
      final ident = '${userData['email'] ?? ''} ${userData['username'] ?? ''} ${userData['usernameLower'] ?? ''} ${userData['uid'] ?? ''}'.toLowerCase();
      if (ident.contains('iqra')) {
        matching.add('saddar');
      } else if (ident.contains('kashif')) {
        final currentShift = getCurrentSession();
        if (currentShift == 'morning') {
          matching.add('saddar');
        } else {
          matching.add('haji_camp');
        }
      }
    }

    return matching;
  }

  /// Resolves the active camp or determines if manual selection is required.
  static String? resolveActiveCamp(Map<String, dynamic> userData) {
    final assigned = getAssignedCamps(userData);
    if (assigned.length == 1) {
      return assigned.first;
    }

    final matchingSchedules = getMatchingScheduledCamps(userData);

    if (matchingSchedules.length == 1) {
      return matchingSchedules.first;
    }

    final hiveActive = getActiveCamp();

    if (matchingSchedules.length > 1) {
      if (hiveActive != null && matchingSchedules.contains(hiveActive)) {
        return hiveActive;
      }
      return matchingSchedules.first;
    }

    if (hiveActive != null && (assigned.isEmpty || assigned.contains(hiveActive))) {
      return hiveActive;
    }

    return assigned.isNotEmpty ? assigned.first : null;
  }

  static int? _parseMinutes(String timeStr) {
    try {
      final str = timeStr.trim().toUpperCase();
      final isPm = str.contains('PM');
      final isAm = str.contains('AM');

      final cleanStr = str.replaceAll(RegExp(r'[^\d:]'), '');
      final parts = cleanStr.split(':');
      if (parts.length >= 2) {
        int h = int.parse(parts[0]);
        int m = int.parse(parts[1]);

        if (isPm && h < 12) h += 12;
        if (isAm && h == 12) h = 0;

        return h * 60 + m;
      }
    } catch (e, st) { logQuiet(e, st, 'camp_session_service#22'); }
    return null;
  }
}

/// Data class representing detected drift between the local computer clock and server time.
class ClockSkewInfo {
  final DateTime localTime;
  final DateTime authoritativeTime;
  final int offsetMinutes;
  final String localSession;
  final String authoritativeSession;
  final bool hasShiftMismatch;

  const ClockSkewInfo({
    required this.localTime,
    required this.authoritativeTime,
    required this.offsetMinutes,
    required this.localSession,
    required this.authoritativeSession,
    required this.hasShiftMismatch,
  });

  bool get isSignificantDrift => offsetMinutes.abs() >= 5 || hasShiftMismatch;

  String get formattedOffset {
    final absMin = offsetMinutes.abs();
    final h = absMin ~/ 60;
    final m = absMin % 60;
    final timeStr = h > 0 ? '$h hrs $m mins' : '$m mins';
    return offsetMinutes > 0 ? '$timeStr behind' : '$timeStr ahead';
  }
}