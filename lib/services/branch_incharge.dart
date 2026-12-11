// lib/services/branch_incharge.dart
//
// The person in charge of a branch (user, 2026-12-11).
//
//   • Linked to a user account or an HR employee ("connect a user or employee … so that we
//     know this person is the in charge and their details are auto filled"), or only typed.
//     Only branch → person: a user and an employee are never linked to each other here
//     (CLAUDE.md §4w).
//   • Handovers ("what if we need to change a person in charge or that employee left …"):
//     "Change person in charge" takes the new person, the day it takes effect and a reason.
//     The person before goes into `inchargeHistory` (from / to / set by / reason). A change
//     dated in the future waits in `inchargeNext` and becomes the current in-charge ON that
//     day when read (nothing has to run that day).
//   • A linked person who left (employee offboarded / resigned …, account deleted or
//     revoked, moved to another branch) is NEVER removed by itself: screens show a warning
//     and a person chooses the new in-charge.
//
// Nothing else in the app reads these fields (checked 2026-12-11): receipts, prescriptions,
// PDFs and WhatsApp use the branch helpline / report number, and approvals go by role.
//
// Branch record fields: inchargeName, inchargePhone, inchargeUserId | inchargeEmployeeId,
// inchargeLinkedAt, inchargeLinkedBranch, inchargeSince (yyyy-MM-dd), inchargeHistory
// (list), inchargeNext (map or null).

import 'package:gmwf/utils/quiet_log.dart';
import 'package:hive/hive.dart';

import 'branch_directory.dart';
import 'branch_scope.dart';
import 'local_storage_service.dart';

enum InchargeKind { user, employee }

class InchargePerson {
  const InchargePerson({
    required this.kind,
    required this.id,
    required this.name,
    this.phone = '',
    this.cnic = '',
    this.what = '',
    this.branch = '',
    this.leftWhy = '',
    this.leftOn,
  });

  final InchargeKind kind;
  final String id;
  final String name;
  final String phone;
  final String cnic;

  /// Role of a user ("Branch Manager"), or department / designation of an employee.
  final String what;

  /// Canonical branch id of the person ('' = none).
  final String branch;

  /// Why the person no longer works here ('' = still working): "offboarded", "resigned",
  /// "account deleted", "access revoked"…
  final String leftWhy;
  final DateTime? leftOn;

  bool get hasLeft => leftWhy.isNotEmpty;

  /// "User · Branch Manager" / "Employee · Dispensary".
  String get label {
    final k = kind == InchargeKind.user ? 'User' : 'Employee';
    return what.isEmpty ? k : '$k · $what';
  }

  String get tag => kind == InchargeKind.user ? 'Linked user' : 'Linked employee';
}

/// One in-charge period (current, planned or past).
class InchargeEntry {
  const InchargeEntry({
    required this.name,
    this.phone = '',
    this.kind,
    this.id = '',
    this.from = '',
    this.to = '',
    this.setBy = '',
    this.reason = '',
    this.setAt = '',
  });

  final String name;
  final String phone;
  final InchargeKind? kind;
  final String id;

  /// yyyy-MM-dd ('' = not known).
  final String from;
  final String to;
  final String setBy;
  final String reason;
  final String setAt;

  DateTime? get fromDate => DateTime.tryParse(from);
  DateTime? get toDate => DateTime.tryParse(to);

  Map<String, dynamic> toMap() => {
        'name': name,
        'phone': phone,
        'kind': kind?.name ?? '',
        'id': id,
        'from': from,
        'to': to,
        'setBy': setBy,
        'reason': reason,
        'setAt': setAt,
      };

  static InchargeEntry? fromMap(Object? raw) {
    if (raw is! Map) return null;
    String s(String k) => (raw[k] ?? '').toString().trim();
    if (s('name').isEmpty && s('id').isEmpty) return null;
    final k = s('kind');
    return InchargeEntry(
      name: s('name'),
      phone: s('phone'),
      kind: k == 'user' ? InchargeKind.user : (k == 'employee' ? InchargeKind.employee : null),
      id: s('id'),
      from: s('from'),
      to: s('to'),
      setBy: s('setBy'),
      reason: s('reason'),
      setAt: s('setAt'),
    );
  }

