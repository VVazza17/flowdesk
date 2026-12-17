# Runbook: the image scan goes red (base-image CVE)

The `security` job in `.github/workflows/ci.yml` builds `backend/Dockerfile` and scans it with Grype:
fixable findings at HIGH or above fail the build (`severity-cutoff: high`, `only-fixed: true`). It also runs
on the daily schedule, so it can go red with no commit from us. The base image does not move: it is pinned by
digest (the `FROM` line of `backend/Dockerfile`, since M2 slice 0), so the image is the same bytes until
someone bumps it. What moves is the vulnerability database, which learns of new advisories daily, and Debian,
which publishes security fixes to `trixie-security` before the published `python:3.12-slim` is rebuilt.

**How a red scheduled run reaches you (2026-12-13).** Nobody watches the Actions tab at 09:17 UTC, so the scheduled run
ends with a `report` job that waits for every job. All green: it pings `CI_SCHEDULED_PING_URL` (a healthchecks.io check).
Any job failed or cancelled: it POSTs to that URL + `/fail`, so the check alerts at once, and the job itself goes red.
If the run never happens at all (GitHub disables scheduled workflows in a repository with no activity for 60 days), the
pings stop and the check alerts when its period runs out. Setup, once:
1. On healthchecks.io, a new check `flowdesk-ci-scheduled`: **period 1 day, grace 6 hours** (ASSUMED: one run a day; GitHub
   may start a scheduled run late under load).
2. Copy its ping URL, then in Git Bash: `gh secret set CI_SCHEDULED_PING_URL` and paste it at the prompt (never as an
   argument: it is a credential). The workflow reads it through `env` and never prints it.

Without the secret the `report` job fails on purpose ("the CI_SCHEDULED_PING_URL secret is not set"): loud beats silent
(Kyle, 2026-12-13). **Fallback:** GitHub e-mails the owner when a scheduled workflow fails (Settings, Notifications, Actions:
"Send notifications for failed workflows only"; menu path ASSUMED, not checked); keep it on, it is the only alert if healthchecks.io is unreachable.

**The cost of the pin.** The base no longer picks up fixes by itself. This scan, which only fires on fixable
HIGH or above, is the tripwire, so lower-severity fixes wait until the next bump.

**Rules.** Fix the image. Do not lower `severity-cutoff`, do not drop `only-fixed`, do not add an ignore
entry. `only-fixed` already excludes findings nobody can act on, so a red run always has a fix available.

First occurrence: 2026-11-08, two HIGH findings in `zlib1g` (CVE-2026-76844, CVE-2026-85091), fixed in
`1:1.3.dfsg+really1.3.1-1+deb13u1`. The published base image still carried `+b1`.

## 1. Read the failure

Open the failed `security` job and read the Grype table: package, installed version, **fixed-in version**,
severity. Reproduce it locally, the same way CI sees it:

```
docker build --no-cache -t flowdesk-api:scan ./backend
docker run --rm -v /var/run/docker.sock:/var/run/docker.sock anchore/grype:latest \
  flowdesk-api:scan --only-fixed --fail-on high -o table
```

`--no-cache` matters, so the apt layer in the Dockerfile re-runs against today's archive. The base itself is
fixed by its digest; there is nothing to pull.

## 2. Ask whether the currently published base image has the fix

The pinned image is what failed. This step looks at what `python:3.12-slim` is *now*, which may have moved on.

```
docker pull python:3.12-slim
docker run --rm python:3.12-slim sh -c 'dpkg-query -W -f="\${Package} \${Version}\n" <package>; apt-get update -qq && apt-cache policy <package>'
```

Compare `Installed` with the fixed-in version, then with `Candidate`.

- **The published image's `Installed` is at or above the fixed version:** a newer base carries the fix. Go to
  step 3a.
- **`Installed` is below it, and `Candidate` is the fixed version:** the published base lags the archive too.
  Go to step 3b.
- **Neither has it:** no fix exists yet. `only-fixed` should have kept this from failing the build, so
  re-read the table. If the finding really has no fix, do not act; if it is in the Python runtime or in
  `pip`, see "Not Debian packages" below.

## 3a. A newer base digest carries the fix: bump the pin

Take the digest of the published tag you checked in step 2:

```
docker buildx imagetools inspect python:3.12-slim      # the "Digest:" line is the multi-arch index digest
```

Then, in `backend/Dockerfile` only:

- Replace the digest in the `FROM python:3.12-slim@sha256:...` line, and update the date in the comment above
  it. The Dockerfile is the one definition: the CI tooling container, `lock-deps.sh` and the smokes read it
  through `infra/base-image.sh`. Do not name the image anywhere else; lint fails if you do.
