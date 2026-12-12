<?php
// GMWF Data API — the only door to the MySQL database (plan: docs/SCHOOL_SQL_PLAN_2026-12-12.md).
//
// This folder is the web root (public_html/<subdomain>). Everything else (code, config,
// migrations, backups, logs) lives in the private "app" folder outside the web root.
// _where.php is written by the deploy workflow and says where that folder is,
// relative to this one. Locally / in CI the app folder sits next to this one.

declare(strict_types=1);

$where = __DIR__ . '/_where.php';
$appDir = is_file($where) ? (require $where) : '../app';
$appDir = str_starts_with($appDir, '/') ? $appDir : __DIR__ . '/' . $appDir;

require rtrim($appDir, '/') . '/bootstrap.php';

\Gmwf\Api\App::run(rtrim($appDir, '/'));
