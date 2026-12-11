// lib/services/stock/proforma_branch_access.dart
//
// Which master-proforma medicines each branch sees (user, 2026-12-02).
// Plan: docs/PROFORMA_BRANCH_ACCESS_PLAN_2026-12-02.md
//
// Three kinds of record, each one entry with its own time (`at`); the newest copy wins,
// entry by entry, so two managers changing different medicines never undo each other:
//   • cell     branch × barcode → hidden true/false (no record = visible, as before)
//   • item     a medicine added from the wizard (merged into the master catalogue box)
//   • request  a branch asking HQ to show a hidden medicine (pending / approved / rejected)
//
// Travel: saved in Hive at once, sent over the LAN (instant inside a branch), and merged
// into ONE cloud document `app_config/proforma_branch_access` (other branches). PCs that
// talk to Firestore listen to that document; the LAN server passes what it hears to its
// desks. Hiding never touches stock, movements, prescriptions or history: screens only
// leave the medicine out of their lists.

import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';

import '../../realtime/realtime_manager.dart';
import '../branch_desk_settings.dart';
import '../branch_directory.dart';
import '../cloud/cloud_db.dart';
import '../cloud/lan_firestore_gate.dart';
import '../local_storage_service.dart';
import '../master_proforma_service.dart';
import 'stock_ledger.dart';
import 'stock_pool.dart';

/// What the add-medicine wizard asks for.
class ProformaNewMedicine {
  ProformaNewMedicine({
    required this.name,
    required this.kind,
    required this.form,
    required this.doses,
    this.price = 0,
    this.packBarcode = '',
  });

  /// Generic name / formula ("Ceftriaxone").
  final String name;

  /// One of [ProformaBranchAccess.kinds].
  final String kind;

  /// Proforma `type` (Tablet, Capsule, Syrup, Injection, Infusion, …).
  final String form;

  /// Each dose becomes its own proforma row with its own barcode ("250 mg", "1 g").
  final List<String> doses;
  final double price;
  final String packBarcode;
}

class ProformaBranchAccess {
  ProformaBranchAccess._();

  static const String boxName = 'proforma_branch_access';
  static const String cloudPath = 'app_config/proforma_branch_access';

  /// LAN event: carries changed entries (or the whole state from the server).
  static const String changedEvent = 'proforma_access_changed';

  /// Kinds the wizard offers (user: "is it a consumable or injectable …").
  static const List<String> kinds = [
    'Oral medicine',
    'Injectable',
    'Infusion',
    'Nebulization material',
    'Dressing / other consumable',
  ];

  /// Forms per kind; the form is saved as the proforma `type`.
  static const Map<String, List<String>> formsByKind = {
    'Oral medicine': ['Tablet', 'Capsule', 'Syrup', 'Suspension', 'Drops', 'Sachet'],
    'Injectable': ['Injection'],
    'Infusion': ['Infusion'],
    'Nebulization material': ['Nebulization'],
    'Dressing / other consumable': ['Dressing Item', 'Consumables', 'Cream', 'Ointment', 'Inhaler', 'Others'],
  };

  static const List<String> doseUnits = ['mg', 'g', 'mcg', 'ml', 'cc', 'IU', '%', 'unit'];

  /// Tests: no LAN, no cloud (temp-dir Hive only).
  @visibleForTesting
  static bool offlineForTests = false;

  /// Bumped on every change, so open screens can refresh.
  static final ValueNotifier<int> revision = ValueNotifier<int>(0);

  /// The LAN server sets these (server.dart), like StockSync does.
  static void Function(Map<String, dynamic> payload)? serverBroadcast;

  static final Map<String, Map<String, dynamic>> _cells = {};
  static final Map<String, Map<String, dynamic>> _items = {};
  static final Map<String, Map<String, dynamic>> _requests = {};
  static final Set<String> _hidden = {}; // '<branch>|<barcode>'
  static bool _loaded = false;
  static StreamSubscription? _cloudSub;
  static Timer? _flushTimer;
  static bool _flushing = false;

  // ── Start ──────────────────────────────────────────────────────────────────

  static Future<Box> _box() async {
    if (Hive.isBoxOpen(boxName)) return Hive.box(boxName);
    return Hive.openBox(boxName);
  }

  /// Opens the local copy, follows the cloud document and retries unsent changes.
  static bool _followsCampMode = false;

  static Future<void> init() async {
    // A branch's camp mode (together / separate) decides which list counts: lists that
    // watch [revision] redraw when it changes, also when it came over the LAN.
    if (!_followsCampMode) {
      _followsCampMode = true;
      BranchDeskSettings.revision.addListener(() {
        if (_campScoped.isNotEmpty) revision.value++;
      });
    }
    try {
      await _box();
      _load();
      await _copyItemsIntoCatalogue();
    } catch (e) {
      debugPrint('[ProformaAccess] init failed: $e');
      return;
    }
    if (offlineForTests) return;
    _flushTimer ??= Timer.periodic(const Duration(seconds: 60), (_) => unawaited(flush()));
    _startCloudListener();
    unawaited(flush());
  }

  static void _startCloudListener() {
    if (_cloudSub != null || offlineForTests) return;
    try {
      // On a LAN desk the SDK is offline (LanFirestoreGate): this answers from the cache only
      // and the desk gets the document from its LAN server instead.
      _cloudSub = CloudDb.instance.doc(cloudPath).sdkRef.snapshots().listen((snap) {
        final data = snap.data();
        if (data != null) unawaited(applyRemote(_fromCloud(data), fromCloud: true));
      }, onError: (Object e) => debugPrint('[ProformaAccess] cloud listener: $e'));
    } catch (e) {
      debugPrint('[ProformaAccess] cloud listener not started: $e');
    }
  }

