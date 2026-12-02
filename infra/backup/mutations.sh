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
  'cls=$(classify_authorize "$code")' 'cls=$(classify_http "$code")'
mutate "check_key asks v2 again" \
  'b2api/v4/b2_authorize_account' 'b2api/v2/b2_authorize_account'
mutate "an endpoint without https:// is accepted again (the old bare-host match)" \
  '[[ $1 =~ ^https://s3\.([a-z0-9-]+)\.backblazeb2\.com/?$ ]] || return 1' \
  '[[ ${1#*://} =~ ^s3\.([a-z0-9-]+)\.backblazeb2\.com/?$ ]] || return 1'
mutate "http:// is accepted" \
  '[[ $1 =~ ^https://s3\.' '[[ $1 =~ ^https?://s3\.'

echo "caught $caught, survived $survived, broken $broken"
[ "$survived" -eq 0 ] && [ "$broken" -eq 0 ]
