#!/usr/bin/env bash
# Shared by the backup container's scripts. Source it; it has no side effects on load.
# Runbook: docs/BACKUP.md

# One JSON object per line on stdout, like the rest of the stack. Values have quotes, backslashes and
# newlines stripped and are cut to 300 characters, so a stray error text can never break the line.
#   jlog LEVEL EVENT [key=value ...]
jlog() {
  local level=$1 event=$2 out="" kv k v
  shift 2
  for kv in "$@"; do
    k=${kv%%=*}
    v=${kv#*=}
    v=$(printf '%s' "$v" | tr -d '"\\\r' | tr '\n' ' ' | cut -c1-300)
    out+=",\"$k\":\"$v\""
  done
  printf '{"event":"%s","level":"%s","timestamp":"%s"%s}\n' "$event" "$level" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$out"
}

# --- time and scheduling (pure arithmetic apart from the two `date` readers) -----------------------

# Seconds since the epoch for the UTC stamp inside a backup file name (db_20261108T033000Z.tar.age).
name_epoch() {
  local base=${1##*/} stamp
  stamp=${base%.tar.age}
  stamp=${stamp##*_}
  stamp=${stamp%%.r[0-9]*}   # a retry object, <db>_<stamp>.r<N>.tar.age, is the same backup
  [[ $stamp =~ ^[0-9]{8}T[0-9]{6}Z$ ]] || return 1
  date -u -d "${stamp:0:4}-${stamp:4:2}-${stamp:6:2} ${stamp:9:2}:${stamp:11:2}:${stamp:13:2}" +%s
}

# The newest backup's epoch in a directory, or 0 if there is none. The files are the record of what has
# been backed up: a wiped volume means "due now", which is the right answer.
latest_backup_epoch() {
  local dir=$1 f e best=0
  for f in "$dir"/*.tar.age; do
    [ -e "$f" ] || continue
    e=$(name_epoch "$f") || continue
    [ "$e" -gt "$best" ] && best=$e
  done
  echo "$best"
}

local_seconds_of_day() {
  echo $((10#$(date +%H) * 3600 + 10#$(date +%M) * 60 + 10#$(date +%S)))
}

# HH:MM -> seconds into the day. Refuses anything else, so a typo in .env fails at start, not at 3 a.m.
slot_seconds() {
  [[ $1 =~ ^([01][0-9]|2[0-3]):([0-5][0-9])$ ]] || return 1
  echo $((10#${BASH_REMATCH[1]} * 3600 + 10#${BASH_REMATCH[2]} * 60))
}

# The most recent scheduled instant at or before NOW.
#   last_slot_epoch NOW SECONDS_INTO_LOCAL_DAY SLOT_SECONDS
# DECISION: plain arithmetic on the local day, so on the two days a year the clocks change the slot can be
# an hour off. A nightly backup does not care; correctness here is "once per day, after the slot".
last_slot_epoch() {
  local now=$1 sod=$2 slot=$3 t
  t=$((now - sod + slot))
  [ "$t" -le "$now" ] || t=$((t - 86400))
  echo "$t"
}

# Is a backup due? True when the newest one is older than the most recent slot. That one rule is also the
# catch-up: a laptop that slept through 03:00 is due the moment it wakes, once, and not again until the
# next slot.   backup_due NOW SECONDS_INTO_LOCAL_DAY SLOT_SECONDS LAST_BACKUP_EPOCH
backup_due() {
  local slot_epoch
  slot_epoch=$(last_slot_epoch "$1" "$2" "$3")
  [ "$4" -lt "$slot_epoch" ]
}

# After a failure wait longer each time, up to a cap. Without this a missing recipient key would write a
# failed task_runs row every retry interval, forever.   next_delay CURRENT BASE CAP
next_delay() {
  local d=$(($1 * 2))
  [ "$d" -ge "$2" ] || d=$2
  [ "$d" -le "$3" ] || d=$3
  echo "$d"
}

# --- what a failure means, and whether another attempt can help ---------------------------------------
#
# Three exit codes tell the scheduler how to retry and whether to page. Everything else that fails exits 1.
#   75 EX_TEMPFAIL  a retry soon can change the outcome (the network or B2 is back; Postgres finishes restarting)
#   76 EX_ALERT     something the owner must hear about NOW: a refused key, a key holding capabilities it must not
#                   have, an upload that is not locked, a delete marker FlowDesk did not make, the bucket over
#                   budget, B2's spending cap reached, B2 refusing the API request itself. Retried like any long-cap
#                   failure; the scheduler POSTs to the monitor's /fail once per occurrence (backup-loop.sh), since
#                   each attempt is a new process and cannot remember it did.
#   78 EX_CONFIG    no number of attempts fixes it: a file nobody has edited, a setting nobody has changed
#   73 EX_NOBOOK    the run could not write its task_runs row (Postgres did not answer within the wait), so it did
#                   nothing. Retried like a transient failure; three in a row page (bookkeeping_alert_due).
EX_NOBOOK=73
EX_TRANSIENT=75
EX_ALERT=76
EX_CONFIG=78

# Which exit code a failure class gets.   exit_code_for_class CLASS
# DECISION: split by whether a retry can help, and by whether it pages. Only an unreachable or unavailable
# destination is transient. Configuration is NoRecipient, ConfigInvalid, BadDatabaseName. The alert classes
# (AuthRefused, CapabilityTooBroad, NotLocked, Tampered, OverBudget, CapExceeded, ApiRefused) page at once and back
# off to the long cap: the fix is made in Backblaze's console or in this code, which a retry cannot do, so it keeps
# trying, slowly, and a container restart tries at once. ApiRefused pages since 2026-12-02 (Kyle: a refused API
# version never recovers by retrying). Everything else (DumpFailed, UploadFailed, SizeMismatch, ...) takes the long cap.
exit_code_for_class() {
  case $1 in
    Unreachable | Unavailable) echo "$EX_TRANSIENT" ;;
    AuthRefused | CapabilityTooBroad | NotLocked | Tampered | OverBudget | CapExceeded | ApiRefused) echo "$EX_ALERT" ;;
    NoRecipient | ConfigInvalid | BadDatabaseName) echo "$EX_CONFIG" ;;
    *) echo 1 ;;
  esac
}

# --- Backblaze B2, through its S3-compatible API (2026-11-25; docs/BACKUP.md) -------------------------------
#
# Two clients, each for what the other cannot do. rclone uploads (MIT, pinned by digest in the Dockerfile); curl's
# --aws-sigv4 reads what rclone does not expose: an object's retention, and the version listing with its delete
# markers. Neither ever sees the secret on its command line: rclone takes it from RCLONE_CONFIG_* in its own
# environment, curl from a config on stdin. NOTHING a provider returns is logged or stored: B2's (and S3's) error
# bodies echo the access key ID, which is itself a secret here, so only a class name ever leaves this file.

# The SigV4 region for an endpoint: https://s3.<region>.backblazeb2.com -> <region>. B2_REGION overrides it (the
# stand-in, which is plain http). Without B2_REGION the endpoint must start with https://: a bare host was accepted
# until 2026-12-01 (MEASURED: the real .env had none), and curl sends a schemeless URL over plain http.
# Every script's preflight goes through here, so a missing scheme fails at once as configuration.
#   s3_region ENDPOINT
s3_region() {
  if [ -n "${B2_REGION:-}" ]; then echo "$B2_REGION"; return 0; fi
  [[ $1 =~ ^https://s3\.([a-z0-9-]+)\.backblazeb2\.com/?$ ]] || return 1
  echo "${BASH_REMATCH[1]}"
}

# One signed S3 request. Body to OUT, HTTP code on stdout ("000" when nothing answered). The key pair comes from
# S3_KEY_ID / S3_SECRET in the environment and reaches curl on stdin, never on its argv.
#   s3_request METHOD PATH_AND_QUERY OUT [extra curl args...]
s3_request() {
  local method=$1 path=$2 out=$3 region
  shift 3
  region=$(s3_region "$B2_ENDPOINT") || { echo 000; return 1; }
  printf 'user = "%s:%s"\n' "$S3_KEY_ID" "$S3_SECRET" |
    curl -sS -K - -o "$out" -w '%{http_code}' -m 60 --aws-sigv4 "aws:amz:$region:s3" -X "$method" "$@" \
      "${B2_ENDPOINT%/}/$path" 2> /dev/null || true
}

# What an HTTP answer was.   classify_http CODE   (prints a class; "ok" for 2xx)
#   000 (nothing answered), 429 and 5xx are transient. 401/403 are the key. 404 is the bucket or the object not
#   being there: configuration. Anything else is S3Failed, the long cap.
classify_http() {
  case $1 in
    2??) echo ok ;;
    000 | 429 | 5??) echo Unreachable ;;
    401 | 403) echo AuthRefused ;;
    404) echo ConfigInvalid ;;
    *) echo S3Failed ;;
  esac
}

# --- B2's spending cap (CapExceeded; Kyle, 2026-11-27; built 2026-12-13) ------------------------------------------
#
# A reached cap is a refusal (403) like a bad key, but it is not the key: it is decided from the response BODY, on
# every path. Only a 401/403 is ever examined, and a refusal that matches no cap pattern stays AuthRefused, which
# pages the same way (exit 76): a wrong guess here can only mislabel a page, never silence one.
# What is known (Backblaze's docs, read 2026-12-13; NONE captured from the real service):
#   native JSON "code"  transaction_cap_exceeded (b2_authorize_account, b2_list_file_versions), download_cap_exceeded,
#                       cap_exceeded (b2_upload_file): DOCUMENTED, not captured. storage_cap_exceeded: in no page read,
#                       ASSUMED.
#   S3 XML / rclone     B2's S3 API documents NO cap error. "cap_exceeded" in a <Code>, or "cap exceeded" in the
#                       message (the native messages' wording, "Transaction cap exceeded", "Usage cap exceeded"), is
#                       ASSUMED: neither documented nor captured. Replace it with the real text when one is seen.
CAP_PATTERN='cap_exceeded|cap exceeded'

# Is this refusal body a spending cap?   body_says_cap FILE
body_says_cap() { grep -Eqi "$CAP_PATTERN" "$1" 2> /dev/null; }

# An S3 answer, judged by its code and (for a refusal) its body.   classify_s3 CODE BODYFILE
classify_s3() {
  local cls
  cls=$(classify_http "$1")
  if [ "$cls" = AuthRefused ] && body_says_cap "$2"; then cls=CapExceeded; fi
  echo "$cls"
}

# --- delete markers: B2's lifecycle hides vs tampering (Kyle, 2026-11-27; amended 2026-12-13) ---------------------
#
# The bucket's lifecycle rule hides each backup 31 days after upload; B2's S3 API lists a hide as a delete marker
# (ASSUMED from the docs; the first real one, about 2027-01-01, is a measurement: docs/BUILD-LOG.md). FlowDesk itself
# never makes one under the backup prefix. A marker is judged by ITS OWN time, never by now (Kyle's amendment
# 2026-12-13: judged by now, an early tamper would turn into a "lifecycle hide" once 31 days had passed):
#   age_at_hide = the marker's LastModified - the upload stamp in the object's own name
#   lifecycle_hidden  the name is exactly flowdesk_<YYYYMMDDTHHMMSSZ>[.r<N>].tar.age directly under the prefix, the
#                     stamp is a real instant (it survives a round trip through date), and age_at_hide >= 30 days
#                     (B2's daily lifecycle batch has about 16 h of margin; a hide inside the 30-day lock is caught)
#   Tampered          everything else: a younger hide, a malformed or foreign name, a marker without a time
# Markers outside the prefix (verify-destination.sh hides its own probe under probe/) are neither: not counted here.
LIFECYCLE_HIDE_MIN_DAYS=30

# The upload instant of a backup object's own name, strictly: the exact pattern, and a stamp that is a real instant.
#   strict_stamp_epoch NAME   (NAME is the part of the key after the prefix)
strict_stamp_epoch() {
  local s e
  [[ $1 =~ ^flowdesk_([0-9]{8}T[0-9]{6}Z)(\.r[0-9]+)?\.tar\.age$ ]] || return 1
  s=${BASH_REMATCH[1]}
  e=$(date -u -d "${s:0:4}-${s:4:2}-${s:6:2} ${s:9:2}:${s:11:2}:${s:13:2}" +%s 2> /dev/null) || return 1
  [ "$(date -u -d "@$e" +%Y%m%dT%H%M%SZ)" = "$s" ] || return 1
  echo "$e"
}

# An S3 LastModified (2026-12-01T12:34:56.000Z) as epoch seconds.   s3_time_epoch TEXT
s3_time_epoch() {
  [[ $1 =~ ^([0-9]{4}-[0-9]{2}-[0-9]{2})T([0-9]{2}:[0-9]{2}:[0-9]{2})(\.[0-9]+)?Z$ ]] || return 1
  date -u -d "${BASH_REMATCH[1]} ${BASH_REMATCH[2]}" +%s 2> /dev/null
}

# One delete marker's verdict: lifecycle_hidden or Tampered.   judge_marker PREFIX KEY LASTMODIFIED
judge_marker() {
  local rest s m
  rest=${2#"$1"}
  s=$(strict_stamp_epoch "$rest") || { echo Tampered; return 0; }
  m=$(s3_time_epoch "$3") || { echo Tampered; return 0; }
  if [ $((m - s)) -ge $((LIFECYCLE_HIDE_MIN_DAYS * 86400)) ]; then echo lifecycle_hidden; else echo Tampered; fi
}

# Every delete marker under PREFIX in a parsed listing, judged one by one, counted in distinct keys. A key with any
# tampered marker counts as tampered, never as hidden. Prints "lifecycle_hidden N tampered M".
#   classify_markers PREFIX < parsed-listing
classify_markers() {
  local p=$1 kind key _v _l lm t="" h="" n_t n_h
  while read -r kind key _v _l lm; do
    [ "$kind" = D ] || continue
    [ "${key#"$p"}" != "$key" ] || continue
    if [ "$(judge_marker "$p" "$key" "$lm")" = Tampered ]; then t+="$key"$'\n'; else h+="$key"$'\n'; fi
  done
  n_t=$(printf '%s' "$t" | sort -u | grep -c . || true)
  n_h=$( (printf '%s' "$h" | sort -u; printf '%s' "$t" | sort -u; printf '%s' "$t" | sort -u) | sort | uniq -u | grep -c . || true)
  echo "lifecycle_hidden $n_h tampered $n_t"
}

# What an rclone failure was, from its exit code and stderr (a file). Unrecognised text is UploadFailed (the long
# cap), never a confident wrong class.   classify_rclone RC ERRFILE
classify_rclone() {
  local rc=$1 file=$2
  [ "$rc" -ne 0 ] || { echo ok; return 0; }
  [ "$rc" -ne 124 ] || { echo Unreachable; return 0; }   # our own timeout
  if grep -Eq 'StatusCode: 40[13]|SignatureDoesNotMatch|InvalidAccessKeyId|AccessDenied|api error Forbidden' "$file" 2> /dev/null; then
    # A refusal: a spending cap only if the text says so (CAP_PATTERN, ASSUMED for rclone's wording), else the key.
    if body_says_cap "$file"; then echo CapExceeded; else echo AuthRefused; fi
  elif grep -Eq 'dial tcp|no such host|connection refused|i/o timeout|TLS handshake timeout|context deadline exceeded|StatusCode: (429|5[0-9][0-9])' "$file" 2> /dev/null; then
    echo Unreachable
  else
    echo UploadFailed
  fi
}

# The version listing of an S3 ListObjectVersions answer, one line per entry:
#   V <key> <size> <versionId> <isLatest>      a stored version
#   D <key> <versionId> <isLatest> <lastModified>   a delete marker (B2: a "hide"); "-" when it has no time
# and, last, "T <true|false> <nextKeyMarker> <nextVersionIdMarker>" for paging. Keys are FlowDesk's own names
# (letters, digits, _ . / -), so plain text extraction is enough; a key with XML escapes would print escaped.
#   parse_versions FILE
parse_versions() {
  tr '<' '\n' < "$1" | awk -F'>' '
    $1 == "Version"           { kind = "V"; k = ""; s = ""; v = ""; l = ""; next }
    $1 == "DeleteMarker"      { kind = "D"; k = ""; v = ""; l = ""; m = ""; next }
    $1 == "/Version"          { print "V", k, s, v, l; kind = ""; next }
    $1 == "/DeleteMarker"     { print "D", k, v, l, (m == "" ? "-" : m); kind = ""; next }
    kind != "" && $1 == "Key"       { k = $2 }
    kind != "" && $1 == "Size"      { s = $2 }
    kind != "" && $1 == "VersionId" { v = $2 }
    kind != "" && $1 == "IsLatest"  { l = $2 }
    kind != "" && $1 == "LastModified" { m = $2 }
    kind == "" && $1 == "IsTruncated"         { t = $2 }
    kind == "" && $1 == "NextKeyMarker"       { nk = $2 }
    kind == "" && $1 == "NextVersionIdMarker" { nv = $2 }
    END { print "T", (t == "" ? "false" : t), (nk == "" ? "-" : nk), (nv == "" ? "-" : nv) }'
}

# Every version and delete marker in the bucket (all pages), parsed, into OUT. Prints the HTTP class: "ok", or
# what went wrong (OUT is then incomplete and must not be used).   list_all_versions BUCKET PREFIX OUT
list_all_versions() {
  local bucket=$1 prefix=$2 out=$3 km="" vm="" page code cls q trunc
  page=$(mktemp)
  : > "$out"
  while :; do
    q="$bucket?versions&max-keys=1000"
    [ -z "$prefix" ] || q+="&prefix=$prefix"
    [ -z "$km" ] || q+="&key-marker=$km"
    [ -z "$vm" ] || q+="&version-id-marker=$vm"
    code=$(s3_request GET "$q" "$page")
    cls=$(classify_s3 "$code" "$page")
    if [ "$cls" != ok ]; then rm -f "$page" "$page.p"; echo "$cls"; return 0; fi
    parse_versions "$page" > "$page.p"
    grep -v '^T ' "$page.p" >> "$out"
    read -r _ trunc km vm < <(grep '^T ' "$page.p")
    rm -f "$page.p"
    [ "$trunc" = true ] || break
    [ "$km" != "-" ] || km=""
    [ "$vm" != "-" ] || vm=""
  done
  rm -f "$page"
  echo ok
}

# Every version's bytes, hidden ones included (whether B2 bills hidden versions is not documented: ASSUMED billed).
#   bucket_bytes < parsed-listing
bucket_bytes() { awk '$1 == "V" { n += $3 } END { printf "%d\n", n }'; }

# Delete markers under PREFIX, unjudged (fetch-b2.sh notes them on restore). run-copy.sh judges them with
# classify_markers: a lifecycle hide is expected there since 2026-12-13.   delete_markers PREFIX < parsed-listing
delete_markers() { awk -v p="$1" '$1 == "D" && index($2, p) == 1 { print $2 }'; }

# The bucket against B2's always-free 10 GB (Kyle, 2026-11-25): ok, warn from 80%, over from 95%. The same numbers
# as app/settings.py (BACKUP_BUDGET_*), pinned equal by backend/tests/test_backup_budget.py.
#   budget_state BYTES BUDGET
BUDGET_WARN_PERCENT=80
BUDGET_OVER_PERCENT=95
budget_state() {
  if [ $(($1 * 100)) -ge $(($2 * BUDGET_OVER_PERCENT)) ]; then echo over
  elif [ $(($1 * 100)) -ge $(($2 * BUDGET_WARN_PERCENT)) ]; then echo warn
  else echo ok
  fi
}

# Is an object locked as the bucket's default should lock it? GOVERNANCE, retained at least DAYS-1 days from NOW
# (one day of slack: B2 rounds and the clocks differ). Reads an S3 GetObjectRetention answer.
#   retention_ok FILE NOW_EPOCH DAYS
retention_ok() {
  local mode until_s until_e
  mode=$(tr '<' '\n' < "$1" | awk -F'>' '$1 == "Mode" { print $2 }')
  until_s=$(tr '<' '\n' < "$1" | awk -F'>' '$1 == "RetainUntilDate" { print $2 }')
  [ "$mode" = GOVERNANCE ] || return 1
  [ -n "$until_s" ] || return 1
  until_e=$(date -u -d "$(printf '%s' "$until_s" | sed 's/T/ /; s/\.[0-9]*//; s/Z$//')" +%s 2> /dev/null) || return 1
  [ "$until_e" -ge $(($2 + ($3 - 1) * 86400)) ]
}

# The two keys' capabilities (docs/BACKUP.md, "The two keys"). Exactly these and no others; listBuckets and
# listAllBucketNames are needed for S3 compatibility (Backblaze's S3 app-keys page).
WRITE_CAPABILITIES="listBuckets listAllBucketNames listFiles writeFiles readFileRetentions"
READ_CAPABILITIES="listBuckets listAllBucketNames listFiles readFiles readFileRetentions"

# Judge a b2_authorize_account (v4) answer: the key must be restricted to exactly one bucket, BUCKET, and hold no
# capability outside the set for MODE. Prints:
#   ok
#   CapabilityTooBroad  an extra capability, or not restricted to exactly one bucket (the list missing, null, empty, or
#                       naming more than one, even if one of them is BUCKET): pages
#   ConfigInvalid       restricted to one other bucket, or a required capability missing
#   CapabilityUnknown   not the shape expected, so a changed API fails closed instead of passing
# The shape is MEASURED (2026-12-01, the real write key): infra/backup/fixtures/b2-authorize-v4-write.json, which the
# self-test and the smoke's stand-in are built from. Until then it was the v2 shape, ASSUMED, and the stand-in was
# built from the same assumption, so it could not catch it. With CAP_INFO_FILE set, also writes the bucket and
# capability NAMES there (not secret) for the probe to show.   judge_capabilities FILE BUCKET write|read
judge_capabilities() {
  local file=$1 bucket=$2 mode=$3 allowed caps buckets c extra="" missing=""
  allowed=$WRITE_CAPABILITIES
  [ "$mode" = write ] || allowed=$READ_CAPABILITIES
  caps=$(jq -r '.apiInfo.storageApi.allowed.capabilities
    | if type == "array" and length > 0 and all(.[]; type == "string") then .[] else error("shape") end' "$file" 2> /dev/null) \
    || { echo CapabilityUnknown; return 0; }
  caps=$(printf '%s\n' "$caps" | tr '\n' ' ')
  # One bucket name per line; "N" for no restriction (the list missing, null or empty); "?" for a shape not known.
  # Neither can be a bucket name (B2 names are 6 to 63 characters).
  # DECISION: an empty list is read as unrestricted, so it pages. What B2 means by one is not documented (ASSUMED).
  buckets=$(jq -r '.apiInfo.storageApi.allowed
    | if (.buckets == null) or (.buckets == []) then "N"
      elif (.buckets | type) != "array" then "?"
      elif all(.buckets[]; type == "object" and (.name | type) == "string") then .buckets[].name
      else "?" end' "$file" 2> /dev/null) || { echo CapabilityUnknown; return 0; }
  [ "$buckets" != "?" ] || { echo CapabilityUnknown; return 0; }
  if [ -n "${CAP_INFO_FILE:-}" ]; then
    if [ "$buckets" = N ]; then c="<all buckets>"; else c=$(printf '%s' "$buckets" | tr '\n' ','); fi
    echo "bucket=$c capabilities=${caps% }" > "$CAP_INFO_FILE"
  fi
  [ "$buckets" != N ] || { echo CapabilityTooBroad; return 0; }
  [ "$(printf '%s\n' "$buckets" | grep -c '')" -eq 1 ] || { echo CapabilityTooBroad; return 0; }
  [ "$buckets" = "$bucket" ] || { echo ConfigInvalid; return 0; }
  for c in $caps; do
    case " $allowed " in *" $c "*) ;; *) extra+="$c " ;; esac
  done
  [ -z "$extra" ] || { echo CapabilityTooBroad; return 0; }
  for c in listFiles readFileRetentions; do
    case " $caps " in *" $c "*) ;; *) missing+="$c " ;; esac
  done
  if [ "$mode" = write ]; then case " $caps " in *" writeFiles "*) ;; *) missing+="writeFiles " ;; esac; fi
  if [ "$mode" = read ]; then case " $caps " in *" readFiles "*) ;; *) missing+="readFiles " ;; esac; fi
  [ -z "$missing" ] || { echo ConfigInvalid; return 0; }
  echo ok
}