  /// For tests: forget the in-memory copy.
  @visibleForTesting
  static void resetForTest() {
    _cells.clear();
    _items.clear();
    _requests.clear();
    _hidden.clear();
    _campScoped.clear();
    _loaded = false;
    _cloudSub?.cancel();
    _cloudSub = null;
    _flushTimer?.cancel();
    _flushTimer = null;
  }

  static void _load() {
    if (!Hive.isBoxOpen(boxName)) return;
    final box = Hive.box(boxName);
    _cells.clear();
    _items.clear();
    _requests.clear();
    for (final k in box.keys) {
      final key = k.toString();
      final v = box.get(k);
      if (v is! Map) continue;
      final m = _plain(v);
      if (key.startsWith('c|')) {
        _cells[key.substring(2)] = m;
      } else if (key.startsWith('i|')) {
        _items[key.substring(2)] = m;
      } else if (key.startsWith('r|')) {
        _requests[key.substring(2)] = m;
      }
    }
    _rebuildHidden();
    _loaded = true;
  }

  static void _ensureLoaded() {
    if (!_loaded && Hive.isBoxOpen(boxName)) _load();
  }

  static void _rebuildHidden() {
    _hidden
      ..clear()
      ..addAll(_cells.entries.where((e) => e.value['hidden'] == true).map((e) => e.key));
    _campScoped
      ..clear()
      ..addAll(_cells.keys.where((k) => k.split('|').first.contains(campSep)).map((k) => k.split(campSep).first));
  }

  /// Branches that hold a show / hide switch of their own for any camp.
  static final Set<String> _campScoped = {};

  // ── Keys and helpers ───────────────────────────────────────────────────────

  /// Joins a branch and one of its camps into a place key: 'karachi@haji_camp'
  /// (2026-12-11: camps run separately have their own show / hide list). Older builds
  /// never read such keys, so they keep following the branch's own list.
  static const String campSep = '@';

  /// Canonical branch id ('Gujrat' → 'gujrat', camps → their branch), or null. A place key
  /// ('karachi@haji_camp') gives its branch.
  static String? branchKey(String? branch) {
    final raw = (branch ?? '').trim();
    final i = raw.indexOf(campSep);
    return BranchDirectory.canonical(i >= 0 ? raw.substring(0, i) : raw);
  }

  /// The place key of [branch] (+ [camp], or a camp already inside [branch]): 'gujrat' or
  /// 'karachi@haji_camp'. null when there is no branch.
  static String? placeKey(String? branch, {String? camp}) {
    final raw = (branch ?? '').trim();
    final i = raw.indexOf(campSep);
    final b = branchKey(raw);
    if (b == null) return null;
    final c = StockPool.normalizeCamp(camp ?? (i >= 0 ? raw.substring(i + 1) : null));
    return c == null ? b : '$b$campSep$c';
  }

  /// The camp of a place key, or null.
  static String? campOfPlace(String? place) {
    final raw = (place ?? '').trim();
    final i = raw.indexOf(campSep);
    return i < 0 ? null : StockPool.normalizeCamp(raw.substring(i + 1));
  }

  /// The place whose list counts for [branch] / [camp] right now: the camp's own place only
  /// while that branch's camps are run separately (BranchDeskSettings camp mode).
  static String? _readPlace(String? branch, String? camp) {
    final p = placeKey(branch, camp: camp);
    if (p == null || !p.contains(campSep)) return p;
    final b = p.split(campSep).first;
    if (!_campScoped.contains(b)) return b; // no camp switch anywhere: the branch list
    return BranchDeskSettings.campsAreSeparate(b) ? p : b;
  }

  /// Hidden or not at [place] for [code]: a camp's own switch wins, else the branch's.
  static bool _hiddenAt(String place, String code) {
    final own = _cells[_cellKey(place, code)];
    if (own != null) return own['hidden'] == true;
    if (place.contains(campSep)) return _hiddenAt(place.split(campSep).first, code);
    return _hiddenByDefault(place, code);
  }

  /// A built-in item meant for other branches only (`onlyBranches` in the master list,
  /// 2026-12-11: Karachi's additions) is hidden in [branch] until a Show switch says otherwise.
  static bool _hiddenByDefault(String branch, String code) {
    final only = MasterProformaService.defaultOnlyBranches()[code];
    return only != null && !only.contains(branch);
  }

  /// True when [barcode] is hidden in [branch] only because the master list keeps it for
  /// other branches (no switch was ever changed there).
  static bool hiddenByDefault(String? branch, String? barcode) {
    final b = branchKey(branch);
    final code = MasterProformaService.normalizeProformaBarcode(barcode ?? '');
    if (b == null || code == null || _cells[_cellKey(b, code)] != null) return false;
    return _hiddenByDefault(b, code);
  }

  static bool _nothingHidden() => _hidden.isEmpty && MasterProformaService.defaultOnlyBranches().isEmpty;

  static String _cellKey(String branch, String barcode) => '$branch|$barcode';

  static String _now() => DateTime.now().toUtc().toIso8601String();

