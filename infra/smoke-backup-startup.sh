#!/usr/bin/env bash
# Backup fix batch, acceptance criterion A6 (docs/specs/2026-12-13-backup-fix-batch.md): a backup started before
# Postgres is ready loses no run, and writes its row once Postgres is up. Also: compose starts Postgres first
# (depends_on service_healthy), and Postgres down for three waits in a row pages ONCE (BookkeepingFailed), with the
# misses recorded on the next row (task_runs.bookkeeping_misses, migration 0016).
#
# Why: three scheduled catch-ups ran before Postgres answered and wrote no row (MEASURED 2026-12-03 06:14Z,
# 2026-12-05 02:31Z and 20:04Z; docs/BUILD-LOG.md addendum 2026-12-05). Docker's own restart after a reboot or a
# Docker Desktop start does not honour depends_on, so the scripts wait for Postgres themselves.
#
# SHARED HOST (CLAUDE.md; the reviewer's amendment 4, 2026-12-13): everything here runs in the smoke's OWN compose
# project, flowdesk-a6smoke, with its own env file (the repo's .env is never read), its own Postgres, volumes, network
# and ports. "Stop Postgres" stops THAT Postgres. Nothing in the flowdesk project, or any other, is stopped, restarted
# or pruned. Cleanup removes this project's containers, volumes, network and locally built images, and nothing else.
# Run from anywhere: bash infra/smoke-backup-startup.sh   (about 3 minutes, plus image builds on the first run)
set -euo pipefail
cd "$(dirname "$0")/.."
export MSYS_NO_PATHCONV=1   # Git Bash on Windows would otherwise rewrite container paths

P=flowdesk-a6smoke
[ "$P" != flowdesk ] || { echo "FAIL: refusing to run in the flowdesk project" >&2; exit 1; }
STUB=$P-stub
work=$(mktemp -d)
winpath() { cygpath -m "$1" 2> /dev/null || printf '%s' "$1"; }
fail() { echo "FAIL: $1" >&2; exit 1; }
dc() { docker compose -p "$P" --env-file "$(winpath "$work/a6.env")" "$@"; }
q() { dc exec -T postgres psql -X -q -U a6 -d a6 -v ON_ERROR_STOP=1 -tA -c "$1" < /dev/null; }

cleanup() {
  local rc=$?
  if [ "$rc" -ne 0 ]; then
    for c in "$P-early" "$P-down"; do
      docker logs "$c" > /dev/null 2>&1 && { echo "--- $c (last 15 lines):" >&2; docker logs "$c" 2>&1 | tail -n 15 >&2; }
    done
  fi
  docker rm -f "$STUB" "$P-early" "$P-down" > /dev/null 2>&1 || true
  [ -f "$work/a6.env" ] && dc down -v --remove-orphans --rmi local > /dev/null 2>&1 || true
  rm -rf "$work"
  exit "$rc"
}
trap cleanup EXIT

mkdir -p "$work/k" "$work/stub/www/cgi-bin"
: > "$work/k/recipients.txt"
# The smoke's own settings. A throwaway password, made here; loopback ports nothing else uses.
cat > "$work/a6.env" << EOF
POSTGRES_USER=a6
POSTGRES_PASSWORD=a6smoke$(date +%s)
POSTGRES_DB=a6
POSTGRES_PORT=55433
API_PORT=58000
COMPOSE_PROFILES=
BACKUP_RECIPIENTS_FILE=$(winpath "$work/k/recipients.txt")
BACKUP_SCHEDULER_ENABLED=true
BACKUP_AT=00:00
B2_BUCKET=
BACKUP_PING_URL=http://stub:8080/cgi-bin/hb/up
EOF

echo "== the smoke's own project ($P): Postgres, migrated, a throwaway age key"
dc build backup migrate > /dev/null
dc up -d postgres > /dev/null
deadline=$((SECONDS + 120))
until [ "$(docker inspect -f '{{.State.Health.Status}}' "$(dc ps -q postgres)")" = healthy ]; do
  [ $SECONDS -lt $deadline ] || fail "the smoke's Postgres never became healthy"
  sleep 2
