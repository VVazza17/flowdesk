#!/usr/bin/env bash
# The scheduler: runs inside the backup container as the postgres user. Every 30 seconds it asks two
# questions. Is a backup due? Is an off-box copy pending? Runbook: docs/BACKUP.md
#
# DECISION: a loop here, not Celery Beat. The backup needs pg_dump 16 (the server's own version, so its
# archives restore on this image), and the worker image is the Python base. It is also the same reasoning
# as the heartbeat sender: a separate container whose failures the health machinery can see, because it
# writes the same task_runs table.
#
# Local first, off-box second, as two independent steps. A backup succeeds when it is encrypted and kept in
# /backups. The copy to Backblaze B2 is retried on its own, so B2 or the network being away is a failed copy,
# never a failed backup, and the copy catches up by itself when they are back.
set -uo pipefail
here=$(dirname "$0")
# shellcheck source=lib.sh
. "$here/lib.sh"

BACKUP_DIR=${BACKUP_DIR:-/backups}
TICK=${BACKUP_TICK_SECONDS:-30}
# The *_SECONDS variants exist for the smoke test, which cannot wait minutes. Production uses the minutes.
RETRY_BASE=${BACKUP_RETRY_SECONDS:-$(( ${BACKUP_RETRY_MINUTES:-15} * 60 ))}
# Two caps, by whether a retry can help (lib.sh, exit_code_for_class): a destination that cannot be reached is
# retried soon (RETRY_CAP, 30 minutes) because the network coming back changes the outcome; the rest back off to
# the long cap (6 hours). Failures nothing but an edit can fix (exit 78) are not retried before the next slot.
RETRY_CAP=${BACKUP_RETRY_CAP_SECONDS:-$(( ${BACKUP_RETRY_CAP_MINUTES:-30} * 60 ))}
RETRY_LONG_CAP=${BACKUP_RETRY_LONG_CAP_SECONDS:-$(( ${BACKUP_RETRY_LONG_CAP_MINUTES:-360} * 60 ))}

# The opt-in (lib.sh, scheduler_enabled): without BACKUP_SCHEDULER_ENABLED=true in this machine's .env the scheduler
# never starts. It records that once, so /health/data reads not_configured, and then idles: exiting would only be
# restarted (restart: unless-stopped), and a `docker compose run backup` on the laptop just waits to be stopped.
if ! scheduler_enabled "${BACKUP_SCHEDULER_ENABLED:-}"; then
  jlog warning backup_scheduler_disabled \
    "detail=BACKUP_SCHEDULER_ENABLED is not true: no backups from this container. Set it in .env on the machine that runs the stack (docs/BACKUP.md)"
  task_skipped ops.backup SchedulerDisabled "BACKUP_SCHEDULER_ENABLED is not true on this machine" > /dev/null 2>&1 || true
  trap 'exit 0' TERM INT
  while :; do
    sleep 3600 &
    wait $! || true
  done
fi

if ! slot=$(slot_seconds "${BACKUP_AT:-03:00}"); then
  jlog error backup_config_invalid "detail=BACKUP_AT must be HH:MM (24-hour), got ${BACKUP_AT:-}"
  exit 1
fi
jlog info backup_scheduler_started "at=${BACKUP_AT:-03:00}" "tz=${TZ:-UTC}" \
  "offbox=$([ -n "${B2_BUCKET:-}" ] && echo b2 || echo not_configured)"

stop=0
trap 'stop=1' TERM INT

backup_delay=$RETRY_BASE
copy_delay=$RETRY_BASE
next_backup_try=0
next_copy_try=0
copy_pending=1   # on start: a restart is also a catch-up, and the copy only sends what the bucket lacks
# DECISION: an alert-class failure (exit 76: AuthRefused, CapabilityTooBroad, NotLocked, Tampered, OverBudget,
# CapExceeded, ApiRefused; lib.sh) tells the monitor once per occurrence, held here in memory like the other flags, and does not lean on the
# provider to deduplicate. An occurrence ends with the next successful copy. The flag is set only when the monitor
# ACCEPTED the signal, so a signal lost to a bad network is tried again on the next attempt. A container restart
# forgets it and may signal once more. Never through /health/ready (ADR-0008 section 4).
alert_signalled=0
# Attempts in a row, per step, that could not write their task_runs row (exit 73, lib.sh). Each step's next row
# records its count (task_runs.bookkeeping_misses, /health/data); the third in a row tells the monitor, once, as
# BookkeepingFailed, until that step writes a row again. In memory, like the flags above.
declare -A bk=([backup]=0 [copy]=0) bk_sig=([backup]=0 [copy]=0)
note_bookkeeping() { # STEP RC
  if [ "$2" -ne "$EX_NOBOOK" ]; then
    bk[$1]=0
    bk_sig[$1]=0
    return 0
  fi
  bk[$1]=$((bk[$1] + 1))
  jlog warning bookkeeping_missed "step=$1" "consecutive=${bk[$1]}"
  if bookkeeping_alert_due "${bk[$1]}" && [ "${bk_sig[$1]}" -eq 0 ] && [ -n "${BACKUP_PING_URL:-}" ]; then
    if signal_monitor_fail "$BACKUP_PING_URL" BookkeepingFailed; then
      bk_sig[$1]=1
      jlog warning bookkeeping_fail_signalled "step=$1" "detail=the monitor was told, once, until this step writes a row"
    else
      jlog warning bookkeeping_fail_signal_failed "step=$1" "detail=the monitor did not accept the failure signal; will try again"
    fi
  fi
}