- Use the **index** digest, not a per-platform one. It is what makes the same line work for amd64 and arm64.
- The interpreter's patch version may change with the bump, and the locks are compiled inside this image.
  Run `bash infra/lock-deps.sh` and check `git diff` shows the `*.lock` files unchanged. If they changed,
  review that as its own change.

Then verify (step 4), and see step 5 for whether the zlib-style workaround block can come out.

## 3b. The base lags: upgrade that one package in the Dockerfile

Edit the marked block near the top of `backend/Dockerfile`:

- Add the package to the `--only-upgrade` list. One package per finding, never `apt-get upgrade`.
- Set the `dpkg --compare-versions ... ge "<fixed-in version>"` assertion to the fixed version from the
  Grype table. The assertion fails the build if the fix did not land, and also if the Debian mirror is
  missing the package, so a bad upgrade can never ship quietly.
- Update the comment above the block with the package, the CVEs, the fixed version and the date.

Do not pin `pkg=version` in the install: when the base later ships a newer version that would turn into a
downgrade error. `--only-upgrade` plus the `ge` assertion survives that.

## 4. Verify before pushing

```
docker build -q -t flowdesk-api:scan ./backend
docker run --rm flowdesk-api:scan dpkg-query -W -f='${Package} ${Version}\n' <package>
docker buildx build --platform linux/arm64 --load -q -t flowdesk-api:scan-arm ./backend
docker run --rm --platform linux/arm64 flowdesk-api:scan-arm dpkg-query -W -f='${Package} ${Version}\n' <package>
```

Then repeat the Grype command from step 1 against `flowdesk-api:scan`; it must exit 0. Both architectures
matter because §13 targets ARM; Debian security fixes can reach one architecture before the other.
Finally run `bash infra/smoke-slice2.sh` (build, `/health/live`, loopback bind).

## 5. Remove the workaround

The patch block is temporary. When the pinned base ships the fixed version (that is, after a bump in step
3a), the `dpkg --compare-versions` assertion passes without the `apt-get install` doing anything. To check,
comment out the block's install and build with `--no-cache`: if the assertion still passes, delete the whole
block and its comment. Because the base is pinned, this can only happen when someone bumps the pin; it will not
happen by itself. Do it in the same change as the bump. Leaving the block in costs one apt layer.

## 6. Record it

Add a `docs/BUILD-LOG.md` line: date, package, CVEs, which of 3a or 3b applied. If 3b, also say when you
expect to remove it.

## Not Debian packages

Grype also reports `pip` and the Python interpreter (`python 3.12.x`, type `binary`). Those are in the
base image, not in our locks, and today they appear only at MEDIUM or lower. If one reaches HIGH:

- `pip` in the image: upgrade it in the Dockerfile, with the same comment and verification as 3b.
- Python itself: a newer published `python:3.12-slim` is the fix (bump the pin, step 3a). Do not hand-patch
  the interpreter.
- A package from `requirements.lock`: that is the `audit` step's job, not this one; fix it with
  `infra/lock-deps.sh`.

## The backup image (scanned, report-only, since 2026-11-25)

The `security` job also builds `infra/backup/` (`docker compose -p flowdesk build backup`) and scans it with the
same settings, **but with `fail-build: false`**: the findings are printed in the job's log and do not turn it red.

**Why report-only (DECISION, 2026-11-25, flagged to Kyle).** The first scan (MEASURED 2026-11-25, Grype with CI's
flags, exit 2) found fixable HIGH and CRITICAL findings, **none of them in rclone**:
- **The Timescale base**, `timescale/timescaledb:2.31.0-pg16`, the same image the stack's Postgres runs:
  - `postgresql16`, `postgresql16-client` and `postgresql16-plpython3` 16.15 (38 findings, fixed in 16.16);
  - `libpq` 18.6;
  - `krb5-libs`, `libssl3` / `libcrypto3`, `libexpat`, `libxslt`, `musl`, `python3`, `zlib`;
  - the image's own `timescaledb-parallel-copy` (go1.26.2, `golang.org/x/text` v0.22.0).
- **Alpine's `age` package**, built with `golang.org/x/crypto` v0.24.0 and go1.25.10.