done
dc run --rm -T migrate > /dev/null 2> "$work/err.log" || { cat "$work/err.log" >&2; fail "migrating the smoke's database"; }
[ "$(q "select count(*) from information_schema.columns where table_name = 'task_runs' and column_name in ('output_count', 'bookkeeping_misses')")" = 2 ] \
  || fail "migration 0016's columns are missing"
dc run --rm --no-deps -T -v "$(winpath "$work/k"):/k" --entrypoint sh backup -ec '
  age-keygen -o /k/age.key 2> /dev/null; age-keygen -y /k/age.key > /k/recipients.txt' > /dev/null 2> "$work/err.log"
grep -q '^age1' "$work/k/recipients.txt" || fail "no throwaway age key"
network=$(docker inspect -f '{{range $name, $_ := .NetworkSettings.Networks}}{{$name}}{{end}}' "$(dc ps -q postgres)")
case "$network" in "$P"_*) ;; *) fail "the smoke's Postgres is on $network, not its own network" ;; esac
# The monitor: busybox httpd answering any /cgi-bin/hb/... path; its -vv log is what reached it.
printf '#!/bin/sh\necho "Content-type: text/plain"\necho\necho ok\n' > "$work/stub/www/cgi-bin/hb"
chmod 755 "$work/stub/www/cgi-bin/hb"
docker run -d --name "$STUB" --network "$network" --network-alias stub -v "$(winpath "$work/stub/www"):/www:ro" \
  alpine:3.23 sh -c 'apk add --no-cache busybox-extras > /dev/null && exec busybox-extras httpd -f -p 8080 -h /www -vv' > /dev/null
echo "ok: $network"

loop() { # NAME [extra -e flags]: the scheduler as a one-off of the smoke's backup service, catching up at once
  local name=$1; shift
  dc run -d --name "$name" --no-deps -T -e BACKUP_DIR=/tmp/smoke -e BACKUP_TICK_SECONDS=1 \
    -e BACKUP_RETRY_SECONDS=2 -e BACKUP_RETRY_CAP_SECONDS=2 -e BACKUP_RETRY_LONG_CAP_SECONDS=2 "$@" \
    backup bash -c 'mkdir -p /tmp/smoke && exec /opt/backup/backup-loop.sh' > /dev/null 2> "$work/err.log"
}
pg_start() {
  dc start postgres > /dev/null
  deadline=$((SECONDS + 120))
  until [ "$(docker inspect -f '{{.State.Health.Status}}' "$(dc ps -q postgres)")" = healthy ]; do
    [ $SECONDS -lt $deadline ] || fail "the smoke's Postgres did not come back"
    sleep 2
  done
}

echo "== A6: a backup that starts while Postgres is DOWN waits, then writes its row once Postgres is up (no run lost)"
dc stop postgres > /dev/null
loop "$P-early" -e BACKUP_PG_WAIT_SECONDS=180 -e BACKUP_PING_URL=http://stub:8080/cgi-bin/hb/early
sleep 20   # the run is due at once (no backup on disk) and is now waiting for Postgres
docker inspect -f '{{.State.Running}}' "$P-early" | grep -q true || fail "the scheduler exited while Postgres was down"
! docker logs "$P-early" 2>&1 | grep -q '"event":"backup_succeeded"' || fail "a backup succeeded with Postgres down"
t_up=$(date -u +%s)
pg_start
deadline=$((SECONDS + 120))
until docker logs "$P-early" 2>&1 | grep -q '"event":"backup_succeeded"'; do
  [ $SECONDS -lt $deadline ] || fail "no backup_succeeded within 120 s of Postgres coming back"
  sleep 2
done
logs=$(docker logs "$P-early" 2>&1)
[ "$(printf '%s\n' "$logs" | grep -c '"event":"backup_succeeded"')" = 1 ] || fail "expected exactly one backup"
! printf '%s\n' "$logs" | grep -q '"event":"backup_bookkeeping_failed"\|"event":"bookkeeping_missed"' || fail "the run gave up instead of waiting"
[ "$(q "select count(*) || ' ' || min(status) || ' ' || coalesce(min(bookkeeping_misses)::text, 'NULL') from task_runs where task_name = 'ops.backup'")" = "1 succeeded 0" ] \
  || fail "expected one succeeded ops.backup row with 0 misses, got: $(q "select status, bookkeeping_misses from task_runs where task_name = 'ops.backup'")"