  static Map<String, dynamic> _plain(Map v) {
    final out = <String, dynamic>{};
    v.forEach((k, val) {
      if (val is Map) {
        out[k.toString()] = _plain(val);
      } else if (val is List) {
        out[k.toString()] = [for (final e in val) e is Map ? _plain(e) : e];
      } else if (val is Timestamp) {
        out[k.toString()] = val.toDate().toUtc().toIso8601String();
      } else {
        out[k.toString()] = val;
      }
    });
    return out;
  }

  static bool _newer(Map<String, dynamic>? incoming, Map<String, dynamic>? current) {
    if (incoming == null) return false;
    if (current == null) return true;
    final a = (incoming['at'] ?? '').toString();
    final b = (current['at'] ?? '').toString();
    return a.compareTo(b) > 0;
  }

  /// The 3-digit proforma barcode of a catalogue row or a stock record, or null.
  static String? barcodeOf(Map item) {
    final direct = MasterProformaService.normalizeProformaBarcode((item['barcode'] ?? item['rollNo'] ?? '').toString());
    if (direct != null) return direct;
    // Exact matches only (2026-12-04): a loose name match (alignStockItemWithProforma) could
    // give a look-alike the hidden medicine's barcode, so hiding one hid the other too.
    if (item['isCustom'] == true || item['custom'] == true) return null;
    try {
      final probe = Map<String, dynamic>.from(item);
      if (MasterProformaService.alignStockItemByCode(probe)) {
        return MasterProformaService.normalizeProformaBarcode((probe['barcode'] ?? probe['rollNo'] ?? '').toString());
      }
      final name = (item['formula'] ?? item['name'] ?? '').toString();
      final form = (item['type'] ?? item['dosageForm'] ?? '').toString();
      final dose = (item['dose'] ?? item['strength'] ?? '').toString();
      if (name.trim().isEmpty || form.trim().isEmpty || dose.trim().isEmpty) return null;
      final m = MasterProformaService.findExactNameDoseTypeMatch(name, form, dose);
      if (m == null) return null;
      final mDose = (m['dose'] ?? '').toString().toLowerCase().replaceAll(RegExp(r'\s+'), '');
      if (mDose != dose.toLowerCase().replaceAll(RegExp(r'\s+'), '')) return null;
      return MasterProformaService.normalizeProformaBarcode((m['barcode'] ?? m['rollNo'] ?? '').toString());
    } catch (_) {
      return null;
    }
  }

  // ── Reads (synchronous, used while building lists) ─────────────────────────

  /// True when HQ hid medicine [barcode] for [branch] (and [camp], or a place key
  /// 'karachi@haji_camp'). A camp's own switch counts only while that branch's camps are run
  /// separately. Unknown branch or barcode = visible.
  static bool isHidden(String? branch, String? barcode, {String? camp}) {
    _ensureLoaded();
    if (_nothingHidden()) return false;
    final place = _readPlace(branch, camp);
    final code = MasterProformaService.normalizeProformaBarcode(barcode ?? '');
    if (place == null || code == null) return false;
    return _hiddenAt(place, code);
  }

  /// True when [item] (catalogue row or stock record) is hidden for [branch] / [camp].
  static bool isItemHidden(String? branch, Map item, {String? camp}) {
    _ensureLoaded();
    if (_nothingHidden()) return false;
    return isHidden(branch, barcodeOf(item), camp: camp);
  }

  /// [all] without the medicines hidden for [branch] / [camp].
  static List<Map<String, dynamic>> visibleItems(List<Map<String, dynamic>> all, String? branch, {String? camp}) {
    _ensureLoaded();
    if (_nothingHidden() || branchKey(branch) == null) return all;
    return [for (final m in all) if (!isItemHidden(branch, m, camp: camp)) m];
  }

  /// Only the medicines hidden for [branch] / [camp] (for "Request from HQ").
  static List<Map<String, dynamic>> hiddenItems(List<Map<String, dynamic>> all, String? branch, {String? camp}) {
    _ensureLoaded();
    if (_nothingHidden() || branchKey(branch) == null) return const [];
    return [for (final m in all) if (isItemHidden(branch, m, camp: camp)) m];
  }

  /// Barcodes hidden for [branch] / [camp] (same rule as [isHidden]).
  static Set<String> hiddenBarcodes(String? branch, {String? camp}) => _hiddenBarcodesAt(_readPlace(branch, camp));

  /// What [camp] of [branch] would hide if its camps were run separately (its own switches
  /// over the branch list), whatever the camps are set to now. Used to show what changes
  /// before the camp mode is switched.
  static Set<String> hiddenBarcodesIfSeparate(String branch, String camp) =>
      _hiddenBarcodesAt(placeKey(branch, camp: camp));

  static Set<String> _hiddenBarcodesAt(String? place) {
    _ensureLoaded();
    if (place == null) return const {};
    final b = place.split(campSep).first;
    final out = {for (final k in _hidden) if (k.startsWith('$b|')) k.substring(b.length + 1)};
    for (final code in MasterProformaService.defaultOnlyBranches().keys) {
      if (_cells[_cellKey(b, code)] == null && _hiddenByDefault(b, code)) out.add(code);
    }
    if (place.contains(campSep)) {
      for (final e in _cells.entries) {
        if (!e.key.startsWith('$place|')) continue;
        final code = e.key.substring(place.length + 1);
        if (e.value['hidden'] == true) {
          out.add(code);
        } else {
          out.remove(code);
        }
      }
    }
    return out;
  }

