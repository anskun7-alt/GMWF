// lib/services/branch_desk_settings.dart
//
// Branch settings the desks must follow.
//   2026-12-03: the dual-token switch ("Dual vitals tokens", field `allowVitalsToken`).
//   2026-12-05: also doctor approval (`allowDoctorInventoryApproval`), donation box
//               (`allowDonationBox`), food details policy (`foodDetailsPolicy`), madrassa
//               mode (`madrassaProgramMode`) and session timings (the session maps inside
//               `sessionsConfig`). See [DeskSetting].
//   2026-12-09: two medicine rules, each settable for the whole branch and per camp
//               (a map `{all: bool, <camp>: bool}`; a camp's own value wins over `all`):
//               new stock needs approval (`stockAddNeedsApproval`) and the dispenser
//               sees medicine names (`dispenserSeesMedicineNames`).
//   2026-12-11: how a branch with camps is run (`campRulesMode`, user: "camps will be
//               managed separately or combined however the user wants"): 'together' =
//               every camp follows the whole-branch value (`all`) of the two medicine
//               rules and the branch's medicine show / hide list; 'separate' = a camp's own
//               value wins (as before). Switching never writes or deletes a rule value:
//               camp values are kept while camps are together and count again once they
//               are separate. No stored mode = 'separate' when any camp value exists, else
//               'together' (both read the same then, so nothing changes on any desk).
//   2026-12-12: patient care details (`patientCareDetails`, user: sugar test type at reception
//               and how-to-give details of injections / drips for the dispenser; "only Karachi
//               Haji Camp evening has it on by default, all others off, even Haji Camp morning
//               and Saddar"). Set per camp AND per session: a map whose keys are `all`,
//               `<camp>`, `<camp>@<session>` or `@<session>` (a branch without camps). The most
//               exact key wins: camp@session, then camp, then @session, then all, then the
//               built-in default ([BranchDeskSettings.careDetailsDefaultOn]). Camp mode does not
//               apply to it: it is always set per camp and session.
//
//   2026-12-16: a second visit today / an injection-only visit (`newVisitRule`,
//               `injectionVisitRule`): 'ask' = the doctor approves (default), 'auto' = given
//               at once, 'off' = not given.
//
// The bug: a setting was saved on the PC that changed it and in the cloud document
// `branches/<id>`, but nothing ever brought a branch's settings down to its desks. A
// desk often holds only a {id, name} stub of its branch, so it fell back to defaults.
//
// Travel now (each setting on its own):
//   • saved in Hive at once (every stored copy of the branch record), with its own time
//     `<field>At` (e.g. `allowVitalsTokenAt`, `sessionTimingsAt`); the newest change wins;
//     a value with no time (older builds) only fills in where this PC has no dated change;
//   • written to `branches/<id>` (nested fields merged properly);
//   • a PC that talks to Firestore follows its own branch document;
//   • the LAN server passes the values to its desks (when a desk connects and on every
//     change) in ONE server → desk event, `branch_settings_changed`. Older builds ignore
//     an event they do not know, and older desks read only the dual-token fields of it;
//   • 2026-12-10 (user: the Gujrat dispenser still saw medicine names; "make sure the LAN is
//     also used"): a change made on a LAN desk PC is ALSO sent to its LAN server, which
//     applies it (newest wins) and passes it to every desk at once. Before, a desk's change
//     went only to the cloud and came back through the server's cloud listener, which
//     never fires while the daily limit is used up or after the listener failed once; the
//     listener now starts again after an error.
// Screens listen to [revision], so a change shows without a restart.

import 'package:gmwf/utils/quiet_log.dart';
import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';

import '../realtime/realtime_manager.dart';
import 'branch_records.dart';
import 'cloud/cloud_db.dart';
import 'local_storage_service.dart';

/// The branch settings the desks follow. [field] is the top-level field of the branch
/// record (for [sessionTimings] the session maps inside `sessionsConfig`), [stamp] the
/// field holding the time of the last change.
enum DeskSetting {
  vitalsToken('allowVitalsToken'),
  doctorApproval('allowDoctorInventoryApproval'),
  stockAddApproval('stockAddNeedsApproval'),
  medicineNames('dispenserSeesMedicineNames'),
  dispenserDays('dispenserPicksDays'),
  donationBox('allowDonationBox'),
  foodDetailsPolicy('foodDetailsPolicy'),
  madrassaMode('madrassaProgramMode'),
  sessionTimings('sessionTimings'),
  campMode('campRulesMode'),
  careDetails('patientCareDetails'),
  newVisitRule('newVisitRule'),
  injectionVisitRule('injectionVisitRule');

  const DeskSetting(this.field);
  final String field;
  String get stamp => '${field}At';
}

class BranchDeskSettings {
  BranchDeskSettings._();

  /// LAN event, server → desks only.
  static const String changedEvent = 'branch_settings_changed';

  static const String _field = 'allowVitalsToken';

  /// Tests: no LAN, no cloud (temp-dir Hive only).
  @visibleForTesting
  static bool offlineForTests = false;

  /// Bumped whenever a branch setting changes on this PC.
  static final ValueNotifier<int> revision = ValueNotifier<int>(0);

  /// Set by the LAN server (server.dart): sends a payload to every connected desk.
  static void Function(Map<String, dynamic> payload)? serverBroadcast;

  static final Map<String, StreamSubscription> _cloudSubs = {};

  // ── Reading a record ───────────────────────────────────────────────────────

  static bool _truthy(Object? v) => v == true || v == 'true' || v == 1;

  static Map? _mapAt(Map? m, String key) {
    final v = m?[key];
    return v is Map ? v : null;
  }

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