started=$(q "select extract(epoch from started_at)::bigint from task_runs where task_name = 'ops.backup'")
[ "$started" -ge $((t_up - 5)) ] || fail "the row was written before Postgres was started (clock check)"
docker rm -f "$P-early" > /dev/null
echo "ok: started with Postgres down, waited, then exactly one succeeded row once it was up"

echo "== Postgres down for three waits in a row: exit 73 each time, the THIRD pages once (BookkeepingFailed)"
dc stop postgres > /dev/null
loop "$P-down" -e BACKUP_PG_WAIT_SECONDS=3 -e BACKUP_PING_URL=http://stub:8080/cgi-bin/hb/down
deadline=$((SECONDS + 90))
until [ "$(docker logs "$P-down" 2>&1 | grep -c '"event":"bookkeeping_missed".*"step":"backup"')" -ge 5 ]; do
  [ $SECONDS -lt $deadline ] || fail "fewer than 5 missed attempts in 90 s"
  sleep 2
done
n_sig=$(docker logs "$STUB" 2>&1 | grep -c 'url:/cgi-bin/hb/down/fail' || true)
[ "$n_sig" = 1 ] || fail "5+ misses in a row should have told the monitor exactly once, got $n_sig"
docker logs "$P-down" 2>&1 | grep -q '"event":"bookkeeping_fail_signalled".*"step":"backup"' || fail "the signal should be logged for the backup step"
first_sig=$(docker logs "$P-down" 2>&1 | grep -n '"event":"bookkeeping_fail_signalled"' | head -1 | cut -d: -f1)
third=$(docker logs "$P-down" 2>&1 | grep -n '"event":"bookkeeping_missed".*"consecutive":"3"' | head -1 | cut -d: -f1)
[ -n "$third" ] && [ "$first_sig" -gt "$third" ] || fail "the signal should follow the third miss"
! docker logs "$P-down" 2>&1 | grep -n '"event":"bookkeeping_missed".*"consecutive":"2"' | awk -F: -v s="$first_sig" '$1 > s' | grep -q . \
  || fail "the counter reset while Postgres was still down"
misses=$(docker logs "$P-down" 2>&1 | grep '"event":"bookkeeping_missed".*"step":"backup"' | tail -1 | sed 's/.*"consecutive":"\([0-9]*\)".*/\1/')
pg_start
deadline=$((SECONDS + 120))
until docker logs "$P-down" 2>&1 | grep -q '"event":"backup_succeeded"'; do
  [ $SECONDS -lt $deadline ] || fail "no backup once Postgres came back"
  sleep 2
done
got=$(q "select bookkeeping_misses from task_runs where task_name = 'ops.backup' order by id desc limit 1")
[ "$got" -ge "$misses" ] && [ "$got" -ge 3 ] || fail "the row after the outage should record at least $misses misses, got $got"
[ "$(docker logs "$STUB" 2>&1 | grep -c 'url:/cgi-bin/hb/down/fail' || true)" = 1 ] || fail "recovery must not signal again"
docker rm -f "$P-down" > /dev/null
echo "ok: $misses+ misses, one BookkeepingFailed signal, and the next row records bookkeeping_misses=$got"

echo "== compose starts Postgres before the backup service (depends_on service_healthy)"
dc stop postgres > /dev/null
dc up -d backup > /dev/null 2> "$work/err.log" || { cat "$work/err.log" >&2; fail "up -d backup"; }
[ "$(docker inspect -f '{{.State.Health.Status}}' "$(dc ps -q postgres)")" = healthy ] || fail "up -d backup returned before Postgres was healthy"
pg_at=$(docker inspect -f '{{.State.StartedAt}}' "$(dc ps -q postgres)")
bk_at=$(docker inspect -f '{{.State.StartedAt}}' "$(dc ps -q backup)")
[[ "$bk_at" > "$pg_at" ]] || fail "backup started ($bk_at) before Postgres ($pg_at)"
echo "ok: Postgres started $pg_at and was healthy before backup started $bk_at"

echo "OK: backup startup smoke passed (A6: a run started with Postgres down waits and writes its one row; three misses page once and are recorded; compose orders the start; only project $P was touched)"
