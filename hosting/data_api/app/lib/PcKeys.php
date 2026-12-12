<?php
declare(strict_types=1);

namespace Gmwf\Api;

/**
 * Per-PC keys (Windows PCs only; phones and the web app have none).
 * Only the SHA-256 of a key is stored. Registering a PC comes with the Data server page (S2);
 * until then a PC simply sends no key.
 */
final class PcKeys
{
    /** Id of the PC that sent [key], '' when none was sent. Throws for a wrong / revoked key. */
    public static function check(string $key): string
    {
        if ($key === '') return '';
        $row = Db::all('SELECT id, revoked_at FROM pc_keys WHERE key_hash = ?', [hash('sha256', $key)])[0] ?? null;
        if ($row === null) throw new AuthError('pc_key_unknown', 403);
        if ($row['revoked_at'] !== null) throw new AuthError('pc_key_revoked', 403);
        Db::run('UPDATE pc_keys SET last_seen_at = UTC_TIMESTAMP(3) WHERE id = ?', [$row['id']]);
        return (string)$row['id'];
    }
}