# The b2_authorize_account version that answers this bucket's keys. MEASURED 2026-12-01 with the real write key: v2
# and v3 answer 400 bad_request, "This request is not currently supported on API version number N"; v4 answers 200.
B2_AUTHORIZE_DEFAULT=https://api.backblazeb2.com/b2api/v4/b2_authorize_account

# What an answer from b2_authorize_account was.   classify_authorize CODE
# A 400 is ApiRefused: B2 refusing the request itself, as it refused v2 and v3 for this key. It used to fall through
# to the generic S3Failed, which named nothing (drill step A15, 2026-12-01); it pages since 2026-12-02. A 401/403 whose
# body names a spending cap (transaction_cap_exceeded is DOCUMENTED for this call, not captured) is CapExceeded. The
# status decides first, so a 400 with a cap-like body stays ApiRefused. Every other code is classify_http's.
#   classify_authorize CODE [BODYFILE]
classify_authorize() {
  case $1 in
    400) echo ApiRefused ;;
    *) classify_s3 "$1" "${2:-/dev/null}" ;;
  esac
}

# Ask B2 what the key in S3_KEY_ID / S3_SECRET may do, and judge it.   check_key BUCKET write|read
# Prints a class. The answer holds an authorization token: it stays in a private temp file and is deleted.
check_key() {
  local out code cls
  out=$(mktemp)
  code=$(printf 'user = "%s:%s"\n' "$S3_KEY_ID" "$S3_SECRET" |
    curl -sS -K - -o "$out" -w '%{http_code}' -m 30 "${B2_AUTHORIZE_URL:-$B2_AUTHORIZE_DEFAULT}" 2> /dev/null || true)
  cls=$(classify_authorize "$code" "$out")
  if [ "$cls" = ok ]; then judge_capabilities "$out" "$1" "$2"; else echo "$cls"; fi
  rm -f "$out"
}

