<?php
declare(strict_types=1);

namespace Gmwf\Api;

/** Outgoing HTTPS (Google certificates, Firestore account read). */
final class Net
{
    /**
     * @param list<string> $headers
     * @return array{0:string,1:string,2:int} body, raw response headers, status
     */
    public static function get(string $url, array $headers = [], int $timeout = 10): array
    {
        $ch = curl_init($url);
        $respHeaders = '';
        curl_setopt_array($ch, [
            CURLOPT_RETURNTRANSFER => true,
            CURLOPT_TIMEOUT => $timeout,
            CURLOPT_CONNECTTIMEOUT => 5,
            CURLOPT_HTTPHEADER => $headers,
            CURLOPT_SSL_VERIFYPEER => true,
            CURLOPT_HEADERFUNCTION => static function ($ch, string $h) use (&$respHeaders): int {
                $respHeaders .= $h;
                return strlen($h);
            },
        ]);
        $body = curl_exec($ch);
        $status = (int)curl_getinfo($ch, CURLINFO_HTTP_CODE);
        $err = curl_error($ch);
        curl_close($ch);
        if ($body === false) throw new \RuntimeException("request failed: $err");
        return [(string)$body, $respHeaders, $status];
    }
}
