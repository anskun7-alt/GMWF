<?php
declare(strict_types=1);

namespace Gmwf\Api;

/**
 * Branch and role spelling, copied from the app so both sides agree:
 * SchoolBranchId.normalize (lib/pages/school/core/school_branch_id.dart) and
 * BranchScope.otherBranchRoles / normaliseRole (lib/services/branch_scope.dart).
 */
final class Branch
{
    public const ALL = 'all';

    /** Roles that see every branch (only these: memory "branch data scope"). */
    public const OTHER_BRANCH_ROLES = ['hqmanager', 'chairman', 'ceo', 'superadmin', 'globaladmin'];

    public static function normalize(?string $branch): string
    {
        $c = strtolower(trim((string)$branch));
        if ($c === '' || in_array($c, ['unknown', 'all', 'global', 'main', 'hq', 'headquarters', 'central', 'headoffice', 'head_office'], true)
            || str_contains($c, 'head office')) {
            return self::ALL;
        }
        if (str_contains($c, 'karachi') || str_contains($c, 'saddar') || str_contains($c, 'haji') || str_contains($c, 'kapaya') || $c === 'khi') return 'karachi';
        if (str_contains($c, 'gujrat') || $c === 'grt' || $c === 'gjt') return 'gujrat';
        if (str_contains($c, 'sialkot') || $c === 'skt') return 'sialkot';
        if (str_contains($c, 'rawalpindi') || str_contains($c, 'pindi') || $c === 'rwp') return 'rawalpindi';
        if (str_contains($c, 'jalalpur') || $c === 'jlj') return 'jalalpurjattan';
        return $c;
    }

    public static function roleKey(?string $role): string
    {
        return (string)preg_replace('/[\s_\-]+/', '', strtolower(trim((string)$role)));
    }

    public static function seesAllBranches(?string $role): bool
    {
        return in_array(self::roleKey($role), self::OTHER_BRANCH_ROLES, true);
    }
}
