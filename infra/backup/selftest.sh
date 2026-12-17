#!/usr/bin/env bash
# Assertions over lib.sh's pure logic. Not part of the image: infra/smoke-m2-slice2.sh mounts it and runs it
# inside the image, where the busybox `date` and awk that production uses are the ones being tested.
#   LIB      the library under test (default the image's); infra/backup/mutations.sh points it at a broken copy
#   FIXTURE  the real b2_authorize_account answer (the smoke mounts infra/backup/fixtures/ at /fixtures)
set -uo pipefail
LIB=${LIB:-/opt/backup/lib.sh}
FIXTURE=${FIXTURE:-/fixtures/b2-authorize-v4-write.json}
export LIB
# shellcheck source=lib.sh
. "$LIB"
export TZ=America/New_York
bad=0
check() { # DESCRIPTION EXPECTED ACTUAL
  if [ "$2" = "$3" ]; then echo "ok:   $1"; else echo "FAIL: $1 (expected '$2', got '$3')"; bad=1; fi
}
holds() { if "${@:2}"; then echo "ok:   $1"; else echo "FAIL: $1"; bad=1; fi; }
fails() { if "${@:2}"; then echo "FAIL: $1"; bad=1; else echo "ok:   $1"; fi; }

echo "-- reading a backup's time from its name"
check "name_epoch" "$(date -u -d '2026-11-08 03:30:00' +%s)" "$(name_epoch flowdesk_20261108T033000Z.tar.age)"
fails "a name without a stamp is rejected" name_epoch notes.tar.age

echo "-- the schedule slot"
check "03:00 is 10800 s" 10800 "$(slot_seconds 03:00)"
check "23:59 is 86340 s" 86340 "$(slot_seconds 23:59)"
fails "24:00 is rejected" slot_seconds 24:00
fails "3:00 is rejected" slot_seconds 3:00
fails "03:60 is rejected" slot_seconds 03:60

echo "-- due, and catching up (slot 03:00)"
now=1000000
noon=43200
slot=10800
check "at 12:00 the latest slot was 9 h ago" -32400 "$(($(last_slot_epoch $now $noon $slot) - now))"
check "at 01:00 the latest slot was yesterday's, 22 h ago" -79200 "$(($(last_slot_epoch $now 3600 $slot) - now))"
holds "12:00, newest backup older than today's slot: due" backup_due $now $noon $slot $((now - 40000))
fails "12:00, backup taken after today's slot: not due" backup_due $now $noon $slot $((now - 30000))
fails "01:00, yesterday's slot already served: not due" backup_due $now 3600 $slot $((now - 70000))
holds "01:00, yesterday's slot missed (slept through it): due, once, on waking" backup_due $now 3600 $slot $((now - 90000))
holds "no backup ever: due" backup_due $now $noon $slot 0

echo "-- backoff after failures (base 900 s, cap 21600 s)"
d=900
seq=""
for _ in 1 2 3 4 5 6; do d=$(next_delay "$d" 900 21600); seq="$seq$d "; done
check "doubles, then holds at the cap" "1800 3600 7200 14400 21600 21600 " "$seq"

echo "-- retention (14 daily, 8 weekly)"
tmp=$(mktemp -d)
base=$(date -u -d '2026-11-08 12:00:00' +%s)
for i in $(seq 0 59); do
  touch "$tmp/flowdesk_$(date -u -d "@$((base - i * 86400))" +%Y%m%dT%H%M%SZ).tar.age"
done
touch "$tmp/flowdesk_20261108T020000Z.tar.age"
touch "$tmp/notes.txt" "$tmp/old.dump" "$tmp/flowdesk_20261108T030000Z.tar.age.partial"
doomed=$(ls "$tmp" | retention_delete 14 8)
check "a second backup on the newest day is not kept" 1 "$(printf '%s\n' "$doomed" | grep -c 20261108T020000Z)"
check "the newest backup is kept" 0 "$(printf '%s\n' "$doomed" | grep -c 20261108T120000Z)"
check "notes, dumps and partials are never named" 0 "$(printf '%s\n' "$doomed" | grep -cE 'notes.txt|old.dump|partial')"
prune_dir "$tmp" 14 8 > /dev/null
check "backups left after pruning" 19 "$(ls "$tmp" | grep -c 'tar.age$')"
check "files that are not backups are untouched" 3 "$(ls "$tmp" | grep -cE 'notes.txt|old.dump|partial')"
check "the newest 14 days are all there" 14 "$(ls "$tmp" | grep 'tar.age$' | grep -cE 'flowdesk_(20261108|20261107|20261106|20261105|20261104|20261103|20261102|20261101|20261031|20261030|20261029|20261028|20261027|20261026)T')"
prune_dir "$tmp" 14 8 > /dev/null
check "pruning twice changes nothing" 19 "$(ls "$tmp" | grep -c 'tar.age$')"
rm -rf "$tmp"