  /// Doctor approves stock requests: same places and order as the old reader
  /// (`LocalStorageService.isDoctorInventoryApprovalAllowed`).
  static bool? explicitDoctorApproval(Map? record) {
    if (record == null) return null;
    const f = 'allowDoctorInventoryApproval';
    if (record[f] != null) return _truthy(record[f]);
    final s = _mapAt(record, 'sessionsConfig');
    final d = _mapAt(s, 'dispensary');
    if (d?[f] != null) return _truthy(d![f]);
    if (s?[f] != null) return _truthy(s![f]);
    return null;
  }

  // ── Rules per branch AND camp (user, 2026-12-09) ───────────────────────────

  /// Key of the value that holds for the whole branch (and for a branch without camps).
  static const String allCamps = 'all';

  /// The key a camp's value is stored under: its id in lower case; no camp = [allCamps].
  static String campKey(String? camp) {
    final c = (camp ?? '').toLowerCase().trim();
    return (c.isEmpty || c == 'null' || c == 'undefined' || c == 'global') ? allCamps : c;
  }

  /// A per-camp rule as stored in [field]: `{all: bool, <camp>: bool}`. A bare true /
  /// false reads as the whole-branch value. null when the record states nothing.
  static Map<String, bool>? campRuleIn(Map? record, String field) {
    final v = record?[field];
    if (v == null) return null;
    if (v is Map) {
      final out = <String, bool>{
        for (final e in v.entries)
          if (e.value != null) campKey(e.key.toString()): _truthy(e.value),
      };
      return out.isEmpty ? null : out;
    }
    return {allCamps: _truthy(v)};
  }

  /// What a rule says for [camp]: the camp's own value, else the whole-branch value,
  /// else [fallback].
  static bool campRuleValue(Map<String, bool>? rule, String? camp, {required bool fallback}) =>
      rule?[campKey(camp)] ?? rule?[allCamps] ?? fallback;

  /// New stock needs approval (user, 2026-12-09), per camp.
  static Map<String, bool>? explicitStockAddApproval(Map? record) =>
      campRuleIn(record, DeskSetting.stockAddApproval.field);

  /// The dispenser sees medicine names (user, 2026-12-09), per camp.
  static Map<String, bool>? explicitMedicineNames(Map? record) =>
      campRuleIn(record, DeskSetting.medicineNames.field);

  /// The dispenser may give 1-3 days instead of the doctor's (user, 2026-12-18), per camp.
  static Map<String, bool>? explicitDispenserDays(Map? record) =>
      campRuleIn(record, DeskSetting.dispenserDays.field);

  // ── Patient care details, per camp and session ────────────────────────────

  /// The key of one camp + session: `haji_camp@evening`; no camp = `@evening`; no session
  /// = the camp's key ([campKey]).
  static String placeKey(String? camp, String? session) {
    final c = campKey(camp);
    final s = (session ?? '').toLowerCase().trim();
    if (s.isEmpty || s == 'all' || s == 'null') return c;
    return c == allCamps ? '@$s' : '$c@$s';
  }

  /// The care-details rule a record states, or null. Keys as stored (lower case).
  static Map<String, bool>? explicitCareDetails(Map? record) {
    final v = record?[DeskSetting.careDetails.field];
    if (v is! Map) return null;
    final out = <String, bool>{
      for (final e in v.entries)
        if (e.value != null && e.key.toString().trim().isNotEmpty)
          e.key.toString().toLowerCase().trim(): _truthy(e.value),
    };
    return out.isEmpty ? null : out;
  }

  /// Built-in default (user, 2026-12-12): ON at Karachi › Haji Camp › evening, and ON
  /// everywhere in Jalal Pur Jattan (every camp, every session). Haji Camp morning, Saddar
  /// and every other branch start OFF.
  static bool careDetailsDefaultOn(String branchId, String? camp, String? session) {
    final b = _clean(branchId);
    if (b.replaceAll(RegExp(r'[\s_-]'), '') == 'jalalpurjattan') return true;
    final c = campKey(camp).replaceAll(RegExp(r'[\s_-]'), '');
    final s = (session ?? '').toLowerCase().trim();
    return b == 'karachi' && (c == 'hajicamp' || c == 'haji') && s == 'evening';
  }

  /// What [rule] says for [camp] + [session]: camp@session, camp, @session, all, else the
  /// built-in default.
  static bool careDetailsValue(Map<String, bool>? rule, String branchId, String? camp, String? session) {
    final c = campKey(camp);
    final s = (session ?? '').toLowerCase().trim();
    for (final k in <String>[
      if (s.isNotEmpty && c != allCamps) '$c@$s',
      if (c != allCamps) c,
      if (s.isNotEmpty) '@$s',
      allCamps,
    ]) {
      final v = rule?[k];
      if (v != null) return v;
    }
    return careDetailsDefaultOn(branchId, camp, session);
  }

  /// Whether reception asks the sugar test type and the doctor / dispenser see how-to-give
  /// details of injections and drips, at [camp] in [session] of [branchId].
  static bool careDetailsOn(String branchId, {String? camp, String? session}) {
    final b = _clean(branchId);
    if (!_isRealBranch(b)) return false;
    return careDetailsValue(explicitCareDetails(recordOf(b)), b, camp, session);
  }

  /// Switches care details on / off for one camp + session (camp null = the branch,
  /// session null = every session of that camp). Other places keep their values.
  static Future<void> setCareDetails(String branchId, bool on, {String? camp, String? session}) {
    final current = explicitCareDetails(recordOf(branchId)) ?? const <String, bool>{};
    return setSettings(branchId, {
      DeskSetting.careDetails: <String, bool>{...current, placeKey(camp, session): on},
    });
  }

  /// Camps run together (one set of medicine rules and one show / hide list).
  static const String campsTogether = 'together';

  /// Each camp has its own medicine rules and show / hide list.
  static const String campsSeparate = 'separate';

