// lib/services/branch_lock.dart
//
// User rule (2026-12-04): normal users see ONLY their own branch (and dispensary staff only
// their own camp where the branch has camps). Only HQ Manager, CEO, Chairman (and the global
// super / global admin accounts, see BranchScope) see every branch.
//
// Screens use this for their branch / camp pickers, their "All Branches" option, the default
// selection and the list they load. A saved other-branch choice is ignored for non-HQ users.

import 'branch_scope.dart';
import 'camp_session_service.dart';
import 'local_storage_service.dart';

class BranchLock {
  BranchLock._();

  static bool _wild(String b) =>
      b.isEmpty || b == 'all' || b == 'global' || b == 'hq' || b == 'unknown' || b == 'null';

  /// Whether the signed-in user may pick other branches / "All Branches".
  static bool canPickOtherBranches([String? role]) => BranchScope.canAccessOtherBranches(role);

  /// The branch a screen may show. HQ: [requested] unchanged. Others: [requested] when it is
  /// their own branch (or one of its camps), otherwise their own branch. Unknown own branch
  /// (no login yet) leaves [requested] alone.
  static String scopeBranch(String? requested, {String? role, String? home}) {
    final req = (requested ?? '').trim();
    if (canPickOtherBranches(role)) return req;
    final own = home ?? BranchScope.homeBranch();
    if (own == null || own.isEmpty) return req;
    final low = req.toLowerCase();
    if (_wild(low)) return own;
    return BranchScope.isHomeBranch(low, home: own) ? req : own;
  }

  /// Keeps only the branches the user may pick. HQ: all of them.
  static List<T> filterBranches<T>(Iterable<T> branches, String Function(T) idOf,
      {String? role, String? home}) {
    if (canPickOtherBranches(role)) return branches.toList();
    final own = home ?? BranchScope.homeBranch();
    if (own == null || own.isEmpty) return branches.toList();
    return branches.where((b) {
      final id = idOf(b).trim().toLowerCase();
      return !_wild(id) && BranchScope.isHomeBranch(id, home: own);
    }).toList();
  }

  /// Dispensary desk roles are bound to their own camp (doctor, dispenser, receptionist, hybrid).
  static bool isCampBoundRole([String? role]) {
    final r = BranchScope.normaliseRole(role ?? BranchScope.debugRole ?? LocalStorageService.getActiveUserRole());
    return r.contains('doctor') || r.contains('dispens') || r.contains('reception') || r.contains('hybrid');
  }

  /// Whether to offer an "All Branches" option.
  static bool showAllBranchesOption([String? role]) => canPickOtherBranches(role);

  /// Camps a user may pick among [camps]. HQ: all. Others: their assigned camps, else the
  /// PC's active camp, else (nothing known) all.
  static List<String> allowedCamps(Iterable<String> camps,
      {String? role, List<String>? assigned, String? active}) {
    final all = camps.toList();
    if (canPickOtherBranches(role) || !isCampBoundRole(role)) return all;
    String c(String s) => CampSessionService.canonicalizeCampId(s.trim().toLowerCase());
    final mine = <String>{
      for (final a in (assigned ?? const <String>[])) if (a.trim().isNotEmpty) c(a),
    };
    if (mine.isEmpty && (active ?? '').trim().isNotEmpty) mine.add(c(active!));
    if (mine.isEmpty) return all;
    final kept = all.where((x) => mine.contains(c(x))).toList();
    return kept.isNotEmpty ? kept : mine.toList();
  }

  /// The camp a non-HQ user's screen shows: [requested] when allowed, else their first
  /// allowed camp. 'all' is only allowed for HQ (or when nothing is known).
  static String? lockCamp(String? requested, Iterable<String> camps,
      {String? role, List<String>? assigned, String? active}) {
    if (canPickOtherBranches(role) || !isCampBoundRole(role)) return requested;
    final allowed = allowedCamps(camps, role: role, assigned: assigned, active: active);
    final all = camps.toList();
    if (allowed.length == all.length && (assigned ?? const []).isEmpty && (active ?? '').isEmpty) {
      return requested; // nothing known about this user's camp
    }
    final r = CampSessionService.canonicalizeCampId((requested ?? '').trim().toLowerCase());
    for (final a in allowed) {
      if (CampSessionService.canonicalizeCampId(a.toLowerCase()) == r) return a;
    }
    return allowed.isEmpty ? requested : allowed.first;
  }

  /// This user's assigned camps (from the signed-in user record).
  static List<String> myCamps() {
    try {
      return CampSessionService.getAssignedCampsFromHive();
    } catch (_) {
      return const [];
    }
  }
}
