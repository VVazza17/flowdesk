#!/usr/bin/env bash
# Update the TimescaleDB extension, after an image bump, in every database that has it (docs/RUNBOOK-IMAGE-CVE.md,
# "The database image"; spec 2026-12-17 item 2). A new image ships the old extension's library as well, so the
# database starts on its old version; this moves each database to the image's default version.
#   bash infra/pg-extension-update.sh [--container NAME]
# --container targets a named container instead of the compose postgres service. FLOWDESK_ENV_FILE as in restore.sh.
#
# Idempotent: a database already at the default is reported and left alone. Each ALTER runs in a fresh session
# (psql -X, one command), because TimescaleDB requires ALTER EXTENSION ... UPDATE to be a session's first command.
set -euo pipefail

container=""
while [ $# -gt 0 ]; do
  case "$1" in
    --container) container="${2:?--container needs a name}"; shift 2 ;;
    *) echo "usage: $0 [--container NAME]" >&2; exit 2 ;;
  esac
done

cd "$(dirname "$0")/.."
env_file=${FLOWDESK_ENV_FILE:-./.env}
set -a; . "$env_file"; set +a
. infra/lib.sh

pg() {
  if [ -n "$container" ]; then docker exec -i "$container" "$@"
  else docker compose --env-file "$env_file" exec -T postgres "$@"; fi
}
q() { pg psql -X -U "$POSTGRES_USER" -d "$1" -v ON_ERROR_STOP=1 -tA -c "$2"; }

default=$(q postgres "select default_version from pg_available_extensions where name = 'timescaledb'")
[ -n "$default" ] || fail "this image offers no timescaledb extension"
echo "server $(q postgres "show server_version"), timescaledb default $default"
dbs=$(q postgres "select datname from pg_database where datallowconn and datname <> 'template0' order by 1")
for db in $dbs; do
  have=$(q "$db" "select extversion from pg_extension where extname = 'timescaledb'")
  [ -n "$have" ] || continue
  if [ "$have" = "$default" ]; then
    echo "$db: timescaledb $have (current)"
    continue
  fi
  q "$db" "ALTER EXTENSION timescaledb UPDATE" > /dev/null
  now=$(q "$db" "select extversion from pg_extension where extname = 'timescaledb'")
  [ "$now" = "$default" ] || fail "$db: timescaledb is $now after the update, expected $default"
  echo "$db: timescaledb $have -> $now"
done