echo "-- retry objects (made by the SFTP copy until 2026-11-25; an old local volume must still prune right)"
check "a retry name is read as the same backup" "$(name_epoch flowdesk_20261108T033000Z.tar.age)" "$(name_epoch flowdesk_20261108T033000Z.r2.tar.age)"
tmp=$(mktemp -d)
for n in flowdesk_20261108T030000Z.tar.age flowdesk_20261108T030000Z.r1.tar.age flowdesk_20261108T030000Z.r2.tar.age \
  flowdesk_20261107T030000Z.tar.age \
  flowdesk_20261106T030000Z.r9.tar.age flowdesk_20261106T030000Z.r10.tar.age \
  flowdesk-probe-20261108T030000Z.tar.age flowdesk_20261108T030000Z.r.tar.age flowdesk_20261108T030000Z.rx.tar.age; do
  touch "$tmp/$n"
done
doomed=$(ls "$tmp" | retention_delete 14 8)
check "of a backup's objects only the highest-numbered survives" "flowdesk_20261108T030000Z.r1.tar.age
flowdesk_20261108T030000Z.tar.age" "$(printf '%s\n' "$doomed" | grep '20261108T030000Z' | sort)"
check "r10 outranks r9 (numeric, not text, order)" "flowdesk_20261106T030000Z.r9.tar.age" "$(printf '%s\n' "$doomed" | grep '20261106')"
check "a backup with only its plain name is untouched" 0 "$(printf '%s\n' "$doomed" | grep -c '20261107')"
check "probe files and malformed names are never named" 0 "$(printf '%s\n' "$doomed" | grep -cE 'probe|\.r\.tar|\.rx\.')"
rm -rf "$tmp"

echo "-- the recipients file"
r=$(mktemp)
printf '# only a comment\n# age1abc\n' > "$r"
fails "comments only (the committed placeholder) is not a recipient" recipients_ok "$r"
printf 'age1%s\n' "qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq" > "$r"
holds "an age1 key line is a recipient" recipients_ok "$r"
printf 'not a key\n' > "$r"
fails "garbage is not a recipient" recipients_ok "$r"
rm -f "$r"

echo "-- the S3 region of a B2 endpoint"
check "s3.us-west-004.backblazeb2.com" us-west-004 "$(B2_REGION= s3_region https://s3.us-west-004.backblazeb2.com)"
check "a trailing slash" eu-central-003 "$(B2_REGION= s3_region https://s3.eu-central-003.backblazeb2.com/)"
check "the real bucket's region (2026-12-01)" ca-east-006 "$(B2_REGION= s3_region https://s3.ca-east-006.backblazeb2.com)"
fails "another host is refused without B2_REGION" env B2_REGION= bash -c '. "$LIB"; s3_region https://example.com'
fails "no scheme is refused (the real .env, 2026-12-01: curl would send it over plain http)" env B2_REGION= bash -c '. "$LIB"; s3_region s3.ca-east-006.backblazeb2.com'
fails "http:// is refused" env B2_REGION= bash -c '. "$LIB"; s3_region http://s3.ca-east-006.backblazeb2.com'
fails "a path after the host is refused" env B2_REGION= bash -c '. "$LIB"; s3_region https://s3.ca-east-006.backblazeb2.com/x'
check "B2_REGION overrides (the stand-in)" us-east-1 "$(B2_REGION=us-east-1 s3_region http://standin:7070)"

echo "-- what an HTTP answer was"
check "200" ok "$(classify_http 200)"; check "204" ok "$(classify_http 204)"
check "nothing answered" Unreachable "$(classify_http 000)"
for c in 429 500 502 503; do check "$c is transient" Unreachable "$(classify_http $c)"; done
for c in 401 403; do check "$c is the key" AuthRefused "$(classify_http $c)"; done
check "404 is configuration" ConfigInvalid "$(classify_http 404)"
check "anything else" S3Failed "$(classify_http 409)"

echo "-- what an answer from b2_authorize_account was"
check "400 is the API refusing the request (v2 and v3, MEASURED 2026-12-01), never S3Failed" ApiRefused "$(classify_authorize 400)"
check "401 is the key" AuthRefused "$(classify_authorize 401)"
check "200" ok "$(classify_authorize 200)"
check "503 is transient" Unreachable "$(classify_authorize 503)"
check "409 stays the generic class" S3Failed "$(classify_authorize 409)"
check "the default is v4, the version that answers (MEASURED 2026-12-01)" \
  https://api.backblazeb2.com/b2api/v4/b2_authorize_account "$B2_AUTHORIZE_DEFAULT"