  /// Barcodes a camp place shows or hides differently from its branch (its own switches).
  static int ownSwitchCount(String place) {
    _ensureLoaded();
    return _cells.keys.where((k) => k.startsWith('$place|')).length;
  }

  /// The record behind one switch (who changed it and when), or null when never changed.
  /// [branch] may be a place key ('karachi@haji_camp').
  static Map<String, dynamic>? cell(String branch, String barcode) {
    _ensureLoaded();
    final p = placeKey(branch);
    final code = MasterProformaService.normalizeProformaBarcode(barcode);
    if (p == null || code == null) return null;
    return _cells[_cellKey(p, code)];
  }

  /// Medicines added from the wizard, newest first.
  static List<Map<String, dynamic>> addedItems() {
    _ensureLoaded();
    final out = _items.values.map((e) => Map<String, dynamic>.from(e)).toList()
      ..sort((a, b) => (b['addedAt'] ?? '').toString().compareTo((a['addedAt'] ?? '').toString()));
    return out;
  }

  /// Requests, newest first; [branch] limits to one branch.
  static List<Map<String, dynamic>> requests({String? branch, String? status}) {
    _ensureLoaded();
    final b = branch == null ? null : branchKey(branch);
    final out = _requests.values
        .where((r) => b == null || r['branch'] == b)
        .where((r) => status == null || r['status'] == status)
        .map((e) => Map<String, dynamic>.from(e))
        .toList()
      ..sort((x, y) => (y['requestedAt'] ?? '').toString().compareTo((x['requestedAt'] ?? '').toString()));
    return out;
  }

  /// Every change to switches, newest first (from each switch's own history).
  static List<Map<String, dynamic>> changeLog({String? branch}) {
    _ensureLoaded();
    final b = branch == null ? null : branchKey(branch);
    final out = <Map<String, dynamic>>[];
    for (final c in _cells.values) {
      if (b != null && c['branch'] != b) continue;
      for (final h in (c['history'] as List? ?? const [])) {
        if (h is Map) out.add({'branch': c['branch'], if (c['camp'] != null) 'camp': c['camp'], 'barcode': c['barcode'], ..._plain(h)});
      }
    }
    for (final r in _requests.values) {
      if (b != null && r['branch'] != b) continue;
      out.add({
        'branch': r['branch'],
        'barcode': r['barcode'],
        'at': r['requestedAt'],
        'by': r['requestedBy'],
        'action': 'requested',
        'note': r['note'],
      });
      if (r['status'] != 'pending') {
        out.add({
          'branch': r['branch'],
          'barcode': r['barcode'],
          'at': r['decidedAt'],
          'by': r['decidedBy'],
          'action': r['status'] == 'approved' ? 'request approved' : 'request rejected',
          'note': r['decisionNote'],
        });
      }
    }
    for (final i in _items.values) {
      out.add({'branch': '', 'barcode': i['barcode'], 'at': i['addedAt'], 'by': i['addedBy'], 'action': 'added to proforma'});
    }
    out.sort((x, y) => (y['at'] ?? '').toString().compareTo((x['at'] ?? '').toString()));
    return out;
  }

  // ── Roles ──────────────────────────────────────────────────────────────────

  static String _role(String? role) {
    var r = (role ?? '').toLowerCase().replaceAll('_', ' ').trim();
    if (r.isEmpty) {
      try {
        r = LocalStorageService.getActiveUserRole().toLowerCase().replaceAll('_', ' ').trim();
      } catch (_) {}
    }
    return r;
  }

  /// HQ Manager and above, plus branch managers and supervisors (user, 2026-12-02).
  /// Never a desk role (doctor, dispenser, receptionist, hybrid).
  static bool canManage(String? role) {
    final r = _role(role);
    if (r.isEmpty) return false;
    if (r == 'server') return true;
    if (r.contains('doctor') || r.contains('dispens') || r.contains('reception') || r.contains('hybrid')) return false;
    if (r.contains('+')) return false; // rec+dis, doc+rec …
    const words = ['admin', 'hq', 'headquarter', 'chairman', 'ceo', 'director', 'president', 'manager', 'supervisor'];
    return words.any(r.contains);
  }

  /// May change every branch (HQ level). Branch managers and supervisors only change their own.
  static bool isHqLevel(String? role) {
    final r = _role(role);
    if (!canManage(r)) return false;
    return !(r.contains('branch') || r.contains('supervisor'));
  }

  /// Whether [role] working in [userBranch] may change [branch].
  static bool canChangeBranch(String? role, String? userBranch, String branch) {
    if (!canManage(role)) return false;
    if (isHqLevel(role)) return true;
    final own = branchKey(userBranch);
    return own != null && own == branchKey(branch);
  }

  // ── Writes ─────────────────────────────────────────────────────────────────

