<?php
declare(strict_types=1);

namespace Gmwf\Api;

use PDO;

/**
 * Creates and updates the tables by itself (user, 2026-12-12: "tables create by themselves").
 *
 * - Every file in app/migrations (`NNN_name.sql`) runs once, in name order, and is recorded in
 *   `schema_migrations` with its checksum.
 * - Checked on every request, but cheaply: a fingerprint of the migration files is kept in
 *   app/state; only when it differs (= a new deploy brought new files) is the database asked.
 * - Two requests at once: a database lock lets one run the migrations, the other waits.
 * - Statements are written so a half-finished file can safely run again (IF NOT EXISTS).
 * - A file that already ran is never run again, even if edited: add a new file instead.
 *   An edited file is reported by /health so it is noticed.
 */
final class Migrator
{
    /** @return array{version:string, applied:int, changed:list<string>} */
    public static function ensure(PDO $pdo, string $dir, string $stateDir): array
    {
        $files = glob($dir . '/*.sql') ?: [];
        sort($files, SORT_STRING);
        $fingerprint = hash('sha256', implode("\n", array_map(
            static fn(string $f) => basename($f) . ':' . hash_file('sha256', $f),
            $files
        )));
        $latest = $files ? basename(end($files), '.sql') : 'none';

        $known = State::read('schema.fingerprint');
        if ($known === $fingerprint) {
            return ['version' => $latest, 'applied' => 0, 'changed' => self::changedList()];
        }

        if (!Db::lock('gmwf_migrate', 60)) {
            Http::json(['ok' => false, 'error' => 'busy_updating_tables'], 503);
            exit;
        }
        try {
            $pdo->exec('CREATE TABLE IF NOT EXISTS schema_migrations (
                name VARCHAR(190) NOT NULL PRIMARY KEY,
                checksum CHAR(64) NOT NULL,
                applied_at DATETIME(3) NOT NULL
            ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci');

            $done = [];
            foreach ($pdo->query('SELECT name, checksum FROM schema_migrations')->fetchAll() as $r) {
                $done[$r['name']] = $r['checksum'];
            }

            $applied = 0;
            $changed = [];
            foreach ($files as $file) {
                $name = basename($file);
                $sum = hash_file('sha256', $file);
                if (isset($done[$name])) {
                    if ($done[$name] !== $sum) $changed[] = $name;
                    continue;
                }
                foreach (self::statements((string)file_get_contents($file)) as $sql) {
                    Db::guard($sql);
                    $pdo->exec($sql);
                }
                $st = $pdo->prepare('INSERT INTO schema_migrations (name, checksum, applied_at) VALUES (?, ?, UTC_TIMESTAMP(3))');
                $st->execute([$name, $sum]);
                Log::info("migration applied: $name");
                $applied++;
            }
            State::write('schema.changed', implode("\n", $changed));
            State::write('schema.fingerprint', $fingerprint);
            return ['version' => $latest, 'applied' => $applied, 'changed' => $changed];
        } finally {
            Db::unlock('gmwf_migrate');
        }
    }

    /** @return list<string> */
    private static function changedList(): array
    {
        $s = trim((string)State::read('schema.changed'));
        return $s === '' ? [] : explode("\n", $s);
    }

    /**
     * Splits a file into statements: a statement ends with ";" at the end of a line.
     * Lines starting with "--" are comments. (Keep ";" out of strings in migrations.)
     * @return list<string>
     */
    public static function statements(string $sql): array
    {
        $out = [];
        $buf = '';
        foreach (preg_split('/\R/', $sql) ?: [] as $line) {
            if (preg_match('/^\s*--/', $line)) continue;
            $buf .= $line . "\n";
            if (preg_match('/;\s*$/', $line)) {
                $stmt = trim(preg_replace('/;\s*$/', '', trim($buf)) ?? '');
                if ($stmt !== '') $out[] = $stmt;
                $buf = '';
            }
        }
        if (trim($buf) !== '') $out[] = trim($buf);
        return $out;
    }
}
