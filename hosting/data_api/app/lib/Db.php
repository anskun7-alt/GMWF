<?php
declare(strict_types=1);

namespace Gmwf\Api;

use PDO;

/**
 * The one database connection. Prepared statements only.
 * Rows are never removed: DELETE / DROP / TRUNCATE are refused here and in migrations
 * (a delete in GMWF is a `deleted_at` mark).
 */
final class Db
{
    private static ?PDO $pdo = null;

    public static function pdo(): PDO
    {
        if (self::$pdo !== null) return self::$pdo;
        $c = App::$config;
        $dsn = sprintf('mysql:host=%s;port=%d;dbname=%s;charset=utf8mb4', $c['db_host'], $c['db_port'], $c['db_name']);
        try {
            self::$pdo = new PDO($dsn, (string)$c['db_user'], (string)($c['db_password'] ?? ''), [
                PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION,
                PDO::ATTR_DEFAULT_FETCH_MODE => PDO::FETCH_ASSOC,
                PDO::ATTR_EMULATE_PREPARES => false,
                PDO::ATTR_TIMEOUT => 10,
            ]);
        } catch (\PDOException $e) {
            Log::error('database connect failed: ' . $e->getMessage());
            Http::json(['ok' => false, 'error' => 'database_unreachable'], 503);
            exit;
        }
        self::$pdo->exec("SET time_zone = '+00:00'");
        self::$pdo->exec("SET SESSION sql_mode = 'STRICT_ALL_TABLES,NO_ENGINE_SUBSTITUTION'");
        return self::$pdo;
    }

    /** @param array<int|string,mixed> $params */
    public static function run(string $sql, array $params = []): \PDOStatement
    {
        self::guard($sql);
        $st = self::pdo()->prepare($sql);
        $st->execute($params);
        return $st;
    }

    /** @param array<int|string,mixed> $params @return array<int,array<string,mixed>> */
    public static function all(string $sql, array $params = []): array
    {
        return self::run($sql, $params)->fetchAll();
    }

    /** @param array<int|string,mixed> $params */
    public static function value(string $sql, array $params = []): mixed
    {
        $v = self::run($sql, $params)->fetchColumn();
        return $v === false ? null : $v;
    }

    public static function guard(string $sql): void
    {
        if (preg_match('/^\s*(DELETE|DROP|TRUNCATE)\b/i', $sql) || preg_match('/\b(DROP\s+(TABLE|DATABASE|COLUMN)|TRUNCATE\s+TABLE)\b/i', $sql)) {
            throw new \RuntimeException('Refused: GMWF never deletes rows or tables.');
        }
    }

    /** Named lock (released by the caller). False when not got within [$wait] seconds. */
    public static function lock(string $name, int $wait = 30): bool
    {
        return (int)self::value('SELECT GET_LOCK(?, ?)', [$name, $wait]) === 1;
    }

    public static function unlock(string $name): void
    {
        self::value('SELECT RELEASE_LOCK(?)', [$name]);
    }
}