  InchargeEntry endingOn(String day) => InchargeEntry(
        name: name,
        phone: phone,
        kind: kind,
        id: id,
        from: from,
        to: day,
        setBy: setBy,
        reason: reason,
        setAt: setAt,
      );
}

/// What screens show for the person in charge of a branch, worked out for one day.
class InchargeState {
  const InchargeState({
    required this.name,
    required this.phone,
    this.person,
    this.live = false,
    this.since = '',
    this.upcoming,
    this.history = const [],
    this.left = '',
    this.leftOn,
  });

  /// Current in-charge's name / phone: the linked record's current values when this PC has
  /// it, else the copy saved on the branch. '' only when nobody was ever set.
  final String name;
  final String phone;

  /// The linked person (null = only typed). Not on this PC = [live] false.
  final InchargePerson? person;
  final bool live;

  /// yyyy-MM-dd the current in-charge took over ('' = not known).
  final String since;

  /// A change dated after today.
  final InchargeEntry? upcoming;

  /// Past in-charges, newest first.
  final List<InchargeEntry> history;

  /// Why the linked in-charge no longer works here ('' = fine). Never cleared by itself.
  final String left;
  final DateTime? leftOn;

  bool get isSet => name.isNotEmpty || person != null;
  bool get hasLeft => left.isNotEmpty;
}

class BranchIncharge {
  BranchIncharge._();

  static const nameField = 'inchargeName';
  static const phoneField = 'inchargePhone';
  static const userIdField = 'inchargeUserId';
  static const employeeIdField = 'inchargeEmployeeId';
  static const linkedAtField = 'inchargeLinkedAt';
  static const linkedBranchField = 'inchargeLinkedBranch';
  static const sinceField = 'inchargeSince';
  static const historyField = 'inchargeHistory';
  static const nextField = 'inchargeNext';

  static String _s(Object? v) => (v ?? '').toString().trim();
  static String _digits(Object? v) => _s(v).replaceAll(RegExp(r'\D'), '');

