#!/usr/bin/env bash
# Migration files may only ADD things. Fails on DROP / DELETE / TRUNCATE / RENAME outside comments.
set -euo pipefail
dir="$(cd "$(dirname "$0")/../app/migrations" && pwd)"
bad=0
for f in "$dir"/*.sql; do
  if grep -v '^\s*--' "$f" | grep -inE '\b(DROP|DELETE|TRUNCATE|RENAME)\b' ; then
    echo "::error file=$f::migration removes or renames something (not allowed)"
    bad=1
  fi
  name="$(basename "$f")"
  if ! [[ "$name" =~ ^[0-9]{3}_[a-z0-9_]+\.sql$ ]]; then
    echo "::error file=$f::migration name must look like 012_what_it_does.sql"
    bad=1
  fi
done
exit $bad
