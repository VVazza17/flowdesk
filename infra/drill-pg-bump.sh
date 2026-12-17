#!/usr/bin/env bash
# The database image bump, rehearsed on throwaway containers (spec 2026-12-17 item 2, acceptance B2). Never touches
# the flowdesk project: every container and volume here is named flowdesk-pgbump-*, created and removed by this script.
#   bash infra/drill-pg-bump.sh <file.dump> [NEW_IMAGE]      (NEW_IMAGE: default, docker-compose.yml's postgres image)
#
# One backup, three fingerprints (infra/drill-fingerprint.sql, cutoff = the backup's name stamp); all must be equal:
#   F1  restored on the dump's own image (its manifest's image=), the baseline;
#   F2  that same data directory started on NEW_IMAGE, then infra/pg-extension-update.sh: the in-place deploy;
#   F3  a fresh NEW_IMAGE container, the extension created at the dump's version, restored by infra/restore.sh, then
#       updated: a backup taken before the bump, restored after it (the version trap, docs/BACKUP.md).
# Exit 0 only when F1 = F2 = F3 and both new servers report NEW_IMAGE's versions.
set -euo pipefail

dump="${1:?usage: $0 <file.dump> [NEW_IMAGE]}"
cd "$(dirname "$0")/.."
. infra/lib.sh
[ -f "$dump" ] || fail "no such dump: $dump"
manifest="${dump%.dump}.manifest"
[ -f "$manifest" ] || fail "no manifest at $manifest"
field() { sed -n "s/^$1=//p" "$manifest" | tr -d '\r'; }
OLD_IMAGE=$(field image)
OLD_TS=$(field timescaledb_version)
NEW_IMAGE="${2:-$(sed -n 's/^x-postgres-image: &postgres-image //p' docker-compose.yml | tr -d '\r')}"
[ -n "$OLD_IMAGE" ] && [ -n "$NEW_IMAGE" ] || fail "cannot tell the old or new image"
[ "$OLD_IMAGE" != "$NEW_IMAGE" ] || fail "the dump was made on $NEW_IMAGE already: nothing to rehearse"
stamp=$(basename "$dump" .dump); stamp=${stamp##*_}
CUTOFF="${stamp:0:4}-${stamp:4:2}-${stamp:6:2}T${stamp:9:2}:${stamp:11:2}:${stamp:13:2}Z"
DB=$(field database)

P=flowdesk-pgbump
remove_own() {
  docker rm -f "$P-old" "$P-new" "$P-fresh" > /dev/null 2>&1 || true
  docker volume rm "$P-data" "$P-fresh" > /dev/null 2>&1 || true
}
remove_own   # a run that was killed leaves them behind
TMP=$(mktemp -d)
trap 'remove_own; rm -rf "$TMP"' EXIT
# A throwaway password: these containers are this script's, and it reaches them by name only (-e NAME).
cat > "$TMP/env" <<ENV
COMPOSE_PROJECT_NAME=$P
POSTGRES_USER=flowdesk
POSTGRES_DB=$DB
POSTGRES_PASSWORD=pgbump$(date +%s)
ENV
set -a; . "$TMP/env"; set +a
export FLOWDESK_ENV_FILE="$TMP/env"

start() {  # start NAME VOLUME IMAGE
  docker run -d --name "$1" -v "$2":/var/lib/postgresql/data \
    -e POSTGRES_USER -e POSTGRES_PASSWORD -e POSTGRES_DB "$3" > /dev/null
  local deadline=$((SECONDS + 120))
  # -h 127.0.0.1: the entrypoint's init server listens on the socket only; ready on TCP means really up.
  until docker exec "$1" pg_isready -q -h 127.0.0.1 -U "$POSTGRES_USER" -d postgres; do
    [ $SECONDS -lt $deadline ] || fail "$1 not ready after 120s"
    sleep 1
  done
}
psql_in() { docker exec -i "$1" psql -X -U "$POSTGRES_USER" -d "$2" -v ON_ERROR_STOP=1 -Atq "${@:3}"; }
versions() { psql_in "$1" "$DB" -c "select 'server ' || current_setting('server_version') || ', timescaledb ' || extversion from pg_extension where extname = 'timescaledb'"; }
fingerprint() { psql_in "$1" "$DB" -v cutoff="$CUTOFF" -f - < infra/drill-fingerprint.sql; }

echo "== backup $(basename "$dump") (cutoff $CUTOFF), old $OLD_IMAGE, new $NEW_IMAGE"
echo "== F1: restore on the old image"
start "$P-old" "$P-data" "$OLD_IMAGE"
bash infra/restore.sh "$dump" --db "$DB" --container "$P-old" > "$TMP/restore1" || { cat "$TMP/restore1"; fail "restore on the old image failed"; }
echo "   $(versions "$P-old")"
fingerprint "$P-old" > "$TMP/F1"

echo "== F2: the same data directory on the new image, then the extension update (the in-place deploy)"
docker stop -t 30 "$P-old" > /dev/null; docker rm "$P-old" > /dev/null
start "$P-new" "$P-data" "$NEW_IMAGE"
bash infra/pg-extension-update.sh --container "$P-new" | sed 's/^/   /'
echo "   $(versions "$P-new")"
fingerprint "$P-new" > "$TMP/F2"

echo "== F3: a fresh new-image container; the extension created at the dump's version ($OLD_TS); restore; update"
start "$P-fresh" "$P-fresh" "$NEW_IMAGE"
psql_in "$P-fresh" postgres -c "DROP DATABASE \"$DB\"" -c "CREATE DATABASE \"$DB\" TEMPLATE template0"
psql_in "$P-fresh" "$DB" -c "SET client_min_messages = warning" -c "CREATE EXTENSION timescaledb VERSION '$OLD_TS'"
bash infra/restore.sh "$dump" --db "$DB" --container "$P-fresh" > "$TMP/restore3" || { cat "$TMP/restore3"; fail "restore on the new image failed"; }
bash infra/pg-extension-update.sh --container "$P-fresh" | sed 's/^/   /'
echo "   $(versions "$P-fresh")"
fingerprint "$P-fresh" > "$TMP/F3"

echo "== fingerprints ($(wc -l < "$TMP/F1") lines each)"
sed 's/^/   /' "$TMP/F1"
want_pg=$(docker run --rm --entrypoint postgres "$NEW_IMAGE" --version | awk '{print $3}')
for f in F2 F3; do
  if ! diff -u "$TMP/F1" "$TMP/$f"; then fail "$f differs from F1"; fi
done
for c in "$P-new" "$P-fresh"; do
  [ "$(psql_in "$c" postgres -c 'show server_version')" = "$want_pg" ] || fail "$c is not on PostgreSQL $want_pg"
done
echo "OK: F1 = F2 = F3 (sha256 $(sha256sum < "$TMP/F1" | cut -c1-16)); old $OLD_IMAGE, new $NEW_IMAGE (PostgreSQL $want_pg)"
