<?php
declare(strict_types=1);

namespace Gmwf\Api;

/**
 * The calls this version answers. /send, /changes and /media come in phase S1
 * (docs/SCHOOL_SQL_PLAN_2026-12-12.md section 6).
 */
final class Router
{
    /** @param array{version:string, applied:int, changed:list<string>} $schema */
    public static function dispatch(array $schema): void
    {
        $m = Http::method();
        $p = Http::path();
        try {
            match (true) {
                $p === '/' || $p === '/health' => self::health($schema),
                $p === '/whoami' && $m === 'GET' => self::whoami(),
                $p === '/admin/backup/run' && $m === 'POST' => self::adminBackupRun(),
                $p === '/admin/backup/latest' && $m === 'GET' => self::adminBackupLatest(),
                default => Http::json(['ok' => false, 'error' => 'not_found', 'path' => $p], 404),
            };
        } catch (AuthError $e) {
            Http::json(['ok' => false, 'error' => $e->reason], $e->status);
        }
    }

    /** @param array{version:string, applied:int, changed:list<string>} $schema */
    private static function health(array $schema): void
    {
        $out = [
            'ok' => true,
            'api' => API_VERSION,
            'schema' => $schema['version'],
            'serverTime' => gmdate('Y-m-d\TH:i:s\Z'),
        ];
        if (Http::isAdmin()) {
            $tables = [];
            foreach (Db::all("SELECT TABLE_NAME AS t, TABLE_ROWS AS n FROM information_schema.TABLES WHERE TABLE_SCHEMA = DATABASE() ORDER BY TABLE_NAME") as $r) {
                $tables[$r['t']] = (int)$r['n'];
            }
            $out += [
                'migrationsAppliedNow' => $schema['applied'],
                'migrationsEditedAfterRunning' => $schema['changed'],
                'tables' => $tables,
                'database' => (string)Db::value('SELECT VERSION()'),
                'php' => PHP_VERSION,
                'lastBackup' => Housekeeping::lastBackupAt(),
                'backups' => Backup::list(),
                'diskFreeMb' => (int)(@disk_free_space(App::$dir) / 1048576),
            ];
        }
        Http::json($out);
    }

    /** Lets each platform (Windows, APK, web) check its sign-in reaches the API (phase S0 check). */
    private static function whoami(): void
    {
        $a = Account::fromRequest();
        Http::json([
            'ok' => true,
            'uid' => $a->uid,
            'email' => $a->email,
            'role' => $a->role,
            'branch' => $a->branch,
            'allBranches' => $a->allBranches,
            'pc' => $a->pcKeyId !== '',
        ]);
    }

    private static function adminBackupRun(): void
    {
        if (!Http::isAdmin()) throw new AuthError('admin_only', 403);
        $file = Backup::run();
        Http::json(['ok' => true, 'file' => basename($file), 'bytes' => filesize($file)]);
    }

    /** The newest backup file, for the nightly off-Hostinger copy (GitHub workflow). */
    private static function adminBackupLatest(): void
    {
        if (!Http::isAdmin()) throw new AuthError('admin_only', 403);
        $files = Backup::files();
        $file = end($files);
        if ($file === false) {
            Http::json(['ok' => false, 'error' => 'no_backup_yet'], 404);
            return;
        }
        header('Content-Type: application/gzip');
        header('Content-Disposition: attachment; filename="' . basename($file) . '"');
        header('Content-Length: ' . filesize($file));
        readfile($file);
    }
}