echo "-- what an rclone failure was (text from rclone v1.76.0 against the stand-in)"
rcl() { local f; f=$(mktemp); printf '%s\n' "$2" > "$f"; classify_rclone "$1" "$f"; rm -f "$f"; }
check "exit 0" ok "$(rcl 0 '')"
check "a wrong secret" AuthRefused "$(rcl 1 'ERROR : Attempt 1/1 failed with 1 errors and: operation error S3: PutObject, https response error StatusCode: 403, RequestID: X, HostID: Y, api error SignatureDoesNotMatch: The request signature we calculated does not match')"
check "a HEAD refused (no readFiles)" AuthRefused "$(rcl 1 'operation error S3: HeadObject, https response error StatusCode: 403, RequestID: X, api error Forbidden: Forbidden')"
check "no such host" Unreachable "$(rcl 1 'Failed to copyto: dial tcp: lookup s3.us-west-004.backblazeb2.com: no such host')"
check "a 503" Unreachable "$(rcl 1 'https response error StatusCode: 503, RequestID: X')"
check "our timeout" Unreachable "$(rcl 124 '')"
check "wording nobody has seen: the long cap, never a confident class" UploadFailed "$(rcl 1 'something an unborn rclone said')"

echo "-- reading a version listing (ListObjectVersions, the stand-in's shape)"
x=$(mktemp)
cat > "$x" << 'XML'
<?xml version="1.0" encoding="UTF-8"?>
<ListVersionsResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/"><IsTruncated>true</IsTruncated><Name>fdbk</Name><NextKeyMarker>flowdesk/b.tar.age</NextKeyMarker><NextVersionIdMarker>v9</NextVersionIdMarker><Version><ETag>&#34;x&#34;</ETag><IsLatest>true</IsLatest><Key>flowdesk/a.tar.age</Key><Size>600</Size><VersionId>v2</VersionId></Version><Version><IsLatest>false</IsLatest><Key>flowdesk/a.tar.age</Key><Size>500</Size><VersionId>v1</VersionId></Version><DeleteMarker><IsLatest>true</IsLatest><Key>flowdesk/b.tar.age</Key><LastModified>2026-12-20T03:10:00.000Z</LastModified><VersionId>v9</VersionId></DeleteMarker><Version><IsLatest>false</IsLatest><Key>flowdesk/b.tar.age</Key><Size>70</Size><VersionId>v8</VersionId></Version><DeleteMarker><Key>probe/p.probe</Key><VersionId>v7</VersionId><IsLatest>true</IsLatest></DeleteMarker></ListVersionsResult>
XML
p=$(parse_versions "$x")
check "every version, in order" "V flowdesk/a.tar.age 600 v2 true
V flowdesk/a.tar.age 500 v1 false
V flowdesk/b.tar.age 70 v8 false" "$(printf '%s\n' "$p" | grep '^V ')"
check "delete markers, with their time when the listing gives one" "D flowdesk/b.tar.age v9 true 2026-12-20T03:10:00.000Z
D probe/p.probe v7 true -" "$(printf '%s\n' "$p" | grep '^D ')"
check "the paging line" "T true flowdesk/b.tar.age v9" "$(printf '%s\n' "$p" | grep '^T ')"
check "bytes count EVERY version, hidden ones included" 1170 "$(printf '%s\n' "$p" | bucket_bytes)"
check "a delete marker under the backup prefix is found" flowdesk/b.tar.age "$(printf '%s\n' "$p" | delete_markers flowdesk/)"
check "one under probe/ is not tampering with backups" "" "$(printf '%s\n' "$p" | delete_markers flowdesk/ | grep probe || true)"
printf '<ListVersionsResult><IsTruncated>false</IsTruncated></ListVersionsResult>' > "$x"
check "an empty bucket: no entries, not truncated" "T false - -" "$(parse_versions "$x")"
check "an empty bucket holds 0 bytes" 0 "$(parse_versions "$x" | bucket_bytes)"
rm -f "$x"

echo "-- the budget (10 GB; warn 80%, over 95%)"
B=10000000000
check "0 bytes" ok "$(budget_state 0 $B)"
check "just under 80%" ok "$(budget_state 7999999999 $B)"
check "80%" warn "$(budget_state 8000000000 $B)"
check "just under 95%" warn "$(budget_state 9499999999 $B)"
check "95%" over "$(budget_state 9500000000 $B)"
check "past 100%" over "$(budget_state 12000000000 $B)"

echo "-- an object's retention"
r=$(mktemp)
now=$(date -u -d '2026-11-25 07:00:00' +%s)
printf '<Retention><Mode>GOVERNANCE</Mode><RetainUntilDate>2026-12-25T07:18:05.186Z</RetainUntilDate></Retention>' > "$r"
holds "GOVERNANCE for 30 days" retention_ok "$r" "$now" 30
fails "GOVERNANCE but asked for 40 days" retention_ok "$r" "$now" 40
printf '<Retention><Mode>COMPLIANCE</Mode><RetainUntilDate>2026-12-25T07:18:05Z</RetainUntilDate></Retention>' > "$r"
fails "COMPLIANCE is not what was decided (Kyle: governance)" retention_ok "$r" "$now" 30
printf '<Retention><Mode>GOVERNANCE</Mode><RetainUntilDate>2026-11-26T07:00:00Z</RetainUntilDate></Retention>' > "$r"
fails "GOVERNANCE for one day only" retention_ok "$r" "$now" 30
printf '<Error><Code>NoSuchObjectLockConfiguration</Code></Error>' > "$r"
fails "no retention at all" retention_ok "$r" "$now" 30
rm -f "$r"