  /// The camp mode a record states ('together' / 'separate'), or null.
  static String? explicitCampMode(Map? record) {
    final v = (record?[DeskSetting.campMode.field] ?? '').toString().toLowerCase().trim();
    if (v == campsTogether || v == campsSeparate) return v;
    return null;
  }

  /// Whether [record] holds a value of its own for any camp (either medicine rule).
  static bool hasCampValuesIn(Map? record) {
    for (final f in [DeskSetting.stockAddApproval.field, DeskSetting.medicineNames.field]) {
      final rule = campRuleIn(record, f);
      if (rule != null && rule.keys.any((k) => k != allCamps)) return true;
    }
    return false;
  }

  /// How the camps of a branch are run: stated, else 'separate' when a camp already has its
  /// own value (the behaviour before the switch existed), else 'together'.
  static String campModeIn(Map? record) =>
      explicitCampMode(record) ?? (hasCampValuesIn(record) ? campsSeparate : campsTogether);

  static String campModeOf(String branchId) {
    final b = _clean(branchId);
    if (!_isRealBranch(b)) return campsTogether;
    return campModeIn(recordOf(b));
  }

  /// True when each camp of [branchId] has its own medicine rules / show-hide list.
  static bool campsAreSeparate(String branchId) => campModeOf(branchId) == campsSeparate;

  /// Switches how the camps of a branch are run. Rule values are not touched (see the top).
  static Future<void> setCampMode(String branchId, String mode) =>
      setSettings(branchId, {DeskSetting.campMode: mode == campsSeparate ? campsSeparate : campsTogether});

  /// Donation box allowed: the old reader's places and order, then the literal dotted
  /// names an older cloud write left behind.
  static bool? explicitDonationBox(Map? record) {
    if (record == null) return null;
    for (final k in const ['allowDonationBox', 'donationBoxAllowed', 'donationBoxEnabled']) {
      if (record[k] != null) return _truthy(record[k]);
    }
    final s = _mapAt(record, 'sessionsConfig');
    final box = _mapAt(s, 'donationBox');
    if (box?['allowDonationBox'] != null) return _truthy(box!['allowDonationBox']);
    if (s?['allowDonationBox'] != null) return _truthy(s!['allowDonationBox']);
    if (s?['donationBoxAllowed'] != null) return _truthy(s!['donationBoxAllowed']);
    for (final k in const ['sessionsConfig.donationBox.allowDonationBox', 'sessionsConfig.allowDonationBox']) {
      if (record[k] != null) return _truthy(record[k]);
    }
    return null;
  }

  static const Set<String> _foodPolicies = {'disabled', 'office_boy', 'kitchen', 'both'};

  /// Who records food details ('disabled' / 'office_boy' / 'kitchen' / 'both'): the old
  /// reader's first stated value; an unknown value counts as nothing stated.
  static String? explicitFoodDetailsPolicy(Map? record) {
    if (record == null) return null;
    final s = _mapAt(record, 'sessionsConfig');
    final d = _mapAt(s, 'dasterkhwaan');
    final raw = record['dasterkhwaanFoodDetailsPolicy'] ??
        record['foodDetailsPolicy'] ??
        d?['foodDetailsPolicy'] ??
        d?['dasterkhwaanFoodDetailsPolicy'] ??
        s?['foodDetailsPolicy'] ??
        s?['dasterkhwaanFoodDetailsPolicy'] ??
        record['sessionsConfig.dasterkhwaan.foodDetailsPolicy'] ??
        record['sessionsConfig.foodDetailsPolicy'];
    if (raw == null) return null;
    final p = raw.toString().toLowerCase().trim();
    if (p == 'none') return 'disabled';
    return _foodPolicies.contains(p) ? p : null;
  }

  static String? _text(Object? v) {
    if (v == null) return null;
    final t = v.toString();
    return t.isEmpty ? null : t;
  }

  /// Madrassa programme mode ('both' / 'hifz_only' / 'nazra_only'): same places and
  /// order as the old reader (`LocalStorageService.getMadrassaProgramMode`).
  static String? explicitMadrassaMode(Map? record) {
    if (record == null) return null;
    final top = _text(record['madrassaProgramMode']) ?? _text(record['madrassaMode']);
    if (top != null) return top;
    final s = _mapAt(record, 'sessionsConfig');
    if (s != null) {
      final m = _mapAt(s, 'madrassa');
      if (m != null) {
        final v = _text(m['madrassaProgramMode']) ?? _text(m['madrassaMode']);
        if (v != null) return v;
        if (m['isNazraOnly'] == true) return 'nazra_only';
      }
      final v = _text(s['madrassaProgramMode']) ?? _text(s['madrassaMode']);
      if (v != null) return v;
      if (s['isNazraOnly'] == true) return 'nazra_only';
    }
    if (record['isNazraOnly'] == true || record['madrassaNazraOnly'] == true) return 'nazra_only';
    return null;
  }

  static const List<String> _departments = ['dispensary', 'dasterkhwaan', 'madrassa', 'school'];
  static const Set<String> _sessionKeys = {'morning', 'evening', 'night', 'breakfast', 'lunch', 'dinner'};

  /// Plain copy (Hive-safe: maps with text keys, lists, text / numbers / booleans).
  static Object? _plain(Object? v) {
    if (v is Map) return {for (final e in v.entries) e.key.toString(): _plain(e.value)};
    if (v is List) return [for (final x in v) _plain(x)];
    if (v is Timestamp) return v.toDate().toUtc().toIso8601String();
    if (v is DateTime) return v.toUtc().toIso8601String();
    if (v == null || v is String || v is num || v is bool) return v;
    return v.toString();
  }

