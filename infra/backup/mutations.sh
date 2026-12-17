#!/usr/bin/env bash
# Mutation check for lib.sh (CLAUDE.md rule 9), the shell counterpart of backend/tools/mutate.py, which mutates
# backend/ only. Each mutation breaks a copy of lib.sh in one place; selftest.sh run against that copy must report a
# FAIL. Run it through `bash infra/mutation-check.sh b2-shell`, which mounts:
#   /src/lib.sh  the library   /selftest.sh  the self-test   /fixtures  infra/backup/fixtures
# Inside the backup image, so the busybox tools production uses are the ones in play. Nothing outside /tmp is written.
# Added 2026-12-01 with the b2api/v4 key check (drill step A15).
set -uo pipefail
SRC=/src/lib.sh
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
caught=0 survived=0 broken=0

run_selftest() { LIB=$1 bash /selftest.sh > "$work/out" 2>&1; ! grep -q '^FAIL' "$work/out" && [ -s "$work/out" ]; }

# The baseline must pass, or a "caught" below means nothing.
if ! run_selftest "$SRC"; then
  grep '^FAIL' "$work/out"
  echo "BASELINE FAILS: fix the self-test before mutating"
  exit 1
fi
echo "baseline: $(grep -c '^ok:' "$work/out") assertions pass"

# mutate DESCRIPTION OLD NEW: OLD must occur exactly once in lib.sh, or the mutation itself is broken (counted, fails).
mutate() {
  local desc=$1 old=$2 new=$3 text n
  text=$(cat "$SRC"; printf x)
  text=${text%x}
  n=$(grep -cF -- "$old" "$SRC")
  if [ "$n" -ne 1 ]; then
    echo "BROKEN    $desc (the text occurs $n times)"
    broken=$((broken + 1))
    return 0
  fi
  printf '%s' "${text/"$old"/"$new"}" > "$work/lib.sh"
  if run_selftest "$work/lib.sh"; then
    echo "SURVIVED  $desc"
    survived=$((survived + 1))
  else
    echo "caught    $desc  ($(grep -m1 '^FAIL' "$work/out" | cut -c1-110))"
    caught=$((caught + 1))
  fi
}

mutate "the bucket name is not compared" \
  '  [ "$buckets" = "$bucket" ] || { echo ConfigInvalid; return 0; }' '  :'
mutate "more than one bucket passes (the count check removed)" \
  "  [ \"\$(printf '%s\\n' \"\$buckets\" | grep -c '')\" -eq 1 ] || { echo CapabilityTooBroad; return 0; }" '  :'
mutate "only the first bucket is read" \
  'then .buckets[].name' 'then .buckets[0].name'
mutate "only the last bucket is read" \
  'then .buckets[].name' 'then .buckets[-1].name'
mutate "an unrestricted key (no bucket list) passes the TooBroad check" \
  '  [ "$buckets" != N ] || { echo CapabilityTooBroad; return 0; }' '  :'
mutate "an empty bucket list is not read as unrestricted" \
  'if (.buckets == null) or (.buckets == []) then "N"' 'if (.buckets == null) then "N"'
mutate "an unknown bucket shape is not refused" \
  '  [ "$buckets" != "?" ] || { echo CapabilityUnknown; return 0; }' '  :'
mutate "a bucket entry without a name is accepted" \
  'type == "object" and (.name | type) == "string"' 'type == "object"'
mutate "capabilities are read from the old v2 path" \
  "caps=\$(jq -r '.apiInfo.storageApi.allowed.capabilities" "caps=\$(jq -r '.allowed.capabilities"
mutate "an empty capability list is accepted" \
  'if type == "array" and length > 0 and' 'if type == "array" and'
mutate "extra capabilities are not refused" \
  '  [ -z "$extra" ] || { echo CapabilityTooBroad; return 0; }' '  :'
mutate "a missing required capability is not refused" \
  '  [ -z "$missing" ] || { echo ConfigInvalid; return 0; }' '  :'
mutate "a 400 from authorize is the generic class again" \
  '    400) echo ApiRefused ;;' '    400) classify_http "$1" ;;'
mutate "check_key classifies with classify_http (the 400 case bypassed)" \
  'cls=$(classify_authorize "$code" "$out")' 'cls=$(classify_http "$code")'
mutate "check_key asks v2 again" \
  'b2api/v4/b2_authorize_account' 'b2api/v2/b2_authorize_account'
mutate "an endpoint without https:// is accepted again (the old bare-host match)" \
  '[[ $1 =~ ^https://s3\.([a-z0-9-]+)\.backblazeb2\.com/?$ ]] || return 1' \
  '[[ ${1#*://} =~ ^s3\.([a-z0-9-]+)\.backblazeb2\.com/?$ ]] || return 1'
