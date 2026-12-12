<?php
declare(strict_types=1);

namespace Gmwf\Api;

/**
 * Database backup written by PHP itself (shared hosting often blocks running mysqldump).
 * File: app/backups/gmwf_data_<UTC time>.sql.gz — table definitions + all rows as INSERTs.
 * Keeps the newest `backup_keep` files (30). Restoring = import the file in phpMyAdmin
 * into an EMPTY database (guide section 8).
 */
final class Backup
{
    public static function dir(): string
    {
        $d = App::$dir . '/backups';
        if (!is_dir($d)) @mkdir($d, 0750, true);
        return $d;
    }

    /** @return list<string> oldest first */
    public static function files(): array
    {
        $f = glob(self::dir() . '/gmwf_data_*.sql.gz') ?: [];
        sort($f, SORT_STRING);
        return $f;
    }

    /** @return list<array{file:string,bytes:int}> */
    public static function list(): array
    {
        return array_map(static fn($f) => ['file' => basename($f), 'bytes' => (int)filesize($f)], self::files());
    }

    public static function run(): string
    {
        @set_time_limit(600);
        $pdo = Db::pdo();
        $final = self::dir() . '/gmwf_data_' . gmdate('Ymd_His') . '.sql.gz';
        $tmp = $final . '.part';
        $gz = gzopen($tmp, 'wb6');
        if ($gz === false) throw new \RuntimeException('cannot write backup');
        try {
            gzwrite($gz, "-- GMWF data backup " . gmdate('c') . " (API " . API_VERSION . ")\n");
            gzwrite($gz, "SET NAMES utf8mb4;\nSET FOREIGN_KEY_CHECKS=0;\n\n");
            $tables = $pdo->query("SELECT TABLE_NAME FROM information_schema.TABLES WHERE TABLE_SCHEMA = DATABASE() AND TABLE_TYPE = 'BASE TABLE' ORDER BY TABLE_NAME")
                ->fetchAll(\PDO::FETCH_COLUMN);
            foreach ($tables as $t) {
                $create = $pdo->query('SHOW CREATE TABLE `' . str_replace('`', '', $t) . '`')->fetch(\PDO::FETCH_NUM)[1];
                gzwrite($gz, "-- Table $t\n" . preg_replace('/^CREATE TABLE/', 'CREATE TABLE IF NOT EXISTS', $create) . ";\n");
                $st = $pdo->query('SELECT * FROM `' . str_replace('`', '', $t) . '`', \PDO::FETCH_ASSOC);
                $batch = [];
                $cols = null;
                foreach ($st as $row) {
                    $cols ??= '(`' . implode('`,`', array_keys($row)) . '`)';
                    $batch[] = '(' . implode(',', array_map(static fn($v) => match (true) {
                        $v === null => 'NULL',
                        // Pictures (and any non-text bytes) as hex so the file imports cleanly.
                        !mb_check_encoding((string)$v, 'UTF-8') => '0x' . bin2hex((string)$v),
                        default => $pdo->quote((string)$v),
                    }, $row)) . ')';
                    if (count($batch) >= 200) {
                        gzwrite($gz, "INSERT INTO `$t` $cols VALUES\n" . implode(",\n", $batch) . ";\n");
                        $batch = [];
                    }
                }
                if ($batch) gzwrite($gz, "INSERT INTO `$t` $cols VALUES\n" . implode(",\n", $batch) . ";\n");
                gzwrite($gz, "\n");
            }
            gzwrite($gz, "SET FOREIGN_KEY_CHECKS=1;\n-- end\n");
        } finally {
            gzclose($gz);
        }
        rename($tmp, $final);

        $all = self::files();
        $keep = max(3, (int)App::cfg('backup_keep', 30));
        // Old backup FILES are removed (not data rows): only the newest [keep] are needed.
        foreach (array_slice($all, 0, max(0, count($all) - $keep)) as $old) @unlink($old);
        Db::run(
            "INSERT INTO api_state (k, v, updated_at) VALUES ('last_backup_at', ?, UTC_TIMESTAMP(3))
             ON DUPLICATE KEY UPDATE v = VALUES(v), updated_at = VALUES(updated_at)",
            [gmdate('Y-m-d H:i:s')]
        );
        Log::info('backup written: ' . basename($final) . ' (' . filesize($final) . ' bytes)');
        return $final;
    }
}
