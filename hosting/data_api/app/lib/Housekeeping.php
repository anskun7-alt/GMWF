<?php
declare(strict_types=1);

namespace Gmwf\Api;

/**
 * Daily jobs without a cron job in hPanel: after any answer, if the last backup is more
 * than 24 hours old, one request (holding a database lock) writes a new one. The caller
 * already has its answer, so nobody waits. With the app fetching every minute, this runs
 * within a minute of being due.
 */
final class Housekeeping
{
    private const BACKUP_EVERY = 86400;

    public static function lastBackupAt(): ?string
    {
        $v = Db::value("SELECT v FROM api_state WHERE k = 'last_backup_at'");
        return $v === null ? null : (string)$v;
    }

    public static function afterResponse(): void
    {
        try {
            $last = self::lastBackupAt();
            if ($last !== null && strtotime($last . ' UTC') > time() - self::BACKUP_EVERY) return;

            if (function_exists('fastcgi_finish_request')) {
                fastcgi_finish_request();
            } elseif (function_exists('litespeed_finish_request')) {
                litespeed_finish_request();
            } else {
                return; // cannot detach from the caller: try on a later request
            }
            ignore_user_abort(true);
            if (!Db::lock('gmwf_backup', 0)) return; // another request is doing it
            try {
                $last = self::lastBackupAt(); // re-check under the lock
                if ($last !== null && strtotime($last . ' UTC') > time() - self::BACKUP_EVERY) return;
                Backup::run(); // also records last_backup_at
            } finally {
                Db::unlock('gmwf_backup');
            }
        } catch (\Throwable $e) {
            Log::error('housekeeping: ' . $e->getMessage());
        }
    }
}