  /// Shows or hides [barcodes] for [branch] (a place key 'karachi@haji_camp', or [camp],
  /// sets that camp's own switch). Nothing about stock changes.
  static Future<int> setHidden({
    required String branch,
    required Iterable<String> barcodes,
    required bool hidden,
    required String by,
    String reason = '',
    String? camp,
  }) async {
    _ensureLoaded();
    final place = placeKey(branch, camp: camp);
    if (place == null) throw ArgumentError('Not a branch: $branch');
    final b = place.split(campSep).first;
    final campOfThis = campOfPlace(place);
    final now = _now();
    final changed = <String, Map<String, dynamic>>{};
    for (final raw in barcodes) {
      final code = MasterProformaService.normalizeProformaBarcode(raw);
      if (code == null) continue;
      final key = _cellKey(place, code);
      final old = _cells[key];
      if ((old?['hidden'] == true) == hidden && old != null) continue;
      // "Show" with no record of its own: nothing to record when the place already shows it
      // (a branch; or a camp whose branch shows it). A camp's first "hide" is always kept,
      // so it stays hidden there even if the branch shows it again later.
      if (old == null && !hidden && !_hiddenAt(place, code)) continue;
      final history = [
        ...((old?['history'] as List?) ?? const []).whereType<Map>().map(_plain),
        {'hidden': hidden, 'at': now, 'by': by, 'action': hidden ? 'hidden' : 'shown', if (reason.isNotEmpty) 'note': reason},
      ];
      changed['c|$key'] = {
        'branch': b,
        if (campOfThis != null) 'camp': campOfThis,
        'barcode': code,
        'hidden': hidden,
        'at': now,
        'by': by,
        if (reason.isNotEmpty) 'reason': reason,
        'history': history.length > 20 ? history.sublist(history.length - 20) : history,
      };
    }
    if (changed.isEmpty) return 0;
    await _writeLocal(changed, markPending: true);
    _share(changed);
    for (final e in changed.values) {
      unawaited(_audit('${hidden ? 'hide' : 'show'}_proforma_medicine', e, by));
    }
    return changed.length;
  }

  /// Barcodes of every master-proforma medicine of [type] (e.g. all infusions).
  static List<String> barcodesOfType(String type, {List<Map<String, dynamic>>? catalogue}) {
    final t = type.trim().toLowerCase();
    final out = <String>{};
    for (final m in catalogue ?? MasterProformaService.getAllProformaItems()) {
      if ((m['type'] ?? '').toString().trim().toLowerCase() != t) continue;
      final code = barcodeOf(m);
      if (code != null) out.add(code);
    }
    return out.toList()..sort();
  }

  /// Shows or hides a whole type (e.g. all infusions) in each of [branches] at once
  /// (user, 2026-12-05). Same records as single switches, so one medicine can still be
  /// shown again afterwards. Returns the number of switches changed.
  static Future<int> setHiddenForType({
    required Iterable<String> branches,
    required String type,
    required bool hidden,
    required String by,
    String reason = '',
    List<Map<String, dynamic>>? catalogue,
  }) async {
    final codes = barcodesOfType(type, catalogue: catalogue);
    if (codes.isEmpty) return 0;
    var n = 0;
    for (final b in branches) {
      n += await setHidden(
        branch: b,
        barcodes: codes,
        hidden: hidden,
        by: by,
        reason: reason.isNotEmpty ? reason : '${hidden ? 'Hid' : 'Showed'} all ${type.trim()}',
      );
    }
    return n;
  }

  /// Adds a new medicine (one row per dose) to the master proforma. [visibleIn] = branches
  /// that see it; every other known branch gets it hidden. Returns the new rows.
  static Future<List<Map<String, dynamic>>> addMedicine(
    ProformaNewMedicine spec, {
    required Set<String> visibleIn,
    required String by,
  }) async {
    _ensureLoaded();
    final name = spec.name.trim();
    if (name.isEmpty) throw ArgumentError('Name is required');
    final doses = spec.doses.map((d) => d.trim()).where((d) => d.isNotEmpty).toList();
    if (doses.isEmpty) doses.add('Standard');
    await _refreshFromCloud(); // newest barcodes from other PCs before numbering

    final now = _now();
    final rows = <Map<String, dynamic>>[];
    final changed = <String, Map<String, dynamic>>{};
    for (final dose in doses) {
      if (MasterProformaService.findExactNameDoseTypeMatch(name, spec.form, dose) != null) {
        throw StateError('$name ${spec.form} $dose is already in the proforma');
      }
      final barcode = _nextBarcode(form: spec.form, taken: {for (final r in rows) r['barcode'].toString()});
      final itemCode = MasterProformaService.adjustBarcodeForType(_itemCodeFor(name, spec.form, dose), spec.form);
      final row = <String, dynamic>{
        'barcode': barcode,
        'rollNo': barcode,
        'itemCode': itemCode,
        'code': itemCode,
        'name': name,
        'formula': name,
        'type': spec.form,
        'dose': dose,
        'kind': spec.kind,
        'defaultPrice': spec.price,
        if (spec.packBarcode.trim().isNotEmpty) 'packBarcode': spec.packBarcode.trim(),
        'isProformaMaster': true,
        'isCustomized': true, // keep the name exactly as HQ typed it
        'addedFromProformaAccess': true,
        'addedAt': now,
        'addedBy': by,
        'at': now,
        'by': by,
        'auditTrail': [
          {'action': 'add_proforma_medicine', 'by': by, 'at': now, 'reason': 'Added from Proforma per branch'},
        ],
      };
      rows.add(row);
      changed['i|$barcode'] = row;
    }

    // Branches that do not see it.
    final visible = {for (final v in visibleIn) branchKey(v)}.whereType<String>().toSet();
    for (final br in BranchDirectory.list()) {
      final b = br['id']!;
      if (visible.contains(b)) continue;
      for (final row in rows) {
        final code = row['barcode'].toString();
        final key = _cellKey(b, code);
        changed['c|$key'] = {
          'branch': b,
          'barcode': code,
          'hidden': true,
          'at': now,
          'by': by,
          'history': [
            {'hidden': true, 'at': now, 'by': by, 'action': 'hidden', 'note': 'Not chosen when the medicine was added'},
          ],
        };
      }
    }

    await _writeLocal(changed, markPending: true);
    _share(changed);
    for (final row in rows) {
      unawaited(_audit('add_proforma_medicine', row, by));
    }
    return rows;
  }