# Is a local backup young enough to upload? Only backups younger than the lock period go to B2: an older one would
# be locked for less time than the rule promises, and after lifecycle deleted its first copy it would be uploaded
# again, every day, forever.   upload_wanted NAME NOW_EPOCH DAYS
upload_wanted() {
  local e
  e=$(name_epoch "$1") || return 1
  [ $(($2 - e)) -lt $(($3 * 86400)) ]
}

# Tell the monitor now. POSTs the class to the ping URL's /fail. Prints nothing (the URL is a credential); returns 0
# only if the monitor accepted it.   signal_monitor_fail URL CLASS
signal_monitor_fail() {
  curl -fsS -m 10 --retry 2 -o /dev/null -d "${2:-Alert}" "$(fail_ping_url "$1")" 2> /dev/null
}

# The class a failed copy is signalled with comes from THAT RUN, never from a database lookup (2026-12-16).
# Until then the scheduler took the newest ops.backup_copy row in task_runs, which nothing tied to the copy that had
# just exited 76: a second copy writing to the same database in between (a manual run-copy.sh; four smoke loops on
# one scratch database, CI run 49934849927) made the page name ITS class, or "Alert" for a row still running.
# task_runs stays the record; it is not the source. The scheduler makes a fresh, empty file for each run and passes
# it as COPY_CLASS_FILE; run-copy.sh writes its class there on the way out (record_run_class), and the scheduler
# reads it back (copy_run_class). One file per run, so no other run can write it.
record_run_class() { # CLASS   (run-copy.sh; a no-op when no file was named, as for a copy run by hand)
  [ -n "${COPY_CLASS_FILE:-}" ] || return 0
  printf '%s\n' "$1" > "$COPY_CLASS_FILE"
}
# Prints the class the run recorded, or Alert when it recorded none or something that is not a class name (a run
# that died before writing it still pages: the page never depends on the class).   copy_run_class CLASS_FILE
copy_run_class() {
  local cls=""
  [ -n "$1" ] && [ -f "$1" ] && read -r cls < "$1"
  if [[ $cls =~ ^[A-Za-z]+$ ]]; then echo "$cls"; else echo Alert; fi
}

