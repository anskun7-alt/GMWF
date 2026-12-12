<?php
declare(strict_types=1);

namespace Gmwf\Api;

/**
 * Who is calling: role and branch, read from the caller's own Firestore account
 * (`users/<uid>`). The read uses the caller's own sign-in token, so Hostinger holds no
 * Firebase key at all; it is one Firestore read per user per 10 minutes.
 * The app's own word about role or branch is never trusted.
 */
final class Account
{
    private const TTL = 600;

    public function __construct(
        public readonly string $uid,
        public readonly string $email,
        public readonly string $role,
        public readonly string $branch,      // normalised; 'all' for HQ roles
        public readonly bool $allBranches,
        public readonly bool $active,
        public readonly string $pcKeyId,     // '' for phones / web
    ) {}

    /** Checks the request's sign-in (and PC key if sent). Throws AuthError. */
    public static function fromRequest(): self
    {
        $auth = Http::header('Authorization');
        if (!preg_match('/^Bearer\s+(\S+)$/', $auth, $m)) throw new AuthError('no_token');
        $token = $m[1];
        $project = (string)App::cfg('firebase_project_id');
        $claims = FirebaseToken::verify($token, $project);
        $uid = (string)$claims['sub'];

        $doc = self::cachedDoc($uid) ?? self::readDoc($uid, $token, $project);

        $deleted = ($doc['isDeleted'] ?? false) === true || strtolower((string)($doc['status'] ?? '')) === 'deleted';
        $revoked = ($doc['isRevoked'] ?? false) === true || ($doc['accessRevoked'] ?? false) === true
            || strtolower((string)($doc['status'] ?? '')) === 'revoked';
        $inactive = ($doc['isActive'] ?? true) === false || strtolower((string)($doc['status'] ?? 'active')) === 'inactive';
        $role = (string)($doc['role'] ?? '');
        $all = Branch::seesAllBranches($role);
        $branch = $all ? Branch::ALL : Branch::normalize((string)($doc['branchId'] ?? ''));

        $acct = new self(
            uid: $uid,
            email: (string)($claims['email'] ?? ($doc['email'] ?? '')),
            role: $role,
            branch: $branch,
            allBranches: $all,
            active: !$deleted && !$revoked && !$inactive,
            pcKeyId: PcKeys::check(Http::header('X-GMWF-PC')),
        );
        if (!$acct->active) throw new AuthError('account_not_active', 403);
        if (!$acct->allBranches && $acct->branch === Branch::ALL) throw new AuthError('account_has_no_branch', 403);
        return $acct;
    }

    /** May this caller touch [branch]? */
    public function mayUseBranch(string $branch): bool
    {
        $b = Branch::normalize($branch);
        if ($b === Branch::ALL) return false; // never write or read "all" as a branch
        return $this->allBranches || $b === $this->branch;
    }

    /** @return array<string,mixed>|null */
    private static function cachedDoc(string $uid): ?array
    {
        $c = json_decode((string)State::read('acct_' . sha1($uid) . '.json'), true);
        return (is_array($c) && ($c['until'] ?? 0) > time() && is_array($c['doc'] ?? null)) ? $c['doc'] : null;
    }

    /** @return array<string,mixed> */
    private static function readDoc(string $uid, string $token, string $project): array
    {
        $url = 'https://firestore.googleapis.com/v1/projects/' . rawurlencode($project)
            . '/databases/(default)/documents/users/' . rawurlencode($uid);
        [$body, , $status] = Net::get($url, ['Authorization: Bearer ' . $token]);
        if ($status === 404) throw new AuthError('no_account', 403);
        if ($status === 403 || $status === 401) {
            Log::error("account read refused by Firestore for $uid ($status)");
            throw new AuthError('account_unreadable', 403);
        }
        if ($status !== 200) throw new AuthError('account_lookup_failed', 503);
        $json = json_decode($body, true);
        $doc = self::plain(is_array($json['fields'] ?? null) ? $json['fields'] : []);
        State::write('acct_' . sha1($uid) . '.json', json_encode(['until' => time() + self::TTL, 'doc' => $doc]));
        return $doc;
    }

    /**
     * Firestore REST values → plain PHP values.
     * @param array<string,mixed> $fields
     * @return array<string,mixed>
     */
    private static function plain(array $fields): array
    {
        $out = [];
        foreach ($fields as $k => $v) $out[$k] = self::value(is_array($v) ? $v : []);
        return $out;
    }

    /** @param array<string,mixed> $v */
    private static function value(array $v): mixed
    {
        return match (true) {
            array_key_exists('stringValue', $v) => (string)$v['stringValue'],
            array_key_exists('booleanValue', $v) => (bool)$v['booleanValue'],
            array_key_exists('integerValue', $v) => (int)$v['integerValue'],
            array_key_exists('doubleValue', $v) => (float)$v['doubleValue'],
            array_key_exists('timestampValue', $v) => (string)$v['timestampValue'],
            array_key_exists('nullValue', $v) => null,
            array_key_exists('mapValue', $v) => self::plain($v['mapValue']['fields'] ?? []),
            array_key_exists('arrayValue', $v) => array_map(
                static fn($x) => self::value(is_array($x) ? $x : []),
                $v['arrayValue']['values'] ?? []
            ),
            default => null,
        };
    }
}