  /// A branch asks to see a hidden medicine.
  static Future<Map<String, dynamic>> requestMedicine({
    required String branch,
    required Map item,
    required String by,
    String note = '',
    String? camp,
  }) async {
    _ensureLoaded();
    final b = branchKey(branch);
    final askingCamp = campOfPlace(placeKey(branch, camp: camp));
    final code = barcodeOf(item);
    if (b == null || code == null) throw ArgumentError('Branch and medicine are required');
    final open = _requests.values.where((r) => r['branch'] == b && r['barcode'] == code && r['status'] == 'pending');
    if (open.isNotEmpty) return Map<String, dynamic>.from(open.first);
    final now = _now();
    final id = 'PREQ-$b-${DateTime.now().millisecondsSinceEpoch}';
    final req = <String, dynamic>{
      'id': id,
      'branch': b,
      if (askingCamp != null) 'camp': askingCamp,
      'barcode': code,
      'name': (item['formula'] ?? item['name'] ?? '').toString(),
      'type': (item['type'] ?? '').toString(),
      'dose': (item['dose'] ?? '').toString(),
      'note': note,
      'status': 'pending',
      'requestedBy': by,
      'requestedAt': now,
      'at': now,
    };
    final changed = {'r|$id': req};
    await _writeLocal(changed, markPending: true);
    _share(changed);
    unawaited(_audit('request_proforma_medicine', req, by));
    return req;
  }

  /// Approve (shows the medicine for that branch) or reject a request. Kept for the audit.
  static Future<void> decideRequest({
    required String id,
    required bool approve,
    required String by,
    String note = '',
  }) async {
    _ensureLoaded();
    final old = _requests[id];
    if (old == null) throw ArgumentError('No such request');
    if (old['status'] != 'pending') return;
    final now = _now();
    final req = {
      ...old,
      'status': approve ? 'approved' : 'rejected',
      'decidedBy': by,
      'decidedAt': now,
      if (note.isNotEmpty) 'decisionNote': note,
      'at': now,
    };
    final changed = {'r|$id': req};
    await _writeLocal(changed, markPending: true);
    _share(changed);
    unawaited(_audit(approve ? 'approve_proforma_request' : 'reject_proforma_request', req, by));
    if (approve) {
      // A camp's request shows the medicine in that camp while the camps are run
      // separately, else for the whole branch.
      final reqBranch = old['branch'].toString();
      final reqCamp = (old['camp'] ?? '').toString();
      final useCamp = reqCamp.isNotEmpty && BranchDeskSettings.campsAreSeparate(reqBranch);
      await setHidden(
        branch: reqBranch,
        camp: useCamp ? reqCamp : null,
        barcodes: [old['barcode'].toString()],
        hidden: false,
        by: by,
        reason: 'Request approved${note.isNotEmpty ? ': $note' : ''}',
      );
    }
  }

  // ── Barcodes ───────────────────────────────────────────────────────────────

  /// Barcode groups in the master list: medicines 001–799, consumables / dressings 800–899
  /// (900s are equipment). A new item goes after the highest number of its group, so a
  /// retired number (e.g. 062, merged into 064) is never given to a different medicine.
  static (int, int) barcodeRange(String form) {
    const consumable = {'dressing item', 'consumables', 'others'};
    return consumable.contains(form.trim().toLowerCase()) ? (800, 899) : (1, 799);
  }

  /// The barcodes [count] new rows of [form] will get (same rule as [addMedicine]).
  static List<String> previewBarcodes(String form, int count) {
    final out = <String>[];
    try {
      for (var i = 0; i < count; i++) {
        out.add(_nextBarcode(form: form, taken: out.toSet()));
      }
    } catch (_) {}
    return out;
  }

  /// The kind a form belongs to.
  static String kindOfForm(String form) =>
      formsByKind.entries.firstWhere((e) => e.value.contains(form), orElse: () => formsByKind.entries.last).key;

  static String _nextBarcode({required String form, Set<String> taken = const {}}) {
    final (lo, hi) = barcodeRange(form);
    final used = <int>{};
    // Numbers still on stock records (also retired ones) are never handed out again.
    try {
      for (final b in StockLedger.items()) {
        final n = int.tryParse(MasterProformaService.normalizeProformaBarcode((b['barcode'] ?? b['rollNo'] ?? '').toString()) ?? '');
        if (n != null) used.add(n);
      }
    } catch (_) {}
    for (final m in MasterProformaService.getAllProformaItems()) {
      final n = int.tryParse(MasterProformaService.normalizeProformaBarcode((m['barcode'] ?? m['rollNo'] ?? '').toString()) ?? '');
      if (n != null) used.add(n);
    }
    for (final k in _items.keys) {
      final n = int.tryParse(k);
      if (n != null) used.add(n);
    }
    for (final t in taken) {
      final n = int.tryParse(t);
      if (n != null) used.add(n);
    }
    final inGroup = used.where((n) => n >= lo && n <= hi);
    final maxUsed = inGroup.isEmpty ? lo - 1 : inGroup.reduce((a, b) => a > b ? a : b);
    if (maxUsed < hi) return (maxUsed + 1).toString().padLeft(3, '0');
    throw StateError('No free barcode left in $lo–$hi. Ask the developer to open a new range.');
  }