# The monitor's failure endpoint for a ping URL: /fail appended to the path, ahead of any query string.
#   fail_ping_url https://hc-ping.com/<uuid>  ->  https://hc-ping.com/<uuid>/fail
fail_ping_url() {
  local u=$1 base query=""
  base=${u%%\?*}
  [ "$base" = "$u" ] || query="?${u#*\?}"
  printf '%s/fail%s' "${base%/}" "$query"
}

# After a failed attempt: when to try again, and the delay to carry into the next failure. Prints
# "NEXT_TRY_EPOCH NEW_DELAY".   retry_plan RC NOW DELAY BASE TRANSIENT_CAP LONG_CAP NEXT_SLOT_EPOCH
#   78: not retried before the next scheduled slot (one row a day, not one every few hours). Held in the
#       scheduler's memory only, so restarting the container, which is also how a changed key or setting is
#       picked up, tries again at once. Nothing is persisted.
#   75, and 73 (no row could be written): back off 15, 30, ... up to TRANSIENT_CAP.
#   else: the same, up to LONG_CAP.
# A delay already above the cap in force is brought down to it, so a short-cap failure after long waits does
# not inherit them.
retry_plan() {
  local rc=$1 now=$2 delay=$3 base=$4 cap=$5 long=$6 next_slot=$7 limit wait
  if [ "$rc" -eq "$EX_CONFIG" ]; then
    echo "$next_slot $base"
    return 0
  fi
  limit=$long
  [ "$rc" -ne "$EX_TRANSIENT" ] && [ "$rc" -ne "$EX_NOBOOK" ] || limit=$cap
  wait=$delay
  [ "$wait" -le "$limit" ] || wait=$limit
  echo "$((now + wait)) $(next_delay "$wait" "$base" "$limit")"
}