echo "-- the key's capabilities (b2_authorize_account v4: the REAL answer, $FIXTURE)"
# Every case below is the captured answer changed by one jq filter, so the shape under test is B2's, not ours. Until
# 2026-12-01 these cases were a hand-made v2 shape, and the stand-in was built from the same assumption: both passed,
# and the real service refused v2 (drill step A15).
j=$(mktemp)
[ -s "$FIXTURE" ] || { echo "FAIL: the fixture is not there: $FIXTURE"; bad=1; }
fx() { jq "$1" "$FIXTURE" > "$j" && judge_capabilities "$j" "$2" "$3"; }   # FILTER BUCKET MODE
setcaps() { printf '.apiInfo.storageApi.allowed.capabilities = [%s]' "$1"; }
BK='.apiInfo.storageApi.allowed.buckets'
W='"listBuckets","listAllBucketNames","listFiles","writeFiles","readFileRetentions"'
R='"listBuckets","listAllBucketNames","listFiles","readFiles","readFileRetentions"'
check "the real write key's answer, as captured" ok "$(fx . fixture-bucket write)"
check "the read key (the captured answer with the read capabilities)" ok "$(fx "$(setcaps "$R")" fixture-bucket read)"
check "the write key's answer presented as the read key: too broad (writeFiles)" CapabilityTooBroad "$(fx . fixture-bucket read)"
check "without the two S3-compatibility capabilities, still allowed" ok "$(fx "$(setcaps '"listFiles","writeFiles","readFileRetentions"')" fixture-bucket write)"
for extra in deleteFiles bypassGovernance writeFileRetentions writeBucketRetentions writeBuckets writeKeys shareFiles readFiles writeFileLegalHolds; do
  check "write key plus $extra: too broad" CapabilityTooBroad "$(fx "$(setcaps "$W,\"$extra\"")" fixture-bucket write)"