  /// The session timings a record states: the session maps (morning, evening, night,
  /// breakfast, lunch, dinner) inside `sessionsConfig`, per department and at the top
  /// level, or null when there are none. Rules stored next to them (dual tokens, food
  /// policy …) are not part of it.
  static Map<String, dynamic>? sessionTimingsIn(Map? record) {
    final s = _mapAt(record, 'sessionsConfig');
    if (s == null) return null;
    final out = <String, dynamic>{};
    for (final e in s.entries) {
      final k = e.key.toString();
      if (_sessionKeys.contains(k) && e.value is Map) out[k] = _plain(e.value);
    }
    for (final dept in _departments) {
      final d = _mapAt(s, dept);
      if (d == null) continue;
      final sub = <String, dynamic>{};
      for (final e in d.entries) {
        final k = e.key.toString();
        if (_sessionKeys.contains(k) && e.value is Map) sub[k] = _plain(e.value);
      }
      if (sub.isNotEmpty) out[dept] = sub;
    }
    return out.isEmpty ? null : out;
  }

  /// The value [record] states for [setting], or null.
  static Object? explicitIn(DeskSetting setting, Map? record) {
    switch (setting) {
      case DeskSetting.vitalsToken:
        return explicitVitalsToken(record);
      case DeskSetting.doctorApproval:
        return explicitDoctorApproval(record);
      case DeskSetting.stockAddApproval:
        return explicitStockAddApproval(record);
      case DeskSetting.medicineNames:
        return explicitMedicineNames(record);
      case DeskSetting.dispenserDays:
        return explicitDispenserDays(record);
      case DeskSetting.donationBox:
        return explicitDonationBox(record);
      case DeskSetting.foodDetailsPolicy:
        return explicitFoodDetailsPolicy(record);
      case DeskSetting.madrassaMode:
        return explicitMadrassaMode(record);
      case DeskSetting.sessionTimings:
        return sessionTimingsIn(record);
      case DeskSetting.campMode:
        return explicitCampMode(record);
      case DeskSetting.careDetails:
        return explicitCareDetails(record);
      case DeskSetting.newVisitRule:
      case DeskSetting.injectionVisitRule:
        final v = '${record?[setting.field] ?? ''}'.toLowerCase().trim();
        return exceptionRules.contains(v) ? v : null;
    }
  }

  static const String exceptionAsk = 'ask';
  static const String exceptionAuto = 'auto';
  static const String exceptionOff = 'off';
  static const exceptionRules = {exceptionAsk, exceptionAuto, exceptionOff};

  /// What a branch does with a second visit today / an injection-only visit. Default: the
  /// doctor approves.
  static String exceptionRule(String branchId, DeskSetting setting) =>
      (explicitIn(setting, recordOf(branchId)) as String?) ?? exceptionAsk;

  static Future<void> setExceptionRule(String branchId, DeskSetting setting, String rule) {
    assert(exceptionRules.contains(rule));
    return setSettings(branchId, {setting: rule});
  }

  // ── The rules with their defaults ──────────────────────────────────────────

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

  static String _clean(String branchId) => branchId.toLowerCase().trim();

  static bool _isRealBranch(String b) => b.isNotEmpty && b != 'all' && b != 'global';

  /// Whether the desks of [branchId] may issue a vitals-only token.
  static bool isVitalsTokenAllowed(String branchId) {
    final b = _clean(branchId);
    if (!_isRealBranch(b)) return true;
    return vitalsTokenAllowedIn(recordOf(b));
  }

  /// Whether the doctor desk has the inventory and approves stock requests. Default
  /// (nothing stated): on for Karachi, off elsewhere — as before.
  static bool isDoctorApprovalAllowed(String branchId) {
    final b = _clean(branchId);
    if (!_isRealBranch(b)) return true;
    return explicitDoctorApproval(recordOf(b)) ??
        (b.contains('karachi') || b.contains('haji') || b.contains('saddar') || b.contains('kapaya'));
  }

  /// Gujrat is the one branch where adding stock waits for approval (user, 2026-12-16:
  /// "I asked the approval for adding meds to the Gujrat branch only"). Every other branch
  /// adds straight onto the shelf, unless HQ switches it on in Branches management.
  static bool stockAddApprovalDefault(String branchId) =>
      const {'gujrat', 'grt'}.contains(_clean(branchId));

  /// Whether stock added on the desks of a branch / camp (Update Stock, Add Medicine)
  /// waits for approval: the switch, else [stockAddApprovalDefault].
  static bool isStockAddApprovalNeeded(String branchId, {String? camp}) {
    final b = _clean(branchId);
    if (!_isRealBranch(b)) return false;
    final rec = recordOf(b);
    final c = campModeIn(rec) == campsSeparate ? camp : null;
    return campRuleValue(explicitStockAddApproval(rec), c, fallback: stockAddApprovalDefault(b));
  }

  /// Whether the dispenser of a branch / camp sees medicine NAMES. Default ON (user,
  /// 2026-12-09: "show names by default"): names are hidden only where HQ / the Chairman
  /// switch them off.
  static const bool medicineNamesDefault = true;

  static bool dispenserSeesMedicineNames(String branchId, {String? camp}) {
    final b = _clean(branchId);
    if (!_isRealBranch(b)) return true; // no branch = an HQ view, never a desk
    final rec = recordOf(b);
    final c = campModeIn(rec) == campsSeparate ? camp : null;
    return campRuleValue(explicitMedicineNames(rec), c, fallback: medicineNamesDefault);
  }

  /// Whether the dispenser of a branch / camp may give another number of days (1-3) than
  /// the doctor wrote, with a reason. Default OFF (user, 2026-12-16: it can be misused;
  /// 2026-12-18: "enable or disable from the branches management").
  static bool dispenserPicksDays(String branchId, {String? camp}) {
    final b = _clean(branchId);
    if (!_isRealBranch(b)) return false;
    final rec = recordOf(b);
    final c = campModeIn(rec) == campsSeparate ? camp : null;
    return campRuleValue(explicitDispenserDays(rec), c, fallback: false);
  }

