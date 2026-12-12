<?php
declare(strict_types=1);

namespace Gmwf\Api;

/**
 * Reads config.php (written by the deploy workflow from GitHub secrets; never in git).
 * Environment variables GMWF_* win over the file, which is what CI uses.
 */
final class Config
{
    /** @return array<string,mixed> */
    public static function load(string $appDir): array
    {
        $file = $appDir . '/config.php';
        $cfg = is_file($file) ? (require $file) : [];
        if (!is_array($cfg)) $cfg = [];

        $env = [
            'db_host' => 'GMWF_DB_HOST',
            'db_port' => 'GMWF_DB_PORT',
            'db_name' => 'GMWF_DB_NAME',
            'db_user' => 'GMWF_DB_USER',
            'db_password' => 'GMWF_DB_PASSWORD',
            'firebase_project_id' => 'GMWF_FIREBASE_PROJECT_ID',
            'admin_token' => 'GMWF_ADMIN_TOKEN',
            'allowed_origins' => 'GMWF_ALLOWED_ORIGINS',
        ];
        foreach ($env as $key => $var) {
            $v = getenv($var);
            if ($v !== false && $v !== '') $cfg[$key] = $v;
        }
        if (is_string($cfg['allowed_origins'] ?? null)) {
            $cfg['allowed_origins'] = array_values(array_filter(array_map('trim', explode(',', $cfg['allowed_origins']))));
        }
        $cfg['db_host'] ??= 'localhost';
        $cfg['db_port'] = (int)($cfg['db_port'] ?? 3306);
        $cfg['firebase_project_id'] ??= 'gmwf-8fc4c';
        $cfg['backup_keep'] = (int)($cfg['backup_keep'] ?? 30);

        foreach (['db_name', 'db_user'] as $must) {
            if (empty($cfg[$must])) {
                Http::json(['ok' => false, 'error' => 'not_configured', 'missing' => $must], 503);
                exit;
            }
        }
        return $cfg;
    }
}