# --- retention --------------------------------------------------------------------------------------

# Reads backup file names on stdin and prints the ones to delete. Keeps the newest backup of each of the
# newest KEEP_DAILY distinct UTC days, plus the newest of each of the newest KEEP_WEEKLY seven-day
# buckets; a file survives if either rule wants it. Names that do not look like backups are ignored, so
# nothing else in the directory can ever be deleted.   retention_delete KEEP_DAILY KEEP_WEEKLY
# DECISION: "weeks" are 7-day buckets counted from the epoch, not ISO calendar weeks. Same count of weekly
# copies, no calendar library.
#
# Retry objects (<db>_<stamp>.r<N>.tar.age) were made by the SFTP copy, removed 2026-11-25; none are made now, and
# the rule below is kept so an old local volume still prunes right. They sort
# AFTER the plain name for the same stamp, so the highest-numbered object of a backup is the one kept and
# the short ones below it are deleted. That is right because a retry is only ever made when every lower
# object is short. Known edge: if the newest backup of a day has ONLY short objects when this runs (its upload
# was interrupted and not yet retried), an older complete backup the same day is the one deleted. One backup
# a day makes that rare, and the retry completes the newer one; it is why the destination is pruned weekly,
# not continuously.
retention_delete() {
  local kd=$1 kw=$2
  awk '{
    if (match($0, /_[0-9]{8}T[0-9]{6}Z(\.r[0-9]+)?\.tar\.age$/)) {
      st = substr($0, RSTART + 1, 15)
      at = 0
      if (match($0, /\.r[0-9]+\.tar\.age$/)) at = substr($0, RSTART + 2, RLENGTH - 10) + 0
      print st, at, $0
    }
  }' |
    sort -k1,1r -k2,2nr |
    awk -v kd="$kd" -v kw="$kw" '
      # Days since 1970-01-01 for a civil date (Howard Hinnant, days_from_civil).
      function dfc(y, m, d,   yy, mm, era, yoe, doy, doe) {
        yy = (m <= 2) ? y - 1 : y
        era = int(yy / 400)
        yoe = yy - era * 400
        mm = (m > 2) ? m - 3 : m + 9
        doy = int((153 * mm + 2) / 5) + d - 1
        doe = yoe * 365 + int(yoe / 4) - int(yoe / 100) + doy
        return era * 146097 + doe - 719468
      }
      {
        day = dfc(substr($1, 1, 4) + 0, substr($1, 5, 2) + 0, substr($1, 7, 2) + 0)
        wk = int(day / 7)
        keep = 0
        if (!(day in dayseen)) { dayseen[day] = 1; if (++ndays <= kd) keep = 1 }
        if (!(wk in wkseen)) { wkseen[wk] = 1; if (++nwk <= kw) keep = 1 }
        if (!keep) print $3
      }'
}

