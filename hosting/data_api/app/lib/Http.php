<?php
declare(strict_types=1);

namespace Gmwf\Api;

final class Http
{
    /** @param array<string,mixed> $body */
    public static function json(array $body, int $status = 200): void
    {
        if (!headers_sent()) {
            http_response_code($status);
            header('Content-Type: application/json; charset=utf-8');
            header('Cache-Control: no-store');
        }
        echo json_encode($body, JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES);
    }

    /** Only the web app's own addresses may call from a browser. */
    public static function cors(array $allowed): void
    {
        $origin = $_SERVER['HTTP_ORIGIN'] ?? '';
        if ($origin === '' || !in_array($origin, $allowed, true)) return;
        header('Access-Control-Allow-Origin: ' . $origin);
        header('Vary: Origin');
        header('Access-Control-Allow-Methods: GET, POST, OPTIONS');
        header('Access-Control-Allow-Headers: Authorization, Content-Type, X-GMWF-PC, X-GMWF-App-Version');
        header('Access-Control-Max-Age: 600');
    }

    public static function method(): string
    {
        return strtoupper($_SERVER['REQUEST_METHOD'] ?? 'GET');
    }

    /** Path after the API's own folder, e.g. "/health". */
    public static function path(): string
    {
        $uri = parse_url($_SERVER['REQUEST_URI'] ?? '/', PHP_URL_PATH) ?: '/';
        // The API's folder below the site's document root ('' for a subdomain of its own,
        // '/data' when it lives in public_html/data of the main domain).
        $root = realpath((string)($_SERVER['DOCUMENT_ROOT'] ?? '')) ?: '';
        $self = realpath(dirname((string)($_SERVER['SCRIPT_FILENAME'] ?? ''))) ?: '';
        $base = ($root !== '' && $self !== '' && str_starts_with($self, $root))
            ? rtrim(str_replace('\\', '/', substr($self, strlen($root))), '/')
            : '';
        if ($base !== '' && str_starts_with($uri, $base)) $uri = substr($uri, strlen($base));
        if (str_starts_with($uri, '/index.php')) $uri = substr($uri, 10);
        return '/' . trim($uri, '/');
    }

    public static function header(string $name): string
    {
        $key = 'HTTP_' . strtoupper(str_replace('-', '_', $name));
        $v = $_SERVER[$key] ?? '';
        if ($v === '' && $name === 'Authorization') {
            $v = $_SERVER['REDIRECT_HTTP_AUTHORIZATION'] ?? '';
        }
        return trim((string)$v);
    }

    /** @return array<string,mixed> */
    public static function body(int $maxBytes = 2_000_000): array
    {
        $raw = file_get_contents('php://input', false, null, 0, $maxBytes + 1) ?: '';
        if (strlen($raw) > $maxBytes) {
            self::json(['ok' => false, 'error' => 'too_large'], 413);
            exit;
        }
        if (self::header('Content-Encoding') === 'gzip') {
            $raw = gzdecode($raw);
            if ($raw === false) {
                self::json(['ok' => false, 'error' => 'bad_gzip'], 400);
                exit;
            }
        }
        if ($raw === '') return [];
        $data = json_decode($raw, true);
        if (!is_array($data)) {
            self::json(['ok' => false, 'error' => 'bad_json'], 400);
            exit;
        }
        return $data;
    }

    /** Admin calls (health detail, backups) carry the admin token from the GitHub secrets. */
    public static function isAdmin(): bool
    {
        $token = (string)App::cfg('admin_token', '');
        $given = self::header('X-GMWF-Admin');
        return strlen($token) >= 24 && $given !== '' && hash_equals($token, $given);
    }
}
