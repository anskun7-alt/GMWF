<?php
declare(strict_types=1);

namespace Gmwf\Api;

/** Small files the API keeps for itself (schema fingerprint, key caches). */
final class State
{
    public static function dir(): string
    {
        $dir = App::$dir . '/state';
        if (!is_dir($dir)) @mkdir($dir, 0750, true);
        return $dir;
    }

    public static function read(string $name): ?string
    {
        $f = self::dir() . '/' . $name;
        return is_file($f) ? (string)file_get_contents($f) : null;
    }

    public static function write(string $name, string $value): void
    {
        $f = self::dir() . '/' . $name;
        $tmp = $f . '.' . bin2hex(random_bytes(3)) . '.tmp';
        file_put_contents($tmp, $value, LOCK_EX);
        rename($tmp, $f);
    }
}
