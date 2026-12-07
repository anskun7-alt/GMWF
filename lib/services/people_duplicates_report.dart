// Users (logins) and employees: true duplicates, REPORT ONLY (DATA_MERGE_PLAN Step B.4, user
// 2026-12-05). Nothing here writes; a merge of two logins or two employees is done by hand with
// the user.
//
// * A login is stored under up to 4 keys on purpose (uid, `user:uid`, `user:email`,
//   `user:username`) — those are one account, not duplicates. A TRUE duplicate is two accounts
//   (different uids) with the same CNIC or the same e-mail; an offline `local-…` uid next to a
//   real uid with the same e-mail / username is the usual case.
// * Employees: different ids with the same CNIC (13 digits). Also counted: employee ids on the
//   deleted list while an employee with the same name is still on this PC — what the old
//   automatic same-name join (removed in Step A.5) may have tombstoned.

class PeopleDuplicatesReport {
  PeopleDuplicatesReport({
    required this.userKeys,
    required this.accounts,
    required this.sameCnicGroups,
    required this.sameEmailGroups,
    required this.localUidTwins,
    required this.employees,
    required this.employeeSameCnicGroups,
    required this.deletedEmployeeIds,
    required this.deletedWithSameNameAlive,
    required this.mergedEmployeeCopies,
  });

  final int userKeys;
  final int accounts;
  final List<List<String>> sameCnicGroups;
  final List<List<String>> sameEmailGroups;
  final int localUidTwins;
  final int employees;
  final List<List<String>> employeeSameCnicGroups;
  final int deletedEmployeeIds;
  final int deletedWithSameNameAlive;
  final int mergedEmployeeCopies;

  /// Counts only (no names, ids, CNICs or e-mails).
  Map<String, Object> counts() => {
        'user keys': userKeys,
        'login accounts (distinct uid)': accounts,
        'accounts sharing a CNIC with another uid (groups)': sameCnicGroups.length,
        'accounts sharing an e-mail with another uid (groups)': sameEmailGroups.length,
        'offline local-… uids with a real twin': localUidTwins,
        'employees': employees,
        'employees sharing a CNIC with another id (groups)': employeeSameCnicGroups.length,
        'employee ids on the deleted list': deletedEmployeeIds,
        'deleted employee ids whose name is still on this PC (old same-name join?)': deletedWithSameNameAlive,
        'employee copies in local_employees_merged': mergedEmployeeCopies,
      };

  static String _digits(Object? v) => (v ?? '').toString().replaceAll(RegExp(r'\D'), '');
  static String _name(Object? v) => (v ?? '').toString().toLowerCase().replaceAll(RegExp(r'[^a-z0-9؀-ۿ]'), '');

  static bool _realCnic(String d) => d.length == 13 && !RegExp(r'^(\d)\1{12}$').hasMatch(d);

  /// READ ONLY.
  static PeopleDuplicatesReport build({
    required Iterable<MapEntry<dynamic, dynamic>> users,
    required Iterable<MapEntry<dynamic, dynamic>> employees,
    Set<String> deletedEmployeeIds = const {},
    int mergedEmployeeCopies = 0,
  }) {
    // One entry per account (uid), whichever key it was read under.
    final byUid = <String, Map>{};
    var userKeys = 0;
    for (final e in users) {
      final v = e.value;
      if (v is! Map) continue;
      userKeys++;
      final k = e.key.toString();
      final uid = (v['uid'] ?? v['id'] ?? (k.startsWith('user:') ? '' : k)).toString().trim();
      if (uid.isEmpty) continue;
      byUid.putIfAbsent(uid, () => v);
    }
    List<List<String>> groupsBy(String Function(Map) keyOf) {
      final g = <String, Set<String>>{};
      byUid.forEach((uid, v) {
        final k = keyOf(v);
        if (k.isEmpty) return;
        g.putIfAbsent(k, () => <String>{}).add(uid);
      });
      return [for (final s in g.values) if (s.length > 1) s.toList()];
    }

    final sameCnic = groupsBy((v) {
      final d = _digits(v['cnic']);
      return _realCnic(d) ? d : '';
    });
    final sameEmail = groupsBy((v) {
      final m = (v['email'] ?? '').toString().trim().toLowerCase();
      return m.contains('@') ? m : '';
    });
    var twins = 0;
    final realByLogin = <String>{};
    byUid.forEach((uid, v) {
      if (uid.startsWith('local-') || uid.startsWith('local_')) return;
      for (final f in const ['email', 'username']) {
        final s = (v[f] ?? '').toString().trim().toLowerCase();
        if (s.isNotEmpty) realByLogin.add('$f:$s');
      }
    });
    byUid.forEach((uid, v) {
      if (!(uid.startsWith('local-') || uid.startsWith('local_'))) return;
      for (final f in const ['email', 'username']) {
        final s = (v[f] ?? '').toString().trim().toLowerCase();
        if (s.isNotEmpty && realByLogin.contains('$f:$s')) {
          twins++;
          return;
        }
      }
    });

    // Employees.
    final empById = <String, Map>{};
    for (final e in employees) {
      final v = e.value;
      if (v is! Map) continue;
      final id = (v['localId'] ?? v['id'] ?? e.key).toString().trim();
      if (id.isNotEmpty) empById.putIfAbsent(id, () => v);
    }
    final empCnic = <String, Set<String>>{};
    empById.forEach((id, v) {
      final d = _digits(v['cnic']);
      if (_realCnic(d)) empCnic.putIfAbsent(d, () => <String>{}).add(id);
    });
    // Best effort: a deleted id whose record is still on this PC (deleted elsewhere) while
    // another employee has the same name. A deleted record that is gone here has no name left.
    var deletedSameName = 0;
    for (final id in deletedEmployeeIds) {
      final v = empById[id];
      if (v == null) continue;
      final n = _name(v['name']);
      if (n.isEmpty) continue;
      final others = empById.entries.where((e) => e.key != id && _name(e.value['name']) == n);
      if (others.isNotEmpty) deletedSameName++;
    }

    return PeopleDuplicatesReport(
      userKeys: userKeys,
      accounts: byUid.length,
      sameCnicGroups: sameCnic,
      sameEmailGroups: sameEmail,
      localUidTwins: twins,
      employees: empById.length,
      employeeSameCnicGroups: [for (final s in empCnic.values) if (s.length > 1) s.toList()],
      deletedEmployeeIds: deletedEmployeeIds.length,
      deletedWithSameNameAlive: deletedSameName,
      mergedEmployeeCopies: mergedEmployeeCopies,
    );
  }
}
