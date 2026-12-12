<?php
declare(strict_types=1);

namespace Gmwf\Api;

/** One log file per month in app/logs (never in the web root, never shown to callers). */
final class Log
{
    public static function error(string $line): void { self::write('ERROR', $line); }
    public static function info(string $line): void { self::write('INFO', $line); }

    private static function write(string $level, string $line): void
    {
        try {
            $dir = App::$dir . '/logs';
            if (!is_dir($dir)) @mkdir($dir, 0750, true);
            @file_put_contents(
                $dir . '/api-' . gmdate('Y-m') . '.log',
                gmdate('c') . " $level $line\n",
                FILE_APPEND | LOCK_EX
            );
        } catch (\Throwable) {
            // Logging must never break an answer.
        }
    }
}