while [ "$stop" -eq 0 ]; do
  now=$(date +%s)

  last=$(latest_backup_epoch "$BACKUP_DIR")
  if backup_due "$now" "$(local_seconds_of_day)" "$slot" "$last" && [ "$now" -ge "$next_backup_try" ]; then
    TASK_BOOKKEEPING_MISSES=${bk[backup]} "$here/run-backup.sh"
    rc=$?
    note_bookkeeping backup "$rc"
    if [ "$rc" -eq 0 ]; then
      backup_delay=$RETRY_BASE
      next_backup_try=0
      copy_pending=1
      next_copy_try=0
    else
      next_slot=$(( $(last_slot_epoch "$now" "$(local_seconds_of_day)" "$slot") + 86400 ))
      read -r next_backup_try backup_delay < <(retry_plan "$rc" "$now" "$backup_delay" "$RETRY_BASE" "$RETRY_CAP" "$RETRY_LONG_CAP" "$next_slot")
      if [ "$rc" -eq "$EX_CONFIG" ]; then
        jlog warning backup_not_retried "detail=a configuration problem; no retry before the next slot. Fix it, then docker compose restart backup to retry now"
      else
        jlog warning backup_will_retry "in_seconds=$((next_backup_try - now))"
      fi
    fi
  fi

  if [ "$copy_pending" -eq 1 ] && [ "$now" -ge "$next_copy_try" ] && ls "$BACKUP_DIR"/*.tar.age > /dev/null 2>&1; then
    # A fresh, empty file per run: the run writes its own class here (lib.sh, record_run_class / copy_run_class).
    class_file=$(mktemp /tmp/copy-class.XXXXXX)
    COPY_CLASS_FILE=$class_file TASK_BOOKKEEPING_MISSES=${bk[copy]} "$here/run-copy.sh"
    rc=$?
    run_class=$(copy_run_class "$class_file")
    rm -f "$class_file"
    note_bookkeeping copy "$rc"
    if [ "$rc" -eq 0 ]; then
      copy_pending=0
      copy_delay=$RETRY_BASE
      alert_signalled=0
    else
      if [ "$rc" -eq "$EX_ALERT" ] && [ "$alert_signalled" -eq 0 ] && [ -n "${BACKUP_PING_URL:-}" ]; then
        # The class THIS run recorded (a class name, never provider text), read above from its own file.
        cls=$run_class
        if signal_monitor_fail "$BACKUP_PING_URL" "$cls"; then
          alert_signalled=1
          jlog warning copy_fail_signalled "error_class=$cls" "detail=the monitor was told, once, until a copy succeeds"
        else
          jlog warning copy_fail_signal_failed "error_class=$cls" "detail=the monitor did not accept the failure signal; will try again"
        fi
      fi
      next_slot=$(( $(last_slot_epoch "$now" "$(local_seconds_of_day)" "$slot") + 86400 ))
      read -r next_copy_try copy_delay < <(retry_plan "$rc" "$now" "$copy_delay" "$RETRY_BASE" "$RETRY_CAP" "$RETRY_LONG_CAP" "$next_slot")
      if [ "$rc" -eq "$EX_CONFIG" ]; then
        jlog warning copy_not_retried "detail=a configuration problem; no retry before the next slot. Fix it, then docker compose restart backup to retry now"
      else
        jlog warning copy_will_retry "in_seconds=$((next_copy_try - now))"
      fi
    fi
  fi

  # `sleep & wait` so a stop signal ends the sleep at once instead of after up to TICK seconds.
  sleep "$TICK" &
  wait $! || true
done
jlog info backup_scheduler_stopped