  /// Dispenser days picker on / off (Branches management).
  static Future<void> setDispenserPicksDays(String branchId, bool allowed, {String? camp}) =>
      setCampRule(branchId, DeskSetting.dispenserDays, allowed, camp: camp);

  /// Whether the branch uses donation boxes. Default off.
  static bool isDonationBoxAllowed(String branchId) {
    final b = _clean(branchId);
    if (!_isRealBranch(b)) return false;
    return explicitDonationBox(recordOf(b)) ?? false;
  }

  /// Who records food details. Default 'disabled'.
  static String foodDetailsPolicyOf(String branchId) {
    final b = _clean(branchId);
    if (!_isRealBranch(b)) return 'disabled';
    return explicitFoodDetailsPolicy(recordOf(b)) ?? 'disabled';
  }

  /// The madrassa programme mode. Default 'both'.
  static String madrassaModeOf(String branchId) {
    final b = _clean(branchId);
    if (!_isRealBranch(b)) return 'both';
    return explicitMadrassaMode(recordOf(b)) ?? 'both';
  }

  // ── Local record ───────────────────────────────────────────────────────────

  /// The stored record of a branch, or null. One record per branch, under
  /// `branch:<id>` (see [BranchRecords]; copies an older build left under other keys
  /// are joined in until they are moved).
  static Map? recordOf(String branchId) {
    final b = _clean(branchId);
    if (!_isRealBranch(b)) return null;
    return BranchRecords.get(b);
  }

  /// [record] with the switch set everywhere it is read from. Nothing else changes.
  static Map<String, dynamic> withVitalsToken(Map record, bool allowed, String at) {
    final map = _withValue(record, DeskSetting.vitalsToken, allowed);
    map[DeskSetting.vitalsToken.stamp] = at;
    return map;
  }

  /// [record] with [value] written everywhere [setting] is read from (no time stamp).
  /// Copies that do not exist are not created, except where the old writers created
  /// them; nothing else in the record changes.
  static Map<String, dynamic> _withValue(Map record, DeskSetting setting, Object value) {
    final map = Map<String, dynamic>.from(record);
    Map<String, dynamic>? s = map['sessionsConfig'] is Map ? Map<String, dynamic>.from(map['sessionsConfig'] as Map) : null;
    Map<String, dynamic>? dept(String key) => s?[key] is Map ? Map<String, dynamic>.from(s![key] as Map) : null;
    void setIfPresent(Map m, String k, Object v) {
      if (m.containsKey(k)) m[k] = v;
    }

    switch (setting) {
      case DeskSetting.vitalsToken:
        final allowed = value as bool;
        map[_field] = allowed;
        for (final k in const ['vitalsTokenEnabled', 'sessionsConfig.dispensary.allowVitalsToken', 'sessionsConfig.allowVitalsToken']) {
          setIfPresent(map, k, allowed);
        }
        if (s != null) {
          final d = dept('dispensary');
          if (d != null) {
            d[_field] = allowed;
            setIfPresent(d, 'vitalsTokenEnabled', allowed);
            s['dispensary'] = d;
          }
          s[_field] = allowed;
          setIfPresent(s, 'vitalsTokenEnabled', allowed);
        }
      case DeskSetting.doctorApproval:
        const f = 'allowDoctorInventoryApproval';
        map[f] = value;
        if (s != null) {
          final d = dept('dispensary');
          if (d != null) {
            d[f] = value;
            s['dispensary'] = d;
          }
          s[f] = value;
        }
      case DeskSetting.stockAddApproval:
      case DeskSetting.medicineNames:
      case DeskSetting.dispenserDays:
      case DeskSetting.careDetails:
        // One stored copy (top level): the whole per-camp map.
        map[setting.field] = Map<String, dynamic>.from(_plain(value) as Map);
      case DeskSetting.campMode:
      case DeskSetting.newVisitRule:
      case DeskSetting.injectionVisitRule:
        map[setting.field] = value;
      case DeskSetting.donationBox:
        map['allowDonationBox'] = value;
        map['donationBoxAllowed'] = value;
        map['donationBoxEnabled'] = value;
        for (final k in const ['sessionsConfig.donationBox.allowDonationBox', 'sessionsConfig.allowDonationBox']) {
          setIfPresent(map, k, value);
        }
        if (s != null) {
          final d = dept('donationBox') ?? <String, dynamic>{};
          d['allowDonationBox'] = value;
          s['donationBox'] = d;
          s['allowDonationBox'] = value;
          s['donationBoxAllowed'] = value;
        }
      case DeskSetting.foodDetailsPolicy:
        map['foodDetailsPolicy'] = value;
        map['dasterkhwaanFoodDetailsPolicy'] = value;
        for (final k in const ['sessionsConfig.dasterkhwaan.foodDetailsPolicy', 'sessionsConfig.foodDetailsPolicy']) {
          setIfPresent(map, k, value);
        }
        if (s != null) {
          final d = dept('dasterkhwaan');
          if (d != null) {
            d['foodDetailsPolicy'] = value;
            setIfPresent(d, 'dasterkhwaanFoodDetailsPolicy', value);
            s['dasterkhwaan'] = d;
          }
          s['foodDetailsPolicy'] = value;
          setIfPresent(s, 'dasterkhwaanFoodDetailsPolicy', value);
        }
      case DeskSetting.madrassaMode:
        final nazra = value == 'nazra_only';
        map['madrassaProgramMode'] = value;
        map['madrassaMode'] = value;
        map['isNazraOnly'] = nazra;
        map['madrassaNazraOnly'] = nazra;
        if (s != null) {
          final m = dept('madrassa');
          if (m != null) {
            m['madrassaProgramMode'] = value;
            m['madrassaMode'] = value;
            m['isNazraOnly'] = nazra;
            s['madrassa'] = m;
          }
          s['madrassaProgramMode'] = value;
          s['madrassaMode'] = value;
          s['isNazraOnly'] = nazra;
          setIfPresent(s, 'madrassaNazraOnly', nazra);
        }
      case DeskSetting.sessionTimings:
        // The session maps become exactly [value]; rules stored next to them stay.
        final timings = value as Map;
        s ??= <String, dynamic>{};
        s.removeWhere((k, v) => _sessionKeys.contains(k) && v is Map);
        for (final name in _departments) {
          final d = dept(name);
          if (d == null) continue;
          d.removeWhere((k, v) => _sessionKeys.contains(k) && v is Map);
          s[name] = d;
        }
        for (final e in timings.entries) {
          final k = e.key.toString();
          if (_departments.contains(k) && e.value is Map) {
            final d = dept(k) ?? <String, dynamic>{};
            d.addAll(Map<String, dynamic>.from(_plain(e.value) as Map));
            s[k] = d;
          } else if (_sessionKeys.contains(k) && e.value is Map) {
            s[k] = _plain(e.value);
          }
        }
    }
    if (s != null) map['sessionsConfig'] = s;
    return map;
  }

