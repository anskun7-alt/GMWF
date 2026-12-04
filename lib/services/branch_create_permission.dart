// lib/services/branch_create_permission.dart
//
// User rule (2026-12-04): ONLY the Chairman may create a branch or a camp. The Chairman may
// allow a specific HQ Manager to create them too (flag `canCreateBranches: true` on that user's
// record, with `canCreateBranchesGrantedBy` / `canCreateBranchesAt`). Nobody else: not the CEO,
// admin, super admin, global admin or a branch manager.

import 'branch_scope.dart';
import 'local_storage_service.dart';

class BranchCreatePermission {
  BranchCreatePermission._();

  static const String grantField = 'canCreateBranches';
  static const String grantedByField = 'canCreateBranchesGrantedBy';
  static const String grantedAtField = 'canCreateBranchesAt';

  /// Tests only: replaces the signed-in user's record.
  static Map<String, dynamic>? debugActiveUser;

  static Map<String, dynamic> _active() {
    if (debugActiveUser != null) return debugActiveUser!;
    try {
      return Map<String, dynamic>.from(LocalStorageService.getActiveUserData());
    } catch (_) {
      return const {};
    }
  }

  static String _role(Map? user) => BranchScope.normaliseRole(user?['role']?.toString());

  static bool isGranted(Map? user) {
    final v = user?[grantField];
    return v == true || v?.toString().toLowerCase() == 'true';
  }

  /// May [user] (default: the signed-in user) create a branch or a camp?
  static bool canCreate([Map? user]) {
    final u = user ?? _active();
    final r = _role(u);
    if (r == 'chairman') return true;
    if (r == 'hqmanager') return isGranted(u);
    return false;
  }

  /// May [user] (default: the signed-in user) give / take the permission? Chairman only.
  static bool canGrant([Map? user]) => _role(user ?? _active()) == 'chairman';

  /// Only HQ Manager accounts can receive the grant.
  static bool canReceiveGrant(Map? user) => _role(user) == 'hqmanager';

  static const String deniedMessage =
      'Only the Chairman (or an HQ Manager the Chairman has allowed) can create branches and camps.';
}