  static String _itemCodeFor(String name, String form, String dose) {
    final letters = name.toUpperCase().replaceAll(RegExp(r'[^A-Z]'), '');
    final stem = letters.isEmpty ? 'NEW' : letters.substring(0, letters.length < 4 ? letters.length : 4);
    final f = form.toUpperCase();
    final suffix = f.startsWith('INJ')
        ? 'INJ'
        : f.startsWith('INF')
            ? 'IV'
            : f.startsWith('SYR') || f.startsWith('SUS')
                ? 'SYR'
                : f.startsWith('CAP')
                    ? 'CAP'
                    : f.startsWith('NEB')
                        ? 'NEB'
                        : '';
    final d = dose.toUpperCase().replaceAll(RegExp(r'[^0-9A-Z.%]'), '');
    final parts = ['MED', stem, if (suffix.isNotEmpty) suffix, if (d.isNotEmpty && d != 'STANDARD') d];
    var code = parts.join('-');
    final existing = {
      for (final m in MasterProformaService.getAllProformaItems()) (m['itemCode'] ?? m['code'] ?? '').toString().toUpperCase(),
      for (final m in _items.values) (m['itemCode'] ?? '').toString().toUpperCase(),
    };
    var n = 2;
    final base = code;
    while (existing.contains(code)) {
      code = '$base-${n++}';
    }
    return code;
  }

  // ── Local store, LAN, cloud ────────────────────────────────────────────────

  static Future<void> _writeLocal(Map<String, Map<String, dynamic>> changed, {required bool markPending}) async {
    final box = await _box();
    _ensureLoaded();
    for (final e in changed.entries) {
      final key = e.key;
      final v = e.value;
      if (key.startsWith('c|')) {
        _cells[key.substring(2)] = v;
      } else if (key.startsWith('i|')) {
        _items[key.substring(2)] = v;
      } else if (key.startsWith('r|')) {
        _requests[key.substring(2)] = v;
      }
    }
    await box.putAll(changed);
    if (markPending) {
      final pending = {...((box.get('_pending') as List?) ?? const []).map((e) => e.toString()), ...changed.keys};
      await box.put('_pending', pending.toList());
    }
    _rebuildHidden();
    if (changed.keys.any((k) => k.startsWith('i|'))) await _copyItemsIntoCatalogue();
    revision.value++;
  }

  /// Added medicines also live in the master catalogue box, so every screen and lookup
  /// (barcode search, name match, stock alignment) knows them.
  static Future<void> _copyItemsIntoCatalogue() async {
    if (_items.isEmpty) return;
    try {
      final box = Hive.isBoxOpen(MasterProformaService.boxName)
          ? Hive.box(MasterProformaService.boxName)
          : await Hive.openBox(MasterProformaService.boxName);
      for (final item in _items.values) {
        final code = (item['code'] ?? item['itemCode'] ?? '').toString();
        if (code.isEmpty) continue;
        final existing = box.get('proforma:$code');
        if (existing is Map && (existing['at'] ?? '').toString().compareTo((item['at'] ?? '').toString()) >= 0) continue;
        await box.put('proforma:$code', LocalStorageService.sanitize(Map<String, dynamic>.from(item)));
      }
    } catch (e) {
      debugPrint('[ProformaAccess] catalogue copy skipped: $e');
    }
  }

  /// Merges entries from the LAN or the cloud. Newest entry wins; a local change that is
  /// not uploaded yet is kept unless the incoming copy is newer still.
  static Future<int> applyRemote(Map<String, dynamic> state, {bool fromCloud = false}) async {
    _ensureLoaded();
    final changed = <String, Map<String, dynamic>>{};
    void take(String prefix, Map<String, Map<String, dynamic>> current, Object? incoming) {
      if (incoming is! Map) return;
      incoming.forEach((k, v) {
        if (v is! Map) return;
        final m = _plain(v);
        final key = k.toString();
        if (_newer(m, current[key])) changed['$prefix|$key'] = m;
      });
    }

    take('c', _cells, state['cells']);
    take('i', _items, state['items']);
    take('r', _requests, state['requests']);
    if (changed.isEmpty) return 0;
    await _writeLocal(changed, markPending: false);
    // The LAN server passes what the cloud told it to its desks at once.
    if (fromCloud && serverBroadcast != null) {
      try {
        serverBroadcast!({'event_type': changedEvent, 'branchId': 'all', 'data': _toState(changed)});
      } catch (_) {}
    }
    return changed.length;
  }

  /// Full state, for a desk that just connected to the LAN server.
  static Map<String, dynamic> fullState() {
    _ensureLoaded();
    return {
      'cells': {for (final e in _cells.entries) e.key: e.value},
      'items': {for (final e in _items.entries) e.key: e.value},
      'requests': {for (final e in _requests.entries) e.key: e.value},
    };
  }

  static Map<String, dynamic> _toState(Map<String, Map<String, dynamic>> changed) {
    final cells = <String, dynamic>{};
    final items = <String, dynamic>{};
    final requests = <String, dynamic>{};
    changed.forEach((k, v) {
      if (k.startsWith('c|')) cells[k.substring(2)] = v;
      if (k.startsWith('i|')) items[k.substring(2)] = v;
      if (k.startsWith('r|')) requests[k.substring(2)] = v;
    });
    return {'cells': cells, 'items': items, 'requests': requests};
  }