A failing scan would keep CI red until the Timescale image is bumped. That is a version decision with restore
consequences ([the version trap](BACKUP.md#the-version-trap)), and the stack's Postgres moves with it, so it is
Kyle's, not this runbook's. **Decided 2026-11-26 (Kyle): the bump to 16.16 is approved, scheduled after IDEA-029's restore
drill passes, never before.** Never change the database image before an off-box backup has been proven to restore. The
order:
1. the drill passes;
2. a fresh verified backup;
3. the bump per this runbook, including any TimescaleDB extension update (`ALTER EXTENSION timescaledb UPDATE`;
   the version trap in BACKUP.md);
4. the gate;
5. CI.

**Then set `fail-build: true` on that step**, and from then on this runbook applies to the backup image as it does to
the backend. **Status 2026-12-17: steps 1 and 2 done; step 3 prepared and rehearsed, not deployed; the scan is still not
clear after it, so `fail-build` stays `false`** ("The database image: 16.15 to 16.16" below).

The Alpine packages (`age`, `curl`, `jq`, `tzdata`, `bash`) still float at build time. rclone does not: it is pinned
(below).

## The database image: 16.15 to 16.16 (prepared 2026-12-17; Kyle deploys)

**What changed in the repo (spec `docs/specs/2026-12-17-m2-close.md`, item 2).** The one definition,
`x-postgres-image` in `docker-compose.yml`, is `timescale/timescaledb:2.31.2-pg16` (was `2.31.0-pg16`). MEASURED
2026-12-17: that image runs PostgreSQL 16.16 and its TimescaleDB default is 2.31.2; it also ships the 2.31.0 library,
so a database made on 2.31.0 starts on it as it is and is then moved by `ALTER EXTENSION timescaledb UPDATE`. The backup
image is built FROM the same tag (its pg_dump becomes 16.16) and `infra/bench-bars.sh` reads the tag from compose.
**Not deployed**: the stack keeps running 2.31.0-pg16 until the steps below.

**Why `2.31.2` and not the newest (`2.32.3-pg16`, 2026-12-10).** The smallest step that reaches 16.16: a TimescaleDB
patch release, no minor upgrade. A minor upgrade is a separate decision with its own changelog to read.

**Rehearsed** by `bash infra/drill-pg-bump.sh <dump>` on throwaway containers (`flowdesk-pgbump-*`; never the
flowdesk project). One backup, three fingerprints (`infra/drill-fingerprint.sql`), which must be identical:
- **F1:** restored on the dump's own image;
- **F2:** that same data directory on the new image, then `infra/pg-extension-update.sh`. This is the deploy below.
- **F3:** a fresh new-image container with the extension created at the dump's version, restored by `restore.sh`,
  then updated. This is a pre-bump backup restored after the bump.

MEASURED 2026-12-17 on `flowdesk_20261217T041803Z.dump` (alembic 0016, 57,151 macro rows, 12,000 daily and 26,832 15m
bars): F1 = F2 = F3. The evidence is in `docs/evidence/2026-12-17-pg-16.16-drill.txt`.

**The version trap after the bump.** A backup taken BEFORE the deploy says `timescaledb_version=2.31.0`, and
`restore.sh` refuses it on a 2.31.2 target as before. Two ways to restore one:
- restore it on `2.31.0-pg16`, as its manifest's `image=` says;
- or do what F3 did: create the database, run `CREATE EXTENSION timescaledb VERSION '2.31.0'` in it, run `restore.sh`
  (it then sees 2.31.0 and accepts), and finish with `bash infra/pg-extension-update.sh`.

### The deploy, in order (Kyle)

**(a) Before anything: a backup newer than this change is in B2.** After the commit that carries this change, wait for
the next scheduled backup (03:00 ET) and its copy, then:

```
curl -s http://127.0.0.1:8000/health/data | python -m json.tool
```

Check three things under `backups`:
- `copy.copied_through` is a name stamp later than the commit;
- `copy.last_attempt_failed` is `false`;
- `copy.tampered` is `false`.

Do not go on otherwise.

**(b) Deploy 16.16.** On the desktop, from the repo root, with the commit pulled:

```
docker compose -p flowdesk stop api worker worker-ops beat backup
bash infra/backup.sh
docker compose -p flowdesk up -d postgres
bash infra/pg-extension-update.sh
docker compose -p flowdesk up -d --build
```

1. The writers stop first, so nothing writes between the safety dump and the image swap.
2. `infra/backup.sh` takes a plain safety dump on 16.15 into `dumps/`. It prints its path; keep the path. It is the
   rollback point.
3. `up -d postgres` recreates only Postgres, on the new image, with the same `pgdata` volume. A minor version needs
   no dump and restore.
4. `pg-extension-update.sh` must print `timescaledb 2.31.0 -> 2.31.2` for `flowdesk`, `postgres` and `template1`,
   and for any other database that has the extension. It stops on the first failure.
5. `up -d --build` rebuilds the backend and the backup image (FROM 2.31.2), runs `migrate` and recreates every
   service. The same commit carries migration 0017 and the URL-less `DATABASE_URL`.

**(c) Password rotation**, if it is done now: `docs/RUNBOOK-POSTGRES-PASSWORD.md`. It is independent of the bump;
doing it after (b) means one restart covers the image, and the rotation's own restart comes after.

**(d) Post-checks:**

```
curl -s http://127.0.0.1:8000/health/ready
docker compose -p flowdesk exec -T postgres psql -U flowdesk -d flowdesk -Atc "select current_setting('server_version'), (select extversion from pg_extension where extname='timescaledb'), (select version_num from alembic_version)"
docker compose -p flowdesk logs --since 15m backup | grep backup_scheduler_started
docker compose -p flowdesk exec -T postgres psql -U flowdesk -d flowdesk -Atq -v cutoff=2026-12-17T04:18:03Z -f - < infra/drill-fingerprint.sql
```

1. `/health/ready` says `"status":"ok"`.
2. The `psql` line prints `16.16|2.31.2|0017`.
3. The backup scheduler has started again.
4. The fingerprint at the drill's cutoff matches `docs/evidence/2026-12-17-pg-16.16-drill.txt` line for line, except
   two lines that the new migration changes: `alembic 0017` (was 0016) and `insert_only_triggers 33` (was 30; 0017's
   `bar_holds` adds three).
5. The next scheduled backup's manifest says `image=timescale/timescaledb:2.31.2-pg16`, `postgres_version=16.16` and
   `timescaledb_version=2.31.2`, and its copy succeeds (`copy.copied_through` moves).

**Rollback.** There is no in-place way back. The 2.31.0 image has no 2.31.2 library, so once (b) step 4 has run, the
old image cannot open this data directory. Going back means restoring the step-2 safety dump on `2.31.0-pg16` into an
empty volume (`docs/BACKUP.md`, "Restoring"). That wipes the volume, so it is irreversible and Kyle's call. Before
step 4, a rollback is just the old tag and `up -d postgres`.

**The backup image's scan after the bump (spec item 5): still not clear, stays report-only.** MEASURED 2026-12-17 with
Grype (`--only-fixed --fail-on high`) on the backup image built FROM 2.31.2:
- The Postgres findings are gone (`postgresql16` 16.15, 38 findings).
- 35 fixable HIGH matches remain. They are in the Timescale base's Alpine packages (busybox and ssl_client
  1.37.0-r31, libssl3/libcrypto3 3.5.9-r1, krb5-libs 1.22.3-r0, python3 3.14.10-r1, sqlite-libs 3.53.4-r0,
  libxml2 2.13.9-r2). Alpine's repository already has every fix; the image was built before them.
- More are in Go: our pinned `rclone` v1.76.0 (go1.27.3, golang.org/x/net v0.62.0) and the base's
  `timescaledb-parallel-copy` (go1.27.3).
- The newest base, `2.32.3-pg16`, still has 7 (busybox, krb5-libs, Go stdlib).

Clearing them needs one of these. Each is a decision, so `fail-build` stays `false`:
- an `apk upgrade` patch block in `infra/backup/Dockerfile`, like the backend's step 3b;
- a newer rclone, per the rclone bump below;
- a Timescale rebuild.

## rclone (the B2 uploader): the bump

rclone is not an Alpine package here (it is only in Alpine's edge branch). `infra/backup/Dockerfile` downloads the
release zip at an exact version and checks it against SHA256 values written in the Dockerfile, and the build refuses
any binary whose `rclone version` is not the pinned one. `backend/tests/test_backup_budget.py` pins that there is
exactly one version line and both hashes. To bump:

1. Pick the release on `https://rclone.org/downloads/` and read its changelog for the S3 backend.
2. In a throwaway container, download `SHA256SUMS` from `https://downloads.rclone.org/v<VERSION>/` and rclone's key
   from `https://rclone.org/KEYS`. Run `gpg --verify SHA256SUMS`: it must say **Good signature** from the key with
   fingerprint `FBF737ECE9F8AB18604BD2AC93935E02FF3B54FA` (`https://rclone.org/release_signing/`).
3. Copy the `linux-amd64.zip` and `linux-arm64.zip` lines into `PIN_RCLONE_SHA256_AMD64` / `_ARM64`, and the version
   into `PIN_RCLONE_VERSION`. Never name them `RCLONE_*`: rclone reads every `RCLONE_*` environment variable as a flag.
4. Build for both architectures (`docker buildx build --platform linux/arm64 --load ... infra/backup`), then run
   `bash infra/smoke-m2-slice2.sh` (the stand-in), then `verify-destination.sh` against the real bucket
   (docs/BACKUP.md).
5. A BUILD-LOG line: the version, and why.

The backup image is built for arm64 under QEMU by hand only (MEASURED 2026-11-25: builds, and rclone, jq and age run).
`infra/ci-checks.sh arm64` covers `backend/` only.
