<?php
// Loads the API: config, classes, error handling. Nothing here needs editing on the server.

declare(strict_types=1);

namespace Gmwf\Api;

const API_VERSION = '0.1.0';

spl_autoload_register(static function (string $class): void {
    $prefix = 'Gmwf\\Api\\';
    if (!str_starts_with($class, $prefix)) return;
    $file = __DIR__ . '/lib/' . str_replace('\\', '/', substr($class, strlen($prefix))) . '.php';
    if (is_file($file)) require $file;
});

final class App
{
    public static string $dir = '';
    /** @var array<string,mixed> */
    public static array $config = [];

    public static function run(string $appDir): void
    {
        self::$dir = $appDir;
        error_reporting(E_ALL);
        ini_set('display_errors', '0');
        set_error_handler(static function (int $no, string $msg, string $file, int $line): bool {
            if (!(error_reporting() & $no)) return false; // silenced with @ on purpose
            throw new \ErrorException($msg, 0, $no, $file, $line);
        });
        set_exception_handler(static function (\Throwable $e): void {
            $id = bin2hex(random_bytes(4));
            Log::error("[$id] " . get_class($e) . ': ' . $e->getMessage() . ' @ ' . $e->getFile() . ':' . $e->getLine());
            Http::json(['ok' => false, 'error' => 'server_error', 'errorId' => $id], 500);
        });

        self::$config = Config::load($appDir);
        Http::cors(self::$config['allowed_origins'] ?? []);
        if (($_SERVER['REQUEST_METHOD'] ?? 'GET') === 'OPTIONS') {
            http_response_code(204);
            return;
        }

        // Tables are created / updated by the API itself, never by hand.
        $schema = Migrator::ensure(Db::pdo(), $appDir . '/migrations', State::dir());

        Router::dispatch($schema);

        // Daily jobs (backup) run after the answer has been sent, so no request waits
        // and no cron job has to be set up in hPanel.
        Housekeeping::afterResponse();
    }

    /** Value from config with a default. */
    public static function cfg(string $key, mixed $default = null): mixed
    {
        return self::$config[$key] ?? $default;
    }
}