done
check "read key plus writeFiles: too broad" CapabilityTooBroad "$(fx "$(setcaps "$R,\"writeFiles\"")" fixture-bucket read)"
check "missing writeFiles" ConfigInvalid "$(fx "$(setcaps '"listFiles","readFileRetentions"')" fixture-bucket write)"
check "missing readFileRetentions (the lock could not be checked)" ConfigInvalid "$(fx "$(setcaps '"listFiles","writeFiles"')" fixture-bucket write)"
echo "-- the bucket restriction: exactly one bucket, the configured one"
check "restricted to one other bucket" ConfigInvalid "$(fx . flowdesk-other write)"
check "restricted to one other bucket (the name changed in the answer)" ConfigInvalid "$(fx "$BK[0].name = \"elsewhere\"" fixture-bucket write)"
check "the bucket list null: unrestricted, too broad" CapabilityTooBroad "$(fx "$BK = null" fixture-bucket write)"
check "the bucket list missing: unrestricted, too broad" CapabilityTooBroad "$(fx "del($BK)" fixture-bucket write)"
check "the bucket list empty: read as unrestricted, too broad" CapabilityTooBroad "$(fx "$BK = []" fixture-bucket write)"
# Rule 9: a second bucket whose entry would WIN a lookup that stopped at the first match, or at the last.
check "two buckets, ours first: too broad" CapabilityTooBroad "$(fx "$BK += [{\"id\":\"x\",\"name\":\"elsewhere\"}]" fixture-bucket write)"
check "two buckets, ours second: too broad" CapabilityTooBroad "$(fx "$BK = [{\"id\":\"x\",\"name\":\"elsewhere\"}] + $BK" fixture-bucket write)"
check "ours listed twice: still two entries, too broad" CapabilityTooBroad "$(fx "$BK += $BK" fixture-bucket write)"
echo "-- shapes that are not the v4 answer fail closed"
printf '{"accountId":"a","allowed":{"bucketId":"b","bucketName":"fixture-bucket","capabilities":[%s],"namePrefix":null},"authorizationToken":"t"}' "$W" > "$j"
check "the v2 shape (the old assumption): unknown" CapabilityUnknown "$(judge_capabilities "$j" fixture-bucket write)"
printf '{"code":"bad_request","message":"This request is not currently supported on API version number 2","status":400}' > "$j"
check "the measured 400 error body: unknown" CapabilityUnknown "$(judge_capabilities "$j" fixture-bucket write)"
check "allowed is a list: unknown" CapabilityUnknown "$(fx '.apiInfo.storageApi.allowed = []' fixture-bucket write)"
check "buckets is a string: unknown" CapabilityUnknown "$(fx "$BK = \"fixture-bucket\"" fixture-bucket write)"
check "a bucket entry without a name: unknown" CapabilityUnknown "$(fx "$BK = [{\"id\":\"x\"}]" fixture-bucket write)"
check "no capabilities: unknown" CapabilityUnknown "$(fx "$(setcaps '')" fixture-bucket write)"
check "a capability that is not a string: unknown" CapabilityUnknown "$(fx "$(setcaps '"listFiles",7')" fixture-bucket write)"
printf 'not json' > "$j"
check "not JSON: unknown" CapabilityUnknown "$(judge_capabilities "$j" fixture-bucket write)"
CAP_INFO_FILE=$j.info judge_capabilities "$FIXTURE" fixture-bucket write > /dev/null
check "what the probe shows: names only, in B2's order" \
  "bucket=fixture-bucket capabilities=listBuckets writeFiles listFiles readFileRetentions listAllBucketNames" "$(cat "$j.info")"
rm -f "$j" "$j.info"

echo "-- check_key end to end, with curl replaced by a function (what was asked, and what the answer becomes)"
cu=$(mktemp -d)
curl() { # records the URL, writes $cu/body to -o, prints $cu/code; the key config on stdin is read and dropped
  local o="" a=""
  while [ $# -gt 0 ]; do case $1 in -o) o=$2; shift 2 ;; *) a=$1; shift ;; esac; done
  cat > /dev/null
  printf '%s' "$a" > "$cu/url"
  [ -z "$o" ] || cp "$cu/body" "$o"
  cat "$cu/code"
}
export S3_KEY_ID=fake S3_SECRET=fake
cp "$FIXTURE" "$cu/body"; printf 200 > "$cu/code"
check "200 with the real answer: ok" ok "$(B2_AUTHORIZE_URL= check_key fixture-bucket write)"
check "it asked v4" https://api.backblazeb2.com/b2api/v4/b2_authorize_account "$(cat "$cu/url")"
printf '{"code":"bad_request","message":"not supported on API version number 4","status":400}' > "$cu/body"; printf 400 > "$cu/code"
check "400: ApiRefused, never S3Failed" ApiRefused "$(B2_AUTHORIZE_URL= check_key fixture-bucket write)"
printf 401 > "$cu/code"
check "401: AuthRefused" AuthRefused "$(B2_AUTHORIZE_URL= check_key fixture-bucket write)"
cp "$(dirname "$FIXTURE")/b2-cap-authorize-403.json" "$cu/body"; printf 403 > "$cu/code"
check "403 with the documented cap body: CapExceeded (check_key reads the body)" CapExceeded "$(B2_AUTHORIZE_URL= check_key fixture-bucket write)"
unset -f curl
unset S3_KEY_ID S3_SECRET
rm -rf "$cu"

echo "-- B2's spending cap: CapExceeded from the body, on every path (fixtures: infra/backup/fixtures/README.md)"
FX=$(dirname "$FIXTURE")
check "authorize 403 with the documented cap body (documented, not captured)" CapExceeded "$(classify_authorize 403 "$FX/b2-cap-authorize-403.json")"
check "authorize 401 with the documented cap body" CapExceeded "$(classify_authorize 401 "$FX/b2-cap-authorize-403.json")"
check "authorize 403 with no body: still the key, and it pages" AuthRefused "$(classify_authorize 403)"
nb=$(mktemp)
printf '{"code":"unauthorized","message":"","status":403}' > "$nb"
check "authorize 403 with a body that names no cap: AuthRefused, pages" AuthRefused "$(classify_authorize 403 "$nb")"
rm -f "$nb"
check "authorize 400 with a cap body stays ApiRefused (the status decides first)" ApiRefused "$(classify_authorize 400 "$FX/b2-cap-authorize-403.json")"
check "authorize 503 with a cap body stays transient (only a refusal is read)" Unreachable "$(classify_authorize 503 "$FX/b2-cap-authorize-403.json")"
check "S3 403 with the cap body (ASSUMED: neither documented nor captured)" CapExceeded "$(classify_s3 403 "$FX/b2-cap-s3-403.xml")"
check "S3 403 refusing with no cap words: AuthRefused, pages" AuthRefused "$(classify_s3 403 "$FX/b2-refused-s3-403.xml")"
check "S3 500 with the cap body: transient" Unreachable "$(classify_s3 500 "$FX/b2-cap-s3-403.xml")"
check "S3 404 with the cap body: configuration" ConfigInvalid "$(classify_s3 404 "$FX/b2-cap-s3-403.xml")"
check "S3 200: ok" ok "$(classify_s3 200 "$FX/b2-cap-s3-403.xml")"
nb=$(mktemp)
printf '{"code":"download_cap_exceeded","status":403}' > "$nb"
check "a body with only a documented cap code (download_cap_exceeded): CapExceeded" CapExceeded "$(classify_s3 403 "$nb")"
printf '<Error><Code>AccessDenied</Code><Message>Usage Cap Exceeded</Message></Error>' > "$nb"
check "the cap words in another case (ASSUMED wording): CapExceeded" CapExceeded "$(classify_s3 403 "$nb")"
rm -f "$nb"
s3_request() { cp "$FX/b2-cap-s3-403.xml" "$3"; echo 403; }
lv=$(mktemp)
check "the listing reads the body: a capped listing is CapExceeded" CapExceeded "$(list_all_versions fdbk flowdesk/ "$lv")"
s3_request() { cp "$FX/b2-refused-s3-403.xml" "$3"; echo 403; }
check "a refused listing without cap words: AuthRefused" AuthRefused "$(list_all_versions fdbk flowdesk/ "$lv")"
unset -f s3_request
rm -f "$lv"
check "rclone 403 with the cap text (ASSUMED: neither documented nor captured)" CapExceeded "$(classify_rclone 1 "$FX/b2-cap-rclone-403.txt")"
check "rclone 403 without it: AuthRefused, pages" AuthRefused "$(rcl 1 'operation error S3: PutObject, https response error StatusCode: 403, RequestID: X, api error AccessDenied: Access Denied')"
check "rclone: cap words without a refusal are not a cap (a dial error)" Unreachable "$(rcl 1 'dial tcp: lookup host: no such host (cap exceeded?)')"
for c in CapExceeded AuthRefused; do check "$c pages (76): a wrong cap guess can only mislabel, never silence" 76 "$(exit_code_for_class $c)"; done

echo "-- delete markers: B2's lifecycle hide or tampering, judged by the marker's OWN time (amendment 2026-12-13)"
st=flowdesk_20261101T030000Z.tar.age
se=$(date -u -d '2026-11-01 03:00:00' +%s)
iso() { date -u -d "@$1" +%Y-%m-%dT%H:%M:%S.000Z; }
check "the strict stamp" "$se" "$(strict_stamp_epoch "$st")"
check "a retry name is the same backup" "$se" "$(strict_stamp_epoch flowdesk_20261101T030000Z.r2.tar.age)"
fails "another database's name" strict_stamp_epoch other_20261101T030000Z.tar.age
fails "a month 13" strict_stamp_epoch flowdesk_20261301T030000Z.tar.age
fails "a 31 November (date would roll it to 1 December)" strict_stamp_epoch flowdesk_20261131T030000Z.tar.age
fails "a 25th hour" strict_stamp_epoch flowdesk_20261101T250000Z.tar.age
fails "no Z" strict_stamp_epoch flowdesk_20261101T030000.tar.age
fails "a sub-folder" strict_stamp_epoch x/flowdesk_20261101T030000Z.tar.age
fails "a partial" strict_stamp_epoch flowdesk_20261101T030000Z.tar.age.partial
check "an S3 time" "$se" "$(s3_time_epoch 2026-11-01T03:00:00.000Z)"
check "an S3 time without milliseconds" "$se" "$(s3_time_epoch 2026-11-01T03:00:00Z)"
fails "no time" s3_time_epoch -
D30=$((30 * 86400))
check "hidden at 29d23h59m: Tampered" Tampered "$(judge_marker flowdesk/ "flowdesk/$st" "$(iso $((se + D30 - 60)))")"
check "hidden at 30d00h00m: lifecycle_hidden" lifecycle_hidden "$(judge_marker flowdesk/ "flowdesk/$st" "$(iso $((se + D30)))")"
check "hidden at 31d: lifecycle_hidden" lifecycle_hidden "$(judge_marker flowdesk/ "flowdesk/$st" "$(iso $((se + D30 + 86400)))")"
check "a malformed name hidden at 40d: Tampered" Tampered "$(judge_marker flowdesk/ flowdesk/flowdesk_20261131T030000Z.tar.age "$(iso $((se + 40 * 86400)))")"
check "a foreign name hidden at 40d: Tampered" Tampered "$(judge_marker flowdesk/ flowdesk/notes.txt "$(iso $((se + 40 * 86400)))")"
check "a marker with no time: Tampered" Tampered "$(judge_marker flowdesk/ "flowdesk/$st" -)"
check "a marker made BEFORE the upload stamp: Tampered" Tampered "$(judge_marker flowdesk/ "flowdesk/$st" "$(iso $((se - 86400)))")"
# The reviewer's case: made at age 5d, looked at when the stamp is 40d old. Judged by now it would be a lifecycle hide.
now_s=$(date -u +%s)
old=$((now_s - 40 * 86400))
oldname=flowdesk_$(date -u -d "@$old" +%Y%m%dT%H%M%SZ).tar.age
check "hidden at age 5d, checked at 40d: still Tampered (the marker's time, never now)" Tampered \
  "$(judge_marker flowdesk/ "flowdesk/$oldname" "$(iso $((old + 5 * 86400)))")"
young=flowdesk_20261120T030000Z.tar.age
ye=$(date -u -d '2026-11-20 03:00:00' +%s)
L1="D flowdesk/$st v1 true $(iso $((se + 31 * 86400)))"
L2="D flowdesk/$young v2 true $(iso $((ye + 2 * 86400)))"
# Rule 9: a second key whose marker would WIN either way a lookup could go wrong (the other key's age, either order).
check "two keys, the lifecycle hide first" "lifecycle_hidden 1 tampered 1" "$(printf '%s\n%s\n' "$L1" "$L2" | classify_markers flowdesk/)"
check "two keys, the early hide first" "lifecycle_hidden 1 tampered 1" "$(printf '%s\n%s\n' "$L2" "$L1" | classify_markers flowdesk/)"
check "one key with a lifecycle hide AND an early one: tampered, not hidden" "lifecycle_hidden 0 tampered 1" \
  "$(printf '%s\n%s\n' "$L1" "D flowdesk/$st v3 false $(iso $((se + 86400)))" | classify_markers flowdesk/)"
L3="D flowdesk/$young v4 false $(iso $((ye + 86400)))"
check "the same key hidden early twice counts one tampered key" "lifecycle_hidden 0 tampered 1" "$(printf '%s\n%s\n' "$L2" "$L3" | classify_markers flowdesk/)"
check "the same lifecycle hide listed twice counts one key" "lifecycle_hidden 1 tampered 0" "$(printf '%s\n%s\n' "$L1" "$L1" | classify_markers flowdesk/)"
check "probe/ markers are neither (verify-destination.sh's own hide)" "lifecycle_hidden 0 tampered 0" \
  "$(printf '%s\n' "D probe/p.probe v7 true $(iso "$se")" | classify_markers flowdesk/)"
check "another prefix that starts the same is not ours" "lifecycle_hidden 0 tampered 0" \
  "$(printf '%s\n' "D flowdesk-old/$st v7 true $(iso "$se")" | classify_markers flowdesk/)"
check "stored versions are not markers" "lifecycle_hidden 0 tampered 0" "$(printf '%s\n' "V flowdesk/$st 600 v1 true" | classify_markers flowdesk/)"
check "no markers at all" "lifecycle_hidden 0 tampered 0" "$(classify_markers flowdesk/ < /dev/null)"
x=$(mktemp)
printf '<ListVersionsResult><IsTruncated>false</IsTruncated><DeleteMarker><IsLatest>true</IsLatest><Key>flowdesk/%s</Key><LastModified>%s</LastModified><VersionId>m1</VersionId></DeleteMarker><DeleteMarker><IsLatest>true</IsLatest><Key>flowdesk/%s</Key><LastModified>%s</LastModified><VersionId>m2</VersionId></DeleteMarker></ListVersionsResult>' \
  "$st" "$(iso $((se + 31 * 86400)))" "$young" "$(iso $((ye + 86400)))" > "$x"
check "end to end from a listing (AWS's documented ListObjectVersions shape; B2's not captured)" "lifecycle_hidden 1 tampered 1" \
  "$(parse_versions "$x" | classify_markers flowdesk/)"
rm -f "$x"

echo "-- missed bookkeeping, and the scheduler's opt-in"
fails "two misses in a row do not page" bookkeeping_alert_due 2
holds "the third does" bookkeeping_alert_due 3
holds "and later ones are due too (the loop signals once)" bookkeeping_alert_due 4
holds "BACKUP_SCHEDULER_ENABLED=true starts it" scheduler_enabled true
for v in "" false TRUE 1 yes " true"; do fails "BACKUP_SCHEDULER_ENABLED='$v' does not" scheduler_enabled "$v"; done
psqlc() { return 1; }
t0=$(date +%s)
fails "Postgres never answers: the wait gives up" wait_for_postgres 3
t1=$(date +%s)
holds "it waited about its limit, not forever" test $((t1 - t0)) -ge 2 -a $((t1 - t0)) -le 10
psqlc() { return 0; }
holds "Postgres answers: the wait returns at once" wait_for_postgres 3
unset -f psqlc

echo "-- which backups go up (only those younger than the lock period)"
now=$(date -u -d '2026-11-25 12:00:00' +%s)
holds "today's" upload_wanted flowdesk_20261125T080000Z.tar.age "$now" 30
holds "29 days old" upload_wanted flowdesk_20261027T120001Z.tar.age "$now" 30
fails "30 days old: it would be locked for less than the promise" upload_wanted flowdesk_20261026T120000Z.tar.age "$now" 30
fails "a weekly from two months ago (else re-uploaded daily after lifecycle deleted it)" upload_wanted flowdesk_20260920T030000Z.tar.age "$now" 30
fails "not a backup name" upload_wanted notes.tar.age "$now" 30

echo "-- the monitor's failure endpoint"
check "plain" https://hc-ping.com/abc/fail "$(fail_ping_url https://hc-ping.com/abc)"
check "trailing slash" https://hc-ping.com/abc/fail "$(fail_ping_url https://hc-ping.com/abc/)"
check "before a query string" 'https://hc.example/ping/abc/fail?rid=1' "$(fail_ping_url 'https://hc.example/ping/abc?rid=1')"

echo "-- the class a failed copy pages with is that run's own (2026-12-16; CLAUDE.md rule 9)"
ct=$(mktemp -d)
# A second copy against the same database has a NEWER ops.backup_copy row, of another class: everything a lookup of
# "the newest row" would answer. The page must still name this run's class, in both orders of the two runs.
psqlc() { echo Unreachable; }
mine=$ct/mine other=$ct/other
COPY_CLASS_FILE=$mine record_run_class CapExceeded
COPY_CLASS_FILE=$other record_run_class ApiRefused
check "this run's class, with a second copy's newer row in the database" CapExceeded "$(copy_run_class "$mine")"
check "the second copy's class, from its own file" ApiRefused "$(copy_run_class "$other")"
COPY_CLASS_FILE=$other record_run_class Tampered
COPY_CLASS_FILE=$mine record_run_class NotLocked
check "the order of the two runs changes nothing (this run's)" NotLocked "$(copy_run_class "$mine")"
check "the order of the two runs changes nothing (the other's)" Tampered "$(copy_run_class "$other")"
unset -f psqlc
: > "$ct/empty"
check "a run that recorded nothing still pages, as Alert" Alert "$(copy_run_class "$ct/empty")"
check "no file at all: Alert" Alert "$(copy_run_class "$ct/none")"
check "no file named: Alert" Alert "$(copy_run_class "")"
printf '%s\n' 'Cap Exceeded: key 0012ab' > "$ct/text"
check "anything but a class name (provider text): Alert" Alert "$(copy_run_class "$ct/text")"
( unset COPY_CLASS_FILE; cd "$ct" && record_run_class CapExceeded )
rc=$?
check "no file named (a copy run by hand): record_run_class succeeds and writes nothing" "0 4" "$rc $(ls "$ct" | wc -l | tr -d ' ')"
rm -rf "$ct"

echo "-- how a failure is retried: exit codes and the two caps"
check "Unreachable is transient" 75 "$(exit_code_for_class Unreachable)"
check "Unavailable is transient" 75 "$(exit_code_for_class Unavailable)"
for c in AuthRefused CapabilityTooBroad NotLocked Tampered OverBudget CapExceeded ApiRefused; do check "$c pages at once (76)" 76 "$(exit_code_for_class $c)"; done
for c in NoRecipient ConfigInvalid BadDatabaseName; do check "$c is configuration" 78 "$(exit_code_for_class $c)"; done
for c in DumpFailed DumpUnreadable EncryptFailed ReadFailed NoTimescale UploadFailed S3Failed SizeMismatch NothingToCopy CapabilityUnknown something-new; do
  check "$c takes the long cap" 1 "$(exit_code_for_class $c)"
done
# retry_plan RC NOW DELAY BASE TRANSIENT_CAP LONG_CAP NEXT_SLOT -> "NEXT_TRY NEW_DELAY"
d=900; seq=""; for _ in 1 2 3 4 5; do p=$(retry_plan 75 1000 "$d" 900 1800 21600 99999); d=${p#* }; seq="$seq$d "; done
check "transient backs off 15, 30, 30, 30 minutes (cap 30)" "1800 1800 1800 1800 1800 " "$seq"
d=900; seq=""; for _ in 1 2 3 4 5 6 7; do p=$(retry_plan 1 1000 "$d" 900 1800 21600 99999); d=${p#* }; seq="$seq$d "; done
check "everything else backs off to 6 hours" "1800 3600 7200 14400 21600 21600 21600 " "$seq"
check "the first retry waits the base delay" "1900 1800" "$(retry_plan 75 1000 900 900 1800 21600 99999)"
check "a configuration failure waits for the next slot, not a backoff" "99999 900" "$(retry_plan 78 1000 14400 900 1800 21600 99999)"
check "a transient failure after long waits is brought down to the short cap" "2800 1800" "$(retry_plan 75 1000 21600 900 1800 21600 99999)"
check "no row could be written (73): the short cap, like a transient failure" "2800 1800" "$(retry_plan 73 1000 21600 900 1800 21600 99999)"
check "the exit code a missed row gets" 73 "$EX_NOBOOK"

exit $bad
