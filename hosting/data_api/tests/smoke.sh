#!/usr/bin/env bash
# Starts the API with PHP's built-in server against a real MariaDB and checks:
# tables create themselves, a second start changes nothing, health / auth / backup answer.
# Used by the GitHub workflow (and by hand with php + mariadb installed):
#   GMWF_DB_HOST=127.0.0.1 GMWF_DB_NAME=gmwf_test GMWF_DB_USER=root GMWF_DB_PASSWORD=root \
#   GMWF_ADMIN_TOKEN=test-admin-token-0123456789abcdef bash tests/smoke.sh
set -euo pipefail
cd "$(dirname "$0")/.."
: "${GMWF_ADMIN_TOKEN:?set GMWF_ADMIN_TOKEN}"
export GMWF_ALLOWED_ORIGINS="${GMWF_ALLOWED_ORIGINS:-https://erp.example.test}"
port=8089
base="http://127.0.0.1:$port"

php -S 127.0.0.1:$port -t public public/index.php > /tmp/gmwf_api_server.log 2>&1 &
pid=$!
trap 'kill $pid 2>/dev/null || true; echo "--- server log"; cat /tmp/gmwf_api_server.log; echo "--- api log"; cat app/logs/*.log 2>/dev/null || true' EXIT
# Wait for the port only (any HTTP call would already create the tables).
for _ in $(seq 1 30); do (echo > /dev/tcp/127.0.0.1/$port) 2>/dev/null && break; sleep 0.3; done

fail() { echo "FAIL: $*"; exit 1; }
admin=(-H "X-GMWF-Admin: $GMWF_ADMIN_TOKEN")

echo "1. first call creates the tables"
h="$(curl -s "${admin[@]}" "$base/health")"; echo "$h"
echo "$h" | grep -q '"ok":true' || fail "health not ok"
echo "$h" | grep -q '"migrationsAppliedNow":2' || fail "expected 2 migrations applied on first call"
for t in schema_migrations change_seq api_state upload_receipts api_audit pc_keys \
         school_students school_attendance school_fee_payments school_audit_logs school_media; do
  echo "$h" | grep -q "\"$t\"" || fail "table $t missing"
done

echo "2. second call: nothing to do, same schema"
h2="$(curl -s "${admin[@]}" "$base/health")"
echo "$h2" | grep -q '"migrationsAppliedNow":0' || fail "migrations ran twice"

echo "3. the state file was lost (new deploy): the database still says done"
rm -f app/state/schema.fingerprint
h3="$(curl -s "${admin[@]}" "$base/health")"
echo "$h3" | grep -q '"migrationsAppliedNow":0' || fail "migrations ran again after losing the state file"

echo "4. public health shows no details"
p="$(curl -s "$base/health")"
echo "$p" | grep -q '"tables"' && fail "public health shows tables"

echo "5. sign-in is required"
w="$(curl -s -o /dev/null -w '%{http_code}' "$base/whoami")"; [ "$w" = 401 ] || fail "whoami without token gave $w"
w="$(curl -s -o /dev/null -w '%{http_code}' -H 'Authorization: Bearer a.b.c' "$base/whoami")"; [ "$w" = 401 ] || fail "whoami with junk token gave $w"

echo "6. CORS only for the web app"
c="$(curl -s -D - -o /dev/null -X OPTIONS -H "Origin: $GMWF_ALLOWED_ORIGINS" "$base/whoami")"
echo "$c" | grep -qi "access-control-allow-origin: $GMWF_ALLOWED_ORIGINS" || fail "CORS missing for the web app"
c="$(curl -s -D - -o /dev/null -X OPTIONS -H 'Origin: https://evil.example' "$base/whoami")"
echo "$c" | grep -qi 'access-control-allow-origin' && fail "CORS allowed another site"

echo "7. admin calls need the admin token"
a="$(curl -s -o /dev/null -w '%{http_code}' -X POST "$base/admin/backup/run")"; [ "$a" = 403 ] || fail "backup without token gave $a"

echo "8. backup can be made, downloaded and imported into an empty database"
b="$(curl -s -X POST "${admin[@]}" "$base/admin/backup/run")"; echo "$b"
echo "$b" | grep -q '"ok":true' || fail "backup failed"
curl -s "${admin[@]}" -o /tmp/gmwf_backup.sql.gz "$base/admin/backup/latest"
gzip -t /tmp/gmwf_backup.sql.gz || fail "backup is not a valid gzip"
if command -v mysql >/dev/null; then
  mysql -h "$GMWF_DB_HOST" -P "${GMWF_DB_PORT:-3306}" -u "$GMWF_DB_USER" -p"$GMWF_DB_PASSWORD" -e 'CREATE DATABASE gmwf_restore_test'
  gunzip -c /tmp/gmwf_backup.sql.gz | mysql -h "$GMWF_DB_HOST" -P "${GMWF_DB_PORT:-3306}" -u "$GMWF_DB_USER" -p"$GMWF_DB_PASSWORD" gmwf_restore_test
  n="$(mysql -N -h "$GMWF_DB_HOST" -P "${GMWF_DB_PORT:-3306}" -u "$GMWF_DB_USER" -p"$GMWF_DB_PASSWORD" -e "SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA='gmwf_restore_test'")"
  [ "$n" -ge 26 ] || fail "restore has only $n tables"
  echo "restore ok: $n tables"
fi

echo "9. unknown path"
u="$(curl -s -o /dev/null -w '%{http_code}' "$base/nope")"; [ "$u" = 404 ] || fail "unknown path gave $u"

echo "ALL SMOKE CHECKS PASSED"