# Delete what retention_delete names, inside DIR only.   prune_dir DIR KEEP_DAILY KEEP_WEEKLY [--dry-run]
prune_dir() {
  local dir=$1 kd=$2 kw=$3 dry=${4:-} name n=0
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    n=$((n + 1))
    if [ "$dry" = "--dry-run" ]; then
      echo "would delete $name"
    else
      rm -f -- "${dir:?}/$name"
      jlog info backup_pruned "file=$name"
    fi
  done < <(ls -1 "$dir" | retention_delete "$kd" "$kw")
  return 0
}

# --- the task_runs ledger, written with psql ----------------------------------------------------------
# The same table and vocabulary the API reads (app/tasks/names.py). PG* variables come from the compose
# environment.

psqlc() { psql -X -q -t -A -v ON_ERROR_STOP=1 "$@"; }

# Wait for Postgres to accept a query, up to SECONDS (BACKUP_PG_WAIT_SECONDS, default 300). On a stack start the
# backup container can run before Postgres is up: compose orders it (depends_on service_healthy), but Docker's restart
# after a reboot or a Docker Desktop start does not honour depends_on. Waiting here is what keeps that attempt from
# being lost (MEASURED 2026-12-03 and 12-05: three catch-ups that wrote no row; docs/BUILD-LOG.md 2026-12-05).
#   wait_for_postgres [SECONDS]
wait_for_postgres() {
  local limit=${1:-${BACKUP_PG_WAIT_SECONDS:-300}} start
  start=$(date +%s)
  until psqlc -c 'select 1' > /dev/null 2>&1; do
    [ $(($(date +%s) - start)) -lt "$limit" ] || return 1
    sleep 2
  done
}

