<?php
declare(strict_types=1);

namespace Gmwf\Api;

/** A caller who may not do this. [reason] goes back to the app as `error`. */
final class AuthError extends \RuntimeException
{
    public function __construct(public readonly string $reason, public readonly int $status = 401)
    {
        parent::__construct($reason);
    }
}