  /// [record] with every change and its time written.
  static Map<String, dynamic> _withChanges(Map record, Map<DeskSetting, (Object, String)> changes) {
    var map = Map<String, dynamic>.from(record);
    for (final e in changes.entries) {
      map = _withValue(map, e.key, e.value.$1);
      map[e.key.stamp] = e.value.$2;
    }
    return map;
  }

  /// Writes the changes into the branch record (merged, never a stub over a full
  /// record). One record per branch: see [BranchRecords.write].
  static Future<void> _writeLocal(String b, Map<DeskSetting, (Object, String)> changes) async {
    if (!Hive.isBoxOpen(LocalStorageService.branchesBox)) return;
    await BranchRecords.write(b, (current) => _withChanges(current ?? {'id': b}, changes));
    revision.value++;
  }

  /// Saves the facilities editor's fields into the branch record: merged into what is
  /// there (`sessionsConfig` one level deep), so fields the editor does not hold
  /// (donation box, times of other changes …) are kept. Then open screens and, on the
  /// LAN server, the desks are told.
  static Future<void> saveRecordFields(String branchId, Map<String, dynamic> fields) async {
    final b = _clean(branchId);
    if (!_isRealBranch(b) || !Hive.isBoxOpen(LocalStorageService.branchesBox)) return;
    await BranchRecords.write(b, (current) {
      final map = current ?? <String, dynamic>{};
      final oldSessions = map['sessionsConfig'];
      map.addAll(Map<String, dynamic>.from(_plain(fields) as Map));
      if (oldSessions is Map && fields['sessionsConfig'] is Map) {
        map['sessionsConfig'] = {
          ...Map<String, dynamic>.from(oldSessions),
          ...Map<String, dynamic>.from(_plain(fields['sessionsConfig']) as Map),
        };
      }
      map['id'] ??= b;
      return map;
    });
    revision.value++;
    _tellDesks(b);
  }

  static String _now() => DateTime.now().toUtc().toIso8601String();

  static String _stampOf(Map? record, String stamp) {
    final v = record?[stamp];
    if (v is Timestamp) return v.toDate().toUtc().toIso8601String();
    return (v ?? '').toString();
  }

  static bool _same(Object? a, Object? b) => const DeepCollectionEquality().equals(a, b);

  /// What the LAN server sends its desks for [branchId], or null when the branch record
  /// states none of the settings. The dual-token fields keep their old names, so older
  /// desks still read them; the session timings travel as `sessionsConfig`.
  static Map<String, dynamic>? payloadFor(String branchId) {
    final b = _clean(branchId);
    final rec = recordOf(b);
    final data = <String, dynamic>{'branchId': b};
    for (final s in DeskSetting.values) {
      final value = explicitIn(s, rec);
      if (value == null) continue;
      data[s == DeskSetting.sessionTimings ? 'sessionsConfig' : s.field] = value;
      data[s.stamp] = _stampOf(rec, s.stamp);
    }
    if (data.length == 1) return null;
    return {'event_type': changedEvent, 'branchId': b, 'data': data};
  }

  // ── Changes ────────────────────────────────────────────────────────────────

  /// Switches dual tokens on / off for a branch (HQ Manager screen).
  static Future<void> setVitalsTokenAllowed(String branchId, bool allowed) =>
      setSettings(branchId, {DeskSetting.vitalsToken: allowed});

  /// Sets a per-camp rule for [camp] (null = the whole branch); the other camps' values
  /// stay as they are.
  static Future<void> setCampRule(String branchId, DeskSetting setting, bool value, {String? camp}) {
    assert(setting == DeskSetting.stockAddApproval ||
        setting == DeskSetting.medicineNames ||
        setting == DeskSetting.dispenserDays);
    final current = campRuleIn(recordOf(branchId), setting.field) ?? const <String, bool>{};
    return setSettings(branchId, {
      setting: <String, bool>{...current, campKey(camp): value},
    });
  }

  /// New stock needs approval on / off (Branches management).
  static Future<void> setStockAddApprovalNeeded(String branchId, bool needed, {String? camp}) =>
      setCampRule(branchId, DeskSetting.stockAddApproval, needed, camp: camp);

  /// The dispenser sees medicine names on / off (Branches management).
  static Future<void> setDispenserSeesMedicineNames(String branchId, bool allowed, {String? camp}) =>
      setCampRule(branchId, DeskSetting.medicineNames, allowed, camp: camp);

  /// Donation box on / off (Branches management).
  static Future<void> setDonationBoxAllowed(String branchId, bool allowed) =>
      setSettings(branchId, {DeskSetting.donationBox: allowed});