# Consecutive attempts of one step that could not write their row (exit 73). The THIRD in a row pages, once
# (Kyle's spec, 2026-12-13): one or two are a stack starting slowly, three are Postgres down for the length of three
# waits and retries.   bookkeeping_alert_due COUNT
BOOKKEEPING_ALERT_AFTER=3
bookkeeping_alert_due() { [ "$1" -ge "$BOOKKEEPING_ALERT_AFTER" ]; }

# The scheduler runs only where the owner opted in: BACKUP_SCHEDULER_ENABLED=true in THAT machine's .env (Kyle,
# 2026-12-13). Compose's environment block reaches `docker compose run` too, so only a per-machine .env line can tell
# the desktop from the laptop, where `docker compose run backup` once started the scheduler (2026-12-12).
#   scheduler_enabled VALUE
scheduler_enabled() { [ "$1" = true ]; }

# Prints the new row's id.   task_start TASK_NAME
task_start() {
  psqlc -c "INSERT INTO task_runs (task_name, started_at, heartbeat_at, status, attempt)
            VALUES ('$1', now(), now(), 'running', 1) RETURNING id" | head -n 1
}

#   task_finish ID STATUS [ERROR_CLASS [ERROR_MESSAGE]]
# TASK_OUTPUT_BYTES and TASK_OUTPUT_WATERMARK (epoch seconds) in the environment, when set, go to task_runs'
# output_bytes (migration 0015) and output_watermark: what the run measured, on success or failure.
# TASK_OUTPUT_COUNT and TASK_BOOKKEEPING_MISSES go to output_count and bookkeeping_misses (migration 0016).
task_finish() {
  local id=$1 status=$2 cls=${3:-} msg=${4:-} bytes=${TASK_OUTPUT_BYTES:-} wm=${TASK_OUTPUT_WATERMARK:-}
  local cnt=${TASK_OUTPUT_COUNT:-} miss=${TASK_BOOKKEEPING_MISSES:-}
  [[ $id =~ ^[0-9]+$ ]] || return 1
  [[ $bytes =~ ^[0-9]*$ ]] || bytes=""
  [[ $wm =~ ^[0-9]*$ ]] || wm=""
  [[ $cnt =~ ^[0-9]*$ ]] || cnt=""
  [[ $miss =~ ^[0-9]*$ ]] || miss=""
  psqlc -v id="$id" -v st="$status" -v cls="$cls" -v msg="${msg:0:500}" -v bytes="$bytes" -v wm="$wm" \
    -v cnt="$cnt" -v miss="$miss" <<'SQL'
UPDATE task_runs
   SET status = :'st', completed_at = now(), heartbeat_at = now(),
       error_class = NULLIF(:'cls', ''), error_message = NULLIF(:'msg', ''),
       output_bytes = NULLIF(:'bytes', '')::bigint,
       output_watermark = to_timestamp(NULLIF(:'wm', '')::double precision),
       output_count = NULLIF(:'cnt', '')::integer,
       bookkeeping_misses = NULLIF(:'miss', '')::integer
 WHERE id = :id;
SQL
}

# A step that is switched off. Neither a success nor a failure; the API reports it as not_configured.
#   task_skipped TASK_NAME ERROR_CLASS MESSAGE
task_skipped() {
  psqlc -v name="$1" -v cls="$2" -v msg="${3:0:500}" <<'SQL'
INSERT INTO task_runs (task_name, started_at, completed_at, heartbeat_at, status, attempt, error_class, error_message)
VALUES (:'name', now(), now(), now(), 'skipped', 1, :'cls', :'msg');
SQL
}

# --- configuration checks --------------------------------------------------------------------------

# The recipients file must hold at least one age public key. A file with only comments is the committed
# placeholder, and the backup then fails closed: it never writes an unencrypted copy.
recipients_ok() {
  [ -s "$1" ] && grep -Eq '^age1[0-9a-z]{50,}$' "$1"
}