mutate "http:// is accepted" \
  '[[ $1 =~ ^https://s3\.' '[[ $1 =~ ^https?://s3\.'

# --- added 2026-12-13 with the backup fix batch (docs/specs/2026-12-13-backup-fix-batch.md, A4) -----------------
# Delete markers: judged by the marker's own time (the amendment), the 30-day threshold, the strict name.
mutate "the marker is judged by NOW, not its own time (the amendment's mutation)" \
  '  m=$(s3_time_epoch "$3") || { echo Tampered; return 0; }' '  m=$(date -u +%s)'
mutate "a marker without a time is judged by now instead of Tampered" \
  '  m=$(s3_time_epoch "$3") || { echo Tampered; return 0; }' '  m=$(s3_time_epoch "$3") || m=$(date -u +%s)'
mutate "the threshold is exclusive (30d00h00m becomes Tampered)" \
  '-ge $((LIFECYCLE_HIDE_MIN_DAYS * 86400))' '-gt $((LIFECYCLE_HIDE_MIN_DAYS * 86400))'
mutate "the threshold is 29 days" 'LIFECYCLE_HIDE_MIN_DAYS=30' 'LIFECYCLE_HIDE_MIN_DAYS=29'
mutate "the threshold is 31 days" 'LIFECYCLE_HIDE_MIN_DAYS=30' 'LIFECYCLE_HIDE_MIN_DAYS=31'
mutate "the threshold is in hours, not days" '$((LIFECYCLE_HIDE_MIN_DAYS * 86400))' '$((LIFECYCLE_HIDE_MIN_DAYS * 3600))'
mutate "the stamp's round trip is dropped (an impossible date is accepted as its rolled-over instant)" \
  '  [ "$(date -u -d "@$e" +%Y%m%dT%H%M%SZ)" = "$s" ] || return 1' '  :'
mutate "the name pattern is not anchored at the start (a sub-folder passes)" \
  '[[ $1 =~ ^flowdesk_(' '[[ $1 =~ flowdesk_('
mutate "the name pattern is not anchored at the end (a .partial passes)" \
  '(\.r[0-9]+)?\.tar\.age$ ]]' '(\.r[0-9]+)?\.tar\.age ]]'
mutate "any prefix is a backup name (another database's dump passes)" \
  '[[ $1 =~ ^flowdesk_(' '[[ $1 =~ ^[a-z]+_('
# Not a mutation: "the stamp's Z optional" ([0-9]{6}Z?) is EQUIVALENT (measured 2026-12-13, it survived): the round
# trip compares against date's output, which always ends in Z, so a name without one still fails. Dropping the round
# trip is the mutation above, and it is caught.
mutate "the S3 time is not parsed (any text is now)" \
  '  [[ $1 =~ ^([0-9]{4}-[0-9]{2}-[0-9]{2})T([0-9]{2}:[0-9]{2}:[0-9]{2})(\.[0-9]+)?Z$ ]] || return 1' \
  '  [[ $1 =~ ^([0-9]{4}-[0-9]{2}-[0-9]{2})T([0-9]{2}:[0-9]{2}:[0-9]{2})(\.[0-9]+)?Z$ ]] || { date -u +%s; return 0; }'
mutate "the prefix is not stripped (every name is foreign)" '  rest=${2#"$1"}' '  rest=$2'
mutate "markers outside the prefix are counted (probe/ pages)" '    [ "${key#"$p"}" != "$key" ] || continue' '    :'
mutate "stored versions are judged as markers" '    [ "$kind" = D ] || continue' '    :'
mutate "a key with a tampered marker also counts as hidden" \
  "  n_h=\$( (printf '%s' \"\$h\" | sort -u; printf '%s' \"\$t\" | sort -u; printf '%s' \"\$t\" | sort -u) | sort | uniq -u | grep -c . || true)" \
  "  n_h=\$(printf '%s' \"\$h\" | sort -u | grep -c . || true)"
mutate "hidden keys are not de-duplicated" \
  "  n_h=\$( (printf '%s' \"\$h\" | sort -u;" "  n_h=\$( (printf '%s' \"\$h\";"
mutate "tampered keys are not de-duplicated" \
  "  n_t=\$(printf '%s' \"\$t\" | sort -u | grep -c . || true)" "  n_t=\$(printf '%s' \"\$t\" | grep -c . || true)"
mutate "the listing parser drops a marker's LastModified" \
  'kind != "" && $1 == "LastModified" { m = $2 }' 'kind != "" && $1 == "LastModifiedX" { m = $2 }'
# The spending cap: from the body, on every path; a wrong guess may only mislabel, never silence.
mutate "classify_s3 ignores the body (a cap is AuthRefused)" \
  '  if [ "$cls" = AuthRefused ] && body_says_cap "$2"; then cls=CapExceeded; fi' '  :'