  /// Who records food details: 'disabled' / 'office_boy' / 'kitchen' / 'both'.
  static Future<void> setFoodDetailsPolicy(String branchId, String policy) {
    final p = policy.toLowerCase().trim();
    return setSettings(branchId, {DeskSetting.foodDetailsPolicy: p == 'none' ? 'disabled' : p});
  }

  /// Changes some session maps (e.g. `{'dasterkhwaan': {'lunch': {...}}}`); the rest of
  /// the branch's timings stay as they are.
  static Future<void> setSessionTimings(String branchId, Map<String, dynamic> timings) =>
      setSettings(branchId, {DeskSetting.sessionTimings: timings});

  /// Changes one or more settings of a branch: dated now, written to every stored copy,
  /// passed to the desks (on the LAN server) and to the cloud (queued when it does not
  /// answer within 6 s).
  static Future<void> setSettings(String branchId, Map<DeskSetting, Object> values) async {
    final b = _clean(branchId);
    if (!_isRealBranch(b) || values.isEmpty) return;
    final at = _now();
    final changes = <DeskSetting, (Object, String)>{};
    for (final e in values.entries) {
      var value = e.value;
      if (e.key == DeskSetting.sessionTimings) {
        value = _mergeTimings(sessionTimingsIn(recordOf(b)) ?? const {}, value as Map);
      }
      changes[e.key] = (value, at);
    }
    await _writeLocal(b, changes);
    _tellDesks(b, madeHere: true);
    if (offlineForTests) return;

    final data = <String, dynamic>{};
    for (final e in changes.entries) {
      _deepMerge(data, _cloudFields(e.key, e.value.$1));
      data[e.key.stamp] = at;
    }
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
      } catch (e, st) { logQuiet(e, st, 'branch_desk_settings#1'); }
    }
  }

  static Map<String, dynamic> _mergeTimings(Map local, Map change) {
    final out = Map<String, dynamic>.from(_plain(local) as Map);
    for (final e in change.entries) {
      final k = e.key.toString();
      if (_departments.contains(k) && e.value is Map) {
        out[k] = {
          if (out[k] is Map) ...Map<String, dynamic>.from(out[k] as Map),
          ...Map<String, dynamic>.from(_plain(e.value) as Map),
        };
      } else if (_sessionKeys.contains(k) && e.value is Map) {
        out[k] = _plain(e.value);
      }
    }
    return out;
  }

  static void _deepMerge(Map<String, dynamic> into, Map<String, dynamic> from) {
    for (final e in from.entries) {
      final cur = into[e.key];
      if (cur is Map<String, dynamic> && e.value is Map<String, dynamic>) {
        _deepMerge(cur, e.value as Map<String, dynamic>);
      } else {
        into[e.key] = e.value;
      }
    }
  }

  /// The cloud fields of a setting (nested maps; merged into `branches/<id>`).
  static Map<String, dynamic> _cloudFields(DeskSetting setting, Object value) {
    switch (setting) {
      case DeskSetting.vitalsToken:
        return {
          _field: value,
          'sessionsConfig': {
            _field: value,
            'dispensary': {_field: value},
          },
        };
      case DeskSetting.doctorApproval:
        const f = 'allowDoctorInventoryApproval';
        return {
          f: value,
          'sessionsConfig': {
            f: value,
            'dispensary': {f: value},
          },
        };
      case DeskSetting.stockAddApproval:
      case DeskSetting.medicineNames:
      case DeskSetting.dispenserDays:
      case DeskSetting.careDetails:
        return {setting.field: Map<String, dynamic>.from(_plain(value) as Map)};
      case DeskSetting.donationBox:
        return {
          'allowDonationBox': value,
          'donationBoxAllowed': value,
          'donationBoxEnabled': value,
          'sessionsConfig': {
            'allowDonationBox': value,
            'donationBoxAllowed': value,
            'donationBox': {'allowDonationBox': value},
          },
        };
      case DeskSetting.foodDetailsPolicy:
        return {
          'foodDetailsPolicy': value,
          'dasterkhwaanFoodDetailsPolicy': value,
          'sessionsConfig': {
            'foodDetailsPolicy': value,
            'dasterkhwaanFoodDetailsPolicy': value,
            'dasterkhwaan': {'foodDetailsPolicy': value, 'dasterkhwaanFoodDetailsPolicy': value},
          },
        };
      case DeskSetting.madrassaMode:
        final nazra = value == 'nazra_only';
        return {
          'madrassaProgramMode': value,
          'madrassaMode': value,
          'isNazraOnly': nazra,
          'madrassaNazraOnly': nazra,
          'sessionsConfig': {
            'madrassaProgramMode': value,
            'madrassaMode': value,
            'isNazraOnly': nazra,
            'madrassaNazraOnly': nazra,
            'madrassa': {'madrassaProgramMode': value, 'madrassaMode': value, 'isNazraOnly': nazra},
          },
        };
      case DeskSetting.sessionTimings:
        return {'sessionsConfig': Map<String, dynamic>.from(_plain(value) as Map)};
      case DeskSetting.campMode:
      case DeskSetting.newVisitRule:
      case DeskSetting.injectionVisitRule:
        return {setting.field: value};
    }
  }

  /// Takes values from the cloud document or from the LAN server, each setting on its
  /// own (newest wins). Returns true when any value on this PC changed.
  static Future<bool> applyRemote(String branchId, Map incoming, {bool fromCloud = false, bool relay = false}) async {
    final b = _clean(branchId);
    if (!_isRealBranch(b)) return false;
    final local = recordOf(b);
    final changes = <DeskSetting, (Object, String)>{};
    for (final s in DeskSetting.values) {
      final value = explicitIn(s, incoming);
      if (value == null) continue;
      final incomingAt = _stampOf(incoming, s.stamp);
      final localValue = explicitIn(s, local);
      final localAt = _stampOf(local, s.stamp);
      if (localValue != null && !incomingWins(localAt: localAt, incomingAt: incomingAt)) continue;
      if (_same(localValue, value) && localAt == incomingAt) continue;
      changes[s] = (value, incomingAt);
    }
    if (changes.isEmpty) return false;
    await _writeLocal(b, changes);
    if (fromCloud || relay) _tellDesks(b);
    return true;
  }

  /// A change sent UP by a desk of this LAN server: applied here (newest wins) and passed on
  /// to every desk. Returns whether anything changed.
  static Future<bool> handleFromDesk(Map message) async {
    final d = message['data'];
    final data = d is Map ? d : message;
    final b = (data['branchId'] ?? message['branchId'] ?? '').toString();
    if (b.isEmpty) return false;
    return applyRemote(b, data, relay: true);
  }

  // ── Whole records from the cloud ───────────────────────────────────────────

  /// Marks a record that holds only a branch's id and name (written when this PC knew
  /// nothing else about the branch). It is not the full record; a full cloud merge
  /// ([mergeCloudRecord]) takes the mark off.
  static const String stubMark = 'isStub';

  static bool isStub(Map? record) => record != null && record[stubMark] == true;

  /// [from] laid over [into]: maps are joined at every level (keys only [into] has stay),
  /// anything else is replaced.
  static Map<String, dynamic> _overlay(Map into, Map from) {
    final out = <String, dynamic>{for (final e in into.entries) e.key.toString(): e.value};
    for (final e in from.entries) {
      final k = e.key.toString();
      final cur = out[k];
      out[k] = (cur is Map && e.value is Map) ? _overlay(cur, e.value as Map) : e.value;
    }
    return out;
  }

  /// The record this PC should hold after reading the cloud document of a branch.
  ///   • cloud fields fill in / update the local record;
  ///   • fields only this PC has are kept (at every level of nested maps);
  ///   • each desk setting is decided on its own by [incomingWins]: the newest dated
  ///     change wins, and a cloud value with no date never beats a dated local one.
  /// Never a replacement: [local] may be null (nothing stored yet).
  static Map<String, dynamic> mergedWithCloud(Map? local, Map cloud, String branchId) {
    final b = _clean(branchId);
    final base = local == null ? <String, dynamic>{} : Map<String, dynamic>.from(_plain(local) as Map);
    final incoming = Map<String, dynamic>.from(_plain(cloud) as Map);
    var out = _overlay(base, incoming);
    for (final s in DeskSetting.values) {
      final cloudValue = explicitIn(s, incoming);
      final localValue = explicitIn(s, base);
      final cloudAt = _stampOf(incoming, s.stamp);
      final localAt = _stampOf(base, s.stamp);
      final cloudWins = cloudValue != null &&
          (localValue == null || incomingWins(localAt: localAt, incomingAt: cloudAt));
      final value = cloudWins ? cloudValue : localValue;
      final at = cloudWins ? cloudAt : localAt;
      if (value == null) continue;
      // Written everywhere the setting is read from, so no older copy of it is left.
      out = _withValue(out, s, value);
      if (at.isEmpty) {
        out.remove(s.stamp);
      } else {
        out[s.stamp] = at;
      }
    }
    out['id'] ??= b;
    out.remove(stubMark);
    return out;
  }

  /// Takes the whole cloud document of a branch (Branches management › Refresh, any
  /// download of branch records): merged by [mergedWithCloud] into the one stored record
  /// (`branch:<id>`; copies an older build left under `<id>` / `branch_<id>` are joined
  /// in and moved away, see [BranchRecords]). A record that already equals the result is
  /// not written again. Returns true when something on this PC changed.
  static Future<bool> mergeCloudRecord(String branchId, Map cloud) async {
    final b = _clean(branchId);
    if (!_isRealBranch(b) || !Hive.isBoxOpen(LocalStorageService.branchesBox)) return false;
    final res = await BranchRecords.write(
      b,
      (current) => mergedWithCloud(current, {'id': branchId.trim(), ...cloud}, b),
    );
    if (!res.changed) return false;
    final local = res.before;
    final merged = res.after;
    var settingsChanged = false;
    for (final s in DeskSetting.values) {
      if (!_same(explicitIn(s, local), explicitIn(s, merged)) || _stampOf(local, s.stamp) != _stampOf(merged, s.stamp)) {
        settingsChanged = true;
        break;
      }
    }
    if (settingsChanged) {
      revision.value++;
      _tellDesks(b);
    }
    return true;
  }

  /// Notes that a branch exists (id and name only), e.g. a branch list read when this PC
  /// held no branches. A record already stored under any key is kept whole — only its
  /// name is brought up to date; otherwise a record marked [stubMark] is created.
  static Future<void> rememberBranchName(String branchId, String name) async {
    final b = _clean(branchId);
    if (!_isRealBranch(b) || !Hive.isBoxOpen(LocalStorageService.branchesBox)) return;
    await BranchRecords.write(b, (current) {
      if (current == null) return {'id': branchId.trim(), 'name': name, stubMark: true};
      if (name.trim().isEmpty || (current['name'] ?? '').toString() == name) return current;
      return {...current, 'name': name};
    });
  }

  static void _tellDesks(String b, {bool madeHere = false}) {
    final send = serverBroadcast;
    try {
      final p = payloadFor(b);
      if (p == null) return;
      if (send != null) {
        send(p);
      } else if (madeHere && !offlineForTests) {
        // A LAN desk PC: send the change up to its server (no-op when not linked).
        RealtimeManager().sendMessage(p);
      }
    } catch (e, st) { logQuiet(e, st, 'branch_desk_settings#2'); }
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
      }, onError: (Object e) {
        debugPrint('[BranchDeskSettings] cloud listener: $e');
        // Start again later (daily limit, network): a dead listener left the desks on
        // old settings until the app was restarted.
        _cloudSubs.remove(b)?.cancel();
        Timer(const Duration(minutes: 3), () => follow(b));
      });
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
