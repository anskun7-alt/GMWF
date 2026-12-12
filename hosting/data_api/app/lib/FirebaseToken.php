<?php
declare(strict_types=1);

namespace Gmwf\Api;

/**
 * Checks a Firebase sign-in token (the same token the app already has after login) with
 * Google's public certificates. No Firebase key is needed on Hostinger, and it uses no
 * Firestore quota. Certificates are cached for as long as Google says (Cache-Control).
 */
final class FirebaseToken
{
    private const CERTS_URL = 'https://www.googleapis.com/robot/v1/metadata/x509/securetoken@system.gserviceaccount.com';
    private const LEEWAY = 60; // seconds of clock difference allowed

    /** @return array<string,mixed> the token's claims (uid in `sub`) */
    public static function verify(string $jwt, string $projectId): array
    {
        $parts = explode('.', $jwt);
        if (count($parts) !== 3) throw new AuthError('token_malformed');
        [$h64, $p64, $s64] = $parts;
        $header = json_decode(self::b64($h64), true);
        $claims = json_decode(self::b64($p64), true);
        $sig = self::b64($s64);
        if (!is_array($header) || !is_array($claims)) throw new AuthError('token_malformed');
        if (($header['alg'] ?? '') !== 'RS256') throw new AuthError('token_alg');

        $kid = (string)($header['kid'] ?? '');
        $cert = self::certs()[$kid] ?? null;
        if ($cert === null) {
            $cert = self::certs(true)[$kid] ?? null; // Google rotated the keys
            if ($cert === null) throw new AuthError('token_key_unknown');
        }
        $ok = openssl_verify("$h64.$p64", $sig, $cert, OPENSSL_ALGO_SHA256);
        if ($ok !== 1) throw new AuthError('token_signature');

        $now = time();
        if (($claims['aud'] ?? '') !== $projectId) throw new AuthError('token_project');
        if (($claims['iss'] ?? '') !== 'https://securetoken.google.com/' . $projectId) throw new AuthError('token_issuer');
        if ((int)($claims['exp'] ?? 0) < $now - self::LEEWAY) throw new AuthError('token_expired');
        if ((int)($claims['iat'] ?? PHP_INT_MAX) > $now + self::LEEWAY) throw new AuthError('token_future');
        if ((int)($claims['auth_time'] ?? PHP_INT_MAX) > $now + self::LEEWAY) throw new AuthError('token_future');
        if (!is_string($claims['sub'] ?? null) || $claims['sub'] === '') throw new AuthError('token_no_user');
        return $claims;
    }

    /** @return array<string,string> kid => PEM certificate */
    private static function certs(bool $refresh = false): array
    {
        if (!$refresh) {
            $cached = json_decode((string)State::read('google_certs.json'), true);
            if (is_array($cached) && ($cached['until'] ?? 0) > time() && is_array($cached['certs'] ?? null)) {
                return $cached['certs'];
            }
        }
        [$body, $headers] = Net::get(self::CERTS_URL);
        $certs = json_decode($body, true);
        if (!is_array($certs) || !$certs) throw new AuthError('token_certs_unavailable');
        $maxAge = 3600;
        if (preg_match('/max-age=(\d+)/i', $headers, $m)) $maxAge = max(300, (int)$m[1]);
        State::write('google_certs.json', json_encode(['until' => time() + $maxAge, 'certs' => $certs]));
        return $certs;
    }

    private static function b64(string $s): string
    {
        return (string)base64_decode(strtr($s, '-_', '+/') . str_repeat('=', (4 - strlen($s) % 4) % 4), true);
    }
}