  static void _share(Map<String, Map<String, dynamic>> changed) {
    if (offlineForTests) return;
    try {
      RealtimeManager().sendMessage({'event_type': changedEvent, 'branchId': 'all', 'data': _toState(changed)});
    } catch (_) {}
    unawaited(flush());
  }

  // Cloud field names must be plain: 'gujrat|062' → 'gujrat__062', barcodes get a letter.
  static String _cloudCellKey(String k) => k.replaceAll('|', '__');
  static String _localCellKey(String k) => k.replaceAll('__', '|');

  static Map<String, dynamic> _toCloud(Map<String, dynamic> state) => {
        'cells': {for (final e in (state['cells'] as Map).entries) _cloudCellKey(e.key.toString()): e.value},
        'items': {for (final e in (state['items'] as Map).entries) 'b${e.key}': e.value},
        'requests': {for (final e in (state['requests'] as Map).entries) e.key.toString().replaceAll('-', '_'): e.value},
      };

  static Map<String, dynamic> _fromCloud(Map<String, dynamic> doc) {
    Map<String, dynamic> mapOf(Object? v) => v is Map ? _plain(v) : <String, dynamic>{};
    final cells = mapOf(doc['cells']);
    final items = mapOf(doc['items']);
    final requests = mapOf(doc['requests']);
    return {
      'cells': {for (final e in cells.entries) _localCellKey(e.key): e.value},
      'items': {for (final e in items.entries) (e.key.startsWith('b') ? e.key.substring(1) : e.key): e.value},
      'requests': {for (final e in requests.entries) ((e.value is Map ? e.value['id'] : null) ?? e.key).toString(): e.value},
    };
  }

  @visibleForTesting
  static Map<String, dynamic> cloudRoundTrip(Map<String, dynamic> state) => _fromCloud(_toCloud(state));

  /// Reads the cloud document once (before numbering a new medicine). Skipped on a LAN desk.
  static Future<void> _refreshFromCloud() async {
    if (offlineForTests || LanFirestoreGate.isLanDesk) return;
    try {
      final snap = await CloudDb.instance
          .doc(cloudPath)
          .get(const GetOptions(source: Source.server))
          .timeout(const Duration(seconds: 8));
      final data = snap.data();
      if (data != null) await applyRemote(_fromCloud(data));
    } catch (_) {}
  }

  /// Uploads changes made on this PC that the cloud does not have yet.
  static Future<void> flush() async {
    if (offlineForTests || _flushing) return;
    _flushing = true;
    try {
      final box = await _box();
      final pending = ((box.get('_pending') as List?) ?? const []).map((e) => e.toString()).toList();
      if (pending.isEmpty) return;
      final changed = <String, Map<String, dynamic>>{};
      for (final k in pending) {
        final v = box.get(k);
        if (v is Map) changed[k] = _plain(v);
      }
      final payload = {..._toCloud(_toState(changed)), 'updatedAt': _now()};
      var sent = false;
      if (LanFirestoreGate.isLanDesk) {
        sent = LanFirestoreGate.relayWrite(cloudPath, payload); // the LAN server uploads it
      } else {
        await CloudDb.instance.doc(cloudPath).set(payload, SetOptions(merge: true)).timeout(const Duration(seconds: 30));
        sent = true;
      }
      if (sent) {
        final now = ((box.get('_pending') as List?) ?? const []).map((e) => e.toString()).toSet()..removeAll(pending);
        await box.put('_pending', now.toList());
      }
    } catch (e) {
      debugPrint('[ProformaAccess] upload waits: $e');
    } finally {
      _flushing = false;
    }
  }

  /// Number of changes on this PC not uploaded yet.
  static int pendingCount() {
    if (!Hive.isBoxOpen(boxName)) return 0;
    return ((Hive.box(boxName).get('_pending') as List?) ?? const []).length;
  }

  static Future<void> _audit(String action, Map<String, dynamic> entry, String by) async {
    try {
      // Hide / show entries carry only the barcode: take the name from the master list.
      var name = (entry['name'] ?? entry['formula'] ?? '').toString().trim();
      if (name.isEmpty) {
        final code = MasterProformaService.normalizeProformaBarcode((entry['barcode'] ?? '').toString());
        if (code != null) {
          for (final it in MasterProformaService.getAllProformaItems()) {
            if (MasterProformaService.normalizeProformaBarcode((it['barcode'] ?? it['rollNo'] ?? '').toString()) ==
                code) {
              name = (it['name'] ?? it['formula'] ?? '').toString().trim();
              if ((entry['type'] ?? '').toString().isEmpty) entry = {...entry, 'type': it['type']};
              break;
            }
          }
        }
      }
      await LocalStorageService.saveLocalInventoryLog({
        'action': action,
        'branchId': entry['branch'] ?? 'all',
        'medicineCode': entry['barcode'],
        if (name.isNotEmpty) 'medicineName': name,
        if ((entry['type'] ?? '').toString().isNotEmpty) 'medicineType': entry['type'],
        'performedBy': by,
        'performedByName': by,
        'details': entry,
        'timestamp': DateTime.now().toIso8601String(),
      });
    } catch (_) {}
  }
}