mutate "classify_s3 reads cap words on any answer (a 500 with them pages as a cap)" \
  '  if [ "$cls" = AuthRefused ] && body_says_cap "$2"; then' '  if body_says_cap "$2"; then'
mutate "the cap pattern loses the error code form" "CAP_PATTERN='cap_exceeded|cap exceeded'" "CAP_PATTERN='cap exceeded'"
mutate "the cap pattern loses the message form" "CAP_PATTERN='cap_exceeded|cap exceeded'" "CAP_PATTERN='cap_exceeded'"
mutate "the cap match is case-sensitive" 'body_says_cap() { grep -Eqi ' 'body_says_cap() { grep -Eq '
mutate "rclone's refusal is never a cap" \
  '    if body_says_cap "$file"; then echo CapExceeded; else echo AuthRefused; fi' '    echo AuthRefused'
mutate "check_key passes no body (a capped key check is AuthRefused)" \
  'cls=$(classify_authorize "$code" "$out")' 'cls=$(classify_authorize "$code")'
mutate "the listing classifies by status only" \
  '    cls=$(classify_s3 "$code" "$page")' '    cls=$(classify_http "$code")'
mutate "authorize reads the body before the status (a 400 with cap words is CapExceeded)" \
  '    400) echo ApiRefused ;;' '    400) classify_s3 403 "${2:-/dev/null}" ;;'
mutate "CapExceeded no longer pages (exit 76)" \
  'OverBudget | CapExceeded | ApiRefused) echo "$EX_ALERT"' 'OverBudget | ApiRefused) echo "$EX_ALERT"'
mutate "ApiRefused no longer pages (exit 76)" \
  'OverBudget | CapExceeded | ApiRefused) echo "$EX_ALERT"' 'OverBudget | CapExceeded) echo "$EX_ALERT"'
# Startup ordering, bookkeeping and the opt-in.
mutate "exit 73 is retried on the long cap" \
  '[ "$rc" -ne "$EX_TRANSIENT" ] && [ "$rc" -ne "$EX_NOBOOK" ] || limit=$cap' '[ "$rc" -ne "$EX_TRANSIENT" ] || limit=$cap'
mutate "EX_NOBOOK is not 73" 'EX_NOBOOK=73' 'EX_NOBOOK=74'
mutate "bookkeeping pages on the fourth miss" 'BOOKKEEPING_ALERT_AFTER=3' 'BOOKKEEPING_ALERT_AFTER=4'
mutate "bookkeeping pages on the second miss" 'BOOKKEEPING_ALERT_AFTER=3' 'BOOKKEEPING_ALERT_AFTER=2'
mutate "bookkeeping's threshold is exclusive" '{ [ "$1" -ge "$BOOKKEEPING_ALERT_AFTER" ]; }' '{ [ "$1" -gt "$BOOKKEEPING_ALERT_AFTER" ]; }'
mutate "any non-empty value enables the scheduler" 'scheduler_enabled() { [ "$1" = true ]; }' 'scheduler_enabled() { [ -n "$1" ]; }'
mutate "the scheduler is always enabled" 'scheduler_enabled() { [ "$1" = true ]; }' 'scheduler_enabled() { :; }'
mutate "the Postgres wait gives up as if it had answered" \
  '    [ $(($(date +%s) - start)) -lt "$limit" ] || return 1' '    [ $(($(date +%s) - start)) -lt "$limit" ] || return 0'
mutate "the Postgres wait does not wait" \
  '  until psqlc -c '"'"'select 1'"'"' > /dev/null 2>&1; do' '  until :; do'
# The class a copy pages with (2026-12-16): the run's own, never a lookup of the newest row.
mutate "lookup without the own-run filter (the newest ops.backup_copy row, as before 2026-12-16)" \
  '  [ -n "$1" ] && [ -f "$1" ] && read -r cls < "$1"' \
  "  cls=\$(psqlc -c \"SELECT error_class FROM task_runs WHERE task_name = 'ops.backup_copy' ORDER BY id DESC LIMIT 1\" 2> /dev/null | head -n 1)"
mutate "the run's class is not written" \
  '  printf '"'"'%s\n'"'"' "$1" > "$COPY_CLASS_FILE"' '  :'
mutate "anything read back passes as a class (provider text pages)" \
  '  if [[ $cls =~ ^[A-Za-z]+$ ]]; then echo "$cls"; else echo Alert; fi' '  if [ -n "$cls" ]; then echo "$cls"; else echo Alert; fi'
mutate "nothing recorded pages with no class" \
  '  if [[ $cls =~ ^[A-Za-z]+$ ]]; then echo "$cls"; else echo Alert; fi' '  echo "$cls"'

echo "caught $caught, survived $survived, broken $broken"
[ "$survived" -eq 0 ] && [ "$broken" -eq 0 ]