  static String ymd(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  static String _pretty(String v) => v
      .replaceAll('_', ' ')
      .split(' ')
      .where((w) => w.isNotEmpty)
      .map((w) => w[0].toUpperCase() + w.substring(1))
      .join(' ');

  static DateTime? _date(Object? v) {
    if (v == null) return null;
    if (v is DateTime) return v;
    if (v is num) return DateTime.fromMillisecondsSinceEpoch(v.toInt());
    if (v is String) return DateTime.tryParse(v);
    try {
      return (v as dynamic).toDate() as DateTime; // Firestore Timestamp
    } catch (_) {
      return null;
    }
  }

  static bool _notStaff(String role) =>
      role.contains('guardian') || role.contains('student') || role.contains('patient') || role.contains('donor');

  // ── People on this PC ───────────────────────────────────────────────────────

  static const _leftStatuses = {
    'offboarded',
    'resigned',
    'terminated',
    'retired',
    'inactive',
    'suspended',
    'revoked',
    'left',
  };

  /// Why a user account no longer works, or ''.
  static (String, DateTime?) _userLeft(Map m) {
    final status = _s(m['status'] ?? m['accountStatus']).toLowerCase();
    if (m['isDeleted'] == true ||
        m['deleted'] == true ||
        status == 'deleted' ||
        status == 'purged' ||
        _s(m['deletedAt']).isNotEmpty) {
      return ('account deleted', _date(m['deletedAt']));
    }
    if (_leftStatuses.contains(status) || m['isRevoked'] == true || m['accessRevoked'] == true || m['isActive'] == false) {
      final why = _leftStatuses.contains(status) && status != 'inactive' && status != 'revoked' ? status : 'access revoked';
      return (why, _date(m['revokedAt'] ?? m['statusChangedAt'] ?? m['accessRevokedAt']));
    }
    return ('', null);
  }

  /// Why an employee no longer works, or ''.
  static (String, DateTime?) _employeeLeft(Map m) {
    final status = _s(m['status']).toLowerCase();
    final details = m['offboardingDetails'];
    final on = details is Map ? _date(details['effectiveDate'] ?? details['offboardedAt']) : _date(m['offboardedAt']);
    if (m['isDeleted'] == true || m['deleted'] == true || _s(m['deletedAt']).isNotEmpty) {
      return ('record deleted', _date(m['deletedAt']));
    }
    if (m['isOffboarded'] == true || _leftStatuses.contains(status) || m['isActive'] == false) {
      final why = _leftStatuses.contains(status) && status != 'inactive' ? status : 'offboarded';
      return (why, on);
    }
    return ('', null);
  }

  static InchargePerson? _fromUser(Map m) {
    final id = _s(m['uid'] ?? m['id'] ?? m['username']);
    final role = _s(m['role']).toLowerCase();
    if (id.isEmpty || _notStaff(role)) return null;
    final name = _s(m['name'] ?? m['displayName'] ?? m['username']);
    if (name.isEmpty) return null;
    final (why, on) = _userLeft(m);
    return InchargePerson(
      kind: InchargeKind.user,
      id: id,
      name: name,
      phone: _s(m['phone'] ?? m['phoneNumber']),
      cnic: _s(m['cnic']),
      what: _pretty(_s(m['role'])),
      branch: BranchDirectory.canonical(_s(m['branchId'] ?? m['branch'])) ?? '',
      leftWhy: why,
      leftOn: on,
    );
  }

  static InchargePerson? _fromEmployee(Map m, String key) {
    final id = _s(m['localId'] ?? m['id'] ?? key);
    final role = _s(m['role'] ?? m['designation']).toLowerCase();
    if (id.isEmpty || _notStaff(role)) return null;
    final name = _s(m['name'] ?? m['employeeName'] ?? m['fullName']);
    if (name.isEmpty) return null;
    final what = [_s(m['designation']), _s(m['department'])].where((e) => e.isNotEmpty).toList();
    final (why, on) = _employeeLeft(m);
    return InchargePerson(
      kind: InchargeKind.employee,
      id: id,
      name: name,
      phone: _s(m['phone'] ?? m['phoneNumber'] ?? m['mobile']),
      cnic: _s(m['cnic'] ?? m['identification']),
      what: what.isEmpty ? '' : _pretty(what.join(' · ')),
      branch: BranchDirectory.canonical(_s(m['branchId'] ?? m['branch'])) ?? '',
      leftWhy: why,
      leftOn: on,
    );
  }

  /// Every user account on this PC, gone ones included (a deleted or revoked in-charge is
  /// still found and reported as gone).
  static List<InchargePerson> _users() => _read(LocalStorageService.usersBox, (v, _) => _fromUser(v), 'users');

  static List<InchargePerson> _employees() => _read(LocalStorageService.employeesBox, _fromEmployee, 'employees');

  static List<InchargePerson> _read(String boxName, InchargePerson? Function(Map, String) make, String tag) {
    final out = <InchargePerson>[];
    try {
      if (!Hive.isBoxOpen(boxName)) return out;
      final box = Hive.box(boxName);
      final seen = <String>{};
      for (final k in box.keys) {
        final v = box.get(k);
        if (v is! Map) continue;
        final p = make(v, k.toString());
        if (p != null && seen.add(p.id)) out.add(p);
      }
    } catch (e, st) {
      logQuiet(e, st, 'branch_incharge#$tag');
    }
    return out;
  }

  /// Whether the signed-in person may pick people of other branches (HQ Manager, Chairman,
  /// CEO). Everyone else picks only the branch's own people.
  static bool canPickOtherBranches([String? role]) {
    try {
      return BranchScope.canAccessOtherBranches(role);
    } catch (_) {
      return false;
    }
  }

  /// People who may be made the person in charge of [branchId], matching [query] (name,
  /// phone or CNIC; empty = everyone). Only people still working; the branch's own first;
  /// other branches only when [otherBranches] is true (HQ).
  static List<InchargePerson> candidates(String branchId, {String query = '', bool otherBranches = false}) {
    final b = BranchDirectory.canonical(branchId) ?? branchId.toLowerCase().trim();
    final q = query.trim().toLowerCase();
    final qd = _digits(query);
    bool matches(InchargePerson p) {
      if (q.isEmpty) return true;
      if (p.name.toLowerCase().contains(q)) return true;
      if (qd.length >= 4 && (_digits(p.phone).contains(qd) || _digits(p.cnic).contains(qd))) return true;
      return false;
    }

    final own = <InchargePerson>[];
    final others = <InchargePerson>[];
    for (final p in [..._users(), ..._employees()]) {
      if (p.hasLeft || !matches(p)) continue;
      if (p.branch == b) {
        own.add(p);
      } else if (otherBranches) {
        others.add(p);
      }
    }
    int byName(InchargePerson x, InchargePerson y) => x.name.toLowerCase().compareTo(y.name.toLowerCase());
    own.sort(byName);
    others.sort(byName);
    return [...own, ...others];
  }

  /// The record of a linked person on this PC (also when they left), or null when it is not
  /// here.
  static InchargePerson? find(InchargeKind kind, String id) {
    if (id.trim().isEmpty) return null;
    for (final p in kind == InchargeKind.user ? _users() : _employees()) {
      if (p.id == id) return p;
    }
    return null;
  }

  // ── The branch record ───────────────────────────────────────────────────────

  /// The link stored on a branch record: (kind, id), or null when nobody is linked.
  static (InchargeKind, String)? linkOf(Map branch) {
    final u = _s(branch[userIdField]);
    if (u.isNotEmpty) return (InchargeKind.user, u);
    final e = _s(branch[employeeIdField]);
    if (e.isNotEmpty) return (InchargeKind.employee, e);
    return null;
  }

  static InchargeEntry? _currentEntry(Map branch) {
    final link = linkOf(branch);
    final name = _s(branch[nameField]);
    if (name.isEmpty && link == null) return null;
    return InchargeEntry(
      name: name,
      phone: _s(branch[phoneField]),
      kind: link?.$1,
      id: link?.$2 ?? '',
      from: _s(branch[sinceField]),
    );
  }

  static List<InchargeEntry> storedHistory(Map branch) {
    final raw = branch[historyField];
    if (raw is! List) return const [];
    return [for (final r in raw) ?InchargeEntry.fromMap(r)];
  }

  static bool _due(InchargeEntry? next, String day) => next != null && next.from.isNotEmpty && next.from.compareTo(day) <= 0;

  /// The branch as it stands on [today]: a planned change whose day has come is the
  /// current in-charge, and the person before it is in the history. Nothing is written.
  static ({InchargeEntry? current, InchargeEntry? next, List<InchargeEntry> history}) effective(Map branch, {DateTime? today}) {
    final day = ymd(today ?? DateTime.now());
    var current = _currentEntry(branch);
    var next = InchargeEntry.fromMap(branch[nextField]);
    final history = [...storedHistory(branch)];
    if (_due(next, day)) {
      if (current != null) history.add(current.endingOn(next!.from));
      current = next;
      next = null;
    }
    history.sort((a, b) => b.to.compareTo(a.to));
    return (current: current, next: next, history: history);
  }

  /// What screens show for the person in charge of [branch] on [today].
  static InchargeState shown(Map branch, {DateTime? today}) {
    final e = effective(branch, today: today);
    final cur = e.current;
    if (cur == null) return InchargeState(name: '', phone: '', upcoming: e.next, history: e.history);
    if (cur.kind == null || cur.id.isEmpty) {
      return InchargeState(name: cur.name, phone: cur.phone, since: cur.from, upcoming: e.next, history: e.history);
    }
    final p = find(cur.kind!, cur.id);
    if (p == null) {
      final ghost = InchargePerson(kind: cur.kind!, id: cur.id, name: cur.name, phone: cur.phone);
      return InchargeState(
        name: cur.name,
        phone: cur.phone,
        person: ghost,
        since: cur.from,
        upcoming: e.next,
        history: e.history,
      );
    }
    var left = p.leftWhy;
    var leftOn = p.leftOn;
    // Moved to another branch since being linked (the branch saved at link time).
    final linkedBranch = BranchDirectory.canonical(_s(branch[linkedBranchField])) ?? '';
    if (left.isEmpty && linkedBranch.isNotEmpty && p.branch.isNotEmpty && p.branch != linkedBranch) {
      left = 'moved to ${BranchDirectory.nameOf(p.branch)}';
      leftOn = null;
    }
    return InchargeState(
      name: p.name.isNotEmpty ? p.name : cur.name,
      phone: p.phone.isNotEmpty ? p.phone : cur.phone,
      person: p,
      live: true,
      since: cur.from,
      upcoming: e.next,
      history: e.history,
      left: left,
      leftOn: leftOn,
    );
  }

  /// "In charge has left (offboarded 05-12-2026)", or ''.
  static String leftText(InchargeState s, String Function(DateTime) dmy) {
    if (!s.hasLeft) return '';
    return s.leftOn == null ? 'In charge has left (${s.left})' : 'In charge has left (${s.left} ${dmy(s.leftOn!)})';
  }

  /// The branch fields for a link to [p] (null = unlink: both ids cleared, the typed name
  /// and phone stay as they are).
  static Map<String, dynamic> linkFields(InchargePerson? p) => {
        userIdField: p != null && p.kind == InchargeKind.user ? p.id : '',
        employeeIdField: p != null && p.kind == InchargeKind.employee ? p.id : '',
        linkedAtField: p == null ? '' : DateTime.now().toUtc().toIso8601String(),
        linkedBranchField: p?.branch ?? '',
      };

  static Map<String, dynamic> _currentFields(InchargeEntry? c) => {
        nameField: c?.name ?? '',
        phoneField: c?.phone ?? '',
        userIdField: c?.kind == InchargeKind.user ? c!.id : '',
        employeeIdField: c?.kind == InchargeKind.employee ? c!.id : '',
        sinceField: c?.from ?? '',
      };

  /// The branch fields for a handover to a new in-charge ([person] linked, or only [name] /
  /// [phone] typed) from [from]. From today or earlier: the person before goes into the
  /// history (ending that day). After today: saved as the planned change; the current
  /// in-charge stays until that day. A planned change whose day already came is applied
  /// first, so it is never lost.
  static Map<String, dynamic> handoverFields(
    Map branch, {
    InchargePerson? person,
    required String name,
    String phone = '',
    required DateTime from,
    required String reason,
    required String by,
    DateTime? today,
  }) {
    final now = today ?? DateTime.now();
    final day = ymd(from);
    final stamp = DateTime.now().toUtc().toIso8601String();
    final e = effective(branch, today: now);
    final entry = InchargeEntry(
      name: name.trim(),
      phone: phone.trim(),
      kind: person?.kind,
      id: person?.id ?? '',
      from: day,
      setBy: by,
      reason: reason.trim(),
      setAt: stamp,
    );
    final history = [...e.history];

    if (day.compareTo(ymd(now)) > 0) {
      // Planned; the current one (perhaps just taken over from an older plan) stays.
      final out = <String, dynamic>{
        ..._currentFields(e.current),
        historyField: [for (final h in history) h.toMap()],
        nextField: entry.toMap(),
      };
      if (_due(InchargeEntry.fromMap(branch[nextField]), ymd(now))) {
        out[linkedAtField] = stamp;
        out[linkedBranchField] = '';
      }
      return out;
    }
    if (e.current != null) history.insert(0, e.current!.endingOn(day));
    return {
      ..._currentFields(entry),
      linkedAtField: person == null ? '' : stamp,
      linkedBranchField: person?.branch ?? '',
      historyField: [for (final h in history) h.toMap()],
      nextField: null,
    };
  }

  /// Cancels a planned change (the current in-charge stays).
  static Map<String, dynamic> cancelPlannedFields() => {nextField: null};

  /// "user:ID" / "employee:ID" / "" (for change checks and the audit line).
  static String linkKey(InchargeKind? kind, String? id) =>
      kind == null || (id ?? '').isEmpty ? '' : '${kind == InchargeKind.user ? 'user' : 'employee'}:$id';
}
