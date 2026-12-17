# FlowDesk — Build Log

A narrative, session-by-session record of what got built and decided. Not a changelog (git
history covers that) and not a spec (docs/architecture.md covers that) — this is the "what
happened and why" thread between them, for a future session to read cold.

**Format:** reverse-chronological, newest entry at top. Append new entries; do not rewrite
old ones except to fix a factual error, and note the correction inline rather than silently
editing history.

---

## 2026-11-08 — M1 gate review: passed

Kyle recorded the M1 gate as **passed**. The review was run as if the ten slices had proven nothing: a fresh
`git clone` into a scratch directory, each §16 clause checked directly, then the slice smokes as a second opinion.

**What was checked, and what held**
- *Fresh clone, one command.* A bare `docker compose up -d` fails ("set in .env"); after `cp .env.example .env` it
  came up in 9 s (image layers were cached). §16 line 1080 itself says "fresh clone + `.env` + `docker compose up`",
  so the `.env` step is in the spec; there was no README saying so (fixed below).
- *Migrations.* Alembic at 0002, the four ops tables and TimescaleDB 2.31.0 present, `migrate` exited 0.
- *Backup restores clean.* Own round-trip, not the script's word: 25 ops rows plus a 5-chunk hypertable with a
  composite primary key. After `backup.sh` then `restore.sh` into a new database, row counts and content hashes were
  identical, the hypertable primary key survived, duplicates were rejected in an old chunk and a new one, the identity
  sequence continued, and restore refused a non-empty target.
- *Redis down.* HTTP 200, `degraded`, `checks.redis` = `{"status":"down","error":"ConnectionError"}`, `/health/live`
  unaffected, recovery to `ok`. Exactly what `docs/HEALTH.md` documents. Postgres down gave 503 `not_ready`; no 500s.
- *Never externally exposed.* Postgres and the API publish on 127.0.0.1, Redis publishes nothing. Probed every host
  IPv4 address including the LAN one: closed.
- *Public profile read-only.* POST/PUT/PATCH/DELETE 405, docs paths 404. The route invariant was checked for the
  `_IncludedRouter` vacuous-pass trap: it sees all four real routes and rejects a nested POST, a Mount and a WebSocket.

**What did not hold literally.** "Killing Redis/**worker/provider**": no worker or provider exists until M2. Kyle moved
those two to M2's gate. IDEA-032 records it as a spec defect (the ninth of the drift class); it is a relocation, not a
waiver.

**Caveats on the evidence**
- The dev stack held 5432 and 8000 and could not be stopped, so the clone ran on 55432 and 18000. A default-port start
  was not tested.
- Five smokes (1, 4, 5, 6, 9) failed on first run, and every cause was the reviewer's: a public-profile stack left
  running held the API port, and seeded test rows broke slice 6's fresh-install precondition. All passed after cleanup.
- Slice 2 was not run (it creates a global buildx builder). Slice 8 was not run during the review because it pinned the
  compose project name to `flowdesk` and would have acted on the dev stack.

**Fixed afterwards (one commit)**
- `infra/smoke-slice8.sh` no longer hard-codes `COMPOSE_PROJECT_NAME=flowdesk`. It pins the name compose derives for the
  invoking checkout (`docker compose config`), still honours an explicit override, and prints the project it is scoped to.
  Verified by running it in the scratch clone: all its checks went green and red as designed, the project was
  `gate-review`, and the dev stack's containers were untouched.
- `README.md` added: what FlowDesk is, the `cp .env.example .env` step, `docker compose up -d`, where the runbooks are.

**Observed, not fixed: the readiness check rebuilds alembic's `ScriptDirectory` on every call.**
`SqlRedisProbes.migration_revisions` (`backend/app/services/health_probes.py`) builds a fresh `Config` and
`ScriptDirectory` each time and re-executes every file in `alembic/versions/`. Measured in a throwaway container:
about 1.3 ms and 2 file executions per call at 2 migrations, no object reuse between calls, and it is synchronous
code inside an `async def`, so it runs on the event loop and the 2 s `asyncio.wait_for` cannot interrupt it. Cost
grows with the number of migrations. Not as hot as first suspected: the 10 s Docker healthcheck hits `/health/live`,
which never reaches it; the only built-in caller of `/health/ready` is the heartbeat, every 300 s, and it does not
call at all while `HEARTBEAT_URL` is blank. The "setup plugin alembic.autogenerate…" log lines seen during the
review were one-off (a single request ID, from a previous run), the first import of alembic, not per request.
The head cannot change while the process lives, so it could be computed once. Decision deferred to Kyle.

**Also noticed, unresolved.** CLAUDE.md says this machine has no arm64 emulation by Kyle's choice. On 2026-11-08
`docker run --platform linux/arm64 python:3.12-slim uname -m` printed `aarch64` and slice 8's arm64 check went green,
so emulation is present now. The CLAUDE.md note was not changed.

## 2026-11-05 — M1 slice 10 closed: the heartbeat drill passed

Result of the drill in `docs/HEARTBEAT.md`, run by Kyle against the real provider (Healthchecks, check
`flowdesk-desktop`, simple schedule, period 5 / grace 40, alert by email). Times are as Kyle reported them, EST.
The drill's calendar date wasn't given and isn't recorded here.

- **Arming:** pings showed on the dashboard within 5 minutes. The real provider accepted the URL and the 5/40
  timing, which closes the "confirm the dashboard accepts them" caveat in the runbook.
- **Outage:** `docker compose down` at 11:57. The DOWN alert arrived at 12:41:10, 44 minutes after the stack went
  down and inside the 45-minute design (period 5 + grace 40).
- **Recovery:** the UP notice arrived at 17:40:05. After that the stack pinged on schedule for about two hours with
  no gaps.
- **Disarmed:** `HEARTBEAT_URL` is blank again on this machine. The sender's logs show `armed: false` and
  `heartbeat_disabled`, as the runbook says to expect.
- **Now proven:** the real provider accepts the sender's pings, the 45-minute timing, an alert reaching someone off
  the box, and the recovery notice. This closes the first two items under "What has been proven" in ADR-0008.
- **Still not proven:** the sender on arm64 as a compose service (third item in that ADR section); the drill has
  been run on one outage shape only (full stack down), not on `degraded`; the smoke hasn't run on Linux.
- **Check paused:** per runbook step 6, Kyle paused `flowdesk-desktop` in the dashboard (reported after the first
  version of this entry). It is paused, not deleted, so it won't alert while `HEARTBEAT_URL` is blank. Pings
  resume it, so re-arming this machine later needs no new check.
- **Slice 10 is closed.** That makes M1 slices 1 to 10 all built. The M1 gate review is next, and its open question
  stands: the gate says "killing Redis/worker/provider", and no worker or provider exists until M2. That's Kyle's
  call; it is not decided here.

---

## 2026-11-04 — M1 slice 10: external dead-man heartbeat

- **What shipped:** `backend/app/heartbeat.py` (a stdlib-only sender), a `heartbeat` compose service,
  `infra/smoke-slice10.sh`, `backend/tests/test_heartbeat.py`, ADR-0008, `docs/HEARTBEAT.md`, IDEA-031. No new
  dependency, migration or CI job. pytest covers the sender's logic in CI; the smoke isn't in CI, to save minutes.
- **Status: built and smoke-tested, not yet proven end to end.** The drill in `docs/HEARTBEAT.md` needs a provider
  account, which only Kyle can create. Until it passes, nothing has shown that an alert reaches anyone: the real
  provider has never been called and the 45-minute timing has never run.
  *(Superseded, recorded 2026-11-05: the drill passed. See the entry above.)*
- **Push, not pull.** A pull monitor would have to reach the API from the internet, and the API is loopback-only.
- **Decided (Kyle):**
  - A ping means `/health/ready` is exactly `ok`, so `degraded` stops pings too. From M2 a dead Redis also stops
    Beat and the internal heartbeat, so nothing else would report it. The planning question offered "any 200" and
    `/health/live` as the alternatives.
  - 45 minutes of silence before an alert (period 5, grace 40), deliberately rather than a default. The downtime
    estimates behind it aren't measured.
  - The consequence is recorded in ADR-0008, not left to be found later: any new `degraded` condition also pages.
    The warning is also in `services/health.py` and `docs/HEALTH.md`.
  - `HEARTBEAT_URL` stays blank on development machines and is set only on a deployed instance. Alerts from a
    sleeping laptop would teach you to ignore them. The drill arms it temporarily.
  - The flapping blind spot goes in the ADR: a stack broken most of the time that lands one `ok` ping per 40 minutes
    reads as healthy.
  - The provider's fallback goes in the ADR as well, including the bad case: a provider that vanishes fails silently.
- **Found while building:**
  - **Healthchecks answers a mistyped UUID with 200 `OK (not found)`**, per its docs, so checking the status code
    alone would report a typo as success. The sender reads the body.
  - The image's `HEALTHCHECK` is inherited by anything built from it. It probes port 8000, so the sender would be
    unhealthy forever and hang `wait_ready`. Disabled for this service.
  - Python as PID 1 ignores SIGTERM unless it installs a handler, which would make every `docker compose stop` wait
    the full 10 seconds. The sender installs one.
- **Verified on Windows / Git Bash, Compose v5.6.1:** `ci-checks.sh lint` and `test` (193 passed, 24 of them new);
  `smoke-slice10.sh`; smokes 1, 6 and 7 for regressions. Smokes 2, 3, 4, 5, 8 and 9 were not re-run. None of this has
  run on arm64. The smoke hasn't run on Linux.
- **Known limits, in ADR-0008:** outages under 40 minutes never page; flapping reads as healthy; a provider that dies
  fails silently; a deployed instance that loses its URL is unmonitored with only a log line; the dashboard's values
  can't be enforced from the repo.
- **Open for the M1 gate review, not decided here:** this is the last slice, but the gate says "killing
  Redis/worker/provider produces the documented health state", and no worker or provider exists until M2
  (`docs/HEALTH.md`). The gate can't pass literally. IDEA-029 (no automatic backups) doesn't block M1, but does block
  M2's first observation.

---

## 2026-11-04 — M1 slice 9: backup/restore

- **What shipped:** `infra/backup.sh`, `infra/restore.sh`, `infra/smoke-slice9.sh`, `docs/BACKUP.md`, a
  `backup-restore` CI job. No application code, migrations or dependencies changed.
- **Why the smoke uses a throwaway hypertable (Kyle's call at planning):** the four ops tables are plain, so a
  round trip of them proves nothing about what every later time series will be. The fixture also has a
  continuous aggregate and two policies, because §8 line 941 requires them and Timescale's backup pages don't
  mention them. It lives in a scratch database, inline in the smoke, with no Alembic revision.
- **Spike result, plain `pg_dump -Fc` + `pg_restore` on 2.31.0-pg16.** Source: 480 rows, 10 chunks.
  - Lost 48 rows, all of `_hyper_1_10_chunk`: `could not find hypertable with id 1`.
  - Lost the parent's primary key: `ONLY option not supported on hypertable operations`.
  - **So a duplicate key in a chunk created after the restore was accepted** (2 rows for one key). A duplicate
    in an old chunk was still rejected, because old chunks kept their own constraint.
  - Still showed 10 chunks, both jobs, `restoring=off`, and an identical aggregate, because the aggregate is
    materialized and its rows were restored separately. Exit code 1, `errors ignored on restore: 2`.
  - The plain restore did not fail outright: on a script that ignored pg_restore's exit code, or a check that
    looked at chunks and jobs, it would have passed. Only a row-level comparison caught the data loss.
- **Spike result, Timescale's documented procedure:** identical in every check, zero messages under
  `--exit-on-error`, so no error allowlist was needed. Works both into a database with the extension
  pre-installed and into a `template0` database without it. The aggregate and both policies survive; the
  retention job runs and deletes nothing.
- **The spike changed the plan.** The planned primary-key test passed on the plain restore, because it inserted
  into an old chunk. Added: index and constraint definitions in the structure comparison, a duplicate-key test
  in a chunk created after the restore, and a "primary key lost" red check.
- **Decided (Kyle):**
  - Nightly scheduling is not built. IDEA-029 holds scheduling, retention and off-box copies, and must be
    resolved before M2 writes its first persistent observation. M1 can therefore pass with no automatic backup.
  - Compressed chunks aren't in the fixture. The spec doesn't use them.
  - CI runs this smoke on every code push.
  - `docs/BACKUP.md` states the version trap explicitly: an old dump needs the old image tag.
- **Built to §15 item 7b, the strictest of three bars:** a fresh *container* and the app serves from it. CLAUDE.md
  says fresh DB, the §16 gate says restores clean. `/health/data` must return a feed name that exists only in
  the source, so the answer can't come from the real database.
- **Also verified by hand, not in the smoke:**
  - Version trap on a real older image (2.30.0-pg16), both directions: refused, naming the right image, nothing
    created. The upgrade path works: restore on the old image, swap the image on the same volume, `ALTER
    EXTENSION timescaledb UPDATE`. Rows, aggregate, chunks and job unchanged. One minor version only.
  - The `docs/BACKUP.md` disaster sequence, literally, on a separate compose project: plain `up -d` first is
    refused (`not empty`), and the documented order ends with `/health/ready` ok. That database had no
    hypertables, since the real schema has none yet.
- **Found, not fixed: slices 3 and 4's "empty" databases aren't extension-free.** The image pre-installs
  timescaledb in `template1`, so `CREATE DATABASE` inherits it, and migration 0001's `CREATE EXTENSION` has only
  ever been a no-op in those smokes. Confirmed on a fresh container. Their passing says less than their comments
  claim. `restore.sh` uses `template0` so that it doesn't depend on this. Tracked as IDEA-030, which also records
  a one-off manual run: on a `template0` database, 0001 does create the extension on this image.
- **Found and fixed in the follow-up: `smoke-slice8.sh` leaked 9 scratch databases per run.** `migrated_url` in
  `test_ops_tables.py` ran `command.upgrade` before its `yield`, so slice 8's deliberately raising migration
  skipped the `DROP`. It now uses `try/finally`, and `smoke-slice8.sh` fails if any scratch database survives a
  raising migration. The 18 left on this machine were dropped by Kyle's decision: 0 tables each, background
  workers only. CI was never affected: its database is discarded.
- **Not proven:** arm64 (nothing here has run on it), restore time at real volumes, and a dump taken under live
  writes. The hand-run checks ran on Windows / Git Bash only. The smoke itself also passed on Linux: the
  `backup-restore` CI job was green on its first run, at `de72da8` (corrected from "has not run yet").
- **Git Bash bit again:** it rewrote the `/health/ready` argument into a Windows path on its way to `docker.exe`,
  which read as the API failing against the restored database. `MSYS_NO_PATHCONV=1` on that call.

---

## 2026-11-04 — M1 slice 8: CI

- **Follow-up, same day (supersedes the matching points below):**
  - The `certifi` licence entry is removed by owner decision. `pathspec` is now the only MPL-2.0 entry.
  - `smoke-slice2.sh` now skips the arm64 half with a notice when the probe reports `exec format error`,
    pointing at CI's arm64 job. Any other probe failure still fails. Reinstalling emulation locally was
    declined. CI's `arm64` job is the only arm64 gate.
  - **The 180 ignored Grype matches, now reviewed: 0 Critical**, 60 High, 63 Medium, 11 Low, 46
    Negligible. All 180 are Debian 13.7 base-image packages, none from our Python dependencies. The 60
    High rows are 18 unique CVEs: 59 rows Debian marks `wont-fix` and 1 `not-fixed` (zlib,
    CVE-2026-85091, a heap buffer overflow). None is on the known-exploited list, and EPSS tops out at
    0.6%. Scanned amd64 only, with the 2026-11-04 Grype DB, on a floating base tag, so this is a
    snapshot. Nothing fixed: it is an input to the base-image choice before deploy.

- **What shipped:** `.github/workflows/ci.yml` with six jobs (lint, test, migration-smoke, arm64,
  security, license); `infra/ci-checks.sh`, the same code for CI and a local shell;
  `infra/lock-deps.sh` and three hash-pinned locks; `backend/pyproject.toml`;
  `backend/tools/license_audit.py` and `banned_phrases.py`; `infra/smoke-slice8.sh`. The Dockerfile
  now installs with `--require-hashes`. Actions are pinned to full SHAs, with `contents: read` and no
  secrets. Runs on push to main and manually; only `security` runs nightly. Docs-only pushes skip CI.
- **Repo visibility:** found public during planning, though it was meant to be private. Kyle made it
  private on 2026-11-04. It had been public since 2026-10-22, with 0 forks. `.env` was never committed;
  the rest of the history was not audited for secrets.
- **mypy:** first-ever `--strict` run reported 27 errors, against a stop threshold of 50 set by Kyle
  (25 in tests, 1 in app, 1 in alembic). All fixed with annotations. Pre-existing `# type: ignore` and
  `# noqa` comments were removed too, so none remain. No runtime behaviour changed. `0002_ops_tables.py`
  changed only in an annotation (`sa.Column[int]`).
- **Decided:**
  - Licences: IDEA-027. PSF-2.0 allowed, MPL-2.0 per package. Note the gate caught `pathspec` (MPL-2.0,
    via mypy) after the original decision named only `certifi`, and the `certifi` entry now matches
    nothing because the `httpx2` swap removed it from the audited set.
  - `httpx` -> `httpx2`: clears the Starlette deprecation warning deferred at slice 2.
  - QEMU on amd64 for arm64, because native arm64 runners aren't free on private repos.
  - Grype, not Trivy, for the image scan: Trivy's action tags were hijacked in March 2026
    (CVE-2026-33634).
  - pip-tools is pinned in `lock-deps.sh`, not in the dev requirements as first planned, so that its
    dependencies stay out of the licence audit. `actions/setup-python` and `setup-buildx-action` were
    dropped from the plan: the checks run in containers and don't need them.
  - The LICENSE file is on hold by owner decision, tied to whether the repo stays private and any later
    commercialisation. So this slice does not complete decision 24, which also requires FlowDesk's own
    repo to carry MIT or Apache-2.0.
- **Banned-phrase check, built earlier than the spec places it.** §16 gives a forbidden-vocabulary test
  to M5.5, and §7.5/§15 have one for premium templates. Kyle moved it here as a lint rule. CLAUDE.md
  claimed "a grep test enforces this" when none had ever existed; that line is corrected. The check
  scans 0 files today because no UI, template or prompt paths exist yet, so it guards nothing real until
  they do. Its tests plant files to prove it fires. M5.5's recommendation vocabulary is a different list
  and is still M5.5's job. Decision 14 and §17 word the "arbitrage" ban differently: IDEA-028, open.
- **Known future friction (not a defect):** the rule is literal with no suppression, so "not guaranteed"
  fails it. That's correct per §17 as written, but it collides with standard disclaimer language, and
  M5.5 is where disclaimers get written.
- **Verified:**
  - CI run 41910297474 on `dbe1dd6`: all six jobs passed, confirmed from the logs. 169 tests passed with
    none skipped, 36 packages licence-audited, slice 3 smoke passed, arm64 answered `/health/live` 200
    under emulation.
  - `smoke-slice8.sh` locally: four gates green; ruff, type error, banned phrase, stale lock, failing
    test, skip guard, raising migration, known advisory, unknown licence and empty licence report each
    go red for the expected reason; phrases in docs don't fire.
  - Smoke 1 and 3 to 7 pass locally against the locked image after the type fixes.
- **Not verified / not covered:**
  - **arm64 is proven only under QEMU.** Nothing has run on arm64 hardware, and migrations and
    TimescaleDB have never run on arm64 at all. This stays open until a deploy to the §13 ARM VM.
  - **The Grype gate has only ever passed.** It has not been shown to go red, because the local smoke
    doesn't run it. The first run reported 193 matches: 180 with no fix (ignored by `only-fixed`, and
    their severities were not reviewed), 13 fixable at Medium or below, in the base image's `pip` 25.0.1
    and Python 3.12.16.
  - The licence gate's red path was tested at tool level, not end to end through a real package.
  - **`smoke-slice2.sh` fails on this machine** at the arm64 half with `exec format error`, because
    emulation went missing from Docker Desktop again. The amd64 build and smoke 3 pass. CI covers the
    arm64 build.
  - `python:3.12-slim` in the Dockerfile is a floating tag, so the base image isn't pinned the way the
    Python dependencies are. §13 names lock files and Actions, not base images, so it's left as is.
- **Actions minutes:** the first run took about 3 minutes end to end. Rounding each job up, that's about
  11 billed minutes per push, well under the plan's 25-minute guess, plus about 3 per night for `security`.

## 2026-11-03 — M1 slice 7: private/public compose profiles

- **What shipped:** `api` (`profiles: [private]`) and `api-public` (`profiles: [public]`) from one
  shared compose definition, on the same loopback port; `COMPOSE_PROFILES=private` in `.env.example`;
  `DEPLOYMENT_MODE` in `app/settings.py`; `app/route_policy.py`; `create_app(mode)`;
  `redact_providers` / `redact_data`; `tests/test_public_profile.py`; `infra/smoke-slice7.sh`.
- **Gate (IDEA-019):** every public-profile route uses only GET, HEAD or OPTIONS, and anything the
  check cannot classify fails it. There is no admin-guarded branch, because no admin route exists; the
  first one defines what "guarded" means. Not internet-ready: `api-public` is on loopback, and strict
  CORS, request-size limits and rate limits have no owning slice (IDEA-019 addendum).
- **Decided:**
  - The invariant is also enforced at startup: a public app with a violating route refuses to boot,
    so it holds before slice 8 CI exists.
  - Redaction removes the key rather than nulling it, since null reads as "no error".
    `last_error_at`, `last_attempt_failed` and `status` stay.
  - `/redoc` is off too. The rider names `/docs` and `/openapi.json`; `/redoc` serves the same schema.
  - An unrecognised `DEPLOYMENT_MODE` refuses to start, with no case-folding. Unset means private (§14).
  - The shared host port is the "choose one" enforcement: enabling both profiles fails on the bind.
- **Measured on Compose v5.6.1:** `--profile public` replaces `COMPOSE_PROFILES=private` from `.env`
  rather than adding to it; `COMPOSE_PROFILES=private,public` enables both. Switching needs the other
  API removed first (`docker compose rm -sf api`), or the port is still held.
- **Found: `iter_route_contexts` silently drops unknown route types nested in an included router**
  (FastAPI 0.162.0, `_IncludedRouter._build_effective_context` returns None), which looked like a hole
  in the fail-closed check. It is not one today: dispatch drops them too, so a live request gets 404.
  Top-level unknown types, Mounts, Hosts and WebSockets are all walked and fail. A test pins the
  walk-matches-dispatch behaviour against a future upgrade. `app.routes` being opaque is pinned too.
- **Corrected:** the plan said the local `.env` lacked `COMPOSE_PROFILES`. It already had it.
  `infra/lib.sh` still defaults it, for any older `.env`.
- **Verified:** full suite in the built image (slice 4/5 pattern, `DATABASE_URL` set against compose
  Postgres): 114 passed, 0 skipped. The first run had 4 failures from a real bug in a violation-message
  f-string, fixed in the code. Smoke 1 through 7 pass (2 and 5 after the fixes below). Smoke 7 can fail: a POST route added to the
  health router stops the public app from starting (`/health/mutate: not read-only (POST)`), and
  disabling redaction is reported as a leak. Fresh-clone check on a wiped volume: `up -d` starts `api`
  in private mode, `/health/ready` ok, schema at 0002. All of this ran from a scratch copy of the
  working tree on port 55432, because of the Postgres service below.
- **Environment problems found during verification:**
  - **arm64 emulation was missing, now installed by Kyle.** The arm64 build first failed with `exec
    format error` at `pip install`, and untouched `HEAD` failed identically, so it was not this slice.
    With emulation installed, `smoke-slice2.sh` passes from the repo with this slice's code: all 8
    arm64 build steps complete, and a throwaway arm64 `python:3.12-slim` container runs. The arm64
    image of FlowDesk itself has still only been built, not started.
  - **Smoke 5 needed a host `python3`**, which this machine's Git Bash lacks, and reported that as
    "non-JSON line in api logs". Fixed in its own commit: validation now runs inside the api
    container, and the failure message is the validator's own. Passes with no host `python3`; a
    non-JSON line and a validator that cannot run each fail with an accurate message.
  - **The native `postgresql-x64-17` service holds 5432** (automatic start, as in slice 1), so
    `docker compose up -d` in the repo fails here until it is stopped or `POSTGRES_PORT` is changed.
  - A GET handler that writes is still unenforced (IDEA-019), and the invariant reads routes, so
    it does not see anything answered from ASGI middleware.

## 2026-10-28 — M1 slice 6: /health/ready · /health/data · /health/providers

- **What shipped:** `backend/app/api/health.py` (three routes appended; `live` untouched),
  `app/services/health.py` (pure logic: checks, feed classification, response assembly),
  `app/services/health_probes.py` (the real Postgres/Redis/Alembic probes), `app/deps.py`,
  `app/settings.py`; `tests/test_health_ready.py`, `tests/test_health_db.py`;
  `infra/smoke-slice6.sh`; `docs/HEALTH.md` (the documented states); IDEA-025. `redis==8.1.0`
  added. Compose `api` now gets `DATABASE_URL` and `REDIS_URL`, still with no `depends_on`.
- **Gate:** Redis killed -> `/health/ready` 200 `degraded`; Postgres killed -> 503 `not_ready`;
  `/health/live` 200 throughout; `/health/data` and `/health/providers` unaffected by Redis and
  `503 unavailable` (not 500) without Postgres; both recover on restart. The smoke script asserts
  all of it against the real stack, and treats any 500 or any answer slower than 10 s as failure.
- **Decided:**
  - Redis down is `degraded` (200), Postgres down or schema behind is `not_ready` (503).
    Redis is never the source of truth. Only the exception class is reported, never its message
    (messages carry DSNs).
  - **Three feed situations, three states.** No rows -> `no_feeds`. A known feed with
    `last_success_at IS NULL` -> `never_succeeded` (`stale: false`, top-level `pending`): not
    stale, just not yet run. A feed that succeeded but is past its threshold -> `stale`. Only
    `stale` means something broke. `providers_health` has no first-seen column, so
    `never_succeeded` has no age and cannot escalate by itself; that needs a §8 column (logged as IDEA-026, an implementation finding, separate from IDEA-023).
    `last_attempt_failed` shows whether a never-succeeded feed has been failing since the start.
    None of this is reachable until M2 (the table is empty); it is tested with synthetic rows.
  - A feed with no configured threshold reports `stale: null` / `no_threshold`. There is no
    global default, because §6.11 ties thresholds to each series' own cadence.
  - Bare JSON, not the §9 envelope: IDEA-025.
  - `/health/data` reports the latest ingestion/backfill/task rows and does not judge them: §8
    has no status vocabulary (IDEA-022), so a verdict would be invented.
- **Depends on IDEA-024 (unresolved):** `/health/data` reads backfill progress from
  `backfill_runs`, which is §16's reading (line 1109). §10 line 1003 says it comes from
  `providers_health`. If IDEA-024 is resolved the other way, the `backfills` key in
  `/health/data` and its query in `health_probes.py` move. Marked with an `ASSUMPTION` comment in
  `assemble_data` and in `docs/HEALTH.md`.
- **Open item with a home now:** the `DATABASE_URL` password-encoding problem from slice 3 (a
  password with URL-reserved characters breaks the URL compose assembles) is still unfixed and
  was deliberately left out of this slice. `app/settings.py` is where the fix belongs: build the
  URL there from `POSTGRES_USER`/`POSTGRES_PASSWORD`/`POSTGRES_DB` with percent-encoding, and let
  compose pass the parts instead of a pre-assembled string. Until then the caveat comment in
  `docker-compose.yml` stands for both `migrate` and `api`.
- **Found:** `TestClient` used without a `with` block gives every request a fresh event loop, so
  a pooled asyncpg connection from one request breaks on the next (`RuntimeError` from
  `/health/data` after `/health/providers`). A test artifact, not a product bug (uvicorn has one
  loop); `test_health_db.py` holds the client open. The imports are also lazy by design:
  `app.deps` loads sqlalchemy/redis inside `get_probes`, so the existing
  `test_live_does_not_pull_in_db_or_redis_clients` still passes unchanged.
- **Verified:** full suite with `DATABASE_URL` against the compose Postgres in a Python 3.12
  container: 56 passed, 0 skipped. `smoke-slice6.sh` passes; `smoke-slice1` through `5` still
  pass after the compose and image change (slice 2 includes the amd64+arm64 build with the new
  dependency).
- **Not verified / not covered:** killing the worker or a provider (also in the M1 exit gate) is
  not testable until M2 creates them. The arm64 image compiles but has not been run. Whether the
  public profile may expose `providers[].last_error` is a slice 7 question, tied to IDEA-019.
  *(Update 2026-11-02: IDEA-019 resolved; the public profile redacts `last_error`.)*

## 2026-10-28 — M1 slice 5: structlog JSON + correlation-ID middleware

- **What shipped:** `backend/app/logging.py` (`configure_logging`: structlog + stdlib bridge, one
  JSON object per line on stdout, `LOG_LEVEL` env, default INFO); `backend/app/middleware.py`
  (`CorrelationIdMiddleware`, pure ASGI); `backend/tests/test_logging.py`;
  `infra/smoke-slice5.sh`. `structlog==26.1.0` added. Uvicorn runs with `--no-access-log`;
  compose passes `LOG_LEVEL` through to `api`.
- **Gate:** one request, one JSON line carrying `request_id`; the response echoes it in
  `X-Request-ID`. The smoke script also asserts every line the api writes is valid JSON.
- **Decided:** an inbound `X-Request-ID` is honoured only if it matches
  `^[A-Za-z0-9._-]{1,64}$`, else a `uuid4().hex` is generated. The regex is not injection
  defence (JSONRenderer already escapes newlines); it bounds length and keeps ids greppable.
  Successful `/health/*` requests (status < 400) log at DEBUG so the 10s Docker healthcheck does
  not flood `docker compose logs api`; any status >= 400 logs at normal level, so a failing probe
  is never hidden. JSON only, no console renderer. `uvicorn.access` is forced off in code as well
  as by the flag, because the first smoke run showed it came back when `configure_logging`
  re-enabled propagation (two lines per request).
- **Known gap (deferred, `# DECISION:` in `middleware.py`):** an unhandled-exception 500 has no
  `X-Request-ID` response header. Starlette's outer `ServerErrorMiddleware` builds that response
  outside our middleware. The log line still carries the id. Fix needs an exception handler.
- **Extension point, not built:** the contextvar binding (`structlog.contextvars`) is where
  propagating the id into Celery tasks goes later, so a scheduled job's logs can carry the id of
  whatever triggered it.
- **Smoke-script note:** because health probes are DEBUG, `smoke-slice5.sh` recreates `api` with
  `LOG_LEVEL=DEBUG`. An EXIT trap restores the stack as found on every exit, failures included:
  the original `LOG_LEVEL` (or none), and api running or stopped as it was. Checked on the pass
  path, a forced failure, and an api that started out stopped.
- **Verified:** full suite with `DATABASE_URL` set against the compose Postgres, run in the built
  `flowdesk-api` image (interpreter and installed deps from the image; `backend/` mounted for
  `tests/`, which `.dockerignore` keeps out of the image; pytest/httpx installed into the
  throwaway container only): 28 passed, 0 skipped, including the migration round trip and
  `alembic check` drift. No scratch databases left behind.

## 2026-10-28 — M1 slice 4: ops tables

- **What shipped:** migration `0002` creating `providers_health`, `ingestion_runs`, `task_runs`
  and `backfill_runs` exactly as §8 lists them (no columns added); SQLAlchemy models in
  `backend/app/models/ops.py` registered on `Base.metadata`; `backend/tests/test_ops_tables.py`;
  `infra/smoke-slice4.sh`. The tests check column names, column order and primary keys against
  §8. The column *types* they assert are the slice-4 decisions below, not spec requirements:
  §8 does not state them (IDEA-022). Do not read those assertions as spec conformance.
- **Decided:** `BIGINT` identity ids, `TIMESTAMPTZ` throughout (watermarks included), `TEXT`
  status with no CHECK, no indexes beyond PKs. Each has a `# DECISION:` comment. §8 types almost
  nothing for these tables, so these are stopgaps, logged as IDEA-022.
- **Spec defects logged:** IDEA-022 (types/nullability/constraints, incl. `backfill_runs`
  uniqueness; notes that TIMESTAMPTZ watermarks assume temporal feeds), IDEA-023
  (`providers_health` has no quarantine columns though line 374 says counts feed it), IDEA-024
  (§10 line 1003 vs §16 line 1109 on first-run progress source; sixth instance of the
  revised-without-dependents drift class).
- **Changed earlier work:** `infra/smoke-slice3.sh` pinned `alembic_version = 0001`, which would
  fail as soon as `0002` exists. It now asserts only that a version is recorded; each slice's own
  script pins its revision.

## 2026-10-28 — M1 slice 3: Alembic baseline + migration smoke test

- **Baseline `0001`** creates the timescaledb extension and nothing else; downgrade is a
  deliberate no-op (dropping the extension would cascade into every later hypertable). The
  migration owns the extension so a restore into a fresh DB (slice 9) does not depend on the
  image's init scripts. `Base.metadata` carries a constraint naming convention from day one.
- **Async env.py** (asyncpg only, no second driver). Alembic's machinery is synchronous;
  `connection.run_sync(fn)` runs it inside the async connection's greenlet so each DB call
  awaits asyncpg underneath. `asyncio.run` is the single place the event loop is created.
- **Pins:** alembic 1.20.1, sqlalchemy 2.0.55 (spec says 2.0; 2.1.x exists and was not
  adopted), asyncpg 0.32.0.
- **`migrate` is a one-shot compose service**, not a dependency of `api`, so `/health/live`
  stays up when Postgres is down. Slice 6's `/health/ready` will report "migrations not
  applied" rather than the API crashing.
- **Found: `docker compose up -d --wait` fails when a one-shot exits, even with exit 0.**
  Verified on **Docker Compose 5.6.1**, with `restart: "no"` set: `--wait` printed
  `container flowdesk-migrate-1 exited (0)` and returned 1. Version-specific behaviour; recheck
  after Compose upgrades. Decision: `--wait` is test plumbing, not the exit gate, so
  `docker compose up -d` stays the one command and only the smoke scripts changed. They now
  share `infra/lib.sh` `wait_ready` (long-running services healthy; one-shots exited 0), and
  slices 1 and 2 were moved onto it. Checked that it can fail: a wrong password makes migrate
  exit 1 and `wait_ready` reports it.
  *(Correction 2026-11-03: this entry does not say which machine. Per Kyle, this observation was on
  the other machine. This machine, Wazza, reports Compose v5.6.1 / Docker Desktop 4.98.0 as of
  2026-11-03. It was upgraded from Docker Desktop 4.34.2 at about 14:12 local that day: the backend
  log has the last 4.34.2 client at 20:11:51Z and the first 4.98.0 client at 20:12:59Z, and the
  install log is stamped 14:12. v2.29.2-desktop.2 is Kyle's reading of this machine; it matches the
  time before the upgrade and is no longer installed here. `--wait` was tested here on v5.6.1 on
  2026-11-03 and reproduces: `container fdverify-migrate-1 exited (0)`, exit 1, every other service
  healthy. Whether it reproduces on v2.29.2-desktop.2 is untested.)*
- **Bug caught on first run:** the `alembic` entry point does not put the project root on
  `sys.path`, so `env.py` could not import `app` (`ModuleNotFoundError`). Fixed with
  `prepend_sys_path` in `alembic.ini`.
- **Slice 2 test fixed:** `test_live_does_not_pull_in_db_or_redis_clients` asserted against the
  shared `sys.modules`, which is order-dependent once any other test imports sqlalchemy. It now
  checks in a fresh subprocess. (The removed no-op `starlette` import line was dead code.)
- **Tests:** `backend/tests/test_migrations.py` (scratch DB; upgrade on empty, downgrade/upgrade
  round trip, single head, `alembic check` drift) is skipped without `DATABASE_URL`; slice 8 CI
  will supply it. Smoke scripts 1, 2 and 3 pass, slice 3 also from a cold `down -v`.

## 2026-10-28 — M1 slice 2: FastAPI app, Dockerfile, /health/live

**What shipped**

- `backend/`: `app/main.py` (app factory), `app/api/health.py` (`GET /health/live` returns
  `{"status":"ok"}`, touches nothing else), `tests/test_health_live.py`, `Dockerfile`
  (`python:3.12-slim`, non-root uid 10001, stdlib healthcheck), pinned `requirements.txt` and
  `requirements-dev.txt` (fastapi 0.162.0, uvicorn 0.54.0, pytest 9.2.0, httpx 0.28.1).
- `api` service in `docker-compose.yml`, published on `127.0.0.1:${API_PORT:-8000}`, no
  `depends_on`. `API_PORT` added to `.env.example`. `infra/smoke-slice2.sh`.
- IDEA-021 logged in `docs/SPEC-DEFECTS.md`; CLAUDE.md's `/healthz` line corrected.

**Verified:** pytest passes (3 tests) inside `python:3.12-slim`. `infra/smoke-slice2.sh`
passes: multi-platform build of linux/amd64 and linux/arm64 succeeds, the compose container
reports healthy, `/health/live` returns 200 with the expected body, and the port is bound to
127.0.0.1. Container runs as uid 10001. `smoke-slice1.sh` still passes.

**Decisions**

- Route is `/health/live` (§16 M1 scope), not `/healthz` (§9, §5). The precedence rule in
  CLAUDE.md is literally about §3 vs §16; applying it here is an inference. See IDEA-021.
- Multi-arch smoke: both platforms are built without `--load` (a manifest list cannot be
  exported by the docker exporter); the host-platform image is what compose runs. This machine
  uses the containerd image store, so no extra builder is needed; the script creates a
  `docker-container` builder `flowdesk-multiarch` only when that store is absent. That fallback
  branch was not exercised here.
- Plain pinned requirements files, not uv/poetry; hash-pinned locks wait for slice 8 CI.
- Tests run in a Python 3.12 container because the host has 3.13.

**Not verified / notes**

- The arm64 half of the build proves it compiles, not that it runs; no arm64 container was
  started. Only emulated-build success is evidence.
- pytest warns that Starlette's `TestClient` with `httpx` is deprecated in favour of `httpx2`.
  Left as is for now; revisit when pinning in slice 8.
- FastAPI's `/docs` and `/openapi.json` are still on; slice 7 should decide for the public profile.
  *(Update 2026-11-02: decided in IDEA-019; both are disabled under the public profile.)*

---

## 2026-10-28 — M1 slice 1: compose with Postgres/TimescaleDB and Redis

**What shipped**

- `docker-compose.yml` at the repo root: `postgres` and `redis`, nothing else. `.env.example`,
  `.gitattributes` (LF for `*.sh`), `infra/smoke-slice1.sh`, and a filled-in `Commands`
  block in CLAUDE.md.
- Pinned `timescale/timescaledb:2.31.0-pg16` and `redis:7.4-alpine`. Both verified with
  `docker buildx imagetools inspect` to publish linux/amd64 and linux/arm64. The first
  candidate, 2.17.2, was rejected as stale (2024 line); 2.31.0 was the newest 2.x pg16 tag
  on 2026-10-28. `timescale/timescaledb` is still the maintained repo.
- Postgres published on `127.0.0.1` only; Redis publishes no host port.

**Verified:** `infra/smoke-slice1.sh` passes on a cold start (`down -v`, then up) and on a
warm one: `select 1`, timescaledb extension present, Redis `PONG`, Redis unpublished,
Postgres bound to loopback.

**Decisions**

- Healthcheck uses `pg_isready -h 127.0.0.1` plus `start_period: 30s`. The `-h` forces TCP
  because the entrypoint's temporary init server is believed to listen on the unix socket
  only. Not tested in isolation: the cold-start pass shows the check does not break init,
  not that a socket-only check would have failed.
- Redis has no persistence: it is never the source of truth.

**What broke**

- A native Windows `postgresql-x64-17` service held port 5432, so compose could not bind.
  Stopped by the user; `POSTGRES_PORT` in `.env` is the escape hatch if it recurs.
- The smoke test's first Redis check was wrong: `docker compose port` prints `:0` with exit 0
  for an unpublished port, so any non-empty output tripped it. Fixed in the script.

**Not done:** no image of ours is built yet, so `docker buildx build` for amd64+arm64 starts
mattering in slice 2 (first Dockerfile). Nothing committed.

---

## 2026-08-16 — M0 closed: seven ADRs, oracle fixtures, IDEAS registry consolidated to twenty

**What shipped**

- All seven ADRs in `docs/adr/` (0001–0007), closing M0's outstanding-deliverables list:
  0001 FX base/quote convention, 0002 raw-vs-adjusted price policy, 0003 point-in-time
  observation model, 0004 snapshot/watermark policy, 0005 event natural keys & episodes,
  0006 delivery semantics, 0007 private-vs-public deployment mode.
- `tests/fixtures/premium_oracle.json` — the three oracle cases required by §15/ADR-0001:
  the §7.5 hand-computed worked example, a real spike-evidence case (verbatim from
  `spikes/spike1_evidence.json`), and a synthetic non-0.1-ratio case.
- `docs/IDEAS.md` consolidated to twenty entries (IDEA-001 through IDEA-020). IDEA-001
  through 012 are the pre-existing parked-feature backlog; IDEA-013 through 020 are new —
  spec defects surfaced while writing the ADRs, not features.

**Decision:** M0 is CLOSED as of this date.

**The eight spec defects found while writing ADR-0005/0006/0007 (IDEA-013–020)**

Each is a real contradiction or gap in the frozen spec, not a proposal — logged so a future
session doesn't have to rediscover them by re-reading §8 line by line.

1. **IDEA-013** — `events.natural_key` (§8, no date component) contradicts §7.16's own
   five-day-episode worked example (which needs five distinct rows to exist). Blocks M3;
   needs a decision on which side is wrong before the dedup framework is built.
2. **IDEA-014** — `events.episode_id`'s inline comment cites `§7.15` (Risk Lens); should
   cite `§7.16` (Episodes). Cosmetic, predates a v4.7 renumbering. Doesn't block M3 alone.
3. **IDEA-015** — CLAUDE.md's §17.1 hard rule ("never integrate a broker API... in any
   phase") cites decision 15 as its authority while decision 15 (as revised in v4.1) actually
   defines a gated Execution Plane that may execute. Pre-v4.1 text that never got updated.
   Resolved same day — see below.
4. **IDEA-016** — `alerts` (§8) has no FK back to the `events` row that fired it — no
   `event_id`, `calculation_run_id`, or `snapshot_id`. `alert_rules`/`alerts` predate the
   events-v2 lineage redesign. Likely blocks M4's alert-history join and M8's per-alert
   retry view.
5. **IDEA-017** — M3's exit gate promises "exactly once" dispatch across all channels
   including Discord, which is structurally impossible (no idempotency key on Discord's
   webhook API — a timeout is indistinguishable from a lost send). Overclaim, not just an
   unspecified mechanism; needs the gate split into in-app (exactly-once, achievable) vs.
   webhook (at-least-once, the real ceiling).
6. **IDEA-018** — IDEA-003's own unfreeze triggers cite "confidence tier: low, per
   ADR-0007," but confidence tiers are §7.16 content and ADR-0007 is private-vs-public
   deployment mode — dangling reference, predates the current ADR numbering.
7. **IDEA-019** — M1's exit gate ("public profile exposes read-only routes only") conflicts
   with §14's own two-tier design, which allows an authenticated admin surface that mutates.
   Needs a `# DECISION:` before M1's acceptance tests are written, since the two readings
   produce different implementations. *(Update 2026-11-02: resolved as B-minimal; see the
   IDEA-019 entry in `docs/SPEC-DEFECTS.md`.)*
8. **IDEA-020** — the LLM spend cap's "hard-stop" is enforced by a Redis daily counter, but
   Redis is explicitly never the source of truth (decision 26) and a restart/eviction resets
   it mid-day — a real, if small, gap between what §14 claims and what's actually guaranteed.

**IDEA-015 was also resolved today**, not just logged: CLAUDE.md's broker rule was rewritten
to match decision 15 as revised (Execution-Plane code is out of scope until M0–M8 ship and
decision 15's gates are met, rather than banned outright), with the drift explained inline.
The other seven (013, 014, 016–020) remain open — each needs either a `# DECISION:` comment
or a spec correction release before the milestone it blocks starts.

**Pattern noticed:** IDEA-015's writeup ended up cataloguing five separate instances of the
same drift class across the ADRs — a revision or renumbering happened somewhere in the spec
and a dependent reference elsewhere was never updated to match (three stale `§` citations,
one stale hard-rule authority, one schema table that predates a redesign). That's what
motivated the full cross-reference audit now queued as a pre-M1 cleanup item (see CLAUDE.md
"Current state").

**Lesson learned — whole-file rewrites drop content near the end**

While drafting IDEAS.md and the ADRs, a whole-file rewrite of a long document silently
dropped content near the end of the file three separate times during this session — not a
tool failure, a self-inflicted editing habit (regenerating the entire file from a truncated
mental model of it instead of extending what was there). Each time it required restoring the
missing entries from git history.

**Mitigation going forward:** default to append-only edits on long documents (add new
sections at the end or via targeted inserts, don't regenerate the whole file), and run
`git diff` before committing any change to a long document to confirm nothing upstream of
the edit point silently disappeared.

## 2026-11-08 — post-gate follow-ups

- **Drift class settled.** IDEA-015 is in the class (it is the defining case). The canonical list now lives at the
  top of `docs/SPEC-DEFECTS.md`; IDEA-032 stays the ninth. The "seventh" in IDEA-019 and "sixth" in IDEA-024 are one
  low and were not edited. The IDEA-006 line is counted with IDEA-014, not separately (stated there; overrule moves
  the count by one).
- **arm64.** CLAUDE.md said this machine had no arm64 emulation; it does. Migrations 0001-0002 and the smoke-9
  hypertable, continuous aggregate and policy DDL ran clean on `timescale/timescaledb:2.31.0-pg16` and the API
  image under `--platform linux/arm64` (QEMU). Nothing needed fixing. Not covered: native arm64, backup/restore on
  arm64, the full compose stack on arm64.
- **`migration_revisions()`** reads the alembic head once in `SqlRedisProbes.__init__`, not per call: a blocking
  directory walk inside an `async def` is not cancelled by `wait_for`. Two tests added. CI lint and tests green
  (195 passed); smoke 6 re-run and passed against the rebuilt image.

- **Image scan red (CI `security` job, push and 2026-11-08 schedule run).** Two HIGH findings in `zlib1g`
  (CVE-2026-76844, CVE-2026-85091), fixed in `1:1.3.dfsg+really1.3.1-1+deb13u1`. The current `python:3.12-slim`
  (digest `sha256:5e2bdb1b...`) still carries `+b1`, so no re-pin was possible. `backend/Dockerfile` now upgrades
  that one package and asserts the fixed version landed. Verified on amd64 and arm64 (QEMU); Grype with CI's flags:
  old image exit 2, new image exit 0. No threshold change, no ignore entry. Procedure: `docs/RUNBOOK-IMAGE-CVE.md`.
  Remove the Dockerfile block once the base image ships the fix (runbook step 5).

## 2026-11-08 — M2 planning decisions, and slice 0

**Decisions (Kyle).**
- D1: the base image is pinned by digest, and the CI tooling container in the same change. Postgres and Redis stay
  on exact version tags: `2.31.0-pg16` is already a version pin, and the drift was in `python:3.12-slim`.
- D2: encrypted dump to Kyle's desktop as the off-box copy. Dev runs count. The six points: local dump first and
  the off-box copy as a separate step (rsync over SSH, catch-up on wake); the key in the password manager,
  never only on the laptop; a stale backup does not degrade `/health/ready` (it shows on `/health/data` and the
  missed-run signal notifies); 14 dailies plus 8 weeklies; `never_completed` with a startup grace for the worker
  check; Beat death and worker death documented as one state.
- D3: worker health is keyed on recent `task_runs` completion, not process liveness, so a wedged worker degrades
  too. Degrading `/health/ready` pages (ADR-0008 section 4).
- D4: M2 builds yfinance, FRED and a fake provider only. Frankfurter goes to M7, EDGAR and both Stock Watchers
  to M10 (IDEA-037, a relocation and not a waiver). Slice 9's number is left vacant.
- D5: disclosures are index-level; the §6.5 vs §8 conflict is IDEA-036.
- IDEA-035's version-home decision waits until slice 6 planning, with IDEA-034.
- IDEA-029's wording is corrected: FRED vintages are re-fetchable (`output_type=4`); what is irrecoverable is
  as-traded live-captured bars and `c_total_return` as it stood on a day. That puts the IDEA-029 line at slice 6,
  not slice 5. The ordering is unchanged, because slice 2 precedes both.

**Slices.** 0 pin the bases (done) · 1 worker and Beat, health keyed on task_runs · 2 scheduled encrypted
backups (IDEA-029) · 3 reference tables, universes, calendars (IDEA-033) · 4 provider framework and fake provider
· 5 FRED and macro vintages (ADR-0003) · 6 prices (ADR-0002, IDEA-034, IDEA-035 decided here) · 7 validation and
quarantine (IDEA-023) · 8 corporate actions workflow · 9 vacant (IDEA-037) · 10 backfill and progress API · 11
frontend scaffold and first-run page.

**Slice 0 result.** `backend/Dockerfile`'s `FROM` is now `python:3.12-slim@sha256:5e2bdb1b...` (the multi-arch
index, resolved 2026-11-08). `infra/base-image.sh` reads it for `ci-checks.sh`, `lock-deps.sh` and smokes 2, 8
and 10, so there is one definition. Lint fails on a second one, and smoke 8 proves the guard and the unpinned-FROM
check both go red. Verified: `lock-deps.sh` regenerates the locks byte-identical under the pinned image;
smokes 2, 8 and 10 pass; `ci-checks.sh arm64` passes under emulation; Grype on the pinned image (zlib block
retained) exits 0. `docs/RUNBOOK-IMAGE-CVE.md` step 3a is now "bump the pin". The cost is stated in the runbook:
the base no longer takes fixes by itself, and the scan is the tripwire.

- **IDEA-034 split recorded; IDEA-038 logged.** The shared provenance vocabulary (`effective_at`, `available_at`,
  `ingested_at`, `revision`, `source`) is settled at slice 5 planning and binds every observation table; the
  `bars`-specific decisions and IDEA-035 wait for slice 6 planning. IDEA-038 is the `effective_ts` (§8) vs
  `effective_at` (ADRs, §16) contradiction, classed as a plain contradiction and not a drift row: no revision
  event is behind it.

## 2026-11-08 — M2 slice 1: Celery worker and Beat, health keyed on completions

**Built.** `worker` and `beat` compose services (same image, no profile, no ports, image healthcheck disabled);
`app/celery_app.py` (factory, no import side effects), `app/worker.py` (entry), `app/tasks/{names,runs,canary}.py`.
The canary is a Beat task every `CANARY_INTERVAL_SECONDS` (60) that records itself in `task_runs`
(`running`/`succeeded`/`failed`, a stopgap under IDEA-022). `/health/ready` gains `checks.worker`, judged from
the newest `succeeded` canary: `ok`, `stale` (older than 3 intervals, **degraded**), `never_completed` (ok inside
a startup grace measured from API start, degraded after), `unknown` (Postgres down or unreadable, no verdict).
Beat death, worker death, a frozen worker and a dead Redis all read `stale`, as one state. States are documented
in `docs/HEALTH.md`.

**Verified.** `infra/smoke-m2-slice1.sh` (interval 3 s): worker stopped, worker *paused* (process alive, not
working), Beat stopped, fresh stack, and Redis stopped each give the documented state; never a 500; `/health/live`
always 200; all recover. Smokes 6, 7 and 10 pass (smoke 6's `/health/data` assertions changed from `no_runs` to
`reported`, since the canary now writes `task_runs`). Lint, mypy, 217 tests, audit, license and the arm64 check
pass. Celery 5.7.0 with the `redis` extra resolves against the pinned `redis==8.1.0`; `celery-types` is a
dev-only dependency so mypy stays strict without an ignore.

**Found along the way.**
- A paused container reports `Status=paused` but `Running=true`; the smoke checks `Running` and `Paused`.
- `docker compose pause` is what a wedged worker looks like to the canary: the case a liveness check misses.
- Without `expires` on the schedule, unpausing replays every missed canary at once; the entry sets
  `expires = 2 x interval`.

**Not done, deliberately.** Sweeping `running` rows whose process died (nothing long-running exists yet; slice
10), and protecting the canary from being starved by a long task (revisit with the first one). Both are written
up in `docs/HEALTH.md` under "What it does not catch yet". The smoke is not in CI, like smokes 6, 7 and 10.

## 2026-11-09 — M2 slice 2: scheduled encrypted backups (built, NOT closed)

**Built.** A `backup` compose service (`infra/backup/`, built FROM the same Postgres image so `pg_dump` is the
server's version). A shell scheduler, not Celery Beat, writing the same `task_runs` table. Two independent
steps: `ops.backup` (dump, `pg_restore --list` check, manifest, tar, `age` to the committed public key, kept in
the `backups` volume, 14 daily + 8 weekly retention) and `ops.backup_copy` (rsync over SSH, `--ignore-existing`,
strict host-key checking against a pinned `known_hosts`, then a ping to `BACKUP_PING_URL`). A sleeping destination
is a failed copy, never a failed backup, and the copy catches up by itself. Catch-up after sleep is one rule: due
when the newest backup is older than the latest slot. Fails closed with no real key in `recipients.txt` (the
committed placeholder), which is the state of the dev stack today. `/health/data` gains `backups.backup` and
`backups.copy` with states; neither touches `/health/ready` (Kyle's call). `infra/restore-backup.sh` decrypts with
the private key (host `age` or the one in the image) and hands the pair to `restore.sh` unchanged.

**Verified** (`infra/smoke-m2-slice2.sh`, against a throwaway sshd whose `authorized_keys` line is the documented
one): encrypted file is an age file with no plaintext header and no plaintext left behind; the copy lands; a second
copy sends nothing; the landed file restores with the private key only and not with an SSH key; the restricted key
is refused a shell, a pull and `..` **by rrsync's own messages** (so a probe failing for another reason cannot pass),
and an absolute path is anchored inside the directory; no recipient writes nothing and records `NoRecipient`; a
stopped destination fails the copy but not the backup; the scheduler backs up once, copies after the destination
returns and pings; unconfigured is `not_configured`. Lint, mypy, 230 tests, smokes 6, 7, 8, 9, 10 and M2 slice 1 pass.

**Not verified, and why the slice is open.** Nothing here has touched the real desktop. IDEA-029 closes only when a
real unattended dump lands there and restores from there (`docs/BACKUP.md`, "Closing the slice"). The desktop's OS
and whether its SSH server runs are unknown; rrsync needs a Unix-style receiver (Windows would need WSL or an sftp
variant, neither built).

**Found along the way.**
- **Smoke 9 had been broken since slice 1** and I did not rerun it then. It fingerprints the real database before
  and after, and the canary writes `task_runs` every minute, so the comparison failed (and was racy). Fixed by
  pausing the worker, Beat and backup service for its duration; the exit trap restarts them.
- `docker.exe` needs Windows paths for `docker cp` under `MSYS_NO_PATHCONV=1`; busybox has no `httpd` applet
  (`busybox-extras`); a paused container's `Status` is `paused` but `Running` is true (slice 1).
- The backup image is not covered by the CI vulnerability scan, which builds `backend/` only. Its apk packages float.

**Transport decision, 2026-11-09 (Kyle): this commit is the rsync/rrsync build as verified; the copy step is
replaced in the next change.** The desktop turned out to be Windows. rsync and rrsync need a Unix-style receiver,
which Windows does not have, so the receiving side moves to **sftp over Windows OpenSSH Server**, and the
write-only restriction moves from rrsync to **NTFS permissions on a dedicated local account**.

Why not WSL2 (the other way to keep rsync): sshd inside WSL2 does not start by itself after a reboot; it needs a
Task Scheduler entry to bring it up. A backup destination that silently stops accepting backups after a reboot is
the failure you only find out about when you need the backup. OpenSSH Server on Windows is a native service with
start type Automatic, so it comes back on its own.

What survives unchanged: the container and its scheduler, local-first encryption, retention, fail-closed with no
recipient, catch-up after sleep, `task_runs` and `/health/data`, `restore-backup.sh`, the missed-run ping. What
moves is `run-copy.sh` and the receiving-side setup in `docs/BACKUP.md`.

## 2026-11-09 — M2 slice 2, transport rebuilt: SFTP over Windows OpenSSH, restriction in NTFS (slice still open)

**Changed.** `run-copy.sh` now uses `sftp` (rsync is gone from the image). It lists the destination, uploads
what is missing or a different size, then lists again and compares sizes. It never relies on rename (denied) or
on overwrite (denied under the recommended permissions). `BACKUP_SSH_PATH` has no default and the copy refuses
without it: a default of `.` would copy into the account's start directory, not the folder the permissions were
set on. New `infra/backup/verify-destination.sh` probes the real destination for the one property everything
rests on (the key cannot delete or rename) and says which of two policies is in force. The smoke's stand-in is
now three SFTP-only sshd containers (no-delete, write-once, open). Unchanged: scheduling, catch-up, encryption,
retention, fail-closed, `task_runs`, `/health/data`, `restore-backup.sh`, the missed-run ping.

**What the NTFS experiments found** (the exact `icacls` commands, run on a throwaway folder on Windows with a
stand-in account; `docs/BACKUP.md` has the table):
- **`D` is not Delete in a deny entry.** icacls's `D` shorthand also sets Synchronize, which blocks almost every
  open, so my first results (everything denied, including reading) were an artifact. `DE` is the right flag.
- **"Create and write, deny Delete and Delete-child" does not stop overwriting.** An open asking only for the
  data-write right on an existing file wrote in place and truncated it (24 bytes to 1). Opens that also ask for
  append were denied. Whether `sftp-server.exe` asks for exactly that is unknown, so this variant may leave a
  stolen key able to destroy every backup without deleting one.
- **Write-once works on NTFS.** Folder: list and add files, this folder only. Files inherit read-only plus an
  explicit deny of write, append and delete. A new file can be created and filled in one open (the creating
  handle is not subject to the new file's inherited deny), and nothing can reopen it for writing. Every
  overwrite, truncate, append, delete, rename and mkdir was denied, whatever access was requested. **This is
  the default (Kyle, 2026-11-09)**, chosen on the measurement and not on preference: the original spec, deny
  Delete and Delete-child, was never append-only (a 24-byte backup was cut to 1 byte in place). The experiment
  is `infra/backup/acl-experiment.ps1`, so it can be re-run on the desktop. The cost is that an interrupted upload cannot be repaired by the account: the copy fails
  loudly (`PartialOnDestination`) and an administrator deletes that one file.

**Chroot and "home is the backup folder" were not used.** Microsoft supports `ChrootDirectory` for SFTP only,
and there are reports of Windows `Match User` + `ChrootDirectory` configurations misbehaving, including the
service not starting; a restriction that can stop sshd is the wrong place for one. Nothing found in Microsoft's
documentation changes a local account's SFTP start directory, so the folder is named explicitly. Consequence: the
session is not chrooted, so a leaked key could read what the `Users` group can read on the desktop (the backups
are encrypted, and it cannot write outside the folder).

**Found along the way.**
- OpenSSH's `sftp ls -l` prints the **full path** in the last column, not the bare name. My first parser matched
  names exactly and silently found nothing, so the post-upload size check reported "missing". It now takes what
  follows the last `/` or `\`, and reads size and name from the right of the line, because Windows owner and
  group columns can contain spaces.
- Alpine's default `sshd_config` carries the `Subsystem sftp` line; my minimal stand-in config dropped it and the
  connection opened and closed at once. Windows' default config has it too, so the setup says not to remove it.
- `>` in Windows PowerShell 5.1 writes UTF-16, which ssh cannot read as `known_hosts`, and the empty-passphrase
  argument to `ssh-keygen` is quoted differently across PowerShell versions: both moved to Git Bash in the docs.
- Smoke assertions of absence ("no shell", "no delete") now also assert the refusal's own words
  (`This service allows sftp connections only`, `remote delete ... Permission denied`).
- `prune.sh` runs correctly under Git Bash on Windows (GNU awk): 45 files in, 18 left, non-backup files untouched.

**Three things that are open, logged so they are not assumed closed.**
1. **The backup image is not covered by CI's vulnerability scan.** The `security` job builds `backend/` only. The
   image's Alpine packages float at every build, on top of a Timescale base nobody scans. Slice 0 closed the
   floating tag on the backend image; this is the same problem on a second image, and it is open.
   (`docs/RUNBOOK-IMAGE-CVE.md`, "What this scan does not cover".)
2. **arm64 is untested for the backup image** (`ci-checks.sh arm64` builds `backend/` only).
3. **Retention on the destination is aspirational.** `prune.sh` is a manual step on the desktop. The 14+8 rule
   runs on the laptop's local volume only; the account cannot delete on the desktop, by design, so nothing prunes
   the copies that matter most. What would run it: a weekly Task Scheduler job on the desktop, as an administrator
   or SYSTEM, running `prune.sh` under Git Bash (needs Git for Windows and a clone of the repo). The `schtasks`
   command in `docs/BACKUP.md` is untested; a PowerShell port with a parity check against `retention_delete` is
   the alternative if Git for Windows is not there. Until one runs, the destination grows without bound.

**Not verified, and why the slice stays open.** Windows OpenSSH Server accepting the `sshd_config`, the
`ProgramData` key file location, the `/C:/...` path form, and how `sftp-server.exe` behaves under these
permissions have never run. They are written from Microsoft's documentation. The first real attempt is the test,
and `verify-destination.sh` is the instrument. Sources: Microsoft's OpenSSH Server configuration page (chroot is
SFTP-only; unsupported keywords; `AuthorizedKeysFile` and administrator key rules), WinSCP's FAQ (drive paths as
`/X:/...`), the Win32-OpenSSH issue tracker and an SSH.NET discussion (chroot problems).

## 2026-11-09 — M2 slice 2, follow-up: retries are new objects; the unchrooted account reaches more than the backups

**Retry shape (Kyle's question: can an interrupted upload be stepped over instead of needing an administrator?).
Yes, and it is built and tested.** Write-once forbids reopening a file, not creating one. A backup now counts as
copied when the destination holds an object of that backup at the same size as the local file. If none does, the
copy creates a NEW object, `<db>_<stamp>.r<N>.tar.age` (N one above the highest already there), and leaves the short
one alone. So the chain never stalls and no administrator step is needed; `PartialOnDestination` is gone as an
error class. The copy never overwrites, under any permission variant: one code path. Retention
(`retention_delete`) was taught the names: it keeps the highest-numbered object of each backup and deletes the lower
ones, which is correct because a retry is only made when every lower object is short; ordering is numeric (r10 beats
r9). Tested by `infra/smoke-m2-slice2.sh` on a no-delete destination (50-byte object left, complete `r1` beside it,
nothing more on the next run) and on a write-once one (plain 50 bytes, `r1` 80 bytes, complete `r2`; a direct
overwrite attempt confirmed refused), a retry object restores, a 50-byte object is refused by `age` before it can
reach a database and creates no database. Self-test: 30 assertions.
Costs: litter on a destination nothing prunes yet (documented), and one known edge in retention (the newest backup of
a day having only short objects at the moment prune runs would let an older same-day backup go). Bug on the way: my
loop reused the variable that held the ssh destination for the object name, so sftp tried to connect to a host named
after the file ("Connection closed", exit 255); found by tracing the script in isolation.

**The Users-group question (Kyle: can flowdesk-backup be removed from Users, closing most of the unchrooted gap?).
Partly answerable, and the exposure is bigger than I said.**
- *Does Windows OpenSSH need `Users` membership to authenticate?* **Not established.** Microsoft's documentation does
  not say. The one relevant Win32-OpenSSH discussion only has a commenter who believes sshd does a network logon
  (which the default "Access this computer from the network" right grants to Everyone) and a reply that sshd's
  configuration governs access; neither was verified. It is a two-minute test on the desktop, with a one-line
  fallback, and the docs now say to try it (step 2, step 7).
- *Would removing it close most of the gap?* **No.** Measured on this laptop's default Windows 10 layout
  (`infra/backup/acl-survey.ps1`): removal drops the account's reads of `C:\Windows`, Program Files and ProgramData,
  but `Authenticated Users`, which every account holds, has **Modify on anything created directly under a drive
  root** (`Authenticated Users:(OI)(CI)(IO)(M)`, inherited by new folders). 17 of this laptop's 20 top-level folders
  carry it. So an SFTP-only account without a chroot can read, change and delete ordinary top-level folders whatever
  groups it is in.
- **Correction to my own earlier text:** I wrote that the account "could not write outside the backup folder". For
  top-level folders on a default install that was wrong; `docs/BACKUP.md` ("What the account can reach", "Limits")
  and `CLAUDE.md` now say so. What would close it: a chroot (the real fix; reported flaky on Windows, so a guarded
  trial with a config backup and `sshd -t`), or removing `Authenticated Users` from the top-level folders that
  matter, or accepting it with the port off the internet. Undecided; the desktop's real layout is the input.

## 2026-11-10 — M2 slice 2, follow-up: the missed-copy alarm on a laptop that leaves home; Tailscale priced (nothing installed)

**Context (Kyle):** the destination is LAN-only, so a leaked key is useless off the home network, which makes
"accept the gap" (the unchrooted account) defensible and the ACL work optional. The cost: copies succeed only when
the laptop is home, on weekdays it is at work or school.

**Finding: the 12 h grace is borderline for a reason that can be fixed, and it is not "the monitor is wrong".**
The ping is sent after a successful copy. Copy retries back off 15, 30, 60, 120, 240, then 360 minutes
(`backup-loop.sh`), and the cap is 360 minutes. A laptop that spends 08:15-18:00 away has burned through the backoff
by the time it returns, so the first success lands as late as ~22:00, not at 18:00. A weekend ping at ~09:00
followed by a Monday ~22:00 ping is 37 h, past period 1 day + grace 12 h (36 h). So it would page on some Mondays
and sit within hours of the line on other days. That is the "mute it" pattern. (The cap is also not wired through
`docker-compose.yml`; only `BACKUP_RETRY_MINUTES` is, so it cannot be changed from `.env` today.)

**Options, as laid out to Kyle (undecided):**
1. *Alarm matches the away pattern.* Wire `BACKUP_RETRY_CAP_MINUTES` through compose and set it to ~30 so a
   success lands within half an hour of getting home, and size the check to the longest *expected* absence:
   period 1 day, grace 24 h (pages at 48 h). Trade: slower news of a real failure, and a laptop lost on a trip is
   noticed in two days. Costs one failed 20 s connect every 30 min while away.
2. *Destination reachable from anywhere (Tailscale).* Copies then succeed wherever the laptop has internet, so
   the 12 h grace is realistic again, and the failure modes left are the real ones (desktop asleep, key expired).
   What it changes:
   - *Code and compose:* nothing. `BACKUP_SSH_HOST` is only a string; the 20 s `ConnectTimeout` covers a relayed
     first connection.
   - *`.env`:* `BACKUP_SSH_HOST=<desktop>.<tailnet>.ts.net` (or the desktop's 100.x address, which is stable per
     device). `known_hosts` is regenerated with `ssh-keyscan` using that exact string; the sshd host key itself does
     not change. If a container cannot resolve the name, use the 100.x address or give the service
     `dns: [100.100.100.100]`; neither is tested.
   - *Runbook:* "same address" (step 3, the DHCP reservation) is replaced by the tailnet name. Add: Tailscale on both
     machines; Run unattended on the desktop; disable key expiry on the desktop (and decide for the laptop), or the
     copy dies silently at 180 days; the desktop must not sleep while plugged in, because it is now the dominant
     failure; the sshd firewall rule is scoped to `100.64.0.0/10` on the profile the Tailscale adapter gets, and the
     LAN rule is removed, so port 22 is closed to the LAN as well as the internet; a tailnet ACL allowing only
     laptop -> desktop:22; verify from inside the container, not just the host.
   - *Risk model (reverses the "useless off my network" premise for one case):* a stolen laptop carries both the key
     and tailnet membership, so from anywhere it reaches the desktop's `Authenticated Users`-writable folders until
     the device is removed in the admin console. A new runbook step ("laptop lost: remove it from the tailnet
     first"). With Tailscale the ACL/survey work is no longer optional.
   - *Monitor:* 12 h grace becomes realistic again. `/health/data` staleness (36 h) is unchanged.
   - *Cost and flags:* $0 within the Personal plan, so `ZERO_COST_MODE` is not touched. It is also free of a code
     flag: if Tailscale goes away, point `BACKUP_SSH_HOST` back at the LAN name. A deploy on the Oracle ARM VM would
     join the same tailnet and use the same config.

**Tailscale, facts checked 2026-11-10:** Personal plan is $0, non-commercial, up to 6 users, unlimited user devices,
ACLs and MagicDNS included (tailscale.com/pricing). Node keys expire after 180 days by default and an expired device
drops off the tailnet; expiry can be disabled per machine on every plan (tailscale.com/kb/1028/key-expiry).
Windows needs "Run unattended" for the node to be up before anyone logs in (tailscale.com/kb/1088/run-unattended);
forum reports of it misbehaving exist and may predate current releases. **Not verified:** whether a Docker Desktop
container resolves MagicDNS names or routes to 100.x addresses through the host's Tailscale; Tailscale's own docs
route containers through a sidecar and say Docker uses its own DNS unless told otherwise.

**Prune retention edge (Kyle's direction, recorded in `docs/BACKUP.md` "Retention on the destination"):** a backup
whose only destination objects are short should not count as that day's backup. The copy would drop a tiny sidecar
after verifying the size; prune counts only backups that have one. Not built.

## 2026-11-10 — M2 slice 2, follow-up: Option 1 chosen; the retry cap is wired; Tailscale parked as IDEA-039

**Decision (Kyle):** the alarm matches the LAN-only destination. `BACKUP_RETRY_CAP_MINUTES` is wired through
`docker-compose.yml` (default **30**, `.env.example` documents it), and the missed-copy check is **period 1 day,
grace 24 h** (`docs/BACKUP.md`). Reason: Tailscale would reverse the premise the ACL decision rests on (a stolen
laptop carries tailnet membership as well as the key), pulling the `Authenticated Users` work forward to solve a
problem Kyle does not have; he needs copies from his desk at night. Tailscale is **parked as IDEA-039** in
`docs/IDEAS.md`, trigger: the first deployed instance (the Oracle ARM VM, §13). The Docker Desktop MagicDNS
question is recorded there as the first thing to test.

**Side effect to know about:** the cap is shared. `backup-loop.sh` uses `RETRY_CAP` for the dump retries as well as
the copy retries, so a persistently failing dump (today: the committed placeholder `recipients.txt` gives
`NoRecipient` until a real key is added) now retries every 30 minutes, about 48 failed `ops.backup` rows a day
instead of about 6, and a `DumpFailed` repeats `pg_dump` that often. Splitting the cap (a separate
`BACKUP_COPY_RETRY_CAP_MINUTES`) is a one-variable change; not done, since the instruction was the one variable.

**Does a workday away bury a real failure? Checked in the code; the answer is "mostly no, with one real hole".**
- *What the twenty rows do.* About 20 failed `ops.backup_copy` rows per workday (15 min, then 30 min steps across
  ~9.75 h). `/health/data` reports `backups.copy` from the age of the newest *success* (`ok` within 36 h) and the
  newest run's status, and `tasks[]` carries only the newest row per task. So a normal weekday reads
  `state: ok`, `last_attempt_failed: true`, `last_error_class: Unreachable`; the row count does not appear in the
  response and does not change the state. Documented in `docs/HEALTH.md` and `docs/BACKUP.md` as the expected state.
- *The hole.* `run-copy.sh` `classify_and_fail` maps every ssh exit 255 (and timeout 124) to `Unreachable`. 255 is
  also what ssh returns for a key the server refuses and for a changed host key. So a copy that has broken for good
  while the laptop is at home produces the same `last_attempt_failed: true` + `Unreachable` as a normal Tuesday,
  and `error_message` (which has the real stderr) is never returned by `/health/data`. The signal that remains is
  `copy.state` turning `stale` at 36 h and the monitor at 48 h. That is the backstop working, and slower than the
  failure deserves. **Documented as a known limit; not fixed.**
- *Proposed fix (needs a go-ahead; touches `run-copy.sh`, `selftest.sh`, the smoke, `HEALTH.md`, `BACKUP.md`).*
  Classify from ssh's stderr instead of the exit code alone: `Permission denied` -> `AuthRefused`; `REMOTE HOST
  IDENTIFICATION HAS CHANGED` / `Host key verification failed` -> `HostKeyChanged`; `Could not resolve hostname`,
  `timed out`, `No route to host`, `Connection refused` and the 124 timeout -> `Unreachable` (unchanged meaning:
  "host away"). The first two are never a normal Tuesday and can be paged on sooner than 48 h. The smoke already has
  stand-in sshd containers to provoke each case. Order of work: add the classes, then the smoke cases, then the docs.

## 2026-11-10 — M2 slice 2, follow-up: ssh failures are classified; the retry cap is split by whether a retry can help

**Kyle asked for:** `Permission denied` -> `AuthRefused`; a changed or unverifiable host key -> `HostKeyChanged`;
resolution failures, timeouts, no route and connection refused stay `Unreachable`; anything unrecognised falls back to
`Unreachable`. And the cap split by whether a retry can help: copy transients 30 minutes, `DumpFailed` the long cap,
`NoRecipient` and `ConfigInvalid` not retried (or the long cap, if one-per-slot needed new state).

**Finding that changed the plan: the production `-q` made the classifier impossible.** `sftp -q` silences ssh's error
text. Run from the image against a stand-in sshd, **every** failure (wrong key, changed host key, unpinned host,
no such host, refused port, timeout) printed only `Connection closed`. So the earlier worry, that the stored detail
was just the tail of the stderr, understated it: the detail was empty of information, and no pattern match could
have worked. `run-copy.sh` now uses `-o LogLevel=ERROR`. With that, OpenSSH 10.2 prints (captured, and pinned in
`selftest.sh`): `fd@sink: Permission denied (publickey,keyboard-interactive).`; `WARNING: REMOTE HOST IDENTIFICATION
HAS CHANGED!` ... `Host key verification failed.`; `No ED25519 host key is known for sink and you have requested strict
checking.` ... `Host key verification failed.`; `ssh: Could not resolve hostname ...`; `ssh: connect to host ... port
2222: Connection refused`; `ssh: connect to host ... Operation timed out`. (My first test run also used a key with
the wrong mode from a Windows bind mount and got a misleading result; production copies the key to mode 600 in
`entrypoint.sh`, and the second run did the same.)

**Built.**
- `classify_ssh_failure RC FILE` (lib.sh): only exit 255 is read for text; 124 is `Unreachable`; other exits are
  `SftpFailed`. Patterns are anchored at the start of a line, so a phrase quoted mid-message does not count. Host-key
  patterns are checked before `Permission denied`. No match is `Unreachable`.
- Exit codes (sysexits): 75 `EX_TEMPFAIL` for `Unreachable` and for "task_runs not writable" (nothing was recorded, so
  nothing is noise); 78 `EX_CONFIG` for `NoRecipient`, `ConfigInvalid`, `BadDatabaseName`; 1 for the rest.
- `retry_plan` (lib.sh) and the scheduler: 75 backs off to `BACKUP_RETRY_CAP_MINUTES` (30), 1 to the new
  `BACKUP_RETRY_LONG_CAP_MINUTES` (360), 78 waits for the next slot. A delay already above the cap in force is brought
  down to it.
- **One-per-slot did not need persistent state.** It is a variable in the scheduler's memory (`next_try = next slot`).
  A restart clears it, which is also exactly when a changed key or setting is re-read, so the cost is: after editing
  `recipients.txt` (read live) the scheduler does not notice until the next slot or `docker compose restart backup`.
  The log line says so. Rows from the placeholder-key dev stack: about 48 a day under the shared 30-minute cap
  (previous commit), now 1 a day.
- `AuthRefused` and `HostKeyChanged` take the **long** cap, not 78 and not 30. My call, not specified: a retry cannot
  help from this machine, but the fix may be on the desktop (authorised_keys, restoring its host key), which this
  machine cannot see; so it keeps trying, slowly. A restart retries at once.

**Tested.** `selftest.sh`: 65 assertions, including the captured OpenSSH text, the traps (mid-line phrase,
no text, unseen wording, an SFTP-level `Permission denied` at exit 1) and the backoff sequences. The smoke
(`infra/smoke-m2-slice2.sh`) provokes each class against the stand-in sshd: bad key, changed key, unpinned host,
no such host, closed port, healthy; then runs three scheduler containers for 16 s at base 2 s / transient cap 2 s /
long cap 600 s: a missing key was tried 1 time, an unreachable host 9, a refused key 4 (2, 4, 8 s backoff).

**Not done, said plainly.**
- `HostKeyChanged` shows on `/health/data` (`last_error_class`) and in the logs. **Nothing pages on it sooner than
  the 48-hour monitor.** Paging sooner means degrading `/health/ready` (ADR-0008 section 4); that is a decision for
  Kyle, not made here.
- A false `HostKeyChanged` is possible on a foreign network if `BACKUP_SSH_HOST` is a raw private IP that another
  network assigns to someone else's machine. Documented (`docs/HEALTH.md`, `docs/BACKUP.md`): use a hostname that
  only resolves at home.
- Not tested against Windows OpenSSH Server's wording (the stand-in is OpenSSH 10.2 on Linux, and the message text
  comes from the *client*, which is what is classified, but the server's `Permission denied (...)` method list will
  differ). `verify-destination.sh` on the real desktop is still the check.

### M2 slice 2: a changed host key pages at once; a bare IP is refused (2026-11-10)

This supersedes the first two "Not done" bullets above.

- **`HostKeyChanged` now tells the monitor immediately**, by POSTing to `BACKUP_PING_URL` + `/fail`, and not through
  `/health/ready` (readiness is about serving requests, and degrading it pages: ADR-0008 section 4). It is sent **at
  most once per occurrence**, held in the scheduler's memory (`backup-loop.sh`, `hostkey_signalled`) like the
  one-per-slot flag, because the provider's deduplication was never verified. An occurrence ends with the next
  successful copy; a container restart forgets it; a signal the monitor did not accept is retried. Each attempt is a
  new process, so `run-copy.sh` exits 76 for this class and the scheduler does the telling.
- **"No <type> host key is known for ..." is `ConfigInvalid`** (exit 78), not `HostKeyChanged`: nothing was pinned, so
  nothing can be impersonating it, and the drill would have paged. Exception, decided here: OpenSSH prints the same
  line when the host has pinned keys but the server offers a different key type, which is a mismatch. So
  `classify_ssh_failure` asks `ssh-keygen -F` whether `known_hosts` holds the host (as `[host]:port` off port 22);
  if so it is `HostKeyChanged`. `AuthRefused` does not signal: it fires legitimately during desktop setup.
- **A bare IP in `BACKUP_SSH_HOST` is refused** by `run-copy.sh` (`ConfigInvalid`) and `verify-destination.sh`, so the
  false `HostKeyChanged` on a foreign network cannot be configured in. A hosts-file or `extra_hosts` entry that maps
  the name to the IP would defeat it; the code cannot see that, and `docs/HEALTH.md` says so.
- **Smoke, run 2026-11-10: passed.** 11 changed-key failures produced exactly 1 signal; 5 refused-key and 1
  unpinned-host failures produced none. The first run failed usefully: the stand-in monitor's static files answer a POST
  with 501, so the signal was (correctly) retried every attempt; the sink now has a CGI endpoint that answers 200.
- **Still unproven:** that the real provider accepts `POST .../fail` on the check's ping URL (healthchecks.io
  documents it), that the container resolves the desktop's name at home, and everything against Windows OpenSSH
  Server. All three are the desktop drill's.

**Addendum, same day: the `-q` sweep.** `verify-destination.sh` still ran sftp with `-q` (silencing ssh's error text,
so every connect failure read "Connection closed") and its `size_of` discarded stderr. It now uses
`LogLevel=ERROR`, classifies a failed connect or upload with `classify_ssh_failure` (with `known_hosts`, host and port,
so a pinned-key mismatch is `HostKeyChanged` and an unpinned host is `ConfigInvalid`), and prints the class and its
`docs/HEALTH.md` meaning beside the failure, plus what ssh said. The smoke's own `remote_size` and `SFTP` helpers had
the same `-q` and are fixed. Swept `infra/` and the docs for every ssh/sftp/scp/ssh-keyscan call: `run-copy.sh` was
already right; `ssh-keygen -q` (key generation, no network) is left alone. The smoke now runs the probe against a
changed key, an unpinned host, a refused key and an unresolvable name and asserts each class. Smoke passed.

## 2026-11-10 — M2 slice 3 planning: reference tables, universes, calendars

**Decided (Kyle).** Design only; nothing built yet. The schema choices are recorded in IDEA-033.
- **Vocabulary.** `universe_membership` is a validity range, not an observation. It uses only `available_at` and
  `source`, with ADR-0003's meaning. The tripwire is written into IDEA-034.
- **Closure gap.** Logged as IDEA-040, not fixed. The seeder is insert-only: a ticker dropped from config is
  reported as drift and no interval is closed. A nullable `closed_available_at` looks like the cheap path and is
  recorded, not chosen. Nothing in M2 can trigger it.
- **Seeded `valid_from` is the seed date.** An empty result is honest and a wrong one is not (a 2012 query should
  not claim XLRE, which did not exist). **Consequence: no historical query against these universes returns
  anything before the seed date.** Revisit at slice 6. Membership in a self-defined universe is a stipulation, not
  an observation, so once first-bar dates exist a membership start can legitimately be declared from them.
- **`BREADTH_UNIVERSE` is created empty.** §6.2 says "S&P 500 constituents" and gives no list, and M2 has no
  constituent provider. Seeding it would mean inventing about 500 tickers.
- **Calendars.** `trading_sessions` is a table. Sessions and holiday/early-close fixtures are slice 3; session math
  is a follow-on. The `exchange_calendars` dependency exists either way.
- **`config.py` vs `settings.py`:** §6.2 says `config.py`, the repo has `settings.py`. That is a `# DECISION:`
  comment, not a defect.
- **Logged:** IDEA-040 (closure gap), IDEA-041 (12 vs 14 vs "11 sector ETFs", a plain contradiction, not a drift row). IDEA-033 and IDEA-034
  carry the decisions above.
- **`provider_mappings` uniqueness (approved):** Index A on `(symbol_id, provider, id_kind)`, Index B on
  `(provider, id_kind, external_id)` excluding `cik` (GOOG and GOOGL share one CIK), both `WHERE retired_at IS
  NULL`, plus CHECKs on `id_kind` and the CIK form. The CHECK is a deliberate exception, recorded in IDEA-022.

### Slice 3 result (2026-11-10)

**Built.** Migration `0003_reference_tables.py` and `app/models/reference.py` (seven tables, schemas as in
IDEA-033); `app/services/reference_seed.py` and `app/services/sessions.py`; `python -m app.seed`, run by the
`migrate` service after `alembic upgrade head`; the §6.2 lists in `app/settings.py`; `exchange-calendars==4.13.2`
in `requirements.txt` and the three locks; `infra/smoke-m2-slice3.sh`; `tests/test_reference_tables.py` and
`tests/test_sessions.py`. `smoke-slice4.sh` now asserts "0002 or later" instead of exactly 0002, since the head
moved. `ci-checks.sh arm64` also imports numpy, pandas and exchange_calendars now.

**Verified.** Lint, mypy and 269 tests pass with none skipped (the real-database tests ran). The calendar fixtures
pass against the library as it is: NYSE 2025-07-04 and the 2025-01-09 national day of mourning have no session,
2025-07-03 and 2025-11-28 close at 13:00 New York (17:00 and 18:00 UTC), the 09:30 open moves with the clock
change, and KRX 2025-01-29, 2025-10-03 and 2025-10-09 have no session. The `provider_mappings` rule holds in the
real database: GOOG and GOOGL share one CIK, a symbol cannot hold two active CIKs, one live ticker string cannot
name two symbols, `id_kind` is a closed set, a CIK must be ten digits. `pip-audit` finds nothing in the three
locks. Smokes 3, 4, 9 and the new M2 slice 3 smoke pass; the arm64 build loads numpy, pandas and
exchange_calendars under QEMU. The smoke 8 and M2 slice 1 smokes were not re-run (smoke 8 includes the licence
gate, which is red).

**What the seed does on a live stack.** 24 symbols, five universes (rotation 14, benchmark 1, style extras 2,
commodity proxies 7, breadth 0), 24 memberships starting on the seed date, two currencies, two exchanges, and
sessions for XNYS and XKRX from 2015-01-01 to a year past today. A second run inserts nothing.

**Open: the licence gate is red.** `exchange-calendars` pulls numpy 2.5.4, whose licence field is
`BSD-3-Clause AND 0BSD AND MIT AND Zlib AND CC0-1.0` (bundled components). `0BSD`, `Zlib` and `CC0-1.0` are not on
the allow-list in `backend/tools/license_audit.py`, and every other package in the set passes. The tool's rule is
that new entries are recorded in IDEA-027 first and are the owner's call. The narrow option, in the tool's own
pattern for `pathspec`, is a per-package exception for numpy covering just those three parts. Nothing has been
changed. Until it is decided, CI's licence job and smoke 8 fail.

**Notes.** pandas 3.1 emits a `Pandas4Warning` about `Series.values` while `exchange_calendars` builds a calendar;
it appears to come from the library and is not ours. Nothing prunes `trading_sessions`; the table is small.

### Slice 3: licence decision (2026-11-10)

The owner allowed numpy as a per-package exception keyed to the exact expression
`BSD-3-Clause AND 0BSD AND MIT AND Zlib AND CC0-1.0` (`EXPRESSION_EXCEPTIONS` in `backend/tools/license_audit.py`,
recorded first in the IDEA-027 addendum). numpy's own licence is BSD-3-Clause; the other parts come from vendored
components, so 0BSD, Zlib and CC0-1.0 are not approved in general. A different string from a future numpy fails the
gate. The "Open: the licence gate is red" paragraph above is superseded by this entry.

Re-run after the exception: lint, mypy, 270 tests, `ci-checks.sh license` (56 packages, 0 not allowed), `smoke-slice8.sh` and `smoke-m2-slice1.sh` all pass. Slice 3 is closed apart from computing sessions on native arm64, which is untested.

## 2026-11-11 - M2 slice 4: provider framework and fake provider

**Decisions (Kyle, on the plan).** (1) Stale feeds stay off `/health/ready`, and the rule is written down as a rule
in `docs/HEALTH.md` ("The readiness rule": it degrades when the machinery has stopped, not when a source is
unavailable). (2) `providers_health.first_seen_at`, with a never-succeeded feed escalating at its own threshold
(IDEA-026 addendum). (3) Tenacity only, Celery retries 0 for ingest tasks: Beat is the outer retry, because a Celery
retry would write a second `ingestion_runs` row for one logical run; the §6.11 / §11 overlap is IDEA-042. (4)
`rows_written` counts created-or-changed rows only, documented as a verification signal so nobody later changes it
to count attempts. Plus: a test that no credential reaches `providers_health.last_error`, asserted on the stored value.

**Built.** `app/ingest/{errors,budget,runner,fake}.py`; `app/tasks/fake_ingest.py` (scheduled only when
`FAKE_PROVIDER_ENABLED`); migration 0004; `classify_feed` escalation; the seed registers declared feeds; compose
passes the fake's variables; `tenacity==9.1.2` (Apache-2.0) in the locks; tests `test_ingest_errors`,
`test_rate_budget`, `test_ingest_runner`, `test_provider_health_states`, `test_fake_provider`;
`infra/smoke-m2-slice4.sh`; HEALTH.md gains the readiness rule and "Killing a provider".

**Left out on purpose** (slice 5 or 6 adds it with a real provider in hand): pagination, windowed quotas (FRED's
limit is in no spec or ADR), partial-batch success, per-capability protocols, env-based provider selection,
`Retry-After`, tuned backoff numbers. The retry numbers (4 attempts, 1 s initial, 60 s cap) are placeholders.

**Found by the credential test.** The scrubber's first version failed on `Authorization: Bearer <key>`: the generic
`name=value` pattern took the word "Bearer" as the value and left the key behind. Fixed by scrubbing Bearer first.
That is the exact-pattern layer; only the exact-value layer (a client passing its own key as `secrets`) is a
guarantee, and `providers_health.last_error` does not depend on either since it never holds the text.

**A correction to the framing of the credential concern.** The public profile already removes
`feeds[].last_error` (IDEA-019, `redact_providers`), so a key there would not be on the public endpoint today. The
private profile serves it unredacted, and one redaction layer is not a reason to store a secret, so the test and
the kind-and-class-only design stand either way.

**Verified.** Lint, mypy, 329 tests; `ci-checks.sh` licence and audit with `tenacity` in the locks (via smoke 8, which passes); smokes 3, 4, 6, 7, 8, M2 slice 1, M2 slice 3 and the new M2 slice 4 pass. Not covered: any real provider, and arm64 for the new code beyond smoke 8's import check.

**Found while verifying.** (1) Smoke 6 failed on a stray `fake` feed: a fake task message still queued in Redis ran after the flag was turned off. The task is now a no-op unless `FAKE_PROVIDER_ENABLED`, with a test. (2) The slice 4 smoke failed once, straight after smoke 6, because `/health/ready` was degraded by a canary smoke 6 had left stale; it now waits for `ready` to be `ok` before it starts, and passed three runs in a row before and after. (3) **Unverified risk, not observed:** the canary shares the worker and its queue with ingest tasks, and a retrying task sleeps while holding a worker slot. A provider that is down for many feeds could in principle starve the canary and degrade `ready`, which would contradict the readiness rule in practice. Nothing here triggers it (one fake feed). Revisit with slice 5 or 6, when real feeds share the worker: a separate queue for the canary is the likely fix, and it is a decision for Kyle.

## 2026-11-11 — M2 slice 5 plan: FRED and macro vintages (approved, not started)

Plan only; no code yet. ADR-0003 binds the slice: availability filtering on row existence, vintages never
overwritten, the widened-window 400 as a bug, `"."` kept as a gap, per-series staleness.

**Decisions (Kyle, 2026-11-11).**
- **Canary starvation is Step 0, before any scheduled feed.** One worker at `--concurrency=2` on one queue means a
  long backfill can starve the canary, and `/health/ready` would degrade and page as a dead worker. Fix: an `ops`
  queue and a `worker-ops` service (`-Q ops -c 1`) for the canary alone; the existing worker takes `-Q ingest`;
  `task_default_queue="ingest"` so a new task defaults to the queue where starvation is survivable; ingest prefetch
  1. A test first shows the starvation going red, then the fix turns it green.
- **Option (b): a second canary on the ingest queue**, with a threshold sized to the longest allowed task. Reason
  to record: without it a wedged ingest worker would surface only as stale feeds, which the readiness rule says
  never pages. That is machinery failure disguised as source failure, and it breaks the rule in the case it was
  written for. Adds a degraded condition, so it pages (ADR-0008 section 4). Smokes M2-1 and M2-4 name which worker
  they stop; HEALTH.md and the comment at `settings.py` ("Revisit when long tasks share the worker") change.
- **Vocabulary** (also in SPEC-DEFECTS IDEA-034 and IDEA-038): `effective_at`, `available_at`, `ingested_at`,
  `revision`, `source`, plus `ingestion_run_id`. `macro_metrics.effective_at` is a **DATE**. §7 has no SQL join of
  `macro_metrics` to `bars`; macro and bars are aligned by date in ThemeScore, Scenario Replay and the Market Graph,
  which must use the session date and never `CAST(ts AS date)`. `value` is nullable: `"."` is a stored gap.
- **Data age on `/health/data`**, from `max(available_at)` per series; `providers_health` stays poll health.
  Thresholds come from each series' own backfilled `available_at - effective_at` history, sized as **generous
  multiples of observed lag**, not tight fits: a release-schedule change is not predicted by history.

**Steps.** 0 canary isolation · 1 migration 0005 (`macro_metrics`) · 2 FRED client and error mapping (the three
400s by message, 429 as `rate_limited`, 423/500 as `transient` and logged, key redaction in httpx's URL logging,
offset paging) · 3 backfill (`output_type=4`, widened window) and daily poll at 08:00 ET, revision only on change ·
4 point-in-time read in `services/`, tested against the GDPC1 oracle (23,526.085 on 2025-05-01, one 2025 quarter
then) · 5 per-series data age · 6 smoke, HEALTH.md, `.env.example` (`FRED_API_KEY`).

**To verify before the backfill is designed.** FRED caps vintage dates per request (series_observations page: 2000
for JSON, lower for daily series); the M0 spike only covered GDPC1 and DGS10, so a widened window on the other
daily series may need chunking. Also which request shapes trigger the "No vintage dates" 400.

**FRED rate limit: documented, not measured.** Source: https://fred.stlouisfed.org/docs/api/fred/errors.html,
**confirmed verbatim on the page by Kyle, 2026-11-12** (the earlier fetch-tool quotation matched it):

> 429 Too Many Requests (Up to 120 requests per minute are allowed before being served a 429 error code. N
> ot complying with the throttling can result in a temporary block.)

The page lists the complete set of status codes it may return: **400, 404, 423, 429, 500**. 423 and 500 are
listed with no explanation, and the page does not mention `Retry-After`. Error bodies are XML or JSON with a
message attribute carrying the description, which matches the three real 400s captured in step 2b. A 6,000/day
figure appears in third-party guides and in no official source found. The `fred` entry in `RATE_BUDGETS` is
`RateBudget(1.0, 1)` (1 request per second, 60 a minute, half the cap), added 2026-11-12. **No 429 has been
observed**, so the 120 is a documented number and the budget is a margin against it, not a measurement; the
client logs status and headers on the first natural 429.
The slice 4 retry placeholders (`RetryPolicy`, `runner.py`) are replaced by a per-provider override for FRED;
its numbers carry the same label.

**Decisions added after approval (Kyle, 2026-11-11).**
- **The ingest canary's false-alarm gap is closed with `heartbeat_at`, not queue priority.** Priority cannot
  help a canary waiting behind a task that already started, and it ties the guarantee to Redis transport
  behaviour that cannot be verified from here. The ingest worker counts as alive if a task completed recently
  **or** one is running with a fresh `heartbeat_at`; queue position stops mattering. This is the same mechanism
  as the sweep for rows left `running` when the time limit kills a task (`tasks/runs.py`, deferred to "the
  first long task, slice 10"). Step 3's FRED backfill is the first long task, so that trigger fired early:
  both are built together at step 3. Step 0 ships without them, so until then the threshold can false-alarm
  (HEALTH.md, "The ingest worker check").
- **FRED client User-Agent (Kyle, 2026-11-11; belongs to step 2).** The client sets an explicit User-Agent from
  `FRED_USER_AGENT`, defaulting to a generic `FlowDesk` string with no personal contact; httpx's default is not
  relied on. Pattern: §6.5's EDGAR rule (mandatory contact UA, fail loudly at startup), except FRED documents no UA
  requirement, so a missing value falls back to the default and does not stop startup. The theory that FRED filters
  on UA is unconfirmed: curl with a Chrome-style UA was reset too (2026-11-11), so the reset may be this
  machine's network. Either way a 401/403 maps to a non-retryable kind and is never `transient`; a connection reset
  cannot be told from a network blip, so it stays `transient`, bounded by the 4 attempts and Beat's next firing,
  and a feed that never succeeds goes stale (`first_seen_at`).

### M2 slice 5, step 0 (2026-11-11): the canary no longer queues behind ingest work — built and verified

**Built.** Two queues, two worker processes. `worker-ops` (`-Q ops -c 1`) runs `ops.canary` and nothing else;
`worker` (`-Q ingest -c 2`) runs everything else, including the new `ops.canary_ingest`. `task_default_queue` is
`ingest`, so a task nobody routed lands where starvation is survivable. `worker_prefetch_multiplier=1`.
`task_time_limit` is `INGEST_TASK_MAX_SECONDS` (default 1800, a guess). `/health/ready` gains
`checks.ingest_worker`, which degrades like `checks.worker`; its threshold is `INGEST_TASK_MAX_SECONDS` plus three
canary intervals, because a legal task can starve its canary for that long. The fake provider gained a `slow`
mode (`FAKE_PROVIDER_SLOW_SECONDS`) so something can hold the slots. HEALTH.md has "The ingest worker check".
Smokes M2-1 and 9 now name `worker-ops` / both workers; M2-4's diagnostics read the `ingest` queue.

**Verified, both ways (Kyle's gate: a fix for a bug nobody demonstrated isn't verified).**
- *Red on the pre-fix stack.* The fix files (`docker-compose.yml`, `celery_app.py`, `services/health.py`,
  `api/health.py`) were stashed, leaving the `slow` fake mode in place (without it nothing saturates the slots) and
  adding the one-line `FAKE_PROVIDER_SLOW_SECONDS` passthrough to the old compose. `smoke-m2-slice5-step0.sh
  --baseline` (saturation only; one worker, one queue) FAILED on the assertion it exists for: `/health/ready` was
  `degraded` with `checks.worker` `stale` at 9 s while both slots were busy. The old stack has no `worker-ops`, so
  the red is the canary starving and not a missing service.
- *Green on the fixed stack* (stash popped, the temporary compose edit discarded): the full smoke passed. Queues
  are separate (the ingest worker never received `ops.canary`, nor the ops worker `ops.canary_ingest`); with both
  ingest slots busy the ingest canary starved up to 16 s, past the ops threshold of 9 s, and `/health/ready` stayed
  `ok` with `checks.worker` `ok`; pausing the ingest worker gave `ingest_worker` `stale` and `degraded` with the ops
  worker `ok`; pausing the ops worker gave the mirror.
- *The project's own 3.12 image,* `ci-checks.sh lint` (ruff, format, mypy, locks, banned phrases) and `ci-checks.sh
  test`: **346 passed, 0 skipped** (the 67 that skip without `DATABASE_URL` ran). The earlier 279 passed / 67
  skipped was a Python 3.13 scratch venv, which is a weaker claim.
- *Edited smokes re-run and passing:* M2-1 (now stopping and pausing `worker-ops`), M2-4, 6 and 9.
- Tests were written first and failed first (ImportError on the new names; the slow-mode tests on assertion).

**Not covered.** arm64 for the new code beyond what `ci-checks.sh arm64` already does (not run), `smoke-slice8.sh`
(not run), and Beat's handling of two entries at the same interval beyond what the smoke exercised.

**KNOWN GAP, shipped on purpose: the ingest canary's threshold can false-alarm until step 3.** It is sound for
one long task per slot. Two slots running long tasks back to back can keep the canary waiting past it, and that
would page a healthy worker. (I said earlier it could only false-alarm "when a task overruns"; that was too
strong.) The decided fix, and why queue priority was rejected, are in the plan entry above under "Decisions
added after approval". Nothing runs long before step 3, so no false alarm is possible until then.

**arm64, known local behaviour.** `ci-checks.sh arm64` failed once ("image did not run as aarch64") on the first
run after a cold Docker Desktop start, and passed on the immediate re-run (2026-11-11). Read as binfmt/QEMU
registration not being ready after a cold start (Kyle's reading; not diagnosed here). **No retry is added:** CI
installs its own QEMU, and a self-retrying gate hides real failures. A local failure right after Docker starts:
run it again before suspecting the code. A failure in CI is real.

### M2 slice 5, step 1 (2026-11-11): macro_metrics and migration 0005

**Built.** `backend/alembic/versions/0005_macro_metrics.py`, `backend/app/models/macro.py`, and
`backend/tests/test_macro_metrics.py`. Columns, in order: `metric` TEXT, `effective_at` DATE, `revision` INT
(default 0), `value` NUMERIC (nullable), `available_at` TIMESTAMPTZ, `ingested_at` TIMESTAMPTZ (default now()),
`source` TEXT, `ingestion_run_id` BIGINT (nullable). Primary key `(metric, effective_at, revision)`: a later value
for a period is a new row. The first table built to the shared provenance vocabulary (IDEA-034); IDEA-038 is
marked resolved.

**Decisions made in the migration, each a `# DECISION:` there.**
- *Plain table, not a hypertable.* §8 does not mark it with the hypertable symbol, and about 17 series of at most
  tens of thousands of rows each is small; 0003 set the precedent.
- *No index beyond the primary key,* and *no CHECK on `revision`* (the ops tables' convention).
- *`ingestion_run_id` is a foreign key to `ingestion_runs`, ON DELETE SET NULL.* §8 gives only a BIGINT. A purged
  ledger row must neither take the observation with it nor be blocked by it.
- *`value` is nullable:* a FRED "." is a stored row with `NULL`, never 0.0 and never forward-filled.

**Tests (written first; 13 of 14 failed before the migration existed, the 14th, "not a hypertable", passed
vacuously because no table existed).** They pin the shape: names and types; the primary key; defaults; a DATE
read back as 2025-01-01 under `SET TIME ZONE 'America/Toronto'` (the failure DATE exists to rule out); a revision
and its first print coexisting (GDPC1 Q1-2025, 23,526.085 then 23,548.210); the same vintage rejected twice with
the stored value untouched; a gap stored as NULL; exact NUMERIC round trip; each identifying column required; the
foreign key and its SET NULL behaviour; downgrade and re-upgrade. They do NOT test point-in-time reads (step 4)
or ingestion (step 3).

**Verified.** In the project's 3.12 image: lint, format and mypy clean; **371 passed, 0 skipped** (346 before, 25 new: 14 for the table, 11 for the triggers), including `test_models_match_migrations`, which diffs the model against the migration. Smokes 3, 4, M2-3
and 9 pass (9 proves a backup round-trips with the new table in the real database). The real database is at 0005 with the triggers (the table was empty; dropped by hand, stamped 0004 and upgraded after the triggers were added). **Restore proven with rows:** on two scratch databases, `pg_dump -Fc | pg_restore --no-owner --exit-on-error` carried two GDPC1 vintages across, and an UPDATE on the restored copy was refused with the intended message and left the value intact.

**Decided (Kyle, 2026-11-11): `available_at` for a date-granular publication is the end of that day in
America/New_York.** Never early, up to 24 hours late, for first prints only: a documented bias with its direction
and size, recorded in an addendum to ADR-0003, in HEALTH.md and in IDEA-034 (it binds every observation table).
M5's outcome tracking must carry it or it will attribute up to a day of lag to the strategy. One assumption stays
open until the backfill meets real data: FRED's dates are presumably US Central, whose day ends an hour after the
New York midnight used here; compare `realtime_start` with known release times for a few series.

**Added: the database refuses to change a stored vintage (Kyle, 2026-11-11).** BEFORE UPDATE, DELETE and TRUNCATE
triggers on `macro_metrics` (same migration 0005). Reason: an overwritten vintage is the only failure here that
is both catastrophic and undetectable, and the primary key does not prevent it. One carve-out, which is mine and
should be read as a refinement of what was asked: an UPDATE may clear `ingestion_run_id` to NULL, because the foreign
key's `ON DELETE SET NULL` is itself an UPDATE and a blanket refusal would have made any referenced
`ingestion_runs` row undeletable. **Checked before blocking DELETE:** nothing deletes from `macro_metrics` (the
table is new; the only DELETEs near it are on `ingestion_runs`, in smokes 4, 9, M2-4 and step 0, and reach it only
as that SET NULL). `pg_restore` loads with COPY into an empty target and `pg_dump` emits triggers after the data, so
restore is unaffected. `DROP TABLE`, the downgrade, is not blocked. So DELETE and TRUNCATE are blocked too.
`docs/RUNBOOK-VINTAGE-REPAIR.md` is the sanctioned way around: BUILD-LOG entry first, a backup, then
`DISABLE TRIGGER USER` / the repair / `ENABLE TRIGGER USER` in one transaction with `SET LOCAL log_statement = 'all'`
so the server log records it. Nothing monitors that the triggers are enabled (not built; the one-transaction rule
is the guard, and the runbook says where a check would go).

**Tests added for it (written first; 11 failed, then passed):** every stored column refuses an UPDATE (seven
cases) and the refused statement changes nothing; DELETE and TRUNCATE refuse; the run pointer may be cleared but
not repointed; the triggers exist and are enabled (`tgenabled = 'O'`); the runbook's procedure works, an
abandoned repair is rolled back with the triggers still enabled, and the guard is back afterwards.

### M2 slice 5, step 2 (2026-11-12): the FRED client

**Built.** `backend/app/ingest/fred.py` (`FredClient`, `FredObservation`), settings `fred_api_key()` and
`fred_user_agent()`, `backend/tests/test_fred_client.py` (57 tests), `.env.example` entries, and HEALTH.md's
"FRED's failures". It fetches and parses; it writes nothing (storing vintages is step 3, reading them back is
step 4). `first_prints(series)` sends output_type=4 with the widened window (1776-07-04 to 9999-12-31, ADR-0003);
`latest(series)` sends no real-time window. Paged with `limit`/`offset`, a page cap of 100, and a refusal of an empty
page before the count is reached.

**Decisions, each in the code.**
- *`httpx2` is now a runtime dependency* (BSD-3-Clause; Pydantic's continuation of httpx, see "Provenance" below). It
  was already a *direct dev pin* from `cc4ec01` (M1 slice 8, replacing `httpx 0.28.1`), not something FastAPI or
  Starlette pulled in: `pip show httpx2` reports `Required-by:` empty. Starlette and FastAPI name it only in optional
  extras (`starlette[full]`, `fastapi[standard]`), and Starlette's `TestClient` imports it. (An earlier version of
  this entry said it was "already the dev dependency behind FastAPI's test client"; that was an assumption, not a
  check, and was wrong.) The runtime lock gains `httpx2`, `httpcore2` and `truststore`;
  licence audit 0 not allowed, `pip-audit` clean, locks regenerated with `infra/lock-deps.sh`. This is a dependency
  I added; the alternative was stdlib `urllib` in a thread, with every timeout, header and test seam hand-built.
- *The client makes the "No vintage dates exist" 400 unreachable:* `observations` raises `ValueError` for
  output types 2, 3 and 4 without an explicit window, before any request. It is still classified (a `permanent`
  configuration bug) in case FRED returns it anyway.
- *Every exception carries fixed text only,* never anything FRED sent back, and `from None` on network errors. The key
  rides in the URL and FRED may echo a request.
- *`httpx2` logs `HTTP Request: GET <url>` at INFO, key included.* This is not hypothetical: with the guard removed
  the test failed. `configure_logging` now holds `httpx2` and `httpcore2` at WARNING whatever `LOG_LEVEL` is.
- *401 and 403 are `permanent`* (Kyle): never retried. 423 and 500 are `transient` and logged with their headers; a
  429 logs its status and all headers but cookies, which is how `Retry-After` gets measured on the first natural one.
- *`FRED_API_KEY` is validated as 32 lowercase alphanumerics* (FRED's own description of a valid key), refused
  without echoing the value. *`FRED_USER_AGENT`* defaults to `FlowDesk/0.1 (macro-data ingest)`: no email.
- *Redirects are not followed* (the key would go to whatever host answered).
- *Paging and the budget:* the runner takes one rate-limit slot per attempt; the client takes one for every further
  page through a `before_next_page` callback the caller supplies.
- *A well-formed empty result is returned empty,* not raised: for a poll it can be legitimate, and whether it is a
  failure is step 3's call.

**Verified.** In the project's 3.12 image: lint, format and mypy clean; **428 passed, 0 skipped** (371 before, 57
new). The two guards that matter most were mutation-checked: removing the logger quieting fails
`test_the_http_library_cannot_log_the_url_even_at_debug`, and putting the exception text into the `Transient`
message fails `test_no_error_text_can_carry_the_key_even_if_fred_echoes_it`. The production image imports the client
(`httpx2` 2.16.0). `ci-checks.sh license` and `audit` pass.

**Provenance of `httpx2`: a gap, recorded and accepted (Kyle, 2026-11-12).** Checked against PyPI and GitHub, not
just the package's own metadata:
- *Repository and publisher:* PyPI's project URLs point to `github.com/pydantic/httpx2`; the PyPI maintainer is
  "Pydantic Services Inc." (`engineering@pydantic.dev`) and the author Tom Christie. The README says it is a
  continuation of HTTPX with Pydantic "picking up stewardship". The history is carried over (`lovelydinosaur` 912
  commits, `Kludex` 165, `florimondmanca`, `sethmlarson`). The Pydantic GitHub org is verified (2022).
- *The gaps:* it is **not** Encode's `httpx` under a 2.x name but a different org's continuation of it; the package
  is **about six months old** (repo and first upload both 2026-05-11, 22 releases since); and **PyPI publishes no
  attestation for 2.16.0** (the provenance endpoint returns 404), so the upload cannot be cryptographically tied to
  the repo. Mitigations: the pin is hash-pinned in both locks, `pip-audit` is clean, and the licence is BSD-3.
- *Why it is accepted:* Starlette itself prefers it, the work to avoid it (a stdlib client plus a hand-written
  redirect-refusing handler on a path carrying an API key, replacing tested code with untested code) was judged to
  be a worse risk than the dependency.
- **Review trigger:** when the pin is next bumped, recheck whether PyPI publishes an attestation for the new
  release. The same note sits above the pin in `backend/requirements.txt`, where a bump will see it.

**NOT verified.**
- **No real FRED call has been made,** so every status mapping is from FRED's documentation, not observed. The
  timeouts (30 s, 10 s connect) are placeholders. The first real call is the first evidence of the response shapes
  (field names, the `count` and `limit` fields, `realtime_*` on output_type=4); the fixtures are written from the
  documented shape and ADR-0003's evidence.
- **The FRED rate budget was withheld until 2026-11-12**, when Kyle read the sentence on FRED's errors page; it is
  quoted verbatim in the slice 5 plan entry above, and `"fred": RateBudget(1.0, 1)` is now in `RATE_BUDGETS`. The
  tripwire test became `test_fred_budget_is_half_the_documented_limit`. Still documented, not measured.
- The slice 4 retry placeholders (4 attempts, 1 s, 60 s) are unchanged: nothing has been observed that would tune
  them. They stay labelled placeholders.

**Not done, deliberately.** `FRED_API_KEY` is not yet passed to any container. `x-api-env` is shared by `api`,
`api-public`, `worker` and `beat`, and the API has no use for the key (and `api-public` faces the outside); step 3
passes it to `worker` only.

### M2 slice 5, step 2b (2026-11-12): the first real FRED calls — PARTIAL, blocked on a key

Asked for before step 3's backfill design: (1) the vintage-date cap on a widened-window `output_type=4` request for
every daily series in 6.4, (2) the real response shape against the documentation-derived fixtures, (3) one real
error body. **There is no FRED API key on this machine** (not in `.env`, not in the environment), so (1) and (2) are
**not measured**. (3) is, and a little more.

**Measured, keyless (3 requests, 1.5 s apart).**
- The API host is reachable from here (`api.stlouisfed.org`; `fred.stlouisfed.org`, the website, was reset earlier).
- **A missing, a malformed and a well-formed-but-unregistered `api_key` are all HTTP 400** with
  `Content-Type: application/json; charset=UTF-8` and a body of the form
  `{"error_code":400,"error_message":"Bad Request.  The value for variable api_key is not registered.  Read https:\/\/fred.stlouisfed.org\/docs\/api\/api_key.html for more information."}`
  (the slashes are JSON-escaped as `\/`; two spaces after "Bad Request."). Not 401, not 403.
- No rate-limit or `Retry-After` header on those responses (a 400, so not informative about a 429).
- The three bodies are in `tests/fixtures/fred/` unmodified, and `backend/tests/test_fred_real_bodies.py` feeds them
  through the client: each is `permanent`, not retried, names the api key, and copies nothing FRED said into the
  exception. **This grounds the 400 / `api_key` branch of the taxonomy.** The 401/403, 423, 429, 5xx, vintage-400 and
  unknown-series branches are still documentation only.

**Not measured, and why it matters.** (1) decides whether the backfill is chunked, so the backfill's windowing is
**pending** (see the step 3 plan). (2) matters because every FRED fixture except the three above is built from the
documented shape.

**The probe is ready.** `probe_fred.py` (kept out of the repo: `spikes/` is frozen, and it is a measurement, not a
test) was run end to end against a local stub FRED (41 requests, no bug left in the loop) and against the real API
with a throwaway key (it stops after one request at the key check). With a key in `.env` it needs one command, takes
about a minute, and paces itself at 1.25 s a request (about 48 a minute against the 120 a minute FRED documents). For
GDPC1 and each of the 17 series in 6.4 it records:
- `series/vintagedates` count over the widened window, and the widened-window `output_type=4` request: HTTP status,
  seconds, bytes, `count` vs rows returned (silent truncation), top-level keys, observation keys, value formats,
  `"."` counts, and anything that is neither a decimal nor `"."`;
- **whether old observations carry a real first-publication date or one bulk-load date** (distinct `realtime_start`
  values, the most common one and its share, and any `realtime_start` earlier than its own `date`). This is a risk
  the plan below depends on: if, say, every 1960s observation of a daily series carries the same `realtime_start`,
  then "first print" for history is a bulk-load date, not a publication date;
- the `latest` shape (`output_type=1`) for DGS10, and real bodies for three provokable errors:
  `output_type=4` with the default window ("No vintage dates exist"), an unknown series, and `limit=100001`;
- it stops at the first 429 and prints that response's headers (cookies removed).
Full responses go to a scratch directory; trimmed ones go to `tests/fixtures/fred/` afterwards.

**To run it (Kyle):** get a free key at https://fredaccount.stlouisfed.org/apikeys, add `FRED_API_KEY=<key>` to the
gitignored `.env` (never in chat), and say so. The key is read from the environment and never printed or written.

### M2 slice 5, step 2c (2026-11-12): the real FRED measurements

With a key in `.env` (never printed; 32 lowercase alphanumerics, checked by shape only) the probe ran: 41 requests
for probe 1 (`vintagedates`, widened `output_type=4`, `latest`, three provoked errors, 18 series) and 68 for the two
follow-ups (latest values per series for a completeness comparison; chunked windows on the six capped series), all
at 1.25 s spacing, **no 429 and no other non-200 except the 400s below**. About 110 requests in total. The scripts
live in the session scratchpad, not the repo (`spikes/` is frozen); fixtures are in `tests/fixtures/fred/`.

**1. The vintage-date cap: 2000, and it is an explicit 400, not silent truncation.** The body, from `DGS10`:
`{"error_code":400,"error_message":"Bad Request.  There are 5147 vintage dates in the specified real-time period:
1776-07-04 to 9999-12-31.  This exceeds the maximum number of vintage dates allowed for this file type (2000)."}`
The message carries the count and the limit, so the detection is mechanical. Per series (vintage dates from
`series/vintagedates`; the error's count is one lower than that endpoint's, cause unexplained): **over the cap, 400:**
DGS10 5,148, DGS2 5,149, DFII10 5,130, VIXCLS 3,971, T10YIE 3,164, T10Y2Y 3,160. **Under, 200:** SOFR 1,902,
IORB 1,319, MORTGAGE30US 856, UNRATE 801, HOUST 791, BAMLH0A0HYM2 784, BAMLC0A0CM 782, CPIAUCSL 671, GDPC1 420,
DTWEXBGS 406, CSUSHPINSA 144, DRCCLACBS 62. (All 17 series of 6.4 plus GDPC1.) **SOFR is 98 vintage dates from the
cap**; that is why the design chunks every series.
`output_type=4` rows are one first print per observation date, not one row per vintage (GDPC1: 420 vintage dates,
140 rows, 140 distinct dates), and several observations can share a vintage (DTWEXBGS: 2,025 rows, 405 vintages).
Chunked windows were then measured on the six capped series (3, 3, 2, 3, 3, 2 windows of at most 1,900 vintage
dates): all 200, `count` equals the rows returned, no date in two windows, no gaps in range except VIXCLS below.

**2. Silent shortfalls the cap does not cover (the correctness finding).** Comparing the union against the latest
values for every series: **every date the union lacks is either earlier than the series' first vintage or a `"."`
that was never published as a number**, never a date inside the covered range with a value. Full table, dates in
latest and absent from `output_type=4` (all before its first date): GDPC1 179, CPIAUCSL 306, UNRATE 146, HOUST 18,
CSUSHPINSA 477, DRCCLACBS 81, MORTGAGE30US 2,047, DTWEXBGS 3,415, SOFR 258, BAMLH0A0HYM2 1, BAMLC0A0CM 1, IORB 1,
DGS10 11,344, DGS2 7,584, T10Y2Y 9,824, T10YIE 2,887, DFII10 722; VIXCLS 5,481 before its first vintage plus **32
holiday `"."` dates inside the range**. In the other direction: dates in `output_type=4` and not in latest: 0 for all
17. This is the "complete costume" the backfill must not wear; the design (step 3 plan, part A) compares against
the latest values and refuses on any unaccounted date.

**3. Real response shape against the documentation-derived fixtures: they agree, with differences worth knowing.**
The real success bodies (`ok_first_prints_DRCCLACBS.json`, `ok_latest_DGS10.json`, unmodified) parse through the
client unchanged. Top-level keys: `realtime_start`, `realtime_end`, `observation_start` (`1600-01-01`),
`observation_end`, `units`, `output_type`, `file_type`, `order_by`, `sort_order`, `count`, `offset`, `limit`,
`observations`. Observation keys: `realtime_start`, `realtime_end`, `date`, `value` (value always a string; `"."`
a gap; no other non-numeric value in any series). Differences: (a) on a first print `realtime_end` is **where the
value's interval ended** (GDPC1: first print 1992-01-29, `realtime_end` 1992-02-27), not `9999-12-31`; what it
means precisely for a never-revised value was not checked;
the client ignores it, as it should; (b) `latest` rows carry `realtime_start = realtime_end =` today; (c) **IORB**
first prints have `realtime_start` **1 to 6 days before their own `date`** on every row (a rate announced ahead of
its effective date), which is legitimate and means `available_at < effective_at` is a valid state; migration 0005
has no CHECK against it, and none may be added; (d) no rate-limit header and no `Retry-After` on any 200, and
`Cache-Control: no-cache`; (e) latency 0.24 to 1 s per request, one 4.2 s outlier (DTWEXBGS).

**4. Real error bodies (HTTP status is 400 for all of them, none 404).** Saved in `tests/fixtures/fred/`:
vintage cap exceeded (above); `output_type=4` on the default window: `No vintage dates exist for the specified
real-time period: 2026-11-12 to 2026-11-12.`; an unknown series: `The series does not exist.` (**HTTP 400, not 404**);
`limit=100001`: `Variable limit is not between 1 and 100000.` The client maps each to `permanent`; the new cap
message gets its own text ("split the window") so a log line says what to do. 401, 403, 404, 423, 429 and 5xx are
still unobserved.

**Method.** Measured 2026-11-12 against `api.stlouisfed.org/fred`; a single session, one key, one network. Counts
will drift as vintages accrue (every number above is today's). The 2000 limit is the message's own figure, stated for
this file type; whether it differs for other output types was not measured.

### M2 slice 5, step 3 plan (2026-11-12) — plan only, no code; windowing settled by step 2c

**Scope:** make macro_metrics fill and stay current, and make a long ingest task something the health model can
tell from a wedged one. Five parts; only A's windowing waits on the measurement.

**A. Backfill (first prints).** `ingest.fred_backfill`, started by hand (`celery call`), never by Beat. Per series,
`FredClient.first_prints` then idempotent insert of `revision = 0` rows with `ON CONFLICT DO NOTHING`;
`available_at` = 00:00 America/New_York on the day after `realtime_start` (ADR-0003 addendum), computed by one
pure, tested function. `rows_written` counts rows created, so a re-run writes 0. Progress in `backfill_runs`
(`total_units` = series, `current_unit` = the series in flight), so a killed run resumes at the first series not
complete. Runs on the `ingest` queue under the heartbeat (part C).
- **WINDOWING (settled by step 2c's measurement, 2026-11-12): chunk every series, uniformly.** FRED refuses a
  window holding more than 2000 vintage dates with an explicit 400, so no series is requested in one piece even
  when today it would fit (SOFR has 1,902 vintage dates and crosses the cap within months; a "chunk only if big"
  rule would break on a date nobody is watching). Per series: `series/vintagedates` over the widened window, split
  the sorted dates into runs of **at most 1,900** (a margin under 2000, which the error text counts one differently
  from `vintagedates`, see 2c), and request `output_type=4` with `realtime_start` = the run's first date and
  `realtime_end` = its last. Measured on all six capped series: every window answered 200, `count` equalled the rows
  returned, **no observation date appeared in two windows**, and **nothing inside the covered range was missing**
  except the VIXCLS holiday gaps below. Windows are disjoint and cover the vintage history, so the union is the
  answer. `FredClient.first_prints` becomes `first_prints_window(series_id, start, end)` plus the chunker in
  `app/ingest/macro.py` (pure, tested on the six real vintage-date counts).
- **The completeness check the backfill must run (the "missing data wearing a complete costume" case).** The cap
  is *not* silent, but two other things are, and both are found only by comparing against the latest values
  (`output_type=1`, one request per series): after assembling the union, every date in the latest series must be
  accounted for. A date is *accounted for* if (a) it is in the union; (b) it is earlier than the earliest date in the
  union (**pre-vintage history**, below); or (c) its latest value is `"."` (**a gap never published as a number**,
  below). Anything else is a **refusal**: the backfill writes nothing for that series and fails with a
  `schema_mismatch`-kind error naming the count, never a partial series. A date in the union and not in latest also
  refuses (never observed: 0 across all 17).
- **Pre-vintage history is not available through `output_type=4`, and FRED does not say so. DECISION FOR KYLE, not
  taken here.** `output_type=4` returns observations only from the series' first stored vintage onward: GDPC1 from
  1991-10 (179 of 319 observations absent, 1947 to 1991), CPIAUCSL 306 of 958, DGS10 11,344 of 16,920, MORTGAGE30US
  2,047 of 2,902. No error, no count, no flag. Those observations exist in the latest values and have **no
  publication date**, so they cannot be stored as first prints with an honest `available_at` (any date would be
  invented, and the point-in-time filter would then show a value as known when nobody can say it was). Options:
  (A) leave them out of `macro_metrics` and document that point-in-time reads start at each series' first vintage
  (recommended: it keeps the table's one promise); (B) store them with `available_at` = the series' first vintage
  date and a marker, which needs a column the table lacks and makes the filter lie in a documented way; (C) keep
  them in a separate non-point-in-time table for features that need long history (z-scores over decades) and never
  read it for replay. Check §7 for which modules need history before the first vintage before choosing.
- **`"."` that was never a number is absent from `output_type=4`.** VIXCLS has 32 market-holiday dates in range
  (e.g. 2010-11-25) that are `"."` in the latest values and appear in no vintage; the BAML and DTWEXBGS gaps that
  *do* appear in `output_type=4` are different (why FRED reports those and not these was not determined). Consequence for the
  poll (part B): on its first run it will see those dates in the latest values with no stored row and, by the
  rule "a period never seen is a new revision 0 at the poll instant", insert them as NULL with `available_at` =
  that day. That is honest (nobody knew it earlier) but writes a burst of gap rows; I propose the poll skips a
  never-seen period whose value is `"."` and counts it in a log field, to be confirmed.
- **Bulk-load `realtime_start`: not present.** The feared case (every old observation sharing one bulk-load date) did
  not occur in any series: distinct `realtime_start` values are about one per vintage (the most common value covers
  at most 1.6 percent of rows), and no first print is dated before its own period except IORB (below). The
  first-print dates in the covered range are real publication dates.

**B. Daily poll.** `ingest.fred_poll`, Beat crontab 08:00 America/New_York (6.4/11), one `run_feed` per series
(`provider='fred'`, `feed=<series id>`), sequential, so each series has its own `ingestion_runs` row, its own
`providers_health` row and its own staleness (ADR-0003 decision 5). Each fetches `latest` (the whole current series,
one request: revisions land on old periods, PAYEMS months back and CPI seasonal factors years back, so a "recent
window" would miss them) and diffs against the newest stored revision of every period:
- *unchanged* writes nothing; *changed* (including value to NULL and NULL to value) appends `revision + 1` with
  `available_at` = the poll instant (injected clock) and `ingested_at` the same instant;
- a period never seen before is a new `revision = 0` whose `available_at` is the poll instant too (it can only be
  new now); a stored period absent from the poll is logged with a count and left alone, never deleted
  (triggers forbid it);
- **the poll refuses a series with no stored baseline** (a `permanent`-kind error naming the backfill). Without this
  guard a poll on an empty series would write the whole history with `available_at` = today, which silently destroys
  point-in-time history. This guard is the one thing here with no precedent in the spec.
- Two writers on one series (a poll during a backfill): a Postgres advisory transaction lock keyed on the series.

**C. The `heartbeat_at` liveness check and the running-row sweep** (decided 2026-11-11; replaces queue priority;
reading confirmed by Kyle 2026-11-12: canary at 3 intervals for condition 1, any running row with a fresh
`heartbeat_at` for condition 2).
- **One definition, in one place.** `app/tasks/liveness.py` holds two constants and one function, and the health
  probe and the sweep both import them; neither restates a number.
  `HEARTBEAT_INTERVAL_SECONDS = 30` (how often a running task writes) and `HEARTBEAT_FRESH_SECONDS = 120` (four
  intervals: three consecutive beats may be lost to a slow commit or a GC pause before a live task looks dead).
  `is_fresh(heartbeat_at, now) -> bool` is `now - heartbeat_at <= HEARTBEAT_FRESH_SECONDS`, and a NULL heartbeat is
  never fresh. A test pins `HEARTBEAT_FRESH_SECONDS >= 3 * HEARTBEAT_INTERVAL_SECONDS` so the two cannot drift
  into a state where a healthy task is swept.
- **What writes it, and when.** `run_recorded` (the one wrapper every task goes through) writes `heartbeat_at` at
  start (as it already does), at completion (already), **and every 30 s in between from a background thread with
  its own short DB connection**, so no task body has to remember to. This matters for the backfill: it is the first
  task long enough to need it, and a beat only at start and end would look dead for its whole run. The thread stops
  when the body returns or raises. **What a beat proves:** the worker process is alive and can reach Postgres. It
  does *not* prove the body is making progress (a body stuck in a call keeps beating). That case is bounded by
  `httpx2`'s 30 s timeout per request and, as the last resort, `task_time_limit` (`INGEST_TASK_MAX_SECONDS`), which
  kills the process and so stops the beats. Backfill progress is a separate signal, `backfill_runs.current_unit`.
- `checks.ingest_worker` is `ok` if the ingest canary succeeded within 3 canary intervals **or** a `task_runs` row
  is `running` with a fresh heartbeat (new status `busy`, which does not degrade); `stale` only if neither.
  Consequence: the ingest canary's threshold no longer needs to be sized to the longest task
  (`INGEST_TASK_MAX_SECONDS` + 3 intervals), so it reverts to 3 intervals and a wedged ingest worker shows in
  minutes, not half an hour. `INGEST_TASK_MAX_SECONDS` stays as the hard `task_time_limit`. This removes step 0's
  documented false-alarm gap and its slow detection together.
- **Sweep, one rule for both tables (Kyle, 2026-11-12).** `ops.sweep` on the **ops** queue (a saturated ingest queue
  cannot starve it), every 2 minutes. The only test of liveness is `is_fresh` on a `task_runs.heartbeat_at`:
  - a `task_runs` row that is `running` and not fresh becomes `failed`, `error_class = 'Orphaned'`;
  - an `ingestion_runs` row that is `running` and whose `task_run_id` does **not** point at a `task_runs` row that is
    both `running` and fresh becomes `failed`, `error = 'Orphaned'` (same class name). A NULL `task_run_id` fails that
    test too, so it needs no special case: the rule is "not linked to a live task".
  - Order within one sweep: `task_runs` first, then `ingestion_runs`, in one transaction, so the two tables cannot
    disagree about the same run for even one sweep.
  - **Migration `0006` adds `ingestion_runs.task_run_id BIGINT NULL REFERENCES task_runs(id) ON DELETE SET NULL`**
    (the macro_metrics precedent for ingestion_run_id). Nullable because rows already written (fake-provider runs,
    smokes) have no task, and **they cannot be backfilled** (there is nothing to link them to); that is the reason to
    do it now, before real FRED rows exist. No row written after the migration may have NULL: `run_recorded` sets a
    context variable holding its row id, and `run_feed` reads it and raises (a `permanent`-kind configuration error)
    if it is unset, so a feed cannot be run outside a recorded task by accident. The earlier "second rule"
    (`INGEST_TASK_MAX_SECONDS` + 1 minute) is deleted. No index on `task_run_id` (the table is small and the sweep
    reads only `running` rows); revisit if it is ever slow.
  - **`backfill_runs` is deliberately excluded from the sweep (Kyle, 2026-11-12). A reasoned exclusion, not a TODO.**
    A resumable backfill spans several task runs by design: M2 slice 10's gate is a worker restart mid-run, after
    which a new task picks the same `backfill_runs` row up. One `task_run_id` FK cannot express "the runs that
    worked on this", and a row that is `running` with no live task between a crash and the resume is **correct, not
    orphaned**: the work is unfinished and waiting to be resumed. So the question the rule must answer there is not
    "is the linked task alive" but "has anything picked this up recently", and that depends on the resume design
    (who resumes, after how long, what a stale-and-unclaimed row means), which is decided at slice 10. Sweeping it
    now with the task rule would mark every crash-then-resume `failed`, which is wrong. `backfill_runs` gets no
    column in `0006`. Step 3's backfill reads and writes its progress row as planned and takes no part in the sweep.
    **Where this is recorded when built:** the docstring of `app/tasks/sweep.py` (what the sweep covers: `task_runs`
    and `ingestion_runs`; what it does not: `backfill_runs`, with this reason) and the sweep section of
    `docs/HEALTH.md`, so a reader of either sees an exclusion with its reason rather than a gap. A test pins that the
    sweep leaves a `running` `backfill_runs` row with no live task untouched.
- **A swept row whose task completes later (DECIDED, Kyle asked for a decision, not whatever the code does).** This is
  reachable: the heartbeat thread can stall (a lost DB connection, a long GC pause, the laptop sleeping) while the
  body carries on, and the sweep fails the row; the body then finishes. Today's code would silently overwrite it:
  `run_recorded`'s completion and failure writes are `UPDATE ... WHERE id = :id` with no status condition
  (`app/tasks/runs.py`). **Decision: the sweep's verdict stands, and the late result is recorded as a note, never as
  a status.**
  - Every completion or failure write becomes `UPDATE ... WHERE id = :id AND status = 'running'`, for `task_runs`
    **and** `ingestion_runs` (`run_feed`'s final write). If it matches zero rows the row was swept: the status stays
    `failed`/`Orphaned`, `error_message` is extended with `completed after sweep at <ts>, rows_written=<n>` (or
    `failed after sweep at <ts>: <ExcClass>`), and a `task_completed_after_sweep` warning is logged.
  - *Why not overwrite with a note:* for the stretch between the last beat and the completion nothing was heard from
    the worker, which is itself the incident (a stalled heartbeat, a sleeping machine); turning the row `succeeded`
    erases that, and `/health/ready` and the page for a real stall would depend on whether a task happened to finish
    afterwards. *Why not refuse silently:* the work did happen and its rows exist (the inserts are idempotent and the
    triggers keep them valid), so a row that says only "Orphaned" would mislead the next reader into re-running the
    backfill; the note carries the fact. The cost is one `failed` row per such event, which is what an operator
    wants to see.
  - Atomicity: the sweep's own `UPDATE` carries `AND status = 'running'` and the freshness condition in the same
    statement, so a sweep and a completion that race are serialized by the row lock: whichever commits first wins and
    the other takes the zero-rows path above. The sweep re-checks freshness in the `UPDATE`, so a beat that lands
    between the sweep's read and write saves the row.
- **The heartbeat thread is torn down on every exit path (design; verified by tests when built).** The pattern is one
  `try/finally` that encloses everything after the thread starts, so it cannot be skipped by a path someone adds
  later: `stop.set()`, then `thread.join(timeout=HEARTBEAT_INTERVAL_SECONDS)`, then a warning if it is still alive.
  Covered: body returns; body raises `Exception`; body raises `BaseException` (`CancelledError`, `SystemExit`,
  `KeyboardInterrupt`); the **final status write itself raises** (it runs inside the `try`, so the `finally` still
  stops the thread); and `SoftTimeLimitExceeded` (an `Exception` subclass, so the same path as a failure). The thread
  is a daemon, so a path the `finally` cannot reach (the hard time limit `SIGKILL`, `kill -9`, power loss) ends it
  with the process, which is the intended meaning: no process, no beats. The thread never raises into the body: its
  DB write is wrapped, logs and keeps trying on the next tick, and a failing heartbeat only makes the row go
  not-fresh. It also exits on its own if its row is no longer `running` (checked in the same `UPDATE ... WHERE
  status = 'running'`, zero rows means stop), so a swept task's thread does not keep writing to a failed row.
  Tests: a thread-count assertion after each exit path above (no `heartbeat` thread alive), a body that raises
  `SystemExit`, a final write that raises, and a thread whose row has been swept stops beating.
- Tests (liveness): `is_fresh` at the boundary and for NULL; the constants relation; a task longer than 3 intervals
  keeps `heartbeat_at` advancing (injected clock and a short interval); a killed task's beats stop and the sweep fails
  it after `HEARTBEAT_FRESH_SECONDS`, not before; a live long task is never swept; an `ingestion_runs` row linked to a
  live task is never swept and one linked to a dead (or NULL) task is; a completion after the sweep leaves `failed` and
  adds the note (for both tables); `ingest_worker` returns `busy` with a stale canary and a fresh running row, and
  `stale` with neither.

**D. Wiring.** `FRED_API_KEY` and `FRED_USER_AGENT` to the `worker` service only (never `x-api-env`, which `api` and
`api-public` share); the key passed to `run_feed(secrets=[...])`; `settings.FRED_SERIES` (the 17 of 6.4, config, not
code, per 6.4's "adding a tile = one row") and per-series `FEED_STALE_AFTER` for the poll's health. A
`FRED_BASE_URL` override (default the real API) so the smoke can run the whole path on the real stack against a local
stub FRED.

**E. Verification.** Tests: the available_at function (DST edges included); the store (first run writes N, identical
re-run writes 0, a changed value appends revision 1 and keeps revision 0, gap to value and value to gap, the baseline
guard, the advisory lock, the foreign key, inserts passing the immutability triggers); the heartbeat liveness
statuses; the sweep; the feed bodies against fixtures. `infra/smoke-m2-slice5-step3.sh`: the real stack, a stub FRED,
a backfill then a poll, a revision injected in the stub and seen as `revision = 1`, a killed worker mid-backfill
swept to `failed`, `ready` staying `ok` while a long backfill runs (the step 0 scenario, now without the false-alarm
gap).

**Files.** New: `app/ingest/macro.py` (pure rules), `app/services/macro_store.py`, `app/ingest/fred_feed.py`,
`app/tasks/fred_ingest.py`, `app/tasks/sweep.py`, `tests/test_macro_store.py`, `tests/test_fred_feed.py`,
`tests/test_heartbeat_liveness.py`, `tests/test_sweep.py`, `infra/smoke-m2-slice5-step3.sh`. New also: `app/tasks/liveness.py`, `alembic/versions/0006_ingestion_runs_task_run_id.py`. Changed:
`app/tasks/runs.py`, `app/ingest/runner.py`, `app/models/ops.py`, `app/tasks/names.py`, `app/celery_app.py`, `app/settings.py`, `app/services/health.py`,
`app/services/health_probes.py`, `docker-compose.yml`, `.env.example`, `docs/HEALTH.md`. **One migration, `0006`:** `ingestion_runs.task_run_id` (part C). `macro_metrics`
and `backfill_runs` already exist.

**What step 3 needs from Kyle, in order.** (1) A FRED key in `.env` so the probe can run; windowing waits on it.
(2) The rate-limit sentence read on FRED's page and the `fred` budget entry added: unit tests do not need it, but
neither the smoke (the runner refuses a provider with no budget) nor any real run can proceed without it.
(3) A yes or a correction on the heartbeat reading in C.

### M2 slice 5: FRED API Version 2 checked against ADR-0003 (2026-11-12)

Asked: does v2 expose vintages, and is v1 on a deprecation path? Read on 2026-11-12: the v1 index
(`fred.stlouisfed.org/docs/api/fred/`), the v2 index (`.../fred/v2/index.html`), the one v2 endpoint page
(`.../v2/release_observations.html`) and FRED's announcement "FRED Launches New Version of API" (4 November 2025,
`fred.stlouisfed.org/news/2025/11/fred-launches-new-version-of-api`). **Caveat on method:** the fetch tool summarized
each page rather than returning it verbatim, so the quotes below are the tool's, and a statement that a page "does
not mention" something is the tool's reading of the page, not a text search I ran.

- **v2 has no vintage support.** It has exactly one endpoint, `fred/v2/release/observations`, "the observations for
  all series on a release". Its request parameters are `release_id`, `format`, `limit` (1 to 500000) and
  `next_cursor`. There is **no `realtime_start`, `realtime_end`, `output_type`, `vintage_dates` or as-of parameter**,
  and observations carry only `date` and `value`. It is a current-values bulk download paged by cursor. The
  ADR-0003 mechanism (`output_type=4` over a widened real-time window) exists only in v1.
- **Nothing says v1 is deprecated.** The v1 index still describes v1 as retrieving data from "FRED and ALFRED", lists
  the vintage-dates endpoint, and says nothing about retirement; neither the v2 pages nor the announcement mention
  v1, deprecation or a timeline. v2 is presented as an addition ("ideal for ... observations for all series on a
  release in bulk"). **Absence of a notice is not a promise**: nothing here dates v1's life.
- **Plan impact: none to the design.** Series-level vintage retrieval is v1 and stays v1. v2 is a possible later
  optimisation for the daily poll (one request per release instead of one per series) but cannot replace v1 for the
  backfill, and the poll needs the *latest* values only, so it would be a legitimate use; not adopted, because 17
  series at one request each is already cheap and v2's own caveat (a response can mix updated and non-updated series
  during a release update; check `last_updated` and reprocess) adds a failure mode v1 does not have.
- **The risk worth carrying to M6 is on the record, not solved:** if FRED ever retires v1, vintage retrieval via
  the API goes with it. The mitigation already in place is that the vintages are *stored* (`macro_metrics`, immutable,
  backed up), so a retirement would stop new history from being fetched but would not erase what is held.
  **Review trigger:** re-read the FRED announcements page (`fred.stlouisfed.org/news/`) for any v1 notice at each
  FRED-client change and at M6 planning; the probe's run with a real key is a second check, since it exercises v1 as it
  is today.

### M2 slice 5, step 3, part A built: the FRED backfill (2026-11-12)

Built to the plan's part A and the decisions Kyle took on step 2c's findings. Parts B (daily poll), C (heartbeat and
sweep), D's remaining wiring and E's smoke are **not** built; this is one reviewable piece.

- **New:** `app/ingest/macro.py` (pure: `available_at_for`, `chunk_vintage_dates`, `account_for`, `FredSeries`),
  `app/services/macro_store.py` (the only writer of `macro_metrics`), `app/ingest/fred_feed.py` (the per-series
  body), `app/tasks/fred_ingest.py` (`ingest.fred_backfill`, started by hand). **Changed:** `app/ingest/fred.py`
  (`vintage_dates`, `first_prints_window`, `first_prints_chunked`; the rate hook is now per request, not per page),
  `app/settings.py` (`FRED_SERIES`, `fred_base_url`), the `worker` service env (`FRED_API_KEY`, `FRED_USER_AGENT`,
  `FRED_BASE_URL`; never `x-api-env`), `.env.example`, migration 0005's comment (no schema change), ADR-0003.
- **What it does per series:** `series/vintagedates`, windows of at most 1,900 vintage dates, `output_type=4` per
  window, the latest values, then `account_for`: a real value with no first print, or a first print the latest
  values lack, **refuses** and writes nothing. Otherwise first prints go in as `revision = 0` in one transaction
  under a per-series advisory lock, skipping rows already stored; a stored row that disagrees with FRED's first
  print refuses (nothing is overwritten). Pre-vintage periods and unpublished `"."` dates are skipped and logged
  (`fred_backfill_series`: `pre_vintage_excluded`, `gaps_without_trace_skipped`).
- **Decisions made while building, each reversible:** (1) **a mismatch between a series' configured and observed
  `first_covered_period` warns and does not refuse** (`fred_vintage_start_changed`): the data is still fully accounted
  for, and refusing would block on a benign change. (2) **Resuming is re-running**: every write is idempotent
  (`rows_written` is 0 on a repeat), so a killed backfill is finished by calling the task again; `backfill_runs`
  records progress (`total_units`, `completed_units`, `current_unit`, status) for the operator. Skipping completed
  series waits for slice 10's resume design. (3) **A failed series does not stop the others**; the task raises at the
  end naming the failed series, and `backfill_runs.status` is `failed`.
- **Not done, on purpose:** no heartbeat yet (part C), so a backfill of this length still relies on the ingest
  canary's long threshold; no stub-FRED smoke yet (part E).


**Verified on the real stack against the real API (2026-11-12, dev database).** `celery call ingest.fred_backfill` on the
`worker` service: all 17 series succeeded in 120 s (about 2 requests a second in total, under the 1 a second budget per
slot; no 429, no retry). **38,294 rows in `macro_metrics` across 17 metrics**, 17 `ingestion_runs` rows `succeeded`
with `rows_written` summing to 38,294, one `backfill_runs` row `succeeded` 17 of 17. Every `pre_vintage_excluded` count
equals the probe's (DGS10 11,344, GDPC1-style gaps as measured), VIXCLS skipped its 32 unpublished holiday dates, and
**no `fred_vintage_start_changed` warning**, so the configured `first_covered_period` of all 17 series matches what FRED
returned. 1,240 stored rows are NULL (gaps FRED did publish in a vintage); 636 rows have `available_at < effective_at`
(IORB, as predicted). **A second run created 0 rows in all 17 series** (`rows_read` 38,294, `rows_written` 0) in 81 s.
The vintage store is therefore populated in the dev database; it is not in any backup yet.
Tests: 484 pass, lint and mypy clean in the 3.12 image; two mutations (an accounting that never reports an unaccounted
value, and a chunk size with no margin) each turned 5 tests red and were reverted.

### M2 slice 5, step 3: why ADR-0003 dates revisions by the poll, and whether FRED can give the true date (2026-11-12)

Asked before the poll is built: was the poll date for revisions chosen for cost? **The ADR does not say so.** Decision 3
never mentions request cost. Its reasoning is: `output_type=4` is first-published only, so it "is not the mechanism
for capturing later revisions"; therefore ongoing ingestion polls, diffs against the last stored value, and dates a
change by the poll on which it was first seen, "accurate to within one polling interval", defended as "conservative
in the safe direction". What it **assumes without testing** is that no cheap way exists to get a revision's true
publication date. ADR-0003's authors tested `output_type=4` only (M0 spikes 3 and 3b).

**That assumption does not hold (measured 2026-11-12, 6 requests).** `output_type=3` ("new and revised observations
only") over the widened window returns a series' whole revision history with each vintage's true date, in one request
per series, in a **wide** format: each row is `{"date": ..., "<SERIES>_<YYYYMMDD>": value, ...}` with one key per
vintage in which that period changed, not the long `realtime_start`/`value` rows of `output_type=4`. GDPC1: 319 rows,
for 1947-01-01 fourteen vintages from 1992-12-22 to 2023-09-28. The same 2000-vintage-date cap applies. A short window
works for a poll: `realtime_start=2026-10-01` on GDPC1 returned the single new row (`2026-07-01`, vintage `20261029`);
DGS10 over `2026-11-02..2026-11-12` returned 7 rows. **A window containing no vintage date answers HTTP 400 "No vintage
dates exist"** (ADR decision 4's error), which for a poll is a normal quiet day and not a configuration bug, so a poll
using this must not treat it as one.

What this changes if adopted: a revision's `available_at` could be `available_at_for(true vintage date)`, the same
convention as a first print, so a rebuild from FRED reproduces the table exactly and the "late by up to one polling
interval" bias disappears; and the backfill could capture the **whole revision history**, not only first prints (the
ADR's "initial history only" rests on the same assumption). What it does not change: periods before a series' first
vintage still have no first-print date. Not yet checked: that `output_type=3` values agree with `output_type=4` first
prints for every series, and what the first vintage column holds for a period whose first print predates it.
**No code changed; the poll is not built; waiting on Kyle's decision.**

### M2 slice 5, step 3: Option 3 chosen; the two unchecked points measured; ADR-0003's rationale falsified (2026-11-13)

**Kyle's decision: Option 3.** The backfill stores the whole revision history and the poll uses the true vintage dates.
Reason on record: with the poll fixed and the backfill unchanged, a replay between a first print and today reads the
original value and misses every revision published in between, so the system would answer "what was first said" when
the question is "what was then believed."

**The two unchecked points, measured** (real API, `output_type=3` against `output_type=4`, windows of about 100
vintage dates; the probe is a scratch script and is not in the repo, like `probe_fred.py`):
- *Do the two outputs agree on first prints?* **Yes: 0 differences in date or value in all 17 series.** Eleven were
  compared in full; the six long dailies (DGS10, DGS2, T10Y2Y, VIXCLS, DFII10, T10YIE) over three windows each
  (first, middle, last), not in full. For the eleven, the last column of every chain equals the latest value (0
  differences) and no chain has two equal consecutive values.
- *What does the first column hold for a period whose first print predates the vintage record?* A revision's date,
  never the first print and never the series' first vintage. Such periods appear in `output_type=3` only if revised
  after the record began (CPIAUCSL 306, UNRATE 119, HOUST 18, CSUSHPINSA 475, DRCCLACBS 81, MORTGAGE30US 266, DTWEXBGS
  3,415); all are earlier than `first_covered_period`, none inside it. Their chains start at an unobserved base.
  `"."` appears inside chains (DTWEXBGS has 211 periods whose only column is `"."`; CPIAUCSL has 247 mid-chain
  `"."` columns followed by a number), which decision 7 already covers as a stored NULL.
- **Not asked for, found, and it changes the plan: cost.** `output_type=3` takes about 0.16 s per vintage date in the
  window. 100 dates: 17 s; 300: 48 s; **600 or more, and the 1,900 the backfill uses now, get a 504 from FRED's gateway
  at exactly 60 s.** 34,244 vintage dates across the 17 series is about 90 minutes of server time. The client maps 504
  to `transient`, so today a too-large window would be retried until the budget ran out. A first attempt at the probe
  died on this (a 60 s read timeout), which is how it was found.

**Built (this commit):** the "No vintage dates exist" 400 is context-dependent. `NoVintageDates` (a `Permanent`
subclass; same kind, never retried) is raised by default, so the backfill is unchanged and fatal;
`FredClient.observations(..., no_vintages_is_empty=True)` turns it into an empty result for a poll, for vintage output
types only, and no other 400 is affected. Five tests (fatal by default, windowed request still fatal without the flag,
quiet day with the flag and exactly one request, a bad key or unknown series is still a failure with the flag, the
flag is refused for `output_type=1`). Ruff, format and mypy clean; 110 pass, 8 DB-gated tests skipped. **Run on the
host with a throwaway venv, not in the pinned container: Docker Desktop was not running. Re-run `ci-checks.sh lint`
and `test` when it is.** HEALTH.md says what each caller sees.

**Recorded:** ADR-0003, Addendum 2026-11-13. It sets out how an ADR is falsified (assumption quoted, what the evidence
covered, the measurement, what survives, inline markers, the Status line), applies it as F1, and replaces the backfill
refusal check with six per-period rules (first-print agreement; a chain starts at a first print or is pre-vintage; a
chain ends at the latest value; every latest value explained; chain structure; stored history is a prefix of fetched).
It also states what no rule can see: a revision missing from the middle of a chain.

**Decisions made while writing it, both reversible, for Kyle to confirm or reverse:**
1. **Pre-vintage periods stay out even when revised.** *Approved by Kyle 2026-11-13, with a correction to how it is
   recorded:* it is **two rules, not one**. A, "no vintage exists" (no publication date; not recoverable; counts
   `no_vintage_excluded` and `gaps_without_trace_skipped`), and B, "revised but pre-vintage" (every revision has a
   real date; the chain has no beginning; **recoverable data we choose not to model**; count
   `revised_pre_vintage_excluded`). B must not inherit A's reason. ADR-0003 addendum, "Two exclusions, two rules, two
   counts".
2. **`output_type=4` stays in the backfill** as the independent witness that a chain begins at a real first print.

**Not built, needs a plan (CLAUDE.md: more than one file):** the wide-format parser; the chain-aware store (revision
numbers, prefix check); the windowed `output_type=3` fetch with 504 splitting (about 100 dates a window); the redesigned
check; the poll; a resume design for a 90-minute run (part C's heartbeat now matters). The 38,294 `revision = 0` rows
in the dev database stay valid. CLAUDE.md's M2 slice 5 notes need the same update when that lands.

### M2 slice 5, step 3: plan for the revision history, the skip, and the poll (2026-11-13). PLAN, NOT BUILT; waiting on Kyle

Decisions this plan rests on: Option 3; ADR-0003 addendum 2026-11-13 (decision 3 falsified, six-rule check, two
exclusions A and B kept apart); `output_type=4` stays as the witness. Nothing below is built.

**What the skip is, and is not.** The backfill **skips a series that is already fully captured**, so a re-run costs
only the incomplete series. **This is not resume.** A series that was interrupted is fetched again from its first
request; nothing resumes inside a series, and slice 10's resume design (what "picked up recently" means, orphaned
`backfill_runs`) stays untouched. It cannot be finer than a series anyway: rules 3 and 4 need the whole series, so a
series is committed all at once or not at all. "Fully captured" is a durable fact, not an inference: a row in the new
`series_history_state` whose `rule_version` equals the code's current one. A change to the six rules bumps the
version and every series is re-captured, on purpose. A `force` argument re-runs a named series.

**Files, in three reviewable commits.** Each ends with something checkable, and I stop after each.

*Commit A, no database.* The rules and the client, proven against stub transports and recorded real bodies.
- `backend/app/ingest/fred.py` (changed): wide-format parser (`FredVintageRow`: period plus `{vintage date: value}`);
  `revision_history(series_id)`: vintage dates, windows of `FRED_O3_WINDOW` (100) dates, **504 splitting** (halve the
  window and retry each half, down to one date; a single date that still 504s is raised as it is today, transient);
  **once a window has 504'd, the rest of that series uses the smaller size** so one slow day does not cost a 60 s
  failure per window. New `GatewayTimeout(Transient)` so the split can tell a 504 from other 5xx; nothing else
  changes for 5xx. **The read timeout for these requests is raised from 30 s to 70 s**: `TIMEOUT` is 30 s today and
  a 300-date window takes 48 s, so at 30 s the client would give up on requests FRED would have answered, and see a
  client timeout where it must see FRED's own 504 at 60 s. 70 s is above the gateway's 60.
- `backend/app/ingest/errors.py`: `GatewayTimeout`.
- `backend/app/ingest/macro.py` (changed, still pure): `build_chains` (union of windows, ordered, equal-neighbour
  skip counted), `check_history` implementing the **six rules** and returning a verdict with **separate** counts
  (`no_vintage_excluded`, `gaps_without_trace_skipped`, `revised_pre_vintage_excluded`, `duplicates_skipped`) and the
  refusal reasons; `FRED_RULE_VERSION`. `account_for` is retired, not kept beside it (two accountings would drift).
- `backend/app/settings.py`: `FRED_O3_WINDOW`, `FRED_READ_TIMEOUT`.
- Tests: `test_fred_history_parser.py`, `test_fred_window_split.py`, `test_macro_history_rules.py`. **One test per rule
  that goes red when that rule is removed** (the mutation habit of the last step), a test that A and B are never
  summed, and fixtures recorded from the real API (a small revised series such as DRCCLACBS, a pre-vintage-revised
  period, a `"."` column, a 400 and a 504 body) under `tests/fixtures/fred/`.

*Commit B, the database and the real run.*
- `backend/alembic/versions/0006_series_history_state.py` + model in `app/models/macro.py`: `series_history_state`
  (`series_id` PK, `rule_version`, `captured_through` date, `completed_at`, `ingestion_run_id` FK SET NULL, counts:
  `first_prints`, `revisions`, and the four exclusion counts as **separate columns**). **A table §8 does not have**,
  by the same reasoning as `providers_health.first_seen_at`: it is the durable "fully captured" fact and the poll's
  window start. `# DECISION` comment on it, not a silent addition. **Number: part C's planned `0006`
  (`ingestion_runs.task_run_id`) is unbuilt, so whichever lands first takes 0006.**
- `backend/app/services/macro_store.py` (changed): `insert_history` (revision numbers from chain position, one
  transaction, the per-series advisory lock kept, **rule 6**: stored rows must be a prefix of the fetched chain, else
  refuse and write nothing), `append_revisions` for the poll. `insert_first_prints` is replaced by `insert_history`
  (the 17 stored `revision = 0` rows are its first elements, so nothing is migrated).
- `backend/app/ingest/fred_feed.py` (changed): `history_body` replaces `backfill_body`: vintage dates, `output_type=4`
  chunked (as now), `output_type=3` windowed, latest last, the six rules, write, then upsert `series_history_state`
  **in the same transaction**, so "captured" can never be true without the rows.
- `backend/app/tasks/fred_ingest.py` (changed): **the skip** (a series whose state row has the current
  `rule_version` is not fetched; logged `fred_history_skipped`; `ingestion_runs` gets no row for a skip), the order
  (smallest vintage count first), and the task layout under the 30-minute question below.
- Tests: DB-backed (skipped without `DATABASE_URL`, run in the container): idempotent re-run writes 0; the skip
  fetches nothing for a captured series and everything for an incomplete one; a rule-version bump re-captures; a
  failing rule writes nothing and leaves no state row; prefix refusal; revision numbers; `available_at` of a revision
  is the vintage date's end of day in New York.
- **Real run on the dev database, timed per series and recorded here**, before Commit C. That run is the measurement
  the 30-minute question needs.

*Commit C, the poll.*
- `backend/app/ingest/fred_feed.py`: `poll_body`: per series, window `[captured_through, today]`, `output_type=3`
  with `no_vintages_is_empty=True` (a quiet day is a success with 0 rows), the same chain builder and the same rules
  applied to the periods that changed (`output_type=4` over the same window witnesses a new period's first print);
  appends revisions; advances `captured_through`. A series with no state row is **refused** (poll before backfill is
  an error, not a silent first print).
- `backend/app/tasks/fred_ingest.py` + `backend/app/celery_app.py`: `ingest.fred_poll` and its Beat entry (08:00
  America/New_York, §6.4); one task, short windows, minutes. A gap after a sleeping laptop is handled by the same
  windowed fetch.
- `docs/HEALTH.md`, `CLAUDE.md`, this log, `.env.example` (window and timeout settings). **Not in C:** part C's
  heartbeat/sweep and the stub-FRED smoke (E) stay separate steps, as before. Poll freshness thresholds per series
  (decision 5) belong with them and are named here so that they are not forgotten.

**How the 90 minutes meets the 30-minute task limit. UNRESOLVED; I need a decision, or a measurement first.**
`task_time_limit` is `INGEST_TASK_MAX_SECONDS`, default 1800, a **hard kill** (`celery_app.py`). Its own comment says
the number is a guess that "the FRED backfill ... could approach". It is now approached:
- *One task for all 17 series cannot work.* About 90 minutes of FRED time in total at 0.16 s per vintage date, plus
  one rate-budget slot (1 s) per window. Killed at 30 minutes, it leaves `task_runs`, `ingestion_runs` and
  `backfill_runs` rows `running` (the sweep is part C, unbuilt; `backfill_runs` is outside it by decision), and
  nothing says so.
- *Per series, most fit, with less margin than they look.* Estimated from 34,244 vintage dates: DGS10, DGS2 and DFII10
  (about 5,150 each) take about 15 minutes; T10YIE, T10Y2Y and VIXCLS (3,160 to 3,970) 9 to 11; SOFR about 5; the
  other ten under 4 each. **The largest is half the limit, on a rate measured at two points on one series at one
  time of day.** If FRED is twice as slow, DGS10 is killed at 30 minutes, *every time*, and because a series is
  all-or-nothing it can never complete. The skip does not help that case: it only skips the finished.
- *The limit is not free to raise.* The ingest canary's staleness threshold is built from it
  (`docs/HEALTH.md`: `INGEST_TASK_MAX_SECONDS` + 3 canary intervals), so a per-task limit above the global one
  invalidates the threshold's assumption, and raising the global one makes a wedged ingest worker take longer to show.
  Part C's heartbeat removes that dependence (the threshold reverts to 3 intervals) and is not built.

Options:
1. **(Proposed default) One Celery task per series, queued smallest first, the global limit unchanged.** The
   backfill task only enqueues; each series is its own task with its own `task_runs` row, so a kill costs one series
   and says which. With two ingest slots the wall time is about 45 minutes. A `soft_time_limit` of the limit minus
   60 s on these tasks lets the run record `failed` with a reason instead of being killed silently. The skip makes
   re-enqueueing the whole set safe. **This does not remove the 2x risk**, it makes it visible and per-series.
2. **A per-task limit for these tasks (for example 2 hours), after part C's heartbeat lands.** Fixes the 2x risk;
   needs part C first, and a decision that a wedged ingest worker may take that long to show until then.
3. **Do the real run in a scratch container with no limit** (it is a one-off, by hand, `celery call` not Beat).
   Zero code, and it is a one-time exception to a guard that exists for a reason.

My recommendation is 1, with the real run's per-series timings deciding whether 2 is needed before the poll goes to
Beat. If any series takes more than about 20 minutes, I stop and bring it to you with the numbers.

**Not covered by this plan:** mid-series resume; the sweep; the bar tables (slice 6); `IDEA-034`/`035` vocabulary.

### M2 slice 5, step 3: the 30-minute question decided: Option 3, as a first-class entry point (Kyle, 2026-11-13)

**Decision.** The history backfill is not a Celery task. It is `python -m app.backfill`, an ordinary entry point of the
backend image, run by hand in the `worker` service's container (`docker compose run --rm` or `exec`; the precedent is
`python -m app.seed` in the `migrate` service). It calls **the same `run_feed` per series**, so `ingestion_runs`,
`providers_health`, the rate budget (the same Redis spacing limiter), the retries, the credential scrubbing and the
provenance chain (`macro_metrics.ingestion_run_id`) behave exactly as under Celery. It is **not a scratch script**:
it is tested, documented in the runbook and part of the repo.

**Reasoning, on record.** The backfill is one-time plus occasional deliberate re-capture (a `rule_version` bump, a
`force` of one series). **The poll is the only thing that runs forever**, and its windows are short, so it fits the
task limit comfortably. Option 3 therefore **removes** the 90-minute question rather than managing it: the guard
(`task_time_limit` = `INGEST_TASK_MAX_SECONDS`, the hard kill the ingest canary's threshold is built from) stays
exactly as it is, and nothing long-running is ever put under it. The 2x-slower-FRED risk changes character: from "a
series is killed at 30 minutes every time and can never complete" to "the run takes three hours instead of ninety
minutes."

**Consequences for the plan** (the plan's Commit B changes; Commit A is unaffected):
- The Celery task `ingest.fred_backfill` and its `max_retries=0` task are **removed**, not kept beside the entry
  point: a task that cannot fit its limit should not exist to be called by mistake. The one-task-per-series fan-out,
  the soft limit and options 1 and 2 are dropped.
- `app/backfill.py` (new, with `if __name__ == "__main__"`), arguments: none (all series not yet captured at the
  current `rule_version`), `--series ID[,ID]` and `--force`. It writes `backfill_runs` as the task did. It does **not**
  go through `run_recorded` (that wrapper is the Celery task's `task_runs` row and heartbeat thread, and a process
  with no task limit does not need either); `ingestion_runs` rows therefore have a NULL `task_run_id`, which is
  already legal (part C's `task_run_id` column is nullable and the sweep treats NULL as "not linked to a live task").
  **That last point matters and is flagged for Kyle:** once part C's sweep exists, an `ingestion_runs` row with a NULL
  `task_run_id` that is still `running` is failed as `Orphaned` after the sweep interval, *including a healthy
  90-minute backfill's current series*. The entry point must either write its own heartbeat-fresh `task_runs` row or
  the sweep must know about it. Decided before part C, not after; recorded here so it cannot be missed.
- A killed or interrupted `python -m app.backfill` is finished by running it again: the skip bounds the cost to the
  incomplete series.

**Stop condition, unchanged.** The first real run is timed per series and recorded in this log. **Any series over
twenty minutes: stop and tell Kyle with the numbers**, before the poll goes near Beat.

### M2 slice 5, step 3, commit A built: the wide-format parser, the windowed fetch with 504 splitting, the six rules (2026-11-13)

No database, no migration, no Celery change. The current backfill still runs as it did; nothing here is wired into it.

- **`app/ingest/errors.py`:** `GatewayTimeout(Transient)`: a 504, same kind and still retryable.
- **`app/ingest/fred.py`:** `_parse_wide_page` and `FredVintageRow`; `FredClient.revision_history(series_id, window=100)`
  returning a `RevisionHistory` (vintage dates, rows, `splits`, `final_window`); `HISTORY_TIMEOUT` (read 70 s, above the
  gateway's 60 s; the default stays 30 s for every other request). A window that 504s is **halved from the same start,
  and the smaller size kept for the rest of the series**; a single date that still 504s is raised. Every attempt,
  timed-out ones included, takes a rate-budget slot. A "No vintage dates exist" 400 inside a window built from the
  series' own dates is `NoVintageDates` and fatal.
- **`app/ingest/macro.py` (pure):** `HISTORY_WINDOW = 100` (measured), `FRED_RULE_VERSION = 1`, `Revision`,
  `FirstPrintRef`, `Refusal`, `HistoryVerdict`, `check_history` with the six rules. **The counts are separate fields
  and no field adds them:** `no_vintage_excluded` and `gaps_without_trace_skipped` (A), `revised_pre_vintage_excluded`
  (B), `duplicates_skipped`.
- **Fixtures, live and unmodified (`tests/fixtures/fred/`, 2026-11-13):** `ok_revisions_DRCCLACBS` (142 periods, 62
  vintages), `ok_revisions_CSUSHPINSA_one_vintage_with_gaps` (515 rows, 144 of them "."), `error_gateway_timeout_o3_window`
  (a real 504, 60 s). No credential in any (checked).

**Real data corrected the parser (found by running the fixture, not by thinking).** `output_type=3` returns **bare
rows**, `{"date": ...}` with no vintage column, for a period that exists in the window but did not change in it (32 of
the 515 rows of the CSUSHPINSA fixture). The first parser rejected them as malformed. They are normal, carry no
information, and are now parsed as empty rows and ignored by the check. The ADR addendum's sentence "a period that was
never revised is in neither output" was corrected to say so.

**Deviations from the plan, each small:** (1) **`account_for` is not retired yet.** The current `backfill_body` still
calls it, so removing it here would break the working backfill; commit B replaces the body and deletes it in the same
change, so the two accountings never coexist beyond this commit. (2) **No `FRED_O3_WINDOW` / `FRED_READ_TIMEOUT`
settings:** the window is a property of FRED's gateway (a constant with its measurement beside it), and an operator
knob would invite setting it to the cap. (3) Rule 6 is in `check_history` as a pure `stored` argument; reading the
stored chain back from `macro_metrics` is commit B.

**Checks.** Ruff, format and mypy clean. **404 pass, 100 skipped** (DB-gated) across the suite; the 139 FRED/macro tests
all pass. Nine `test_banned_phrases.py` errors are a Windows `PermissionError` on pytest's temp directory on this host
and occur identically with these changes stashed; they were not caused by this commit. **Ran on the host in a throwaway
venv, not the pinned container (Docker Desktop was not running): re-run `ci-checks.sh lint` and `test` when it is.**
**Mutation check, ten mutations, each turned the suite red and was reverted:** each of rules 1, 2, 3, 4 and 6 removed;
rule 5's conflict check and its repeated-value skip removed separately; exclusion B not counted; A and B merged into
one count; bare rows not skipped.

### M2 slice 5, step 3, commit B built: the history store, the skip, and `python -m app.backfill` (2026-11-13)

**Decision recorded (Kyle, 2026-11-13): a manual backfill is a task execution and belongs in `task_runs` like any
other.** The entry point calls `run_recorded` (plain Python, not Celery-bound), so a backfill has a real ledger row
and the sweep's rule works on it unchanged: no exception, no special case, and the NULL-fails-naturally property
(`ingestion_runs.task_run_id` NULL is "not linked to a live task") survives. This supersedes the flag I raised after
commit A (that the entry point would need its own `task_runs` row or a sweep exemption): neither is needed.
**Two things this does not yet give, both part C and both already planned:** `run_recorded` writes its row at start and
at end only, and the 30-second heartbeat thread belongs to part C's change to `run_recorded`, which the entry point
inherits without changing; and `ingestion_runs.task_run_id` (the link from each series' run to this row) is part C's
migration. Until part C lands there is no sweep to apply the rule, so nothing is wrongly failed in the meantime.

- **New:** `app/backfill.py` (`python -m app.backfill [--series A,B] [--force]`; `backfill_all`, `execute`,
  `parse_args`); `alembic/versions/0006_series_history_state.py` and `SeriesHistoryState` in `app/models/macro.py`;
  `vintage_for` in `app/ingest/macro.py` (the inverse of `available_at_for`, tested across both clock-change days).
- **Rewritten:** `app/services/macro_store.py` (`insert_first_prints` is replaced by `commit_history`: it takes the
  per-series advisory lock, reads the stored chains, runs the judge, and only if every rule holds inserts each chain's
  missing tail and upserts the state row, all in one transaction), `app/ingest/fred_feed.py` (`history_body`:
  `output_type=3`, then `output_type=4` as the witness, then the latest values last, then the six rules).
- **Removed:** the Celery task `ingest.fred_backfill` (`app/tasks/fred_ingest.py`, its `celery_app` include),
  `account_for` and `Accounting` and their tests. The name `ingest.fred_backfill` survives only as the `task_runs`
  ledger name.
- **Migration 0006 is `series_history_state`**; part C's `task_run_id` migration is now `0007`. The table is a
  departure from section 8 with a `DECISION` comment in the migration. Its counts are separate columns
  (`no_vintage_excluded`, `gaps_without_trace_skipped`, `revised_pre_vintage_excluded`, `duplicates_skipped`): A is not B.
- **The skip is not resume, and the code says so.** A series is skipped only if its state row has the current
  `FRED_RULE_VERSION`; one that was interrupted is fetched again from its first request (a test pins that the first
  call is `vintagedates`). `--force` needs `--series`: re-capturing everything must be asked for by name.
- **One dropped item from the plan:** "smallest series first" existed to fit the 30-minute limit, which no longer
  applies; series run in configured order.
- **The slow-series warning:** `fred_history_series_over_twenty_minutes` is logged for any series over 20 minutes
  (the stop condition). It does not stop the process; the person watching the run does.

**Tests.** Run on the real compose Postgres (not skipped). The **full suite was 511 passed** (26 `test_banned_phrases`
tests deselected for the host-only Windows `PermissionError` on pytest's temp directory noted at commit A); ruff,
format and mypy clean. One test (the revision-number hole) was added after that run. It passes: the
"stored revisions re-inserted" mutation run below executed `test_fred_backfill.py` and `test_backfill_cli.py` in full,
unmutated in every other respect, and went green. **The full suite was not re-run after that addition**: the throwaway venv
under the scratch directory lost its `Scripts` folder and the host was reported low on memory, so rebuilding it was
left alone. Re-run `bash infra/ci-checks.sh lint` and `test` in the pinned container. New and rewritten: whole
history stored with revision numbers, `available_at` from FRED's vintage date and gaps stored as NULL; a re-run
writes 0 and a new revision is appended alone; the two exclusions stored apart; a failed rule writes nothing, not
even the state row; stored history that disagrees refuses (rule 6) and changes nothing; **the 38,294 old `revision = 0`
rows stay valid** (only revisions are added, `ingested_at` of the old rows untouched); a window that 504s is split and
the stored history is identical to the unsplit one; a stored chain with a hole in its revision numbers is refused;
skip, rule-version bump, `--force`, interrupted-restarts-from-the-first-request, continue-past-a-failed-series, and
the `task_runs` row (succeeded, and failed with `BackfillIncomplete`).
**Mutation check, ten mutations on the store, the skip and the ledger: nine turn the suite red** (refusal not raised;
state row not written; hole check removed; B written into A's column; the skip never skipping; the skip ignoring the
rule version; `--force` ignored; a skipped series not counted done; the `run_recorded` wrapper bypassed). **One stays
green and is an equivalent mutant:** re-inserting the already-stored revisions changes nothing observable, because
`ON CONFLICT DO NOTHING` and the primary key absorb them; the real guards there are the key, the immutability
triggers and rule 6. Not a test gap, and not hidden.

**The first real run on the dev database (started 2026-11-13 07:45 UTC; NOT finished, see below).**
- *Stop condition (any series over 20 minutes):* **not triggered.** Per-series wall time, `python -m app.backfill` against
  the real API with the real Redis budget: **DGS10 590 s (9.8 min), DGS2 435 s, T10Y2Y 269 s**, and the other eight finished
  series 3 to 13 s each (MORTGAGE30US 11.9, BAMLH0A0HYM2 12.3, BAMLC0A0CM 11.1, CPIAUCSL 10.5, UNRATE 13.0, HOUST 11.7,
  CSUSHPINSA 5.3, DRCCLACBS 3.3). **Eleven series, 22 minutes in all, no window split, no `fred_vintage_start_changed`
  warning, no rule refusal.** The largest is under half the 20-minute line.
- *The 90-minute estimate was wrong, and why.* It assumed 0.16 s per vintage date, measured on DGS10. The small series cost
  about 0.015 s per vintage date: the cost follows the **rows a window returns**, not the number of vintage dates, and a
  daily series returns far more rows per window. 34,244 vintage dates in total did not mean 90 minutes. The six series
  still to run (VIXCLS, DTWEXBGS, DFII10, T10YIE, SOFR, IORB) include two daily series of DGS10's size.
- *Cross-check of the two exclusions against the first backfill's single `pre_vintage_excluded` count.* A plus B equals it
  where it was recorded: DGS10 11,320 + 24 = 11,344; CPIAUCSL 0 + 306 = 306; UNRATE 27 + 119 = 146; HOUST 0 + 18 = 18. The
  split is new information the old count hid: UNRATE's 119 and CPIAUCSL's 306 are *revised* pre-vintage periods (B, recoverable),
  DGS10's 11,320 are unrevised (A, not recoverable). `macro_metrics` went from 38,294 to 50,766 rows with the 11 series
  done; the old `revision = 0` rows were extended, not rewritten (DGS10: 5 rows created, 4 of them revisions).
- *What went wrong, and it is operational, not a code bug.* The laptop **slept** during VIXCLS's first request (07:45 UTC
  start; VIXCLS began 08:07; the next event is a `transient` failure at 17:14, 9 hours later): the request hung until
  the machine woke and the connection died, then `run_feed` treated it as an ordinary transient failure and began its
  retry. That is the retry policy working as designed, and it is also a real hazard of a ~45-minute run on a laptop:
  **do not let the machine sleep during a backfill** (and a stale `task_runs.heartbeat_at` will say so once part C's
  heartbeat and sweep exist).
- *The run was then interrupted by the environment.* The harness stopped the `docker compose run` client because the system
  was low on memory. The container (`flowdesk-worker-run-...`) was still up at 17:15 UTC with 0% CPU and no new event after
  the failed attempt, so what it is doing is unknown; **I did not restart it, as instructed for a memory-pressure stop.** State
  in the database at that moment: **11 of 17 series captured** (`series_history_state` rows, rule version 1),
  `backfill_runs` 11 of 17 `running` (current unit VIXCLS), one `ingestion_runs` row (VIXCLS) `running`, one `task_runs`
  row `running`. Those three `running` rows will stay so until the process finishes or is stopped (the sweep is part C).
  Finishing is `python -m app.backfill` again: the skip means the eleven cost nothing. **Waiting on Kyle** to say when
  to start it (memory), and whether to stop the idle container first.
- *My monitor of the run was wrong once:* a `cut` in the pipe buffered the lines, so a watch that should have seen DGS10
  finish said nothing for 30 minutes. Fixed (line-buffered `grep` only); recorded because "no events" is not evidence that
  nothing happened.

#### The first real run, finished (2026-11-13 17:37 UTC). Corrects the paragraph above that said it was interrupted.

The run was **not** dead when the previous paragraph said so: the harness had stopped the `docker compose run` client,
but the container kept working, and it was in its retry backoff (0% CPU) when I looked. It finished on its own. I
misread an idle process as a stopped one; recorded because the earlier paragraph is wrong about it.

- **Outcome: 16 of 17 series captured; `backfill_runs` `failed` 16 of 17; the `task_runs` row `failed`
  (`BackfillIncomplete`); no `ingestion_runs` row left `running`.** `macro_metrics` holds 56,795 rows over 17 metrics. The
  16 captured series hold 34,173 first prints and 18,487 revisions. Exclusions across them, kept apart: A, never revised,
  34,404 (`no_vintage_excluded`) and 0 (`gaps_without_trace_skipped`); B, revised but pre-vintage, 4,708.
- **Stop condition (any series over 20 minutes): never triggered.** Slowest: DGS10 590 s, DFII10 537 s (two fast transient
  failures, then success on a later attempt), T10YIE 480 s, DGS2 435 s, T10Y2Y 269 s, SOFR 183 s; the rest under 20 s
  (DTWEXBGS 9.7, IORB 19.1). The whole run's compute was about 45 minutes; its wall time was 10 hours because the laptop
  slept during VIXCLS.
- **VIXCLS is the one failure, and it is a flaw in my rules, not in FRED or the code path.** Rule 2 refused it and wrote
  nothing (correct behaviour for the rule as written): 32 periods have an `output_type=3` chain and no `output_type=4`
  first print. They are the market-holiday dates the 2026-11-12 addendum called "in no vintage": **FRED added `"."` rows
  for them in one bulk change on the 2014-02-05 vintage** (checked for 2010-11-25 and 2010-12-24 against the whole record),
  so they have a real publication date. `output_type=4` does not report a first print whose value is `"."`. The 2026-11-12
  claim was true only of `output_type=4`. VIXCLS keeps the 4,135 `revision = 0` rows from the first backfill and has no
  `series_history_state` row.
- **Proposed, not made, waiting on Kyle:** accept a chain that starts with `"."` and has no `output_type=4` row as a gap
  first print (revision 0, NULL, dated by its vintage per ADR decision 7), counted apart as
  `gap_first_prints_unwitnessed`; a chain that starts with a number and lacks an `output_type=4` row still refuses. No
  `FRED_RULE_VERSION` bump, because the change only admits more and the 16 captured series already satisfy it. Principle to
  record with it: bump the version when a change makes the rules stricter or changes what is stored, not when it relaxes a
  refusal. A correction to the 2026-11-12 addendum goes in the same change.
- **Logging flaw to fix with it:** `fred_history_series_done` is emitted for a failed series too, so "VIXCLS done 251 s" was
  a refusal. It becomes an event carrying the outcome.
- **Remaining after that:** `python -m app.backfill --series VIXCLS` (the other 16 are skipped by the state rows, which is
  also the test of the skip on real data); the full suite and the container lint/test re-run; commit.

#### The VIXCLS amendment made, the sixteen checked from data, VIXCLS captured, container checks green (2026-11-13)

**Why this exists as a second commit.** It exists *because of* the first. The history backfill (commit 1) was run for real;
its rule 2 refused VIXCLS and wrote nothing, and that refusal is what exposed the unwitnessed gap first prints. **The
refusal was the safety net working, not a defect**: a series with a chain `output_type=4` cannot corroborate was held
back instead of being stored half-understood, and the amendment below was made from what the refusal showed. Commit 1
is the backfill as designed; this commit is what running it taught.

**A caveat about the workaround, not a repo defect.** The throwaway-venv checks used at commits A and B (ruff, format,
mypy, pytest on the host) are **not equivalent to `bash infra/ci-checks.sh`**. The container lints all of `backend/`,
including `alembic/`; the venv checks ran on `app` and `tests` only, which is why five over-long lines in two migration
docstrings survived until the container lint ran. "Clean" in the commit A and B entries above means clean for the venv's
scope. Use the container run as the gate; the venv is only a faster loop.

Kyle approved points 1, 2, 3 and 5 of the amendment; **point 4 (no version bump) was rejected as an argument and
settled from data instead**, as he directed.

- **Logging first.** `fred_history_series_done` fired for failed series too and misled twice. It is gone: a series now
  logs `fred_history_series_captured` or `fred_history_series_failed`, and a test pins that a failed series never emits
  the first (nor the old name).
- **Does the amendment change anything already stored? No, measured.** `gaps_without_trace_skipped` was **0 in all sixteen**
  captured `series_history_state` rows, and a chain that starts with an unwitnessed `"."` would have refused its series, so
  none is among the sixteen. Independently, FRED's latest values for **DGS10, DGS2 and T10Y2Y** (named as having holidays
  "exactly like VIXCLS") against the table: every `"."` inside the record is stored as a NULL period, **229 of 229, 229 of
  229, 138 of 138**; their holidays were reported by `output_type=4`, VIXCLS's were not. So skipping the bump is free
  and `FRED_RULE_VERSION` stays 1. **The principle is corrected rather than the data bent to it:** *bump when a change makes
  the rules stricter or changes what is stored; for a relaxation, first count whether any captured series would store
  differently, and bump if any would.* (`macro.py` comment, 0006's docstring and ADR-0003 F2 all say this now.)
- **Rename.** `gaps_without_trace_skipped` asserted "no trace of a publication exists"; that was false. It is now
  **`gaps_without_o4_first_print_skipped`** (a latest `"."` found in neither output), in the verdict, the logs, the model and
  the table (migration **0007**, a rename that keeps the sixteen rows). Old BUILD-LOG entries keep the old name, as history.
- **Rule 2 amended.** A chain at or after the earliest first print that begins with `"."` and has no `output_type=4` row is a
  **gap first print**: revision 0, NULL, dated by its vintage, held to rule 3, counted apart as
  **`gap_first_prints_without_o4_witness`** (new column, same migration). A chain that begins with a number and lacks an
  `output_type=4` row still refuses; a gap first print before the record is still exclusion B.
- **ADR-0003 corrected, mechanism followed (F2).** The 2026-11-12 claim that VIXCLS's 32 holiday dates "appear in no
  vintage ... no one published them" carries an inline `[Corrected ...]` marker, the Status line names F2, and F2 quotes the
  assumption, says what its evidence covered (`output_type=4` only; the record had noted the inconsistency unexplained),
  gives the measurement, and lists what survives and what is superseded. **Measured:** the 2014-02-05 vintage turned **93**
  periods into `"."` (32 inside VIXCLS's record, 61 before it): `output_type=3` shows all 93, `output_type=4` for the same
  vintage returns one row and none of them. New live fixtures: `ok_revisions_VIXCLS_holiday_gaps_2014-02-05`,
  `ok_first_prints_VIXCLS_2014-02-05`.
- **Sleep warning.** `python -m app.backfill` prints `KEEP THIS MACHINE AWAKE ...` to stderr before anything else and logs
  `fred_history_keep_awake`; a test pins it.
- **VIXCLS captured** (`python -m app.backfill`, nothing else named): the **sixteen were skipped with no request at all**
  (the skip, proven on real data), VIXCLS took **92 s**: 4,169 first prints, 10 revisions, **32 gap first prints**,
  exclusions A 5,257 + 0 and B 192, 44 rows created. The holidays are revision 0, NULL, available at 05:00 UTC on
  2014-02-06 (the end of 2014-02-05 in New York). **`backfill_runs` 17 of 17 `succeeded`; the `task_runs` row `succeeded`.
  `macro_metrics` holds 56,839 rows. The first real backfill is complete, all seventeen series.**
- **Tests.** Mutations on the amendment (gap-first branch removed; number-first also accepted; gap-first accepted before the
  record; unwitnessed count dropped; gap-first exempted from rule 3): the last was GREEN, which exposed a missing test (a gap
  first print whose period is absent from the latest values), added; all five are now red. Local run on the real Postgres:
  522 passed. **In the pinned container, `bash infra/ci-checks.sh lint` passes (ruff, format, mypy, locks, banned phrases)
  and `bash infra/ci-checks.sh test` passes: 549 passed.** (The container lint also covers `alembic/`, which my local check
  had skipped; it found five over-long migration docstring lines, fixed.) The 26 `test_banned_phrases` tests that errored
  only on this Windows host's temp directory pass in the container, so that error was host-only, as said.
- **Still open:** the poll (commit C); part C (heartbeat thread in `run_recorded`, `ingestion_runs.task_run_id` as
  migration **0008**, the sweep); nothing is committed.

### M2 slice 5, step 3, part C built: heartbeat thread, `task_run_id` (0008), and the sweep (2026-11-13)

Built to the design Kyle decided on 2026-11-11/12 (step 3 plan, part C), after the two commits of the history backfill.
The design's open item (a manual backfill needs a ledger row) is closed by Kyle's decision of today: **the entry point
goes through `run_recorded`, so a manual backfill is a task execution with a real `task_runs` row, a live heartbeat and
the sweep's rule applied to it unchanged, with no exception.** Nothing is committed.

- **New:** `app/tasks/liveness.py` (the one definition of alive: interval 30 s, fresh 120 s, `stale_cutoff`, `is_fresh`),
  `app/tasks/sweep.py` (+ task `ops.sweep`, `ops` queue, every 120 s), migration `0008_ingestion_runs_task_run_id`,
  `NotRecorded`, `tests/{__init__,conftest,recorded}.py`, `test_liveness.py`, `test_task_heartbeat.py`, `test_sweep.py`.
- **`run_recorded`** (`app/tasks/runs.py`, rewritten whole, it is small): publishes its row id in a `ContextVar`; runs a
  daemon heartbeat thread (own event loop, own `NullPool` connection from `engine.url`) torn down by one `finally` on every
  exit path; every final write is `WHERE id = :id AND status = 'running'`, and a zero-row match (swept) appends a note
  instead of changing the verdict. **`run_feed`** reads the context variable, raises `NotRecorded` before writing
  anything if it is unset, writes `task_run_id`, and has the same conditional final writes and note.
- **Health:** `checks.ingest_worker` gains `busy` (alive, not degraded); its threshold reverts from `INGEST_TASK_MAX_SECONDS`
  plus three intervals to **three intervals**, so a wedged ingest worker shows in minutes, not half an hour. The step 0
  "KNOWN GAP" in HEALTH.md is gone. `HEALTH.md` has a new "The sweep" section with both exclusions and their reasons.
- **The fake provider's task now goes through `run_recorded`** (it did not before), so it has a ledger row and counts for `busy`.

**Decisions made while building, for Kyle to confirm or reverse:**
1. **The sweep does not touch `ops.backup` and `ops.backup_copy` (`UNSWEPT_TASKS`). Found while building; not in the design.**
   The backup container writes those rows with psql, not through `run_recorded`, so nothing beats their heartbeat. A generic
   "running and stale" rule would fail a healthy dump or SFTP copy longer than 120 s as `Orphaned`, and the script's own
   unconditional final `UPDATE` would then overwrite the verdict. A reasoned exclusion like `backfill_runs`, in the sweep's
   docstring, in HEALTH.md, pinned by a test. The alternative (make the shell scripts heartbeat) is a larger change to code that
   is working. **Two writers of `task_runs`, on two protocols.** The backup scripts' final write (`task_finish` in `infra/backup/lib.sh`) is an unconditional `UPDATE ... WHERE id = :id`; `run_recorded`'s is `WHERE id = :id AND status = 'running'`, so that a swept row keeps the sweep's verdict. If the backups ever join the sweep, that write becomes conditional **in the same change**, or the sweep's verdict is overwritten by the next `task_finish`.
2. **`busy` counts only tasks that run in the ingest worker (`INGEST_WORKER_TASKS`), not the manual backfill.** The backfill is
   a separate process; its beats say nothing about the ingest worker, and counting them would let a wedged ingest worker read
   `busy` for the length of a backfill. A test pins that the backfill is in neither set.
3. **A feed that finishes after the sweep still updates `providers_health`** (the source answered); the run row keeps the
   sweep's `failed` with the note. The design said the sweep's verdict stands for the run row and was silent on this table.
4. **Test infrastructure:** `run_feed` refusing to run unrecorded broke every test that called it directly, so there is a
   `tests/recorded.py` stand-in and a shared `scratch_url` in `tests/conftest.py`; `tests/__init__.py` makes `tests` a package
   (mypy rejected the cross-test import otherwise, and plain `pytest` would not find it without `python -m`).
5. **`ingestion_runs` has a column section 8 lacks** (`task_run_id`), annotated in `test_ops_tables.py` like 0004's.

**Verification.** In the pinned container: `ci-checks.sh lint` passes and `ci-checks.sh test` passes, **586 tests**. 17 mutations
across the sweep (boundary, the backup exclusion, ingestion rows never swept, "live" meaning any row, `backfill_runs` swept), `run_recorded`
(unconditional success write, thread never stopped, a beat that ignores a swept row, context variable not published, late
note dropped), `run_feed` (guard removed, link not written, unconditional write), health (busy asked when ok, ops worker
gets busy, probe's freshness filter removed) and `is_fresh` (`>=` to `>`): **all red**; one (`backfill_runs` swept) was first red
for the wrong reason (a `NameError`) and was redone and is caught by its own test. **Smokes on the real stack, all pass:**
`smoke-m2-slice1.sh` (two edits: it ran `truncate task_runs`, which a foreign key now refuses, so it is a `delete`), `smoke-m2-slice4.sh`
(the fake provider, now through `run_recorded`), and `smoke-m2-slice5-step0.sh`, whose saturation scenario now asserts the part C
mechanism: the ingest canary starved to 16 s (past the 9 s threshold), `checks.ingest_worker` read **`busy`**, readiness stayed `ok`.
**The real Beat-scheduled sweep, observed:** a dead task and its orphaned ingestion run planted in the dev database were both
failed (`Orphaned`) in about 110 s, the sweep recorded its own `task_runs` row, and `/health/ready` was `ok` at migration 0008.

**Not done, on purpose:** a smoke that kills the ingest worker mid-task and waits for the sweep (the freshness window is a code
constant, so it would take 4+ minutes; the unit tests and the planted-row run cover the rule, and the step 0 smoke covers the
wedged-worker states); a check that watches the sweep itself (it is visible as `ops.sweep` rows, nothing reads them); the poll
(commit C of the history work, still unbuilt); `backfill_runs` resume (slice 10).

**One consequence worth knowing.** A laptop that sleeps through a backfill, as on 2026-11-13, now behaves as designed: when it wakes,
the sweep may fail the backfill's task and its current series' ingestion run as `Orphaned` before the next beat lands; the backfill
then carries on, its late result is appended as a note, and the series' rows are written all the same. The row says what happened.

#### Part C follow-up (2026-11-13): decisions approved, the kill-and-sweep smoke, and the monitoring gap logged

- **All three decisions above approved** by Kyle (the backup exclusion, `busy` counting only the ingest worker's own tasks,
  `providers_health` on a late completion). Decision 1 now also records the two-writers fact.
- **`infra/smoke-m2-slice5-step3-sweep.sh`: a real death leaves a sweepable row.** The unit tests and the planted-row run test
  the SQL; only a hard kill tests that a process which dies mid-task leaves what the sweep looks for. It `SIGKILL`s the ingest
  worker mid-task (a graceful `SIGTERM` would not do: Celery's warm shutdown lets the task finish, and `run_recorded`'s
  `finally` then writes a status, so there would be nothing to sweep). It takes about five minutes by construction (a beat is fresh
  for 120 s and Beat sweeps every 120 s); making the window an environment variable to shorten it would make it tunable in
  production for the sake of a test. **Passed on the real stack (2026-11-13):** the task's heartbeat was seen to advance (29 s past its start, so the thread is live in
  the real process); after the `SIGKILL` both the `task_runs` row and its linked `ingestion_runs` row stayed `running`; readiness
  read `busy` while the dead worker's last beat was fresh and `stale` and degraded **119 s after the kill**; Beat's sweep failed both
  rows as `Orphaned` **199 s after the kill, when the last beat was 199 s old** (the freshness window is 120 s: a live task is never
  swept, and a dead one is found within 120 to 240 s); the rows stayed swept when the worker came back, the sweep had its own
  succeeded `ops.sweep` row, and readiness recovered to `ok`. The documented cost showed too: a worker killed mid-task reads `busy`,
  not `stale`, until its last beat goes stale.
- **Sweep monitoring: a gap, logged and deliberately not built (Kyle, 2026-11-13).** Nothing watches `ops.sweep` itself. The
  sweep shares the `ops` queue and the ops worker with `ops.canary`, so the death of the ops worker already degrades
  `/health/ready` through `checks.worker`. What stays uncovered is narrow: **the sweep task failing (or being skipped) while the
  canary keeps succeeding**, which leaves orphaned `running` rows unswept without any state changing. Revisit if that case is ever
  seen, or when a second task joins the ops queue; the check would be "the newest `ops.sweep` success is within a few sweep
  intervals", on the same pattern as `checks.worker`.

### M2 slice 5, step 3: the daily FRED poll built (2026-11-13)

After the three commits (the history backfill, the VIXCLS amendment, part C). **Not committed.**

- **What it is.** `ingest.fred_poll` (`app/tasks/fred_ingest.py`), a Celery task on the ingest queue, Beat `crontab(08:00)`
  America/New_York (the app timezone), expires after six hours. Every series in `settings.FRED_SERIES`, one after another, each
  through `run_feed` (its own `ingestion_runs` and `providers_health` row), inside one `run_recorded` task; a failed series does not
  stop the others and the task raises `PollIncomplete` naming them.
- **How a series is polled** (`poll_body`, `app/ingest/fred_feed.py`). It reads `series_history_state.captured_through`, asks FRED
  only for the vintages from that date **inclusive** (`FredClient.revisions_since`: the same windows, 504 splitting and 70 s timeout as
  the backfill), takes the first prints of that window from `output_type=4` as the witness for new periods and the latest values
  from `output_type=1`, **merges the new columns onto the stored chains and runs the same six rules (`check_history`) over the merged
  history**, and `commit_history` appends only the tail that is new. So the poll cannot drift from the backfill's rules, and a quiet
  day writes 0. **Every revision is dated by FRED's vintage, never by the poll** (ADR-0003 addendum, F1); a test polls "in 2031" and
  stores the same `available_at`.
- **It refuses** a series with no captured history or one captured under older rules (`NoBaseline`, before it even asks FRED):
  polling an empty series would write its whole history with `available_at` set to today, which destroys point-in-time history.
  The fix is `python -m app.backfill`, never to poll harder.
- **Rule 3 is the poll's daily consistency check:** after the merge every chain must end at FRED's latest value. A revision published
  between the poll's own reads makes it refuse; the next poll sees both. A known race, kept because the alternative is to store a chain
  that stops short.

**Decisions made while building, for Kyle to confirm or reverse:**
1. **`since` is inclusive, so the 400 "No vintage dates exist" never arises in the poll, and `no_vintages_is_empty` goes unused by it.** The
   windows are built from `series/vintagedates`, and the last captured vintage is itself in the window, so a quiet day is "no vintage
   after `captured_through`", which merges to zero new rows. Inclusive on purpose: a vintage is a DATE, so if FRED changes a value again on
   the date we already captured, the stored column and the fetched one disagree and rules 5 and 6 refuse (a test pins exactly that);
   exclusive would have missed it. The context-dependent 400 stays built and tested (the capability Kyle asked for); the poll's design
   simply never sends a window without vintages, so for it a 400 would mean the record moved and is fatal.
2. **The poll leaves the exclusion counts in `series_history_state` alone** (`commit_history(exclusion_counts=False)`): its verdict sees
   pre-vintage and gap periods only where its window touches them, so overwriting the A, B and duplicates counts would replace a full
   capture's numbers with a partial view. The totals (`first_prints`, `revisions`) are over the merged history and are refreshed.
3. **FRED feed thresholds: 72 h = three missed daily polls (`FRED_POLL_STALE_AFTER`).** Until now the FRED feeds had none and read as
   unjudged. This is poll health, not data freshness (HEALTH.md says so); ADR-0003 decision 5's per-series cadence is about the data and
   belongs to step 4's point-in-time read. A missing `FRED_API_KEY` makes the task raise `NotConfigured` rather than silently do nothing.

**Verification.** 15 poll tests on a real Postgres (quiet day writes 0 and leaves the state alone; a revision is dated by FRED; a new period is a
witnessed first print; a gap first print the `output_type=4` omits; a revised pre-vintage period is excluded, not an error; no baseline; older
rules; a same-date change is refused as rules 5 and 6; a chain not ending at the latest value is refused as rule 3; catching up through 258 vintages
with 504 splitting; exclusion counts untouched; one series never touches another's state row; `poll_all` continues past a failure; each run is linked
to its task; the poll's own clock cannot move a date) plus Beat's schedule, the route, the feed thresholds, `revisions_since`, and the merge helper.
**Mutation: 13 mutants, all red**; one (`UPDATE` without its `WHERE series_id`) was first green because every test had a single state row, which
would have advanced all seventeen in production, so a two-series test was added. **Run for real against the real API on the dev database:** the
poll succeeded for all 17 series in about 70 s (about 4 s each), wrote **13 rows** (observations FRED published since the captures that day), and a
**second poll wrote 0**. What it wrote is worth reading: DGS10's 2026-11-11 (Veterans Day) is a stored NULL, published as `"."` on 2026-11-13; IORB's
three periods dated 11-14 to 11-16 were published on 11-13 (`available_at < effective_at`, legitimate by the migration's own note); every
`available_at` is the end of the publication day in New York, which for today's rows is hours AFTER we polled (the documented always-late bias).
`/health/providers` now judges the FRED feeds `fresh`.

**Not done.** Beat has not yet fired the schedule: the poll was started by hand (`celery call`), and the first scheduled run is 08:00 America/New_York
tomorrow if the stack is up (the entry and its route are pinned by tests, not observed firing). No smoke script with a stub FRED (the plan's part E);
the real-API run above stands in for it today. Step 4 (the point-in-time read) is next.

#### The poll: follow-ups approved (2026-11-13), the invariant, the column semantics, and a general lesson

Kyle approved all three decisions and asked for four things, done before the poll's commit:
- **The invariant that makes the 400 unreachable is recorded where someone tempted to optimise will read it:** `FredClient.revisions_since`
  and `poll_body` (docstrings), HEALTH.md (beside the 400 row), and the ADR (a "Decision 4 as built" note). It is also **executable**: the
  shared fake FRED now answers a vintage-less window with the real 400 (measured 2026-11-12), so a poll that skipped the vintage-date read gets
  it in a test, and a second test shows the 400 directly. Mutation: replacing the read with a direct request turns the test red.
- **`series_history_state` now says, on its own columns, that it carries two vintages of truth** (migration **0009**, `COMMENT ON TABLE` and on
  every column, visible in `\d+` and any SQL client; the model docstring says the same). `captured_through`, `completed_at`, `ingestion_run_id`,
  `first_prints` and `revisions` are CURRENT (the poll advances them); the five exclusion and duplicate counts are AS OF THE LAST FULL CAPTURE and
  the poll never updates them, so `captured_through` can be a week newer than the counts beside it. Three tests: every column has a comment (so a
  column added later must say which vintage it belongs to), the frozen ones say "NOT CURRENT", and the two sets match the code that decides.
- **The general lesson, written up as CLAUDE.md rule 9 ("test keyed code with at least two keys"):** the poll's `UPDATE series_history_state` had no
  `WHERE series_id`, it survived a green suite because every fixture had a single series, and in production it would have advanced all seventeen
  rows. That is not a FRED trap. **Applying it found the same hole elsewhere:** dropping the `WHERE provider, feed` from either `providers_health`
  update in `run_feed` left every test green (a failure in one feed would have stamped `last_error` on every feed). `test_one_feeds_outcome_never_touches_
  another_feeds_health_row` now covers both paths, and both mutants are red. The other keyed writes are by primary key, which is unique.
- **A bonus from the models-match-migrations check:** it compares column comments, so it failed until the model carried the same words as
  migration 0009. The model's comments are now generated from the migration's literals, and from here on `alembic check` fails if the
  semantics on the database and in the model ever differ. The container gate (`lint` clean, `test` 614 passed) was green only after that.

### M2 slice 5, step 4 plan: the point-in-time read (2026-11-14). PLAN, NOT BUILT; waiting on Kyle

The slice's step list (2026-11-11) says: "4 point-in-time read in `services/`, tested against the GDPC1 oracle (23,526.085 on 2025-05-01, one
2025 quarter then) · 5 per-series data age · 6 smoke, HEALTH.md, `.env.example`." Steps 0 to 3 are done and committed. This is step 4 only.

**What it is.** The one place that answers "what did we know about metric M, about period P, at instant T": a row-**existence** filter on `available_at`
(ADR-0003 decision 2), not a value filter. It is the primitive that live and replay will both read through (ADR-0004), so it takes `as_of` as an
argument and reads no clock. It lives in `services/` because it touches the database; `signals/` stays pure.

**Evidence the data is ready, found while planning (real data, dev database).** CPIAUCSL 2025-01-01 is stored as revision 0 = **319.086**, available
2025-02-13 05:00 UTC, and revision 1 = **318.961**, available 2026-02-14 05:00 UTC. M0 spike 3b recorded first print 319.086 and current 318.961 for that
period, independently, through `output_type=4`. The backfill's `output_type=3` chain reproduces both, and dates the revision to FRED's vintage
(2026-02-13, CPI's annual seasonal-factor revision) where the old design would have dated it by whichever poll saw it first.

**Proposed interface** (`app/services/macro_read.py`; frozen dataclasses; `as_of` must be timezone-aware, a naive one raises):
- `value_as_of(engine, metric, period, as_of)` -> `Observation` or `Missing(reason)`.
- `series_as_of(engine, metric, as_of, *, start=None, end=None)` -> `Snapshot(observations, coverage)`: for each period the **latest revision with
  `available_at <= as_of`** (`DISTINCT ON (effective_at) ... ORDER BY effective_at, revision DESC`), periods with no such row absent.
- `latest_as_of(engine, metric, as_of)` -> the newest period known at `as_of`. ADR-0003 decision 6 (a signal at the open resolves to the prior
  session's value) needs no extra code: `available_at` is already the end of the publication day in New York, so 09:30 on day D cannot see D's print.
- `revisions_of(engine, metric, period, as_of=None)` -> the chain as it stood, for diagnosis and for M5 ("what was believed when").
- **Boundary:** `available_at <= as_of`, inclusive; a test pins the exact instant and one microsecond either side.
- **A stored NULL is a published gap** (decision 7), returned as `Observation(value=None)`, never as `Missing`, and never forward-filled.
- **`Missing` carries a reason, not a bare absence** (value objects, not exceptions): `NOT_PUBLISHED_AS_OF` (no row at or before `as_of`);
  `PREDATES_VINTAGE_RECORD` (the period is earlier than the series' `first_covered_period`: a value exists in FRED's latest values but no publication
  date does, exclusion A/B); `BEFORE_VINTAGE_RECORD` (`as_of` is earlier than the series' `first_vintage`: no replay of that day is possible);
  `UNKNOWN_METRIC`. `Coverage` carries `first_vintage` and `first_covered_period` from `settings.FRED_SERIES`, so a caller sees the boundary and
  "no value exists" is never confused with "a value exists but predates the vintage record" (the ADR-0003 addendum's own requirement of this step).
- **No new index** (migration 0005 said: add `(metric, available_at)` when a measured query needs it). The acceptance check measures the largest series
  (DGS10, about 5,600 rows) and the plan changes only if it is slow.

**Tests.**
1. `tests/test_macro_read.py` (scratch DB, synthetic chains): the exact boundary; **existence, not value** (a period first printed after `as_of` is absent,
   one revised after `as_of` shows its earlier revision); a published gap versus a missing period; each `Missing` reason; ordering and `start`/`end`;
   decision 6 (a daily series read at the next open); a naive `as_of` raises; and **two metrics with different chains, asserting one read never returns
   the other's rows** (CLAUDE.md rule 9, checked by deleting the `WHERE metric`).
2. A **recorded-real-data oracle** (`tests/fixtures/fred/ok_revisions_DRCCLACBS.json`, 142 periods and 62 vintages, live data): seed it through the
   real `check_history` and `commit_history`, then for every vintage date (and one instant before it) compare `series_as_of` with an **independent
   pure-Python resolution computed straight from the fixture's columns**. That tests the read against data it did not produce.
3. `tests/test_macro_oracle_live.py`: the M0 spike 3b numbers for CPIAUCSL, PAYEMS excluded (not stored), against the **real stored data**: as of
   2025-02-14 the 2025-01-01 CPI is 319.086; as of 2026-02-13 still 319.086; from 2026-02-14 05:00 UTC it is 318.961. It reads the main database
   read-only and **skips when the series is not captured** (the container's fresh database), so it runs in a development stack after any rule change.
4. Mutations as before: the comparison `<=` to `<`; revision order; the `metric` filter; `Missing` reasons swapped.

**Files.** New: `app/services/macro_read.py`, `tests/test_macro_read.py`, `tests/test_macro_oracle.py` (the recorded-fixture oracle),
`tests/test_macro_oracle_live.py`. Changed: `app/settings.py` (a small `fred_series(metric)` lookup), `docs/BUILD-LOG.md`, `CLAUDE.md`. **No migration, no
route, no change to the writers.**

**Decisions I need from Kyle.**
1. **The oracle.** GDPC1 is **not** one of the 17 stored series (it was the M0 spike's test series, not in section 6.4's list), so the original
   "GDPC1 oracle" cannot be run against stored data. I propose CPIAUCSL (above: independent M0 values, already reproduced by the real data) plus the
   recorded DRCCLACBS fixture. The alternative is adding GDPC1 as an 18th series (a config row, two measured boundary dates, one backfill of a few
   minutes), which is outside the spec's list and the feature freeze's spirit for the sake of one test. **Recommend CPIAUCSL.**
2. **The live oracle as a skip-unless-captured test against the main database** (read-only; runs only in a development stack), rather than a one-off
   recorded check. It costs a test that depends on a developer's data being present. **Recommend yes**, because it re-validates the stored data after
   any rule change, which the container cannot.
3. **No HTTP route in step 4.** Every number shown must exist in Postgres first, and the read is the primitive for it, but a route would need the
   section 9 envelope (`{data, as_of, stale}`, which the health endpoints deliberately do not use, SPEC-DEFECTS) and the public-profile route invariant
   (IDEA-019). Service-level only until a consumer needs it. **Recommend yes.**
4. **`Missing` as a value, `as_of` inclusive and timezone-aware.** Confirm.

**After step 4, unchanged:** 5 per-series data age on `/health/data` from `max(available_at)`, thresholds from each series' own observed
`available_at - effective_at` lag as generous multiples (the 2026-11-11 decision); 6 smoke, `HEALTH.md`, `.env.example`. Not step 4: ADR-0004's snapshots and
watermarks (M3), signals, bars (slice 6).

### M2 slice 5, step 4 built: the point-in-time read (2026-11-14)

Decisions taken by Kyle on the plan: **(1) both oracles**: CPIAUCSL as the live oracle, and GDPC1 captured once as a recorded fixture so that ADR-0003's
stated assertion runs (GDPC1 is **not** added to the ingest list: a production scope change for a test is not worth it, but an ADR assertion nothing
verifies is the drift this project keeps finding); **(2) the live oracle as a skip-unless-captured test, with the skip made loud**; **(3) no HTTP route**; **(4)
`Missing` as a value, `as_of` inclusive and timezone-aware**, with the absence reasons specified up front. Not committed.

- **New:** `app/services/macro_read.py` (`series_as_of`, `value_as_of`, `latest_as_of`, `revisions_of`; frozen `Observation`, `Missing`, `Coverage`, `Snapshot`;
  `Reason`), `tests/{seedfred,liveskips,test_liveskips,test_macro_read,test_macro_oracle,test_macro_oracle_live}.py`, four recorded GDPC1 fixtures
  (`tests/fixtures/fred/ok_{vintagedates,revisions,first_prints,latest}_GDPC1.json`, about 200 KB, captured 2026-11-14). **Changed:** `tests/conftest.py` (the
  banner hook). No migration, no route, no writer changed.
- **The five kinds of no answer** (the module docstring is the specification; precedence is the order): `UNKNOWN_METRIC` (nothing configured or stored);
  `BEFORE_VINTAGE_RECORD` (T is before the series' first vintage, so no replay of that instant is possible for any period); `PREDATES_VINTAGE_RECORD` (the period is
  earlier than `first_covered_period`: FRED's latest values hold a number but no publication date exists, exclusion A or B); `NOT_PUBLISHED_AS_OF` (a revision of
  the period exists, none at or before T); `UNKNOWN_PERIOD` (no revision of that date exists at any time: not an observation date, or beyond what we hold).
  `first_covered_period` is what keeps the second-to-last two distinct; a test shows the same question collapsing to `UNKNOWN_PERIOD` without the bounds, and
  another shows all three on real GDPC1 data. A stored NULL is a published gap and is an `Observation`, never a `Missing`.
- **ADR-0003's assertion, run.** On the recorded GDPC1: 23,526.085 as of 2025-05-01 (one 2025 quarter), 23,548.210 as of 2026-07-31 (+0.094%, four quarters). **The
  assertion has to be pinned to the spike's date, not to "today":** the fixture shows Q1-2025 now reads **23,650.213**, revised by BEA's 2026-09-30 annual
  update. The six rules also accept GDPC1's whole real history (a series the pipeline had never processed).
- **The read against an independent resolution.** For every vintage date of two real series (DRCCLACBS 62, GDPC1 420; the instant itself and one microsecond before)
  `series_as_of` equals a pure-Python resolution computed straight from the fixture's columns, which uses neither the database nor the read module. No instant
  disagrees.
- **The live oracle found nothing wrong and one thing worth recording.** Against the real stored data it reproduces all twelve of M0's CPIAUCSL points (first
  print at its publication, the value then current at the spike's run time), the stored revision dated 2026-02-13 (CPI's annual seasonal revision, FRED's own date),
  **and the one period M0 recorded as `"."`: October 2025 CPI, never collected during the US government shutdown, stored as a published NULL.** Two independent
  paths (`output_type=4` in M0, `output_type=3` here) agree on every point.
- **The loud skip, and a gate it would have broken.** The live oracle needs captured data, so on a fresh database it skips permanently, which is an
  absent test unless it says so. Its reason carries a marker and `tests/conftest.py` prints a banner from `pytest_terminal_summary` listing every skipped
  live-data check **whatever the verbosity** (CI passes no `-rs`); the banner is a pure function with its own tests. **Then I found what I had not checked:
  `ci-checks.sh test` runs against the development stack's own Postgres, so on this machine the live oracle RAN in the container and passed; and GitHub's runner,
  which runs the same script against a fresh database, would have skipped it, and the script's gate (`grep skipped="0"`) would have turned CI permanently
  red** (or invited someone to weaken the gate). The docstring I had written, "not run by the container", was wrong. The gate is now
  `python -m tools.junit_skips`: **any skip fails the run, except a skip whose reason carries the live-data marker, which is allowed and PRINTED again**, so it is
  loud twice (pytest's banner, then the gate). Tested (a live skip passes and prints; a `DATABASE_URL not set` skip still fails; one bad skip among allowed ones
  fails), and **verified in the pinned image against an empty database (what GitHub has): 3 skipped, the banner printed, the gate printed each one, exit 0**.
- **Performance, measured 2026-11-14 on the real DGS10: 5,583 stored rows (5,577 periods), 7 timed runs after a warm-up, median / max:**
  `series_as_of` over the **whole series, 5,577 rows returned: 54 ms / 71 ms** (mostly transfer); `series_as_of` over **one year, 224 rows: 4.7 ms / 5.2 ms**;
  `value_as_of`, **1 row: 2.7 ms / 3.4 ms**; `latest_as_of`, **1 row: 2.7 ms / 3.0 ms**. Migration 0005's "add `(metric, available_at)` when a measured query needs it" is
  not triggered **by this load**. **That is a conclusion about about 5,600 rows of daily macro per series, the smallest load `macro_read` will ever carry, and not
  about bars.** Slice 6 (prices: thousands of symbols, intraday, years deep) **must re-measure with its own row counts; it must not inherit "no index needed"**. The
  same warning is in `macro_read`'s module docstring, where its author will see it.
- **Mutation, 13 mutants on the read, all red**, after a correction: two stayed green at first (dropping `WHERE metric` from `value_as_of` and `latest_as_of`),
  because my two-metric test gave both metrics chains of the same shape and the right answer arrived by luck of ordering. **The other key's data must be able
  to WIN the ordering** (a higher revision of the same period, a newer period); that refinement is in CLAUDE.md rule 9.
- **Verification:** in the pinned container `ci-checks.sh lint` passes and `ci-checks.sh test` passes, **650 tests**, with the live oracle running (it reads the dev
  stack's database there); 618 locally before the gate tool and its tests were added. The mutations above and the empty-database run are the other evidence.

**Next, unchanged:** step 5, per-series data age on `/health/data` from `max(available_at)`, thresholds from each series' own observed `available_at - effective_at` lag as
generous multiples; step 6, smoke, `HEALTH.md`, `.env.example`.

### M2 slice 5, step 5 built: per-series data age on `/health/data` (2026-11-14)

The home the readiness rule points to: a stale series is visible without degrading `/health/ready`. Not committed.

- **One deviation from the recorded plan, decided by the data.** The 2026-11-11 plan said to size thresholds from each series' **lag** (`available_at - effective_at`). "Has a new
  period stopped arriving?" is a question about the **gap between publications**, and the two differ widely on the real data (measured, five years of first prints):
  DRCCLACBS publishes about every **91** days but its lag is **143**; HOUST about every 30 with a lag of 48; MORTGAGE30US weekly with a lag of 1; IORB's lag is zero or negative.
  Sized from lag, the quarterly series would have taken over a year to read stale. So: **threshold = 3 x p95 of the gaps between consecutive publication days, rounded up
  to whole days (floor 2)**; lag stays on the response as information. **p95, not the maximum**, so that the 2025 shutdown (CPI's longest gap 55 days against a median of 29,
  HOUST's 114 against 30) does not set the threshold for five years. Result: daily series **9 days**, weekly **21 to 24**, monthly **105 to 109**, DRCCLACBS **286**.
- **First prints only.** Age is `now - max(available_at)` over `revision = 0`: a revision proves the source is alive, not that new periods arrive, and DRCCLACBS revises almost
  weekly. A test with a revision published long after the first print pins it.
- **Thresholds are config, measured once** (`settings.FRED_DATA_STALE_AFTER`, dated 2026-11-14), like `FRED_SERIES`' boundaries, not computed per request. `python -m app.measure_cadence`
  (read-only) prints gaps, the rule's suggestion and the configured value; **for all 17 series the suggestion equals the configured value**. A live-data test fails loudly in a
  development stack if a threshold leaves 2 to 6 x its measured p95 (skips loudly on a fresh database, allowed by the gate).
- **Four states, and the two non-fresh non-stale ones are deliberate:** `unjudged` (stored, no threshold: never reported fresh) and `no_data` (configured, nothing stored: not captured
  yet, not stale). The age is **clamped at zero** because `available_at` is tonight's midnight for a value published today.
- **Changed:** `app/services/health.py` (`assemble_data_age`, `assemble_data` gains `data_age`; the `HealthProbes` protocol gains `macro_age`), `health_probes.py`, `api/health.py`,
  `settings.py`. **New:** `app/ingest/cadence.py` (pure), `app/measure_cadence.py`, `tests/{fakeprobes,test_cadence,test_data_age,test_macro_age_db,test_data_age_live,livedb}.py`.
  `tests/livedb.py` is the shared "is there real captured data" gate (the step 4 live oracle now uses it). No migration. The public profile serves `data_age` unchanged (series ids and
  ages are not secrets); a test pins it.
- **A bug caught on the way, in my own measuring query:** `available_at` is 00:00 New York on the day AFTER publication, so a plain `AT TIME ZONE 'America/New_York'` date is one day late.
  The gaps were unaffected (a constant shift) but the dates would have been wrong; the query subtracts a microsecond first (the inverse of `available_at_for`), and a test pins the
  exact publication dates.
- **Mutation: 17 mutants on the probe, the measuring query, the assembly, the route, the cadence maths and the config; all red.** One was green at first: removing the floor, because my
  floor test landed on exactly 2 days through the ceiling (1.2 rounds up to 2). The floor only bites when 3 x p95 is under 2 days, which real data (whole-day gaps, p95 >= 1) never reaches;
  the test now reaches it directly with a synthetic p95 of 0.2. *(Corrected 2026-11-14: this entry first called the floor "a guard real data never reaches", which invites deleting it. It is forward-looking, for slice 6's sub-daily cadences, and its VALUE, 2 days, is a daily-cadence value that must become unit-aware then; the note is beside `FLOOR` in `app/ingest/cadence.py`.)*
- **Real endpoint, dev stack, 2026-11-14:** all 17 series `fresh`; e.g. DGS10 0.61 days against 9, CPIAUCSL 3.61 against 105 (newest period 2026-10-01, lag 40), DRCCLACBS 80.65 against 286
  (lag 146), IORB's newest period 2026-11-16 (lag -3). **Cost, with its row count:** `macro_age` is one grouped scan, **11.3 ms median (11.6 max) over 56,852 `macro_metrics` rows
  (38,355 first prints, 17 series)**. That is the macro load only; it is not a conclusion about any larger table.
- **A hazard that bit me and is now guarded.** A `ruff format .` run from the repo root (a failed `cd`) reformatted the Python code blocks inside the FROZEN `docs/architecture.md`
  and five spike files; git undid it, and a root `ruff.toml` now excludes `docs`, `spikes`, `tests` and `infra` (committed in `7966d94`).

**Next:** step 6, smoke, `HEALTH.md`, `.env.example` (`FRED_API_KEY`), and the slice 5 gate review.

### M2 slice 5, step 5 follow-ups (2026-11-14)

- **`revisions_of(..., *, as_of)` is a required keyword.** The whole-chain read, the module's one hindsight-leak path, must now be written
  `as_of=None` at every call site, visible in every diff; omitting it (or passing it positionally) is a `TypeError`, pinned by a test.
- **Lint coverage, written down** (CLAUDE.md "Commands" has the table; `tests/test_lint_coverage.py` pins it). The gate runs inside `backend/`, config
  `backend/pyproject.toml`, 112 files; `mypy` `files` must equal the directories of Python (`app`, `tests`, `alembic`, `tools`). The repo-root `ruff.toml` excludes
  `docs spikes tests infra` but only governs a run from the root; the nearest config wins, so it never reaches `backend/tests`. Checked empirically: identical file
  list from `backend/` and from the root. Mutation: breaking the root guard or mypy's `files` goes red.
- **The 2-day floor is forward-looking, not dead** (note beside `FLOOR`; wording corrected above). Its VALUE is a daily-cadence value and must become unit-aware in slice 6.
- **Plan numbers: rule 10 added to CLAUDE.md.** Three plan numbers falsified by measurement so far: ADR-0003 F1, F2, and step 5's lag-sized thresholds (gap is the quantity).
- **Beat and `ingest.fred_poll`.** Observed (not exact-time): `task_runs` id 2725, a Beat-fired run on the `ingest` queue, succeeded, fired 2026-11-14 13:34 NY on wake after an
  ~18 h sleep (Beat catches up). The 08:00 firing with an awake machine is **still unobserved** (next expected 2026-11-15 13:00Z). Pinned deterministically instead:
  `tests/test_beat_schedule.py` (entry, ingest queue with no per-entry override, 6 h expiry, 08:00 New York in winter and summer); mutants on the hour and the queue are red.

### M2 slice 5, step 6 and gate review (2026-11-14). Not committed; the gate is Kyle's call

**Step 6.** `docs/HEALTH.md` gains "What has and has not been shown for a killed FRED" and drops a stale "Not built yet" on the 504 splitter. `.env.example` now says what
`FRED_API_KEY` is required for and what a blank does (`NotConfigured`, loud, in both the backfill and the poll; read from the code, not assumed). `FRED_USER_AGENT` and
`FRED_BASE_URL` were already documented.

**The stub-FRED smoke (Kyle: close this one first, 2026-11-14).** A full poll against a stub was not built: it needs a seeded baseline per series, and it would run on the development
database. What was built is narrower and aimed at what the column protects. `bash infra/smoke-m2-slice5-fred-failures.sh` runs ONE FRED call per status (500, 429, 423)
through the real mapping path (`FredClient` -> `run_feed` -> `ingestion_runs` / `providers_health`), inside the worker container (real image, real Redis limiter, real Postgres), against a local stub
that answers that status and **echoes the whole request URL, canary key included, in its body**. Feeds are `SMOKE_<status>` under provider `fred`, removed afterwards; no real series is touched.
- **Why not a closed port** (Kyle's point, confirmed): a refused connection's text is `All connection attempts failed`, no URL. **Checked 2026-11-14 on httpx2 itself:** `Response.raise_for_status()`
  raises `HTTPStatusError` with the message `Server error '500 Internal Server Error' for url '<full URL including api_key=...>'`. So the leak is real the day someone replaces our status mapping with
  httpx2's. Our `_raise_for_status` never calls it: every message is fixed text, and `_get` catches `httpx2.HTTPError` and keeps only the class name.
- **What it asserts:** a positive control (the stub does echo the key, so "absent" can fail); 500 and 423 map to `transient`, 429 to `rate_limited`, each retried (2 requests for 2 attempts); the exception text has
  no key, no `api_key`, no URL; `providers_health.last_error` is exactly `<kind>:<Class>`; `ingestion_runs.error` is `failed <kind>:<Class>...` without the key; `/health/providers` and `/health/data`
  serve the key nowhere (and `/health/providers` does list the SMOKE feeds, so the absence is not an empty answer); `/health/ready` stays 200.
- **Mutation, run against rebuilt worker images, both red:** (1) the 500/423 branch appends `response.url` to its message: FAIL at "the exception text carries the key" (the stored columns would still
  have been clean, because `ingestion_runs.error` is scrubbed by exact value and `last_error` takes the class only, so the text check is the one that catches layer 1 failing);
  (2) `health_error` returns `kind:Class:text`: FAIL at "providers_health.last_error is 'transient:Transient:FRED answered 500', expected 'transient:Transient'". Sources restored, worker rebuilt clean, smoke green.
- **The two leak sinks guard different things; neither covers the other** (noted beside both assertions in the smoke, and at `_raise_for_status` in `app/ingest/fred.py`). The exception MESSAGE (logs, anywhere exception text
  surfaces) is caught only by the exception-text check. The STORED columns (served over HTTP) are caught only by the exact `last_error` check. Mutant 1 above stayed clean in the columns; mutant 2 never touched the message.
  Deleting either check as redundant removes a sink's only guard. **`response.raise_for_status()` is the reflex call and it leaks** (its message carries `api_key=`); a comment says so where error handling gets added.
- **Not covered:** 401/403, 404, 504, 400 and the schema-mismatch kinds through the real worker (unit-tested only); the poll's merge under failure; recovery from failure on the real stack (slice 4's smoke shows
  recovery for the fake). 429's `Retry-After` is not known: the stub sends none, and no real 429 has been seen.

**Beat: accepted** (Kyle). The schedule is pinned deterministically across DST (`tests/test_beat_schedule.py`), the queue is pinned, and the task ran through the real worker (task_runs 2725, ingest queue, succeeded).
- **Lateness, with no near-miss.** Due 13:00Z (08:00 New York), ran 18:34Z: 5 h 34 min late after an ~18 h sleep. That lateness did not use up the 6 h expiry: Celery computes a seconds-valued `expires` from the
  moment the message is SENT (`celery/app/amqp.py`, `add_seconds_to_datetime(now, expires)`), and Beat sent it at 18:34Z. Checked in the Celery source, not assumed. The expiry bites only if the message waits more than 6 h
  in the queue after Beat sends it (worker down or saturated). On a laptop that sleeps, Beat and the worker wake together.
- **Expiry stays 6 h** (Kyle's decision). A morning-long worker outage costs one day of a poll that reads the full revision history on its next run; a longer expiry buys nothing real.
- **A dropped poll is benign, by design, and visible at 72 h.** The poll asks FRED for every vintage since `captured_through` (inclusive) and merges onto the stored chains, revisions dated by FRED's vintage, never by the poll,
  so the next poll catches up and a double run merges zero new rows. One dropped poll is not alerted; the FRED feeds go stale in `/health/providers` after **72 h** (three missed polls: poll health). `/health/data` `data_age`
  is a different quantity (the age of the newest first print, 9 days for the daily series) and is not the signal for a dropped poll.
- **Beat's schedule file is `/tmp/celerybeat-schedule` inside the container**, so last-run memory is probably lost on a container recreate. **ASSUMED, untested.** Parked as **IDEA-043**, not fixed: compose is not
  touched at a gate boundary, and a skipped idempotent poll costs nothing. Its unfreeze trigger is slice 6, whose price polls are not catch-up-safe in the same way.

**No FRED 429, 423 or 500 observed: accepted as an observation gap, permanently.** Two different sentences, now separate:
1. *We have never seen FRED do it.* Fine forever; it is the provider's behaviour. HEALTH.md says so for each status.
2. *We have never tested our handling.* **No longer true** for 500, 423 and 429: the smoke above runs each through the real worker and the credential invariant. Still not exercised through the real worker: the other
   statuses in the table (above).

**Slice 5 against its steps and the M2 gate clauses**
- Steps 0 to 5 built and committed; step 6 above. Container gate: lint passes, 682 tests pass (2026-11-14); the new smoke passes.
- "Re-ingesting identical payloads yields identical canonical rows": shown by `rows_written` 0 on re-runs and a second poll (real data), and by the idempotency tests.
- Backfill resume: not built (slice 10); the skip is not resume.
- **Slice 5 closes with two named gaps, not three:**
  1. *Beat's 08:00 firing on an awake machine is unobserved* (accepted). Check `task_runs` after 2026-11-15 13:00Z with the machine awake; a Beat container recreate dropping a missed firing is ASSUMED, untested.
  2. *No real FRED 429, 423 or 500 has ever been seen* (accepted permanently; the handling is now tested).


## 2026-11-14 — M2 slice 6 plan: prices (ADR-0002, IDEA-034, IDEA-035). PLAN, NOT BUILT; waiting on Kyle

Plan only; no code, no migration. Rule 10 applies: **every number below is tagged MEASURED (date, how) or ASSUMED.** Nothing about `bars` has been
measured in this project yet, and the only price measurements that exist are M0 spike 2's (2026-07-31). Slice 6 is where slice 5's "no index needed" stops
being inheritable, so step 1 is measurement, before any schema is committed to.

### Numbers this plan stands on

| Number | Value | Status |
|---|---|---|
| Symbols seeded | 24, all `asset_class = etf` | **MEASURED 2026-11-14**, `SELECT count(*) FROM symbols` on the dev stack (14 rotation + SPY + QQQ + RSP + 7 commodity proxies) |
| NYSE sessions | 3,235 rows, 2015-01-02 to 2027-11-12, about 251 a year | **MEASURED 2026-11-14**, `trading_sessions` (XNYS); the per-year figure is derived from it. XKRX: 3,160 rows |
| `provider_mappings` rows | 0 | **MEASURED 2026-11-14.** No yfinance mapping is seeded; slice 6 must seed 24 |
| `BREADTH_UNIVERSE` | empty (§6.2 gives no constituent list) | **MEASURED** (slice 3); S&P 500 daily bars are therefore out of this slice |
| 15-minute bars per regular session | 26 | arithmetic (6.5 h x 4); early closes have fewer |
| Daily rows, 24 symbols x 2 years | about 12,000 | derived from the two MEASURED rows above |
| 15-minute rows, 24 symbols | about 157,000 a year (24 x 26 x 251) | derived; the 26 is arithmetic, the 24 and 251 are MEASURED |
| Scanner universe, 15-minute | about 3.3 million a year (500 x 26 x 251) | **ASSUMED**: "~500" is §6.12's wording, there is no list, and the scanner is Phase 2, not M2. Quoted only to show where the index question starts to bite |
| Revision rows for `c_total_return` | at most about 48,000 a year (24 x 4 dividends x about 502 daily rows) | **ASSUMED**: 4 dividends a year is a guess, several of the 24 pay none; every earlier bar is rewritten by each dividend (ADR-0002, **MEASURED 2026-07-31**, KO) |
| yfinance intraday look-back | 15-minute data limited to about 60 days | **ASSUMED, not verified**: my recollection of yfinance's documented limits. M0 spike 2 tested daily bars only. Step 1 measures it. If true, **intraday history is not backfillable and a missed 15-minute bar is gone for good** |
| yfinance batch and spacing | about 100 tickers per request, 1 s or more apart | **ASSUMED**: §6.12's text ("roughly"); no spike measured it. It becomes `RATE_BUDGETS["yfinance"]` only after step 1 |
| What `auto_adjust=False` returns | `Close` is split-adjusted; `Adj Close` is total return; unknown ticker gives an empty frame without raising; SPY has an extra `Capital Gains` column; holidays are absent | **MEASURED 2026-07-31**, M0 spike 2 (NVDA 10:1 split, KO, SPY), `spikes/spike2_evidence.json`. **The yfinance version is not recorded in the spike files**, so step 1 re-runs the key checks on the version we pin |
| Whether Yahoo's US volume is consolidated | unknown | **ASSUMED nothing**; `venue_scope` must not claim it until measured (D1) |
| Timing and plan shape of any `bars` read | none | **NOT MEASURED.** The only reads timed are macro: 2.7 to 54 ms on 5,583 rows of one series, and the data-age scan at 11 ms over 56,852 rows (**MEASURED 2026-11-14**). Neither says anything about `bars` |

### Prerequisites, neither of them code

1. **IDEA-029 must close first, for anything scheduled.** Slice 2's restore drill from the real desktop is still open. What a lost machine would erase for good is what only a live run captures: bars as
   traded at the time, and `c_total_return` as it stood on a day. So steps 1 to 5 below (nothing scheduled, daily backfill only, all re-fetchable) can proceed; **step 6 (Beat) cannot be enabled until the drill passes.** That is yours to do on the desktop.
2. **IDEA-043 is decided before step 6**, because a missed intraday bar, unlike a missed FRED poll, is not caught up by the next run. Recreating `beat` between firings is untested (ASSUMED to lose its last-run memory); run that test first.

### Decisions I need from you (each blocks something, none is taken)

- **D1. Provenance columns on `bars` (IDEA-034).** Recommend adding `source`, `feed`, `venue_scope`, `available_at`, `ingested_at`, `ingestion_run_id` and one more §8 lacks, **`raw_basis`**
  (`live` | `reconstructed` | `unreconstructed`), because ADR-0002 makes `c_raw` three different things (a live capture; `c_split_adj` times the cumulative split factor; or, for backfill spanning a split before
  slice 8, not yet reconstructable), and a reader must be able to tell. No `revision` column on `bars` (D2). `venue_scope` is stored as `provider_default` until consolidation is measured; claiming `consolidated` would be inventing it.
  Names and meanings follow the settled vocabulary; types differ as already decided (an intraday `available_at` is a real instant, no end-of-day rule).
- **D2. Where `c_total_return` revisions live (IDEA-034).** Recommend a separate table keyed like `macro_metrics`: `bar_total_return(symbol_id, interval, ts, revision, value, available_at, ingested_at, ingestion_run_id, source)`,
  written in the same transaction as the bar; `bars.c_total_return` keeps the latest value and is **never read by a replay** (a comment and a test say so). Cost: two homes for one number, which is the drift this project has been bitten by, hence the rule.
  Alternative: derive total return on read from raw prices and confirmed dividends (no revisions, no table), which needs dividends as a first-class feed and departs from ADR-0002 decision 4 as written.
- **D3. The version home for a confirmed split (IDEA-035), decided now, built in slice 8.** Spec options: (a) `data_version` in the key of the largest table, every hot read filters it; (b) derive adjusted columns on read. Recommend a third: **(c) `bars` stays the current canonical
  version with its key unchanged; a confirmed action moves the superseded rows' adjusted columns into `bars_superseded(…, superseded_at, corporate_action_id)` and rewrites in place.** Raw columns never change, so "raw history is immutable" holds, "a new data version without deleting raw" holds, and no read pays for versioning.
  I have not measured anything to prefer it; it is the option that does not touch the hot path.
- **D4. A batch with one dead ticker.** An unknown or delisted ticker returns an empty frame without raising (**MEASURED 2026-07-31**). One feed per universe-and-interval (24 symbols in one request) means one bad symbol would either fail every symbol's rows or hide. Recommend: **write the good symbols' rows, then fail the run
  with `empty_result` naming the symbols**, so the failure is a failure and the data is not held hostage. Per-symbol quarantine states are slice 7 (IDEA-023).
- **D5. Timestamps.** Daily bar `ts` = the session's `opens_at` instant from `trading_sessions`; intraday `ts` = the bar's start instant. Nothing may `CAST(ts AS date)` (settled in the slice 5 vocabulary); the session date is a join to `trading_sessions`. **Only completed bars are stored** (bar end at or before the fetch), so no row is ever the in-progress bar; `available_at` is the fetch instant (ASSUMED reasonable: the first moment we could have known it).
- **D6. A spec gap I would log as IDEA-044 on your word:** §8 gives retention for 1-minute (90 days) and 30-minute (2 years) bars and says nothing about the 15-minute bars that §6.1 and §11 poll. Recommend 2 years, same as 30-minute (ASSUMED, a choice not a measurement).
- **D7. Out of this slice, by name:** S&P 500 constituent bars (no list exists), the Stooq fallback (M2 builds yfinance, FRED and a fake only, IDEA-037), 1-minute bars (paid path), the intraday-to-daily continuous aggregate (it would be a second source for daily bars; the provider's own daily bar is the one), validation and quarantine (slice 7), corporate-action confirmation (slice 8).

### Steps (each ends with something you can verify)

1. **Measure before designing.** (a) A throwaway hypertable at three synthetic sizes, 12,000 / 157,000 / 3,300,000 rows (the three rows above), timing and `EXPLAIN` for: latest bar per symbol; one symbol's window; **a cross-section of all symbols at one timestamp** (rotation and breadth read this way, and it is the shape the primary key `(symbol_id, interval, ts)` does not serve; **the hypothesis, ASSUMED, is that it needs an `(interval, ts)` index and that the macro conclusion does not carry**); chunk interval. (b) A live yfinance probe on the pinned version: one daily batch of 24 and one 15-minute batch, column sets by name, an empty-frame ticker, the real intraday look-back, the batch timing, and whether a 15-minute call returns the in-progress bar. Everything recorded as MEASURED with date and how, and this plan's table updated, including any number it falsifies (rule 10 keeps the tally).
2. **Migration for `bars` (+ `bar_total_return`, `bars_superseded` if D2 and D3 are taken) and the 24 `provider_mappings`.** Hypertable, indexes chosen by step 1, comments on columns as in 0009. Migration smoke and `alembic check`.
3. **yfinance client and error mapping.** `auto_adjust=False` always and explicit; columns mapped by name, unexpected schema rejected (`schema_mismatch`); an empty frame is `empty_result`; `RATE_BUDGETS["yfinance"]` from step 1. New dependency: needs the hash-pinned lock, the license audit (its dependency tree, not just yfinance), the vulnerability scan, and an **arm64 wheel check** (an HTTP dependency with compiled wheels is exactly where arm64 breaks; ASSUMED available, unchecked). No key exists, so the FRED credential concern does not apply, but the same "fixed-text messages, never the library's" rule and the same two-sink smoke are built **at the same time as the client, not after** (that is what slice 5 taught).
4. **Daily backfill, 2 years x 24, as an entry point** (like `app.backfill`, the same `run_feed` and `run_recorded` path). Raw reconstruction from the `Stock Splits` column inside the window, `raw_basis` recorded, idempotent on `c_raw` / `c_split_adj` (**a re-run writes 0 rows**, the M2 gate clause), `c_total_return` going through the revision path. Nothing scheduled.
5. **Point-in-time read `bars_as_of`** in `services/`, with `as_of` a required keyword and a stated hindsight path, if any. Tests follow rule 9 with a second symbol AND a second interval whose data would win the ordering (a newer `ts`, a higher revision), and a mutation run for every keyed read. Re-timed at its own row counts.
6. **Beat: 16:30 daily and every 15 minutes in session**, on the ingest queue. **Blocked on both prerequisites.** Data age for bars on `/health/data` with thresholds from measured gaps (the 2-day floor's value becomes unit-aware here; see the note beside `FLOOR`).
7. **Smoke, HEALTH.md, `.env.example` (nothing new expected), gate review**, with the failure smoke against a URL-echoing stub for yfinance's failure kinds, named gaps stated, not implied.

### Where I expect this plan's numbers to be wrong

The three most likely to be falsified, in order: the 60-day intraday limit (it decides whether a missed bar is unrecoverable), the batch and spacing figure (it decides the budget), and the assumption that the primary key serves the reads that matter. If step 1 falsifies any, this entry gets an addendum saying so and the tally in CLAUDE.md rule 10 goes to four.

### Addendum 2026-11-15 — Kyle's decisions on D1–D7 (recorded this day; they were given in an earlier session and never written down)

Source: Kyle, 2026-11-15, restating the earlier session's answers. **Standing rule from this date: any decision Kyle gives is written to disk in the turn it is given.**
Status of each: **D1, D2, D4, D6, D7 decided. D3 and D5 PENDING.** IDEA-043 is unfrozen.

- **D1: DECIDED, yes.** Add the provenance columns (`source`, `feed`, `venue_scope`, `available_at`, `ingested_at`, `ingestion_run_id`) and `raw_basis`
  (`live` | `reconstructed` | `unreconstructed`). **`venue_scope` is stored as `provider_default` until consolidation is measured**; never `consolidated` before then.
- **D2: DECIDED, yes, with one constraint.** `c_total_return` revisions live in a separate table keyed like `macro_metrics`
  (`bar_total_return(symbol_id, interval, ts, revision, value, available_at, ingested_at, ingestion_run_id, source)`), written in the same transaction as the bar.
  `bars.c_total_return` holds **the latest vintage only**. **The point-in-time read must never select it: explicit column lists, never `SELECT *`** (a test pins the read's
  column list). **The column comment on `bars.c_total_return` must say it carries the latest vintage and must not be read by a replay.**
- **D3: PENDING (held until step 1 measures).** The deciding principle, from Kyle: **pick the option that makes it impossible for a replay to read a post-split rewritten
  value without explicitly asking for it.** If all three options (a: `data_version` in the key; b: derive adjusted columns on read; c: `bars_superseded`) satisfy that, pick
  the one with the fewest moving parts and **say which measured number made the choice moot.** Not decided here, and the step 1 benchmark does not touch it: it
  measured no versioned-read shape. Built in slice 8 either way.
- **D4: DECIDED, yes, plus an escape hatch.** Write the good symbols' rows, fail the run with `empty_result`, and **name the dead symbols**. Then distinguish
  **"failed today" from "gone"**: a delisted symbol needs a way out of the universe that is **not a code edit**, or the run stays red forever.
  *Proposal for the mechanism (mine, NOT yet approved):* an operator command that closes the symbol's `universe_membership` interval (data, with a recorded reason and date; never a
  delete of bars), after which the feed no longer requests it and the run can go green. The failure text says "empty today" for a first empty result and "empty for N
  consecutive runs: suspected gone, retire with <command>" after that; **N is not set and is ASSUMED to need a measured choice**. Retirement is always an explicit act, never automatic.
  Per-symbol quarantine states stay slice 7 (IDEA-023).
- **D5: PENDING, I propose and Kyle approves.** The rules, written out. They pin the three things Kyle named:
  1. **Open or close: a bar's `ts` is its OPEN (start) instant**, for daily and intraday alike. Daily `ts` = that session's `opens_at` from `trading_sessions`. The bar's end is `ts` + the
     interval for intraday, and `closes_at` from `trading_sessions` for daily (not `ts` + 24 h). Only completed bars are stored (end at or before the fetch); `available_at` = the fetch instant.
  2. **Timezone: `TIMESTAMPTZ`, i.e. an absolute UTC instant, stored and compared as instants.** The client converts to UTC at the boundary; a timezone-naive provider index is rejected
     (`schema_mismatch`). No SQL converts `ts` to a local zone or `CAST(ts AS date)`.
  3. **Session boundary is exchange-local, via the calendar:** a bar belongs to the session whose `[opens_at, closes_at)` contains its `ts`, found by a join to `trading_sessions`
     (built from `exchange_calendars` in the exchange's own zone, so DST, early closes and XKRX follow the exchange, not New York or UTC). The session date is `trading_sessions`' exchange-local date.
     Regular-session bars only (`prepost` explicit and false).
  **Not pinned by these rules (named, not hidden):** (i) **whether yfinance labels an intraday bar by its open or its close is ASSUMED open and not verified**; step 1(b)'s live probe decides it, and
  if it is the close the client shifts by the interval; (ii) what instant yfinance's *daily* label means (assumed: the exchange-local date, mapped to the session by date; unverified); (iii) the 15-minute grid on early-close
  days (the last bar may be short; unmeasured); (iv) ties and duplicate timestamps within a batch (the primary key rejects them, the client's behaviour on one is undecided).
- **D6: DECIDED as a handoff, not a recommendation.** Retention for 15-minute bars is logged as **IDEA-044**, a disk-budget question that comes to Kyle with a
  GB-per-year figure (315 bytes/row at 24 and at 500 symbols, plus what compression does to it) and no recommendation from me. The figures follow in `docs/IDEAS.md` once the benchmark's guard is verified. (Note: this plan's
  earlier "D6" text proposed 2 years; that proposal is withdrawn.)
- **D7: DECIDED, yes.** Out of this slice, by name: S&P 500 bars, Stooq, 1-minute bars, the intraday-to-daily aggregate, quarantine (slice 7), corporate actions (slice 8).
- **IDEA-043: UNFROZEN 2026-11-15**, before prices go on Beat: a missed price bar cannot be caught up the way a FRED poll can. The recreate test (`infra/idea043-beat-recreate.sh`) is run
  as its first step; its result decides the volume.

### Addendum 2026-11-15 — step 1(a) measured, IDEA-043 tested, and the disk guard's first version measured the wrong thing

**C: free space, MEASURED 2026-11-15 03:27, PowerShell `Get-PSDrive C`: 1,396.45 GB free of 1,862 GB** (`df -k /c` agrees: 1,952,874,564 KB total). Docker's VM disk is a different filesystem:
**`/dev/sdc`, 1,007 GB total, 937 GB free, MEASURED 2026-11-15 by `df` inside a container.** `docker_data.vhdx` (25.4 GB) lives on C: and grows into it.
Dev stack at the start of the session: `/health/ready` 200; `macro_metrics` **56,852 rows**, the figure slice 5 closed with. `benchpg` and its volume were removed by name; no prune was run.

**The guard.** The first version checked C: only. C: is the right limit for the VHDX growing, but it is **blind to the VM disk filling**, and it showed it: the first benchmark moved C: by 1 GB while the VM
disk took about 2 GB. `infra/bench-bars.sh` now watches **both**, each with its own floor (its own start value minus a 15 GB budget), kills the container if either trips, and reports the lowest value seen on each.
Tested by running it with a zero budget (it trips and cleans up). The benchmark was then re-run under the corrected guard: **lowest seen, host C: 1,395 GB (start 1,395), VM disk 935 GB (start 937): this run used 2,052 MB of the VM disk
and no measurable C:.** The first run's numbers were reproduced, so they stand.

**Step 1(a) results** (`docs/evidence/2026-11-15-bars-benchmark.txt`; MEASURED 2026-11-15, TimescaleDB 2.31.0 / PG 16.15, median of 5 `EXPLAIN ANALYZE`, **synthetic data** (smooth prices to 4 dp, random volume), weekly chunks,
draft columns = section 8 plus the D1 provenance columns):

| Rows | Uncompressed | Compressed | Latest per symbol | One symbol, 30 d | Cross-section at one ts |
|---|---|---|---|---|---|
| 12,024 (24 sym, daily) | 755.6 B/row (101 chunks) | **965.4 B/row, larger** | 1.6 / 5.0 ms | 0.6 / 0.8 ms | 0.04 / 0.22 ms |
| 162,888 (24 sym, 15 min) | 286.7 B/row | 108.6 B/row | 0.9 / 3.0 ms | 0.85 / 1.8 ms | 0.04 / 1.2 ms |
| 3,393,500 (500 sym, 15 min) | 246.0 B/row | 65.2 B/row | 4.2 / 20.7 ms | 3.0 / 1.9 ms | 0.15 / 19.4 ms |

(Timings are uncompressed / compressed.) **What this says:**
- **Rule 10 tally goes to four. This plan's hypothesis that the cross-section "needs an `(interval, ts)` index and that the macro conclusion does not carry" is FALSIFIED.** With only the primary key and the hypertable's default `ts` index, chunk exclusion plus that index
  answered the cross-section in 0.04 to 0.15 ms even at 3.4 million rows, and the extra index changed nothing (it cost 1.6 to 24 MB). **Limit of the claim:** each table held one interval, so a table mixing daily and 15-minute rows at the same `ts` was not measured.
  So, for what was measured, **no index beyond the primary key is needed**, as in slice 5.
- Compression is a real saving for 15-minute bars (0.38x and 0.27x) and a real read cost at 500 symbols (cross-section 0.15 to 19.4 ms). It **hurts the daily table because 12,000 rows over 101 weekly chunks is about 120 rows a chunk**: the daily table needs a much longer chunk interval, a step 2 choice not yet measured.
- **Not measured by this benchmark:** the 60-day intraday limit and the batch/spacing figures (both step 1(b), a live probe, not run), any versioned-read shape (D3), and real-price compression.
- 315 bytes/row (Kyle's figure) was **not reproduced**: the earlier run was not kept. Measured here: 246 to 287 uncompressed, a floor given the synthetic data. IDEA-044 carries both.

**IDEA-043 TESTED** (`infra/idea043-beat-recreate.sh`, `docs/evidence/2026-11-15-idea043-beat-recreate.txt`; MEASURED 2026-11-15, throwaway Redis and Beat on their own network, a `*/2` crontab entry, **one trial per case**, not the real schedule):
- **A, today's setup (schedule file in the container's `/tmp`), container removed and recreated across a missed firing: the recreated Beat did NOT run the missed firing.** The ASSUMED "loses its last-run memory" is now MEASURED for a recreate.
- **B, schedule file on a named volume: the recreated Beat ran the missed firing at once (caught up).**
- **A trap found on the way: a fresh named volume is root-owned and Beat runs as uid 10001, so the first attempt died with `Errno 13` on the schedule file.** The fix therefore needs the mount path created and owned by `flowdesk` in the image (`backend/Dockerfile`, so a new volume inherits it), not just a `volumes:` line in compose.
- **Not tested:** a plain `docker restart` (the container's filesystem survives it), catch-up of *several* missed firings (Celery's behaviour is to run a missed entry once, not once per miss: unverified here, and for 15-minute price bars that means a long outage still loses the bars in between), and the real Beat schedule. **Catch-up by Beat is therefore not a substitute for a gap check on the data**; that belongs to step 6.
- Not built: compose and the Dockerfile are untouched. IDEA-043 is unfrozen, and the build is step 6's first task, pending your go-ahead on the shape above.

### Addendum 2026-11-15 (second) — Kyle's decisions on IDEA-044, D5, D4, D3, IDEA-043, the index scope, and Monday's probe

Written the turn they were given. **Status after this addendum: D1, D2, D4, D5, D6/IDEA-044, D7 DECIDED. D3 DECIDED BY MEASUREMENT (both branches recorded below). IDEA-043 fix APPROVED.**

- **IDEA-044: CLOSED. No retention policy and no compression.** Reasoning (Kyle): C: has 1,396 GB free (MEASURED 2026-11-15); at 500 symbols the data grows about 1 GB a year uncompressed; compression takes the cross-section read from 0.15 ms to 19 ms to save space not needed.
  The unreproduced 315 bytes/row is replaced by the measured 246 to 287 range, with 315 marked unreproduced (`docs/IDEAS.md`). **Reopen only if the universe grows about 10x or free space on C: drops below about 100 GB.**
- **D5: APPROVED**, as proposed, with one addition and four answers.
  - **Rules (unchanged):** `ts` = the bar's open instant, `timestamptz` UTC; session boundaries exchange-local via `trading_sessions`.
  - **Addition: `available_at`.** For intraday bars it is **no earlier than `ts` + interval**; for daily bars it is **the session close** (`trading_sessions.closes_at`). **The point-in-time read filters on `available_at`, never on `ts`.**
    Filtering `ts <= T` returns a bar still forming at T, leaking up to one interval of the future into a replay. It is the same unifying rule as FRED. (This replaces the earlier text that made `available_at` the fetch instant;
    the fetch instant is `ingested_at`.) **Never store yfinance's in-progress bar**: its values are not final.
  - **The four gaps, answered:** (i) open- vs close-labelling is **MEASURED Monday, not assumed** (the earlier "assumed open" is withdrawn as a basis for any code); (ii) a daily bar's label is **the exchange-local session date, with `available_at` at that session's close**;
    (iii) **early-close days: only bars inside that day's `trading_sessions` window; no synthetic bars after an early close**; (iv) **a duplicate `(symbol, interval, ts)` in one batch: identical rows are deduplicated; differing rows fail that symbol for the run under D4. Never last-write-wins.**
- **D4: APPROVED, with an operator command.** The command **closes the symbol's universe membership by setting an end date (`valid_to`) and never deletes**, so a backtest as of an earlier date still includes the symbol (deleting would be survivorship bias).
  **Confirmed 2026-11-15** against migration 0003 and the dev database: `universe_membership` has `valid_to DATE NULL`, half-open `[valid_from, valid_to)`, `valid_to` the first day NOT a member; **the seed already never reopens a closed interval** (it reports drift, `reference_seed.py`).
  "Empty for N runs" raises a **distinct `likely_gone` failure that prompts the operator; it never retires a symbol on its own. N = 5 trading sessions, ASSUMED.**
  *Two things the table cannot yet say (flagged for the command's design, not decided):* it has no column for who closed it or why (`source` describes the opening row; the command needs a place for a reason, a migration or a convention); and **seeded membership starts on the seed date, so an as-of query before that date finds no members at all,
  retired or not**, which limits the survivorship protection to dates after the seed (already noted in CLAUDE.md for slice 6).
- **D3: DECIDED BY A MEASUREMENT MONDAY; both branches recorded now.** The measurement: *does yfinance return split-adjusted history with `auto_adjust=False`, checked against a known split on the pinned version?*
  - **Branch 1, split-adjusted: re-fetches rewrite old bars, so D3 is decided IN SLICE 6**, using the principle already recorded (pick the option that makes it impossible for a replay to read a post-split rewritten value without explicitly asking for it; if all three satisfy it, the fewest moving parts, naming the number that made the choice moot).
  - **Branch 2, truly raw: slice 6 never rewrites a bar, and D3 moves to slice 8.**
  - Existing evidence points at branch 1 (M0 spike 2, MEASURED 2026-07-31: `Close` is split-adjusted under `auto_adjust=False`, NVDA 10:1), but the yfinance version was not recorded then, so **it is not a measurement on the pinned version and does not decide the branch.**
- **IDEA-043 fix: APPROVED.** A named volume for Beat's schedule file; **the Dockerfile creates the mount path owned by uid 10001** (a compose-only fix hits the Errno 13 trap). It lands with a smoke that reruns case B, so it is not one trial forever (built this turn; see below).
  **Slice 7 (validation) requirement, logged: "Beat catch-up is not a gap check."** Beat running a missed entry once (or not at all) says nothing about which bars are missing; validation must detect gaps in the stored data itself, per symbol and interval.
- **Index result, scope recorded.** The falsification of "the cross-section needs an `(interval, ts)` index" **holds for single-interval tables only.** If the schema puts 15-minute and daily bars in one table, **re-measure before relying on it.** That, and the daily table's chunk interval, are **step 2 schema choices**.

### Step 1(b), Monday: the live yfinance probe (market hours). **RUN 2026-11-16; answers in "Addendum 2026-11-16 — step 1(b) measured" below.** Step 2's schema does not start until every answer below is in.

Every answer is recorded as MEASURED with its date, and this plan's table is updated, including any number it falsifies (rule 10 tally is four now).
1. Whether intraday bars are labelled by **open or close**.
2. Whether history comes back **split-adjusted with `auto_adjust=False`**, compared against a known split (decides D3's branch).
3. How the **in-progress bar** shows up, so it can be excluded.
4. The **60-day 15-minute history limit** (ASSUMED until then).
5. The **batch size and spacing that does not get throttled** (feeds `RATE_BUDGETS["yfinance"]`).
6. The **pinned yfinance version** (not recorded in the M0 spike files).

### 2026-11-15 — IDEA-043 built (approved the same day)

- `backend/Dockerfile`: `/var/lib/beat` created and owned by `flowdesk` (uid 10001) in the image, so a new named volume inherits it. `docker-compose.yml`: `beat` mounts `beat_schedule:/var/lib/beat` and runs `--schedule=/var/lib/beat/celerybeat-schedule`; the `/tmp` path is gone.
- **`infra/smoke-m2-beat-schedule.sh` PASSED (2026-11-15, about 9 minutes):** the built image's `/var/lib/beat` is uid 10001 (also run against the pre-fix image: it fails there, so the check can fail); compose carries the path and the volume and no `/tmp` schedule;
  **the real dev `beat`, force-recreated twice, still has its schedule file, owned by `flowdesk`**; and the throwaway test, **now with NO `chown` (the image alone provides the ownership)**: case A (control, `/tmp`) did not catch up (0 firings), case B (fresh named volume) did (1 firing). One trial per case per run; the smoke is how it is repeated.
- Two mistakes of mine on the way, both caught by the harness and fixed: the first Beat trial restarted 10 s after a firing, so no boundary fell in the downtime (invalid, caught by reading the timestamps), and the first smoke run used an image id `docker compose images -q` returned that Docker could not find (the smoke failed rather than passing on nothing).
- Gates: `ci-checks.sh lint` passes (ruff, format, mypy over 113 files); `/health/ready` 200 after the recreate.
- **Slice 7 (validation) requirement, in force: "Beat catch-up is not a gap check".** Catch-up runs a missed entry once; it says nothing about which bars are missing. Validation must find gaps in the stored data, per symbol and interval.
- Not run here: `ci-checks.sh test` (no Python changed) and the arm64 build of the Dockerfile change (a `RUN mkdir && chown`, nothing architecture-specific; CI's arm64 job is the gate).

### Addendum 2026-11-15 (third) — Kyle's decisions: D4 close reason, the pre-seed gap and hindsight as named limitations, gap-driven polling, one more probe item

Written the turn they were given.

- **D4 close reason: DECIDED.** A `close_reason` column on `universe_membership`, **added by migration in step 2, alongside the `bars` schema.** **Required whenever the operator command sets `valid_to`.**
  Allowed values: **`delisted`, `merged`, `removed_by_operator`.** **No "who" column: there is one operator.**
  *(Mine, for step 2 to settle, not decided: how "required whenever `valid_to` is set" is enforced. The natural form is a CHECK that `valid_to IS NULL OR close_reason IS NOT NULL`, with a second CHECK on the three values. Rows closed before the column exists: none, the seed never closes an interval, so the CHECK can go on without a backfill. To be confirmed against the live table in step 2.)*
- **D4 pre-seed gap: a NAMED LIMITATION, not a fix. Do not backdate `valid_from`.** Two different facts: *"FlowDesk tracked this from date X"* (what `valid_from` records) and *"this was tradable from date Y"* (what a backtest needs). Backdating would record the second as if it were the first.
  An as-of query before the seed date finding no members is the honest answer; **do not "fix" the empty pre-seed result by backdating.** Decided when backtesting is built.
- **Known limitation 2, recorded with the first: the universe was chosen in 2026, so its composition is hindsight-selected whatever the dates say.** Small for broad ETFs, but real. Together these are **known limitations of any backtest over this universe**, to be decided when backtesting is built.
  (Both are also the survivorship caveat already in CLAUDE.md for slice 6: the membership dates only protect against survivorship after the seed.)
- **Step 2 DESIGN REQUIREMENT: the price poll is gap-driven, not interval-driven.** Each run fetches **from the last stored bar per symbol** (subject to the provider's lookback limit), not "the last interval".
  So the number of missed Beat firings does not matter: **one run after any outage fills the gap.** That also makes the untested multi-firing catch-up (IDEA-043's "not tested" item) **a non-issue for correctness.**
  **If the gap exceeds yfinance's intraday lookback limit (MEASURED Monday), the run records an unrecoverable gap explicitly, rather than silently storing a partial window.**
  *(Mine, to settle in step 2/3, not decided: where an unrecoverable gap is recorded (a row naming symbol, interval, and the missing range; `ingestion_runs` alone cannot hold per-symbol ranges), and what a symbol with no stored bar yet fetches from (the backfill's window, not the lookback). Slice 7's gap detection reads that record.)*
- **Monday's probe (step 1(b)): "exactly as listed in the plan", plus one item (7).** When it checks split adjustment, it **records which symbol and which split date it compared against**, so the result can be re-run on a future yfinance version.
  The list is now seven items: (1) open- vs close-labelling, (2) split-adjusted or raw with `auto_adjust=False`, (3) the in-progress bar, (4) the 60-day 15-minute limit, (5) batch size and spacing, (6) the pinned yfinance version, **(7) the symbol and split date used for (2).**
  **Monday's date: the next market open after 2026-11-15, which is 2026-11-16 (a Monday).** Step 2's schema still does not start until all seven are in.

### Addendum 2026-11-15 (fourth) — Kyle's decisions on the three step 2 additions

Written the turn they were given. These settle the three items marked "mine, not decided" in the previous addendum.

- **`close_reason` check: DECIDED, two-way.** `CHECK ((valid_to IS NULL) = (close_reason IS NULL))` **plus** the three-value check (`close_reason IN ('delisted', 'merged', 'removed_by_operator')`, which a NULL passes).
  A reason on an open membership is as wrong as a closed one with no reason. Added by migration in step 2, alongside the `bars` schema.
- **Unrecoverable-gap record: DECIDED, in scope for step 2.** A table carrying **symbol, interval, the missing range, and when it was recorded.** **If a gap is later filled, the record is marked resolved with a timestamp. It is never deleted:**
  the history of what was missing is itself point-in-time data. (Column names, the key, and whether "range" is two columns or a range type are step 2 choices, not decided here.)
- **First poll: REVERSED from my proposal. The poll never fetches deep history, mirroring FRED's precedent.** A symbol with no stored bars **fails with a distinct `not_backfilled` reason, visible in the run**, just as the FRED poll refuses a series with no captured history (`NoBaseline`).
  **Deep history comes from a separate, recorded bars backfill command, the counterpart to `python -m app.backfill`, built in slice 6 so prices can actually flow.** The poll only extends what is already there.
  That keeps poll runs small and bounded and keeps every deep fetch on the record. This replaces my "a symbol with no stored bar fetches from the backfill window" proposal, which is withdrawn.
  (Consequence for the step list: step 4, "daily backfill, 2 years x 24, as an entry point", is that command; step 6's Beat entries come after it has run. The poll's per-symbol start is "the last stored bar", from the gap-driven requirement above.)

**State: nothing further until Monday's probe (2026-11-16).** Step 2's schema does not start until all seven probe answers are in.

### Addendum 2026-11-16 — step 1(b) measured: the live yfinance probe

**How (all MEASURED 2026-11-16):** two scratch scripts run in the pinned base image (`python:3.12-slim@sha256:5e2bdb1b…`, Python 3.12.16, linux/amd64), with yfinance installed
fresh from PyPI. Run 1 went from 17:10 to 17:12 UTC (**12:10 to 12:12 ET, regular session open**). Run 2 went from 17:13 to 17:28 UTC and repeated one fetch across a 15-minute boundary. The scripts and their output are kept for re-running:
`docs/evidence/2026-11-16-yfinance-probe-script{1,2}.py.txt` (renamed `.txt` so no linter picks them up; they are measurements, not repo code, as `probe_fred.py` was) and
`docs/evidence/2026-11-16-yfinance-probe-run{1,2}.txt`, plus `-run2.json`. Run 1 crashed at its batch section (`yf.shared` no longer exists in 1.8.0); everything before that point is in its output, and run 2 redid the batches.
Every call used `auto_adjust=False` and `prepost=False` unless noted. **Note on the clock:** in this session's first message I said the market was closed. That was wrong: Git Bash's `date` ignored `TZ`. The container's UTC clock is the record.

**The seven answers.**

1. **Open or close labelling: intraday bars are labelled by their OPEN.** MEASURED on SPY 15m: the session's first bar is `09:30` (a close label would start at `09:45`). 60m bars are `09:30`, `10:30`, `11:30`. At 12:10 ET the forming bar was labelled `12:00`, and at 12:28 ET a `12:15` bar had appeared.
   The index is tz-aware `America/New_York`. **D5 rule 1 holds as written; the client does not shift.** D5's "(i) ASSUMED open" is now MEASURED. The end-of-session `15:45` label was not observed, because the probe ran mid-session.
2. **Split adjustment with `auto_adjust=False`: `Close` IS split-adjusted (branch 1).** MEASURED twice, on two code paths (`Ticker.history` and `yf.download`):
   - **NVDA, 10-for-1, effective 2024-06-10** (yfinance `.splits`: `2024-06-10 09:30 -04:00: 10.0`). The 2024-06-07 `Close` is **120.888**. The as-traded close that day was 1,208.88 (public record, not fetched by this probe).
     The series runs straight through the split date (120.888 to 121.79). Raw prices would drop about 90%. This matches M0 spike 2's `Close` to the last digit.
   - **XLK, 2-for-1, effective 2025-12-05** (yfinance `.splits`), a universe member. The 2025-12-04 `Close` is 145.535 and the 2025-12-05 `Close` is 146.60, with no halving.
   - The `Stock Splits` column carries the ratio on the effective date (10.0, 2.0), so raw can be reconstructed from it inside a window.
3. **The in-progress bar is returned as an ordinary last row, with no flag, and its values change between fetches.** MEASURED: at 12:10:22 and 12:11:29 ET the `12:00` bar's Low, Close and Volume differed (744.32/744.37/481,054, then 744.23/744.61/523,803).
   **Today's daily bar is also returned during the session**, labelled `2026-11-16 00:00 -05:00`, with partial values (Volume 18.02 M at 12:10, 18.23 M at 12:13).
   **Exclusion rule, from the measurement:** drop an intraday row unless `ts + interval <= fetch instant`. Drop a daily row unless that session's `closes_at <= fetch instant`. **Nothing in the frame marks the row; only the clock can.**
4. **15m look-back: a `start=` request is refused when it reaches back more than 60 days.** MEASURED on SPY:
   - `start` = today − 59 days (2026-09-18) returned 1,077 bars from `2026-09-18 09:30`.
   - `start` = today − 60 days (2026-09-17, which yfinance sent as 04:00 UTC, 60.55 days before the end) raised `YFPricesMissingError: … The requested range must be within the last 60 days.` So did −61, −62 and −70 days.
   - **But `period="60d"` returned 1,545 bars back to 2026-08-24 (84 calendar days, about 60 trading sessions), and `period="61d"` was refused.** So the limit is 60 calendar days on the `start=` path and 60 sessions on the `period=` path.
   - Not measured: whether the refusal comes from yfinance or from Yahoo, and whether `period=` reaching older bars holds on other days. **The gap-driven poll fetches from a `start`, so its operative limit is 60 calendar days.** Data older than that may still be reachable through `period=`. Whether the unrecoverable-gap record uses the conservative 60 calendar days is a step 2/3 choice and not decided here.
5. **Batch and spacing: NO throttling was seen; the threshold was NOT found** (deliberately not provoked). MEASURED:
   - One `yf.download` of all 24 tickers (`threads=True`, `group_by="ticker"`): daily 2y took **0.96 s** (500 rows, 0 empty), 15m 60d took **1.12 s** (1,545 rows), and 15m 5d took **0.73 s**.
   - Five more 15m 5d batches at 2 s spacing took 0.61 to 0.68 s each, with 0 empty. `threads=False` took 2.54 s.
   - In total, about 10 batches of 24 in run 2 (a few hundred per-ticker requests) plus about 45 single calls in run 1, all within about 20 minutes. No 429, no empty frame and no error except the deliberate dead ticker.
   - **What this supports, and no more:** one 24-ticker batch per 15 minutes is far inside anything observed. `RATE_BUDGETS["yfinance"]` is step 3's to set, and any figure above about one batch per 2 s is unmeasured.
6. **Pinned version: yfinance 1.8.0**, the newest on PyPI on 2026-11-16 (`pip index versions`). It brought pandas 3.1.1, numpy 2.5.5, requests 2.34.2, curl_cffi 0.17.0, peewee 4.5.3, platformdirs 4.14.5, beautifulsoup4 4.15.0, protobuf 7.36.2, websockets 17.4 and pytz 2026.6.
   It is not in any lock yet. Step 3 adds it hash-pinned with the licence and arm64 checks. **curl_cffi has compiled wheels: that is the arm64 check's target.** Also seen in 1.8.0: `raise_errors=` is deprecated (use `yf.config.debug.hide_exceptions`), and `yf.shared._ERRORS` is gone.
7. **Re-run reference for (2): NVDA, 10:1, effective 2024-06-10, compare the 2024-06-07 `Close` (120.888 adjusted; 1,208.88 as traded). Also XLK, 2:1, effective 2025-12-05, compare 2025-12-04 with 2025-12-05.**
   To re-run on a future version: script 1's section 2 and script 2's section D. A version that returns about 1,208.88 for NVDA on 2024-06-07 is truly raw and flips the branch.

**D3: BRANCH 1, split-adjusted. D3 is decided IN SLICE 6**, by the recorded rule ("split-adjusted means D3 is decided in slice 6"). A re-fetch rewrites old bars' prices whenever a split lands after them. **Only the branch is decided here.** Choosing among (a), (b) and (c) is Kyle's, under the recorded principle, and comes before step 2's schema.
Measured facts that bear on it, without choosing:
- **Five universe members split inside the 2-year backfill window**: XLK, XLE, XLY, XLU and XLB, all 2:1 on 2025-12-05, as yfinance reports. So the first backfill already spans a split, and `raw_basis = reconstructed` is needed in slice 6, not only in slice 8.
- **`Adj Close` is rewritten after the fact even when `Close` is not**: NVDA 2024-06-07 `Adj Close` was 120.679 in M0 spike 2 (2026-07-31) and is 120.544 today, while `Close` is identical. That is D2's premise, now measured.

**Findings outside the seven, which bear on step 2/3 and are flagged, not resolved:**
- **F-a. A completed bar is not final.** MEASURED on SPY 15m: the `11:45` bar (ended 12:00) had Volume 772,495 at 12:10, 787,021 at 12:11, 794,162 at 12:13 and **845,187 at 12:28**, still changing 28 minutes after it closed.
  The `12:00` bar's **Open** changed after it ended (745.420 to 745.410, between 12:13 and 12:28).
  - This falsifies the premise under D5's "only completed bars are stored", namely that a completed bar's values are final. It also bears on the M2 gate's "a re-run writes 0 rows" for recent intraday bars, and on D5 (iv)'s "differing rows fail that symbol".
  - How long revisions continue was not measured. **Rule 10 tally: five.** The premise was implicit, not a written number; I count it because code would have been built on it. Kyle may rule otherwise.
- **F-b. Some 15m volumes don't add up.** MEASURED on SPY: today's 15m bars from `10:30` to `11:30` carry Volume 12.04 M, 14.06 M, 15.28 M, 16.12 M and 16.85 M, rising every bar and identical in both fetches. The other bars carry 0.7 to 4.7 M.
  The 15m bars sum to about 86 M; the daily bar said 18.2 M. Seen on SPY only, on one day; other symbols were not checked. This is a slice 7 validation case (an intraday-vs-daily volume reconciliation); nothing is decided here.
- **F-c. `yf.download` returns a timezone-NAIVE index for daily bars** (`2024-11-18 00:00:00`, tz `None`). Its 15m index is tz-aware, and `Ticker.history` daily is tz-aware midnight `America/New_York`.
  D5 says a naive provider index is rejected (`schema_mismatch`), so a batched daily fetch would always be rejected as written. The naive value is the exchange-local session date (D5 (ii)). Whether the client accepts a naive *daily* date and maps it to `trading_sessions`, or fetches daily another way, is a D5 amendment for Kyle.
- **F-d. Columns, by name.** A batch with `actions=True` returns `Open, High, Low, Close, Adj Close, Volume, Dividends, Stock Splits` **and `Capital Gains`** (fund distributions). `Ticker.history` 15m with `actions=False` returns the first six. Step 3's by-name mapping must expect `Capital Gains`, or `schema_mismatch` fires on every batch.
- **F-e. A dead ticker in a batch** (`ZZZQXFAKE` with three live ones): the batch succeeds. The dead ticker appears as an all-NaN column group, yfinance logs a 404 and "1 Failed download", and the live tickers are complete. This is the shape D4's "name the dead symbols" detects. It matches M0 (MEASURED 2026-07-31).
- A 1m prepost fetch's last row was a live quote (Volume 0, O=H=L=C). 1m is out of scope (D7), so this is recorded only.

**Plan numbers updated.** "Where I expect this plan's numbers to be wrong":
- The 60-day limit is **confirmed for `start=`** and **exceeded on `period=`** (not counted as a falsification).
- The batch figure is **bounded below and not found**.
- The primary key result was already falsified at step 1(a).
- New: F-a, counted (tally five).

**State: probe complete, D3 branch 1. Step 2's schema has NOT started.** Before it can start: Kyle's D3 option, and Kyle's calls on F-a (revised completed bars), F-c (naive daily index) and the gap-limit choice in item 4.

### Addendum 2026-11-16 (second) — Kyle's decisions on D3, F-a, F-c, the gap limit, F-b and F-d

Written the turn they were given. **Status after this addendum: D3 DECIDED (option b). D5 AMENDED twice (F-a settle-then-store, F-c naive daily index). Gap limit DECIDED. Step 2's schema waits only on S being MEASURED, then on Kyle.**

- **D3: option (b). Raw storage, splits applied on read.** This also decides IDEA-035's version home (`docs/SPEC-DEFECTS.md`).
  - **Stored prices are as-traded**, rebuilt at ingest as yfinance's split-adjusted price × the ratios of every split whose effective date is after the bar's session date. **Volume is divided by the same ratios.** These rows get `raw_basis = reconstructed`.
    **The rebuilt values inherit the provider's rounding** (yfinance returns the adjusted value to its own precision; multiplying back does not restore digits the provider never sent).
  - **A minimal `splits` table lands in slice 6:** symbol, effective date, ratio, first-seen timestamp. Everything else about corporate actions (confirmation workflow, dividends, the split detector, `corporate_actions`) stays in slice 8.
  - **The adjusted read as of T applies only splits with an effective date on or before T.** Stored bars never change when a split happens: a new split is a new `splits` row, not a rewrite.
  - **After a split, a re-fetch must rebuild identical raw prices. A mismatch is a validation failure, not an overwrite.**
  - **Reference check, recorded:** NVDA 2024-06-07 rebuilds to about **1,208.88** (adjusted `Close` 120.888 × 10, split effective 2024-06-10; MEASURED 2026-11-16, step 1(b) item 2). Alongside it, from the same measurement: XLK 2025-12-04 rebuilds to about 291.07 (145.535 × 2) and 2025-12-05 stays 146.60 (no ratio applies on or after the effective date).
  - Rejected: **(c)**, because its default read returns rewritten values; **(a)**, because every split rewrites full history.
- **F-a: settle-then-store. This amends D5.**
  - **An intraday bar is stored only after its settle point: the session close plus a settle window S.** `available_at` is the settle point, not `ts` + interval: the settled values did not exist before then.
    (This replaces D5's addition "for intraday bars `available_at` is no earlier than `ts` + interval".)
  - **The same rule applies to daily bars and to the backfill.**
  - **S is UNMEASURED.** Protocol (Kyle): re-fetch today's SPY and two other symbols' 15m bars at the close, at close + 1 h and tomorrow before the open; record when the values stop changing; set S with a margin; mark it MEASURED. Progress is below.
  - **Spec check, done this turn: §6.1 and §11 DO need intraday bars during the session. Conflicts reported to Kyle, not resolved** (list below).
  - **Rule 10 count stands at five. F-a counts** (Kyle's ruling; the "Kyle may rule otherwise" note is settled).
- **F-c: accepted, daily only. This amends D5 rule 2.** For daily bars, a timezone-naive index is read as the **exchange-local session date** and **must match a `trading_sessions` row, otherwise `schema_mismatch`**. A timezone-naive intraday index is still rejected.
- **Gap limit: 59 calendar days on `start=`.** The poll records an unrecoverable gap beyond that. **No `period=` fallback path** (step 1(b) item 4's `period="60d"` reach is not used).
- **F-b** (15m volumes that don't sum to the daily bar) **goes to slice 7's validation list.**
- **F-d** (`Capital Gains`) **goes into step 3's column mapping.**

#### Settle measurement, first points (MEASURED 2026-11-16; S still UNMEASURED)

**The protocol's first two points were missed:** this turn started at 18:25 ET (PowerShell `Get-TimeZone` and the UTC clock; Git Bash's `TZ=` output is wrong again and must not be used), after both the close and close + 1 h.
What was done instead:
- **Post-close snapshot, 23:26:46 UTC (18:26 ET, close + 2 h 26 min):** SPY, QQQ, XLK, 15m and 1d, `period="5d"`, yfinance 1.8.0 in the pinned base image (`docs/evidence/settle/`: `probe.py.txt`, `Dockerfile`, `run.sh`, `snap-*.json`, `run.log`).
- **Compared with step 1(b)'s midday SPY fetches** (12:13 and 12:28 ET, `2026-11-16-yfinance-probe-run2.json`):
  - The `09:30` to `11:30` bars are **identical** in all three fetches.
  - `11:45` (ended 12:00) changed between 12:13 and 12:28 (Volume 794,162 to 845,187), then **held** to 18:26.
  - **`12:00` (ended 12:15) changed after 12:28** (Volume 728,992 to 762,747): still revising at least 13 minutes after it ended, consistent with F-a.
  - So mid-session, revision of a completed bar was seen up to 28 minutes after it ended and not beyond. **This is a lower bound on revision time, not S**: what happens across the close and overnight is what the scheduled snapshots measure.
- **The end-of-session label is now MEASURED:** 26 bars today, `09:30` to `15:45` (step 1(b) item 1's open note).
- **A hint, not a finding:** every earlier day's daily volume in the snapshot is a round hundred (SPY 40,698,600; 39,151,000; …) and today's is not (SPY 67,827,833; QQQ 41,810,606; XLK 12,985,041). That suggests the daily bar is replaced by a consolidated figure overnight. The pre-open snapshot tests it.
- **F-b recurs, wider than SPY** (same snapshot): 15m-volume sum / daily volume is 2.54 for SPY today and **11.55 for QQQ today**, 0.81 to 1.36 on earlier days for SPY and QQQ, and 0.92 to 1.10 for XLK. For slice 7.
- **Scheduled** (UTC; a background loop in the Claude session, because registering a Windows scheduled task was refused): 2026-11-17 14:00 (09:00 ET, pre-open), then Tuesday's close at 21:01, 21:10, 21:20, 21:35, 22:05, 23:05, 2026-11-18 01:00, and Wednesday pre-open at 14:00. Tuesday's run covers the at-close and close + 1 h points that today's missed.
  The loop dies if the session ends; a sleeping laptop delays a snapshot, and each snapshot records its real UTC time.

#### Spec conflicts with settle-then-store (reported, NOT resolved)

Kyle's rule for anything that needs intraday bars during the session: **read a provisional live fetch, labelled provisional, never stored.** Consumers the spec names during the session:
1. **§6.1**: "15-minute-cadence quote/bar polling during market hours for the ETF universe". Polling is compatible; *storing* from it is not, under settle-then-store.
2. **§11 `ingest_bars_intraday`**: `*/15 min 9:30–16:00 Mon–Fri`. As written it is a storing ingest during the session. Under F-a it becomes one post-settle run per session (plus, possibly, a provisional live read that stores nothing). §11's schedule must change; that is a spec correction.
3. **§11 Phase 1 compute tasks on intraday data:** `compute_breadth` "hourly intraday", `compute_rotation` "every 30 min intraday", `compute_regime` after each breadth run, `compute_alerts` chained after each, `compute_premiums` "after each foreign/US/fx ingest tick", and `ingest_foreign_bars` `*/15 min during each configured foreign exchange's hours` (XKRX; whether settle-then-store covers foreign bars is not stated). §6.12's rate-budget paragraph also says "intraday breadth is computed from the 11 sector ETFs + RSP/SPY".
4. **Phase 2 (not M2, listed for completeness):** `compute_themes` and `compute_pairs` every 30 min intraday, `compute_sympathy` "each intraday bars tick", `compute_scanner` `*/5 min market hours`.
5. **The direct conflict: hard rule §17.1, "every number shown in the UI or a brief exists in Postgres first. Never compute ad hoc in a handler."** An intraday rotation, breadth or premium figure computed from a never-stored provisional fetch either is not shown, or is shown without existing in Postgres. Storing the *computed* figure while its inputs are unstored breaks replay comparability (`signals/` purity exists so live and replay agree): a replay at T cannot reproduce it, because its inputs were never kept.
   **Options I can see, none chosen:** (i) no intraday signals in Phase 1; signals run after the daily settle only. (ii) Store provisional bars in a separate, clearly provisional table that no replay reads, with intraday outputs marked provisional too. (iii) Show intraday figures as provisional and unstored, as an explicit exception to the "exists in Postgres" rule.
   Each is Kyle's; (ii) contradicts "never stored" as given and is listed only so the trade-off is visible.

**State: decisions recorded. S UNMEASURED; the pre-open snapshot comes first (2026-11-17 09:00 ET). Step 2's schema has NOT started, and will not until S is MEASURED and Kyle has seen it.**

### Addendum 2026-11-17 — Kyle's decision on the settle-then-store spec conflicts; what the M2 gate says

Written the turn it was given. **Settle-then-store is narrowed, not dropped. The rule: provisional values never pass for settled ones.** "Never stored" (previous addendum) is replaced.

- **`bars` (settled): unchanged.** Stored only after its settle point; `available_at` is the settle point. **Every read and every backtest at daily or slower granularity reads only this table.**
- **A provisional table (named in step 2)** holds intraday bars fetched during the session. **Append-only**; each row's `available_at` is its fetch time; **only rows that changed since the previous fetch are stored**.
  Only intraday computations read it (rotation, breadth, premiums, alerts), and their replays read it as of T, which is exactly what was known at T.
  **Nothing ever moves a row from provisional into `bars`**; the settled ingest fetches independently after the settle point.
- **§17.1 is preserved:** every intraday figure is computed from stored provisional rows, so it exists in Postgres first and can be reproduced. **Option (iii) rejected; option (i) not needed.**
- **Foreign bars (XKRX): the same two-table rule**, settle point from that market's `trading_sessions` close.
- **§11 correction logged as IDEA-045** (`docs/SPEC-DEFECTS.md`): `ingest_bars_intraday` becomes a provisional ingest every 15 minutes during the session plus a settled ingest once per session after the settle point. Flagged for the next correction release.
- **Build order (Kyle): steps 2–4 build the settled bars and the backfill first.** Whether the provisional table is a later step of slice 6 or waits for the milestone that builds the intraday computations depends on the M2 gate.
- **Settle snapshots:** now run from a Windows scheduled task Kyle registered. The in-session loop was stopped by Claude Code on 2026-11-16 at about 19:00 ET (low memory while idle) before any scheduled point, and is not restarted.
  When the Wednesday 09:00 ET snapshot is in: compare everything, set S with a margin, mark it MEASURED, report. Step 2's schema starts after that.

#### What the M2 gate says (read 2026-11-17, `docs/architecture.md` §16 line 1109; reported, ambiguities NOT resolved)

**The M2 gate does not require intraday ingest.** Its clauses: re-ingesting identical payloads yields identical canonical rows; synthetic split ≠ dilution; extreme move quarantines, never silently accepts;
confirmed split creates a new data version without deleting raw; holiday/half-day fixtures pass; backfill progress survives worker restart. Plus the relocated IDEA-032 clause (killing the worker and a provider each give a documented health state).
M2's scope text names "raw + split-adjusted + total-return price fields" and "rate-budget enforcement" and nothing intraday. **By Kyle's rule, the provisional table therefore waits for the milestone that builds the intraday computations.**

Ambiguities for Kyle, not resolved:
1. **Which milestone that is.** §16 does not say "intraday" for M4 (Rotation, the first vertical slice), but §11 schedules `compute_rotation` "every 30 min intraday" as Phase 1. **M6 is the first to say it explicitly:** "daily constituent breadth + sector-level intraday". M7 (Premium Monitor) asks for "per-input timestamps (US price, foreign price, FX) each displayed", which reads as in-session but does not say so. Candidates: M4 (if §11 binds rotation's intraday cadence), M6 (the first explicit mention), or M7.
2. **"Half-day fixtures pass"** applies to the settled 15m bars too (D5 (iii): only bars inside an early close's window). Satisfiable without the provisional table; noted only because "half-day" is the one gate clause that touches intraday bars.
3. **"Re-ingesting identical payloads yields identical canonical rows"** is about `bars`. The provisional table is append-only by design and is not "canonical"; if a later reader applies the clause to it, its change-only rule is what makes a re-run write 0 rows. Recorded so it is not mistaken for a gap.

### Addendum 2026-11-17 (second) — Kyle's ruling on the provisional table's milestone

- **Not decided by milestone. Rule: the provisional table is built by the first milestone that implements a computation §11 schedules intraday.**
- **M4 planning item, logged:** decide whether `compute_rotation`'s 30-minute intraday cadence (§11) binds M4. Recorded in IDEA-045 (`docs/SPEC-DEFECTS.md`) and in `CLAUDE.md` so M4 planning finds it.
- Gate ambiguities 2 (half-day fixtures) and 3 (re-ingest clause vs. the provisional table): **noted, no action.**

### Addendum 2026-11-17 (third) — settle measurement, interim comparison (S NOT set)

Committed now on Kyle's instruction, so the evidence does not live on one machine only. **S is not set and no revision policy is chosen; both are Kyle's, from Wednesday's numbers.**
Evidence: `docs/evidence/settle/snap-*.json` (three snapshots), `compare.py.txt` (diffs each consecutive pair, by symbol, interval, session date and field) and its output `compare-2026-11-17-interim.txt`.
Snapshots (MEASURED): Mon 2026-11-16 18:26 ET (in-session loop), Tue 01:55 ET (Kyle's scheduled task, first run), Tue 09:00 ET (pre-open).

**Mon 18:26 → Tue 01:55 ET (overnight):**
- **15m, Monday's session: Volume only, no price changed.** SPY 17/26 rows, QQQ 21/26, XLK 13/26. Largest: SPY 14:45 32,445,065 → 1,482,190 (−95.4%), QQQ 11:15 62,254,615 → 1,084,932 (max rel −98.6%), XLK 09:45 3,157,665 → 938,154 (−70.3%). The large ones are the F-b inflated bars being corrected; others moved by tens of shares.
- **15m, sessions Nov 10–13: no change.**
- **1d, Monday: replaced.** Volume to a round hundred (SPY +1.79%, QQQ +2.37%, XLK +1.33%); QQQ Open and High by 0.01, XLK Low by 0.0001.
- **1d, Friday Nov 13: Volume revised a session later** (SPY +0.86%, QQQ +0.72%; XLK unchanged). A round-hundred daily volume is therefore not final either.
- **Not every F-b case was corrected:** SPY Nov 10 (15m sum / daily 1.35) and QQQ Nov 13 (1.35) still disagree. Still slice 7.

**Tue 01:55 → 09:00 ET: no value changed in any common row.**

**Limit for Wednesday's report:** each snapshot fetches `period="5d"`, so how far back daily revisions reach is visible only within five sessions (Wednesday's snapshot covers about Nov 11–17). A revision older than that cannot be seen by this probe.

**Wednesday's report (Kyle, 2026-11-17), expected per interval, not one number:** S for 15m prices and 15m volume separately; S for daily bars, including whether Monday's daily bar changes again on Tuesday night and how far back daily revisions reach; and, after each proposed S, the count of changed rows and the size of the changes, by field. Kyle decides from that whether post-S revisions are stored as dated versions (like macro) or flagged by validation. **Step 2 still waits.**

### Addendum 2026-11-17 (fourth) — daily look-back widened; revision policy for `bars` decided

- **Probe change, made at 09:40 ET, before the 16:01 ET run:** `docs/evidence/settle/probe.py.txt`'s daily fetch is now `period="3mo"`; the 15m fetch stays `period="5d"`.
  **Snapshots from 2026-11-17 16:01 ET onward carry about 3 months of daily bars; earlier ones carry 5 sessions.** A revision to an older daily date therefore becomes visible only from the 16:01 baseline onward, never against the three earlier snapshots.
  `compare.py.txt` diffs only rows present in both snapshots, so mixing the two periods is safe; its "rows only in one snapshot" line now names the widening.
- **Decided (Kyle), so step 2 is not blocked by the revision policy: `bars` holds the FIRST settled value, and it is never overwritten.**
  Whether later revisions are kept as dated versions in a separate table (like D2's `bar_total_return`) or only flagged by validation is **decided from a two-week tail measurement. Either answer leaves `bars` unchanged.**
  Consequence for the M2 gate's "re-ingesting identical payloads yields identical canonical rows": a re-fetch that returns a revised value does not change `bars` under either answer.
- **Gate for step 2:** Wednesday's report still sets S per interval (15m prices, 15m volume, daily). **Step 2's schema starts once Kyle has approved S for both 15m and daily. It does not wait for the two-week tail.**

### Addendum 2026-11-17 (fifth) — the two-week tail measurement is scheduled

**Kyle registered a Windows scheduled task, `FlowDesk-settle-daily`:** daily at 09:00 ET from 2026-11-19 through 2026-12-03, running the same `docs/evidence/settle/run.sh` (so the same probe: 15m `5d`, 1d `3mo`).
Read back 2026-11-17 (`Get-ScheduledTask`, read-only): start `2026-11-19T09:00:00`, every 1 day, end boundary `2026-12-03T09:30:00`, action `bash.exe …/docs/evidence/settle/run.sh`.
It follows `FlowDesk-settle-probe`, whose last trigger is 2026-11-18 09:00 ET. The tail decides whether post-S revisions are kept as dated versions or only flagged by validation; `bars` is unchanged either way.
**The snapshots land on this machine only until committed:** commit them as they arrive, not just at the end.

### Addendum 2026-11-18 — settle measurement: the S proposal per interval (S NOT set; Kyle's)

Evidence (`docs/evidence/settle/`): five snapshots, `compare-2026-11-18.txt` (consecutive diffs, `compare.py.txt`), and
`settle-by-s-2026-11-18.txt` from the new `settle_by_s.py.txt`, which also reads step 1(b)'s Monday 12:13 / 12:28 ET SPY fetches.
It brackets each revision of a **completed** bar as (previous look, next look], ages from the session's 16:00 ET close, then counts,
for each candidate settle point P, revisions certainly after P ("after"), possibly after ("straddles"), and the rows whose post-P
window was looked at twice ("tested", with the gap from P to the first look).

#### What ran and what didn't (MEASURED 2026-11-18, System event log and `Get-ScheduledTaskInfo`)

- **Tuesday's post-close points (16:01, 16:10, 16:20, 16:35, 17:05, 18:05 ET) and Wednesday 09:00 ET never ran.** The laptop slept
  15:08–18:54, 19:04–19:59 and 20:10–11:12 (Wed); the 16:01–18:05 and Wed 09:00 triggers did not wake it (wake source "Unknown").
- **The 20:00 trigger did wake it** (wake source names `FlowDesk-settle-probe`), but Docker Desktop did not come up within `run.sh`'s
  10-minute wait (`run.log` 01:10Z: `failed to connect to the docker API`), and the machine slept again at 20:10, when the script ended.
- **A substitute was taken by hand: Wed 2026-11-18 11:15 ET** (same `run.sh`, after starting Docker Desktop; in session, so
  Wednesday's rows are still forming; `settle_by_s.py.txt` drops observations made before a bar ended, `compare.py.txt` does not).
  It is the **first snapshot with 3 months of daily bars** (the 16:01 run that was to be the first never happened).
- **A fifth snapshot, Wed 11:18 ET, was not taken by hand:** `FlowDesk-settle-probe`'s StartWhenAvailable catch-up of the missed 09:00
  run (LastRunTime 11:18:17, result 0), which had been waiting for Docker since the 11:12 wake. Committed with the others.
  Being 3 minutes after the 11:15 one, it tests nothing about settling (`settle_by_s.py.txt` counts a row as tested only when its
  post-P looks are at least 12 h apart). **In-session, it shows SPY's 11:00 bar (ended 11:15) going from 735,252 to 15,549,598 shares
  within 3 minutes of ending** (XLK's 11:00: +6.75%): F-b's inflated volume appears on a just-completed bar, not only later.
- **Consequence:** the 16:00–18:26 window is unobserved for every session, and **Tuesday's session has one look only, so it measures
  nothing.** Night-1 behaviour (the first overnight after a session) is observed for **one session (Monday 11-16), three symbols.**
- **Risk to the two-week tail (`FlowDesk-settle-daily`, from 2026-11-19 09:00):** same settings as the probe task (WakeToRun,
  StartWhenAvailable, DisallowStartIfOnBatteries, StopIfGoingOnBatteries, Interactive). The same failure is expected unless Docker
  Desktop is running before 09:00. Not changed: the task is Kyle's.

#### Findings (MEASURED, from the five snapshots and the two midday fetches)

- **15m prices: no revision of a completed 15m bar's price observed at any age after the close** (earliest look close+2h26, Monday;
  390 rows over five sessions, but only Monday's looked at within hours). 16:00–18:26 unobserved.
- **15m volume: revised once, in night 1, never again.** Monday's 51 rows changed in (close+2h26, close+9h55]; none changed in
  (+9h55, +17h00] or (+17h00, +43h15]. Friday 11-13's rows did not change in its night 2 (Mon night) or night 3 (Tue night).
  Sizes: 22 rows are the F-b inflated bars corrected (−49.6% to −98.6%, max abs 61.2 M shares, QQQ 11:15); the rest move by
  under 0.5% (median of all 51: 0.14%). In-session, a completed bar's volume was seen changing up to 28 min after it ended (F-a).
- **Daily: revised in night 1 AND night 2, not in night 3.**
  - Night 1 (Monday's bar, Mon night): Volume all three (SPY +1.79%, QQQ +2.37%, XLK +1.33%; to round hundreds); prices by at most
    0.01 (QQQ Open, High) and 0.0001 (XLK Low).
  - **Night 2, Volume only:** Monday's bar again on Tue night, bracket (Tue 09:00, Wed 11:15] (SPY +0.24%, QQQ +1.81%, XLK +0.10%;
    still round hundreds); Friday's bar on **Mon** night, bracket (Mon 18:26, Tue 01:55] (SPY +0.86%, QQQ +0.72%, XLK none).
    **Friday's revision followed the next session, not the calendar,** so S is counted in sessions, not hours.
  - Night 3 onward: no change (Friday's bar on Tue night; Thursday 11-12's on Mon and Tue nights). Tested on 9 rows, 3 sessions.
  - **Every revision whose bracket closes before Wednesday fell between 18:26 and 01:55 ET; none in 01:55–09:00.** That the Tuesday-night
    revision also fell before 09:00 Wed is ASSUMED from this (its bracket reaches 11:15).
- **How far back daily revisions reach: unmeasured beyond five sessions.** Only one 3-month snapshot exists; the tail measures it.

#### Proposal per interval (Claude's; NOT set. Settle point P for session D, in ET, counted in sessions)

| Interval | Proposed P | Margin over the last observed revision | After P (certain / possible) | Tested |
|---|---|---|---|---|
| 15m prices | **09:00 on D+1** (same as volume: a `bars` row stores prices and volume together, so a row settles at the later of the two) | none observed at all after close+2h26 | 0 / 0 | 390 rows; Monday from P+0h |
| 15m volume | **09:00 on D+1** | ≥ 7h05 past the latest bracket end (01:55) | 0 / 0 | 390 rows; Monday from P+0h, Friday from P+9.4h |
| Daily | **09:00 on D+3** | one full session and night past night 2 | 0 / 0 | 9 rows (11-10, 11-11, 11-12); Monday's D+3 is 11-20 |

Counts and sizes at the other candidates (`settle-by-s-2026-11-18.txt`):
- 15m volume at close+2h25: **51 rows after** (max rel −98.61%, median 0.14%); plus 1 straddling (SPY 12:00, +4.63%, in session). At D+1, D+2, D+3: 0 / 0.
- 15m prices: 0 / 0 at every candidate.
- Daily prices at close+2h25: 2 rows after (Open, High, Low; max abs 0.01). At D+1 and later: 0 / 0.
- Daily volume at close+2h25: 5 rows after (max rel 2.37%, median 1.33%); at **D+1 09:00: 5 rows after** (max rel 1.81%, median 0.72%: the
  night-2 revisions); at **D+2 09:00: 0 after, 3 straddling** (the Tuesday-night bracket; 0 if the ASSUMED overnight timing holds);
  at D+3: 0 / 0.

**For Kyle to weigh (not decided):**
1. **Daily latency.** P = D+3 means a session's daily bar reaches `bars` three sessions later (Monday's on Thursday morning); D+2 means two.
   Every daily read and backtest reads only `bars`. The cost of a shorter P is volume only: prices settle by D+1 (max move 0.01).
   Shortening P for daily is possible only if a first-settled volume that later moves by up to ~2.4% (observed) is acceptable, or if the
   tail's answer (dated versions) absorbs it.
2. **Evidence is thin:** night 1 is one session, three large ETFs; weekend and holiday behaviour is one Friday. The tail (if it runs) adds
   about ten sessions of night-2/night-3 evidence for daily and none for 15m night 1 except where a snapshot lands both before and after it,
   which a 09:00-only schedule never does (it brackets a whole close-to-open span).
3. **The P rule needs `trading_sessions` for D+k**, which the seed already holds.

**State: S proposed, NOT set. Step 2's schema has NOT started; it starts once Kyle approves S for 15m and daily.**

### Addendum 2026-11-18 (second) — Kyle's decision: S is set (MEASURED 2026-11-18)

Written the turn it was given. **S is MEASURED 2026-11-18** (five snapshots and two midday fetches; `docs/evidence/settle/settle-by-s-2026-11-18.txt`).
Counted in **sessions**, not calendar days (Friday's daily bar was revised after Monday's session, not over the weekend); D+k is the k-th
session after D in `trading_sessions`. All times ET.

- **15m bars: settle point = 09:00 on D+1** (the next session). Prices and volume together: a `bars` row settles at the later of the two.
  **Zero changes after it in 390 rows.** Limits: rests on **one session's night 1 (Monday 2026-11-16) and three symbols** (SPY, QQQ, XLK);
  **the 16:00–18:26 window is unobserved.**
- **Daily bars: settle point = 09:00 on D+2.** Prices are final by D+1 (night-1 moves of at most 0.01). Only volume revises after that,
  by 0.1–1.8% (night 2). At D+2: 0 certain revisions after it, 3 straddling (Monday's night-2 revision, ASSUMED overnight like every
  other bracketed revision, so before Wednesday 09:00).
  **D+3 rejected (Kyle):** it delays every daily read by a session to guard against a revision measured on 9 rows.
  **Reopen and move to D+3 if the two-week tail shows post-D+2 revisions are frequent.**
- **Principle (Kyle): S controls freshness, not correctness.** The first settled value, with `available_at` = the settle point, is always
  a true record of what was known then. Revisions after S are handled by the pending revision policy (dated versions or validation flags,
  decided from the tail), and `bars` does not change either way.
- **The two-week tail:** `run.sh`'s Docker wait goes from 10 to 30 minutes (60 × 30 s). Kyle has set the PC not to sleep on mains power
  until 2026-12-03, so the tail does not rely on wake timers, which fired once in seven tries (Kyle's count). **Each 09:00 snapshot also
  re-tests the 15m S for the previous sessions** (it is a look after D+1 09:00 for every earlier session in the 5-day window).
- **Finding for the milestone that builds the provisional table, recorded in IDEA-045:** in session, a just-completed 15m bar's volume
  jumped about 20× within 3 minutes of the bar ending (SPY 11:00 on 2026-11-18, 735,252 → 15,549,598), and such inflated volumes are
  corrected overnight (Monday: 22 bars, −50% to −99%). **Provisional intraday volume is unreliable by up to an order of magnitude**; any
  intraday computation that uses volume must treat it that way. Prices showed no such problem.

**Next: step 2's schema, proposal only. No migration until Kyle approves it.**

### Step 2 proposal (2026-11-18) — the price schema. PROPOSAL, NOT BUILT; waiting on Kyle

Nothing below is migrated. Numbers are MEASURED (date, how) or ASSUMED, per rule 10.

#### Measured first: one table or two, and the chunk interval (MEASURED 2026-11-18)

`SCENARIO=step2 bash infra/bench-bars.sh` (new scenario in the step 1(a) harness, same throwaway container, both disk guards; this run
used about 2.0 GB of the VM disk). Evidence: `docs/evidence/2026-11-18-bars-step2-benchmark.txt`. TimescaleDB 2.31.0 / PG 16.15,
synthetic data, uncompressed, median of 5 `EXPLAIN ANALYZE`, PK plus the hypertable's default time index only.
The mixed table reproduces the real collision: **a daily bar's instant is its session's 09:30 open, the same instant as the first 15m bar.**

| Table | Rows | Chunk | B/row | Latest per symbol (ms) | 1 symbol, 30 d | 1 symbol, all | Cross-section |
|---|---|---|---|---|---|---|---|
| daily only, 24 sym, 700 d | 12,024 | 7 d (101 chunks) | 755.6 | 2.35 | 4.98 | 3.27 | 0.047 |
| daily only | 12,024 | 28 d (26) | 430.6 | 0.49 | 1.84 | 1.34 | 0.044 |
| **daily only** | 12,024 | **365 d (2)** | **253.4** | **0.44** | **0.98** | **0.56** | 0.054 |
| 15m only, 24 sym, 365 d | 162,888 | 7 d (53) | 286.7 | 0.92 | 3.12 | 7.91 | 0.049 |
| **15m only** | 162,888 | **28 d (14)** | **250.3** | **0.69** | **2.20** | **6.68** | 0.061 |
| MIXED, 24 sym, 1d + 15m | 174,912 | 7 d (101) | 289.3 | 1d 1.48 / 15m 1.50 | 3.82 / 4.28 | 3.76 / 9.05 | 0.061 / 0.054 |
| MIXED, 500 sym, 1d + 15m | 3,644,000 | 7 d (101) | 242.3 | 1d 6.99 / **15m 43.1** | 3.96 / 6.65 | 4.68 / 31.6 | 0.240 / 0.194 |

- **The cross-section in a mixed table is fine**: 0.05 to 0.24 ms, correct row counts (24, 500), via the time index plus the `interval` filter.
  So step 1(a)'s result (no `(interval, ts)` index needed) **holds for a mixed table too**, and the cross-section does not decide the question.
- **What differs is the chunk interval.** One hypertable has one. Daily bars want long chunks (365 d: about a third of the 7 d size on disk, every
  read under 1 ms); 15m wants about 28 d. A mixed table must use the 15m size, and its daily rows then sit at about 120 a chunk.
- At 500 symbols (Phase 2's scanner size, ASSUMED) the mixed table's 15m latest-per-symbol is 43 ms, against 4.2 ms for a 15m-only table of
  3.4 M rows at step 1(a) (a different run; not a controlled comparison).
- **A first run was discarded as an artifact and is not in the evidence file:** its 15m history ended 335 days before the daily history, so
  15m reads walked empty chunks (61 ms). The fill now puts the 15m history at the end, as it will be in reality (daily backfilled 2 years,
  15m from go-live).

#### Recommendation: two tables

**`bars_daily` and `bars_intraday`, both settled, both insert-only.** Reasons, in order:
1. They need different chunk intervals (measured above).
2. They have different settle points (D+2 vs D+1) and write paths.
3. Total return exists for daily only: 15m `Adj Close` equals `Close` in all 1,842 15m rows across the five settle snapshots, while daily
   differs in 68 of 198 rows of the 3-month window (MEASURED 2026-11-18, the snapshots).
4. The 60-day limit and the unrecoverable-gap record are intraday concerns.

**This departs from §8's single `bars` (with an `interval` column): flagged, not silently reinterpreted.** `bars_intraday` keeps `interval`
(CHECK `'15m'` only) so 30m or 1m can join later without a new table. If Kyle prefers one table, the cross-section is measured fine; the cost
is daily rows on 28-day or 7-day chunks.

#### `bars_daily` (hypertable, chunk 365 days)

| Column | Type | Notes |
|---|---|---|
| `symbol_id` | BIGINT NOT NULL FK `symbols.id` | `symbols.id` is BIGINT (MEASURED 2026-11-18, `information_schema`) |
| `effective_at` | TIMESTAMPTZ NOT NULL | the session's `opens_at` (D5). **Named by the binding vocabulary, not D5's `ts`**: Q2 |
| `o_raw`, `h_raw`, `l_raw`, `c_raw` | NUMERIC NOT NULL | as traded (D3 b): live, or adjusted × later split ratios. The provider's float by its shortest repr, no rounding (Q7) |
| `v_raw` | BIGINT NOT NULL | as traded: adjusted volume ÷ later split ratios (Q6) |
| `raw_basis` | TEXT NOT NULL, CHECK IN (`live`, `reconstructed`, `unreconstructed`) | D1. `live` = no split after the session at fetch time; `reconstructed` = a later split was multiplied back |
| `source` | TEXT NOT NULL | `'yfinance'` |
| `feed` | TEXT NOT NULL | `yfinance.daily` for the poll, `yfinance.daily.backfill` for the backfill, so a reader can tell them apart (Q4) |
| `venue_scope` | TEXT NOT NULL, CHECK IN (`provider_default`) | D1: never `consolidated` until measured; widening the CHECK is a migration |
| `available_at` | TIMESTAMPTZ NOT NULL | **the settle point, 09:00 ET on D+2** (S, MEASURED 2026-11-18). CHECK `available_at > effective_at`: a cheap guard against an in-session value, safe here (unlike macro, where a value can be known before its period) |
| `ingested_at` | TIMESTAMPTZ NOT NULL DEFAULT now() | never used for point-in-time filtering |
| `ingestion_run_id` | BIGINT NULL FK `ingestion_runs.id` ON DELETE SET NULL | as `macro_metrics` |

**Key: PRIMARY KEY (`symbol_id`, `effective_at`).** No other index (measured). **Immutable, enforced by the database** with the `macro_metrics`
trigger pattern (UPDATE, DELETE and TRUNCATE refused; only `ingestion_run_id` may go to NULL). That is what "`bars` holds the first settled value
and is never overwritten" means in DDL. A re-fetch inserts with ON CONFLICT DO NOTHING (`rows_written` counts real inserts, so a re-run writes 0);
a re-fetch that disagrees with a stored row is a validation failure (D3), detected in code, never an overwrite.

**Dropped from §8's `bars`, each a departure, flagged:** `c_split_adj`, `v_split_adj`, `adjustment_factor` (D3 b derives adjusted values on read
from `splits`; storing them would store the rewritten value D3 exists to avoid); `dollar_volume` (derived from `c_raw × v_raw`, no M2 consumer);
**`c_total_return`, Q3.**

#### `bars_intraday` (hypertable, chunk 28 days)

The same columns as `bars_daily`, plus **`interval` TEXT NOT NULL CHECK IN (`15m`)**. **Key: PRIMARY KEY (`symbol_id`, `interval`, `effective_at`)**,
§8's shape. `effective_at` = the bar's open instant (open-labelled, MEASURED 2026-11-16). **`available_at` = 09:00 ET on D+1.** `feed` =
`yfinance.15m`. Immutable by the same trigger. Not built here: the provisional table (IDEA-045's milestone rule).

#### `bar_total_return` (plain table; D2, now daily only)

`symbol_id` FK, `effective_at` TIMESTAMPTZ, `revision` INT NOT NULL DEFAULT 0, `value` NUMERIC NOT NULL, `available_at`, `ingested_at`, `source`,
`ingestion_run_id`. **PRIMARY KEY (`symbol_id`, `effective_at`, `revision`)**, immutable trigger, as `macro_metrics`.
Revision 0's `available_at` is the bar's settle point; a later revision's is the fetch that saw it (dated by the poll, because no provider vintage
exists: the ADR-0003 F1 situation). Plain table, not a hypertable: at most about 48,000 rows a year (ASSUMED, the plan's figure), following the
`macro_metrics` precedent. Written in the same transaction as the bar (D2).

#### `splits` (plain table; D3 b)

`symbol_id` FK; **`effective_at` DATE** (the exchange-local session date the split takes effect: a date, like a macro period); `ratio` NUMERIC
NOT NULL CHECK `ratio > 0` (10.0, 2.0; a reverse split is below 1); `available_at` TIMESTAMPTZ NOT NULL; `ingested_at`; `source`; `ingestion_run_id`.
**PRIMARY KEY (`symbol_id`, `effective_at`).** Immutable trigger: a re-fetch reporting a different ratio for the same date is a validation failure,
never an overwrite.
- **Kyle's "first-seen timestamp" is `ingested_at`**: the table is insert-only, so a row's write time is when we first saw it.
- **`available_at` = the effective session's `opens_at`.** yfinance gives no announcement date; a split is certainly known when it takes effect.
  With that, **the adjusted read as of T uses `splits.available_at <= T`**, the same filter as every other table, and it is exactly Kyle's rule
  "only splits effective on or before T".
- Reference values for step 4's tests: NVDA 2024-06-07 rebuilds to 1,208.88; XLK 2025-12-04 to 291.07; XLK 2025-12-05 stays 146.60.

#### `bar_gaps`: the unrecoverable-gap record (plain table)

`id` BIGINT identity PK; `symbol_id` FK; `interval` TEXT CHECK IN (`1d`, `15m`); **`missing_from`, `missing_to` TIMESTAMPTZ NOT NULL, half-open
`[missing_from, missing_to)` over bar open instants**, CHECK `missing_to > missing_from`; `recorded_at` TIMESTAMPTZ NOT NULL DEFAULT now();
`ingestion_run_id` FK (the run that found it) ON DELETE SET NULL; `resolved_at` TIMESTAMPTZ NULL. **UNIQUE (`symbol_id`, `interval`,
`missing_from`)**, so a re-run cannot record the same gap twice.
- **Two columns, not a range type**: the `universe_membership` `valid_from`/`valid_to` precedent. An exclusion constraint against overlapping
  ranges would need `btree_gist`, a new extension (0003 declined it for the same reason).
- **Never deleted; resolving sets `resolved_at` once.** A trigger refuses DELETE, TRUNCATE and any UPDATE except `resolved_at` from NULL to a
  value (and `ingestion_run_id` to NULL).
- `recorded_at`, not `ingested_at`: a gap is a fact about our own data, not a provider observation (the `universe_membership` tripwire's reasoning).
- **The gap is computed against `trading_sessions`**, so holidays and early closes are never gaps. The limit is 59 calendar days on `start=` (decided).
- Expected use: intraday. A daily gap is reachable through the backfill's deep history, so a daily row would mean the backfill itself failed.

#### `universe_membership.close_reason` (D4, as decided 2026-11-15)

`ALTER TABLE universe_membership ADD COLUMN close_reason TEXT NULL`, plus `CHECK ((valid_to IS NULL) = (close_reason IS NULL))` and
`CHECK (close_reason IN ('delisted', 'merged', 'removed_by_operator'))`.
**Confirmed against the live table (MEASURED 2026-11-18, dev database): 24 rows, 0 with `valid_to` set**, so both CHECKs go on without a backfill.

#### Also step 2 (from the plan), not schema

24 `provider_mappings` rows for yfinance, through the seed (insert-only), not the migration. MEASURED 2026-11-18: 0 exist; alembic head is 0009.

#### Migrations and tests

`0010` the price tables (`bars_daily`, `bars_intraday`, `bar_total_return`, `splits`), `0011` `bar_gaps`, `0012` `close_reason`. Each with column
comments, a downgrade, the migration smoke and `alembic check`. Tests: every trigger refuses UPDATE, DELETE and TRUNCATE and allows only its
carve-out; every CHECK; **rule 9 for every keyed write** (a second symbol whose rows would win every ordering, left exactly as it was, checked by
mutation; `bars_intraday` cannot yet have a second interval value, so the second key is a symbol).

#### Questions for Kyle (each blocks the migration; recommendations, not decisions)

1. **One table or two.** Recommend two (above).
2. **`ts` or `effective_at`.** The vocabulary entry (IDEA-034, settled 2026-11-11) binds names on every observation table and says `bars`
   "does not re-decide it"; D5 wrote `ts`. Recommend `effective_at` (an instant here, a DATE in `macro_metrics`, as that entry already allows).
3. **`c_total_return`: two decisions conflict.** D2: "`bars.c_total_return` holds the latest vintage". 2026-11-17: "`bars` holds the FIRST settled
   value and is never overwritten". Both cannot hold. Recommend **no `c_total_return` column on `bars_daily`**: total return lives only in
   `bar_total_return`, which also removes D2's "two homes for one number" risk.
4. **`available_at` for backfilled rows.** No vintage exists for a 2-year backfill. Recommend the settle point (D+2 09:00) like the poll, with
   `feed` saying `backfill`; its hindsight is bounded by post-S revisions, which the tail is measuring. The alternative, the fetch instant, is
   honest but makes all history invisible to any replay before 2026. **It is a statement about what was known, so it is yours.**
5. **Database-enforced immutability on `bars_*`** (the `macro_metrics` triggers). Recommend yes.
6. **Volume reconstruction exactness (ASSUMED):** adjusted volume ÷ ratio is assumed to be an integer. Step 4 checks it on the five 2025-12-05
   splits; a non-integer fails the symbol and is never rounded.
7. **Prices stored as the float's shortest repr** (yfinance sends float32-looking values such as 749.6599731445312), never rounded. Recommend yes.
8. **Not schema, but it decides whether `bar_total_return` ever gets a revision 1:** the gap-driven poll fetches only from the last stored bar,
   so a dividend that rewrites old `Adj Close` is never seen. Detecting it needs a periodic history re-fetch. That is step 3/4's; raised now.
9. **15m across a split (ASSUMED):** intraday prices are assumed split-adjusted like daily. No split falls inside the 60-day window now, so it
   cannot be measured; the client reconstructs from `splits` either way.

**State: S set. Step 2 PROPOSED, not built. No migration until Kyle approves.**

### Addendum 2026-11-18 (third) — Kyle's decisions on the step 2 proposal

Written the turn they were given.

- **Two tables: APPROVED.** `bars_daily` (365-day chunks) and `bars_intraday` (28-day chunks, `interval` limited to `15m` for now).
  The departure from §8's single `bars` is **IDEA-046** (`docs/SPEC-DEFECTS.md`), citing the step 2 benchmark, for the next correction release.
- **The time column is `effective_at`**, per the settled vocabulary. **Terminology correction: D5's `ts` was shorthand.** Every D5 rule reads
  with `effective_at` for `ts` (the bar's open instant; a daily bar's is its session's `opens_at`).
- **No total-return column on `bars_daily`.** Total return lives only in `bar_total_return`, with revisions. **This supersedes D2's
  `bars.c_total_return`** and resolves its contradiction with "first settled value, never overwritten". **"Current total return" is the latest
  revision there.**
- **Backfill `available_at` = the settle point, a RECORDED EXCEPTION to the unifying rule** (`available_at` = when the value became knowable).
  - Rationale (Kyle): market bars are not published later like macro figures; the trades were public at the session close. Only provider corrections
    are uncertain, and those are measured (prices: none observed after night 1; volume: up to about 2% so far, bounded further by the two-week tail).
  - **Limitation: backfilled values may include corrections made after the settle point.**
  - **Every backfilled row carries a backfill `feed`, so a strict replay can exclude them.**
  - Rejected: the fetch instant, because no replay before 2026 could see any history.
- **`splits.available_at` = the open of the effective day: APPROVED. First-seen is `ingested_at`.**
- **Dividends and late corrections: one periodic history re-fetch job, planned for step 3 or 4.** It re-fetches trailing daily history and compares
  against the stored first-settled values. It feeds the revision policy (late volume corrections), `bar_total_return` (dividend rewrites) and `splits`
  (new splits). Frequency and window are decided when it is built. (This answers the proposal's question 8.)
- **The other open questions: Claude takes its own recommendation unless one changes a recorded decision.** Checked; none does:
  - Q5, database-enforced immutability on `bars_daily`/`bars_intraday`: **yes**, the `macro_metrics` triggers. It is the DDL form of "never overwritten".
  - Q6, volume reconstruction exactness: **ASSUMED exact; step 4 checks it on the five 2025-12-05 splits; a non-integer fails the symbol, never rounds.**
    Consistent with D3 ("volume is divided by the same ratios").
  - Q7, prices as the float's shortest repr, never rounded: **yes.** Consistent with D3 ("the rebuilt values inherit the provider's rounding").
  - Q8: answered by Kyle (the re-fetch job above).
  - Q9, 15m across a split: **ASSUMED split-adjusted like daily; the client reconstructs from `splits` either way.** Not measurable now (no split
    inside the 60-day window).

**Then: build step 2** (migrations, triggers, comments, rule 9 tests, mutation checks, container gate).

### 2026-11-18 — M2 slice 6 step 2 built: the price schema (migrations 0010–0012)

Built as approved (addendum 2026-11-18 third). Alembic head is now **0012**.

- **`0010_price_tables`**: `bars_daily` (hypertable, 365-day chunks, PK `(symbol_id, effective_at)`), `bars_intraday` (hypertable, 28-day chunks,
  PK `(symbol_id, interval, effective_at)`, `interval` CHECK `'15m'`), `bar_total_return` (plain, PK `(symbol_id, effective_at, revision)`), `splits`
  (plain, PK `(symbol_id, effective_at DATE)`, `ratio > 0`). CHECKs on the bars: `raw_basis` (three values), **`feed IN ('poll', 'backfill')`**,
  `venue_scope IN ('provider_default')`, `available_at > effective_at`. The hypertables are created with `create_default_indexes => false` plus a named
  plain btree on `effective_at` (TimescaleDB's DESC default cannot be declared on a model, so `alembic check` would report drift).
- **`0011_bar_gaps`**: identity PK, UNIQUE `(symbol_id, interval, missing_from)`, half-open `[missing_from, missing_to)`, CHECKs on interval,
  non-empty range and `resolved_at >= recorded_at`.
- **`0012_universe_membership_close_reason`**: the column plus the two-way CHECK and the three-value CHECK, as decided.
- **Insert-only triggers** (UPDATE, DELETE, TRUNCATE) on all four 0010 tables and on `bar_gaps`. **DECISION, one deviation from 0005's form, not its
  rule:** the function compares the whole row as `jsonb` minus `ingestion_run_id`, instead of 0005's hand-written column list, so a column added later
  is covered without anyone remembering to list it. The carve-out is the same (clearing `ingestion_run_id`, which ON DELETE SET NULL needs).
  `bar_gaps`' function also lets `resolved_at` go from NULL to a value, once.
- **Comments on every column and table**; each time column's comment starts `TIME COLUMN.` and says what the instant means, including the settle points
  (D+1, D+2) and the backfill exception. Models in `app/models/prices.py` carry the same literals (`alembic check` compares them).
- **`feed` is the closed pair `poll | backfill`** (DECISION, from Kyle's "every backfilled row carries feed = backfill"): a strict replay's
  `feed <> 'backfill'` cannot be defeated by a spelling. The proposal's `yfinance.daily.backfill` form is not used.

**Measured while building (MEASURED 2026-11-18, the tests on TimescaleDB 2.31.0):** a BEFORE TRUNCATE trigger on a hypertable fires (TRUNCATE is
refused), and the row triggers are cloned onto chunks (an UPDATE or DELETE addressed to a chunk table directly is refused too).
**Known ways around the triggers, all DDL, none a data path:** DROP TABLE, and TimescaleDB's `drop_chunks()` (drops chunk tables, no row trigger
fires). Nothing in FlowDesk calls `drop_chunks` (IDEA-044: no retention policy). Stated in 0010's docstring.

**Tests: `backend/tests/test_price_tables.py`, 125 tests.** Shape (columns, keys, hypertables and chunk intervals, indexes, comments), every CHECK both
ways, every trigger and its carve-out, the downgrade to 0009 and back. **Rule 9:** every key test has a second symbol whose rows would win every
ordering the key applies (the same instant and a later one, larger values; higher revisions; an earlier-recorded gap), and asserts those rows are
exactly as they were; the run-pointer test purges one run and asserts the other symbol's pointer is untouched; the gap-resolve and membership-close
writes are keyed and leave the other row alone.

**Mutation check: 38/38 caught** (`bash infra/mutation-check.sh m2-slice6-step2`, driver `backend/tools/mutate.py`; output
`docs/evidence/2026-11-18-step2-mutation-check.txt`). Each mutation breaks one snippet in a copy of `backend/` inside the container (the working tree is
never touched), runs only the tests named for it, and counts as caught only on a real test FAILURE with no ERROR, so a mutation that broke the
migration itself cannot pass for a catch. Only `test_price_tables.py` runs: `alembic check` would flag most schema mutations as drift, which would say
nothing about these tests. Covered: each key losing a column (5 tables), each CHECK loosened or removed, each trigger removed, the jsonb comparison
ignoring a column, the carve-out too loose and too strict, ON DELETE SET NULL removed, the chunk intervals, the default indexes, the comments.
**Not mutation-testable yet:** `bars_intraday`'s `interval` in the key (only one value is allowed, so no second interval can exist to collide).

**Gates:** `ci-checks.sh lint` passes (ruff, format, mypy over 119 files, banned phrases). `ci-checks.sh test`: **807 passed, 0 failed** (2026-11-18, third run). Two earlier runs failed: the first on two `test_reference_tables.py` tests that
0012 changes correctly (the pinned column list gains `close_reason`; a hand-closed interval must now carry a reason, so the test sets
`removed_by_operator`; what it checks, that the seed never reopens a closed interval, is unchanged); the second on
**`test_task_heartbeat.py::test_a_task_longer_than_three_intervals_keeps_its_heartbeat_advancing`, a PRE-EXISTING INTERMITTENT FAILURE, not caused
by this step**: under full-suite load a read of `task_runs.heartbeat_at` went backwards (17:30:37.302 then 17:30:36.848). It passed 5 of 5 alone and in
the other two full runs. Not investigated or fixed here (out of scope); flagged for Kyle.
The dev database was rebuilt and migrated to 0012 (`docker compose up -d`; `/health/ready` 200; the 24 memberships untouched, `close_reason` NULL).

**Not done here, by design:** no ingest writes these tables yet (steps 3–4), the 24 yfinance `provider_mappings` (step 3, through the seed), the
periodic history re-fetch job (step 3 or 4), the operator command that sets `close_reason`.

### 2026-11-18 — the heartbeat flake: the cause is this machine's wall clock, and the fix is in the tests

`test_task_heartbeat.py::test_a_task_longer_than_three_intervals_keeps_its_heartbeat_advancing` failed once in the step 2 gate (a `heartbeat_at` read
went from 17:30:37.302 to 17:30:36.848). Kyle: diagnosis first; a flaky test in the gate is a bug, never a re-run.

**Diagnosis (each of Kyle's three questions):**
- **Where the timestamp is computed:** in Python, `datetime.now(UTC)` (`app.tasks.runs.utcnow`), through the injected `clock`, for the insert, every beat and
  the final write. Postgres's `now()` is never used; it would not help, because Postgres runs in the same VM on the same kernel clock.
- **Two writers racing:** no. The backward read happened during the body, before any final write; the heartbeat thread is the only writer and is
  sequential; the scratch database held one row.
- **A timestamp computed before a slow UPDATE landing after a later one:** impossible with one sequential writer. And the bad value (36.848) is EARLIER
  than the fixture's own first log line (36.900), written by the same process before the row existed. No ordering of writes can produce that; only a
  clock that went backwards can.

**Cause, MEASURED 2026-11-18 (`docs/evidence/clock-step-probe.py.txt`, CLOCK_REALTIME against CLOCK_MONOTONIC every 2 ms in a container):**
**Docker Desktop's WSL2 VM steps the wall clock back about 2.2 to 2.5 s every 30 s**, idle (3 steps in 95 s) and under the full suite (11 in 330 s,
worst 2.48 s). Kernel `5.15.167.4-microsoft-standard-WSL2`, clocksource `tsc`. Compared with the Windows clock (coarse: each reading bracketed within
about ±0.8 s) the VM clock runs about 8% fast between steps and stays within roughly 0 to −2.5 s of it. ASSUMED explanation, not verified: a
mis-calibrated TSC in the VM, corrected by the host's periodic time sync.

**Reproduced before the fix:** the unchanged test run 150 times with the probe alongside (`docs/evidence/heartbeat-repeat.sh.txt`):
**5 failed, 145 passed. Every failing iteration's end timestamp is earlier than its start, and each straddles a step the probe recorded**; the 2 steps
that caused no failure fell outside a test body (`docs/evidence/heartbeat-repeat-before.txt`).

**Fix: the test, because the false assumption lived there.** It asserted `beats == sorted(beats)` over real `datetime.now()` readings, i.e. that the OS
wall clock is monotonic, which on this machine it is not. It now injects `tests/clocks.py`'s `stepless_clock()` (anchored once to the real clock, then
advanced by `time.monotonic()`), so it pins what the code guarantees: each beat written from the clock, in order, by the one thread. **After:
150 of 150 passed across 7 measured steps** (`heartbeat-repeat-after.txt`).

**`GREATEST(heartbeat_at, new)` rejected, and pinned by a new test** (`test_a_clock_step_backwards_is_written_as_is_never_held_at_the_maximum`, 50 of
50 passed, `heartbeat-repeat-after-step-test.txt`): it would mask the step and turn a FORWARD clock error into a sticky one (a clock an hour ahead,
corrected, would keep a dead task looking alive for that hour). A backward step costs at most ~2.5 s of apparent age against a 120 s freshness
threshold, judged on the same clock. Mutation-checked: `bash infra/mutation-check.sh heartbeat-clock` applies GREATEST to the beat and the new test
catches it (1/1).

**Same class, found by grepping the tests:** `test_ingest_runner.py::test_a_later_failure_does_not_erase_the_last_success` asserts
`last_error_at >= last_success_at` for two runs milliseconds apart: the same latent flake (never observed). It now uses one `stepless_clock()` for
both runs; `run_feed` already takes a `clock`. Gate after both: **808 passed**, lint clean (120 files).

**Flagged for Kyle, NOT changed (a design change, not a flake fix):** `/health/providers` derives `last_attempt_failed` from
`last_error_at > last_success_at` (`app/services/health.py`). On this clock, two attempts less than ~2.5 s apart can be ordered wrongly. Attempts on
one feed are normally minutes apart, so the practical risk is small, but the inference orders events by wall clock, which this machine does not
support. The robust form records the last attempt's outcome directly instead of inferring it.

**Environment finding, for every later slice:** on this machine two wall-clock instants less than ~2.5 s apart cannot be ordered, and a duration
measured by the wall clock runs ~8% long. Nothing in the design today depends on that precision (heartbeat 120 s, settle points hours, FRED 72 h).
**But the rate limiter's spacing is a Redis key TTL on the same VM clock, so a configured spacing is about 8% shorter in real time** (step 3's yfinance
budget must allow for it). Whether to fix the VM clock (Docker Desktop / WSL settings) is Kyle's; it is not changed.

### 2026-11-18 — recorded: `bars_intraday`'s `interval` key column has no mutation test (Kyle)

While `ck_bars_intraday_interval` allows only `'15m'`, no test can put two intervals side by side, so dropping `interval` from `bars_intraday`'s primary
key would pass every test (the one gap in step 2's 38/38). **Rule: whoever widens that CHECK adds, in the same commit, a rule 9 test with a second
interval whose rows would win the ordering, and the matching mutation in `backend/tools/mutate.py`.** Written beside the CHECK in
`app/models/prices.py`, in the mutation suite, and in CLAUDE.md.

### 2026-11-18 — step 3 STOPPED at the licence gate (yfinance's dependency tree); nothing of step 3 committed

`yfinance==1.8.0` was pinned and locked (`bash infra/lock-deps.sh`), then the gates were run. **Reverted, not committed**: the licence gate fails, and
IDEA-027 makes every new allow-list entry the owner's decision. Re-adding is the two lines in `requirements.txt` plus `lock-deps.sh`.

**MEASURED 2026-11-18:**
- **Licence gate: 73 packages, 4 not allowed.** All four are RUNTIME (they ship in the image). The licence text was read from each wheel's metadata
  and licence file:

| Package | Via | pip-licenses string | What the licence file says |
|---|---|---|---|
| certifi 2026.10.23 | curl-cffi, requests | `Mozilla Public License 2.0 (MPL 2.0)` | MPL-2.0 (a CA bundle). Weak copyleft, the `pathspec` precedent (`PACKAGE_EXCEPTIONS`), but that one is dev-only |
| cffi 2.1.1 | curl-cffi | `MIT-0` (License-Expression) | MIT No Attribution: MIT minus the notice requirement |
| peewee 4.5.3 | yfinance | `UNKNOWN` (no licence metadata at all) | MIT text ("Permission is hereby granted, free of charge…"), Copyright (c) 2010 Charles Leifer |
| protobuf 7.36.2 | yfinance | `3-Clause BSD License` | BSD-3-Clause text, Google Inc.; an allowed licence under a spelling the allow-list does not have |

- **Vulnerability audit: no known vulnerabilities** in any of the three locks.
- **arm64 (QEMU, not hardware): the lock installs with binary wheels only (`--only-binary=:all:`) and `curl_cffi` 0.17.0, `yfinance` 1.8.0 and
  `pandas` 3.1.1 import.** The lock moves numpy to 2.5.4; its licence expression must still match the exact one IDEA-027 reviewed (not checked,
  since the gate stopped first on these four).

**For Kyle, to decide together with the licence entries (none chosen):**
1. **The four entries.** certifi needs a per-package MPL exception (and this one ships, unlike pathspec); cffi needs `MIT-0`; peewee needs an
   expression exception keyed to `UNKNOWN` for that package after reading its MIT file (the numpy pattern); protobuf needs the spelling
   `3-Clause BSD License`, globally or per package.
2. **"Stored errors are `<kind>:<Class>` only."** Recorded today (HEALTH.md, slice 5): `providers_health.last_error` is exactly `<kind>:<Class>`;
   `ingestion_runs.error` is `<kind>:<Class>: <text we wrote>`, never the library's; and D4 requires the run to NAME the dead symbols, which only
   the second form can do. Claude reads the instruction as "nothing the library says is stored" (fixed-text exceptions, as the FRED client). The
   literal reading would change HEALTH.md's format and contradict D4; flagged, not chosen.
3. **Rate budget vs the limiter's wait.** The budget from the measured floor is one 24-ticker batch per 900 s. The limiter refuses after waiting 60 s
   (`max_wait_seconds`), so a second request inside 15 minutes (the 15m batch after the daily one at the same settle time, or any retry) is refused
   with `budget_unavailable`, by design. Scheduling must space the feeds (step 6). Also: the spacing is a Redis TTL on the VM clock, which runs ~8%
   fast, so 900 s is about 830 s real, still far inside what was measured (batches 2 s apart).
4. **D4's `likely_gone` after 5 sessions**: proposed derivation from stored data, not a new table: a symbol whose last stored bar is 5 or more sessions
   behind the newest session any symbol in the batch stored. An outage that empties every symbol therefore never reads as 24 retirements.

### Addendum 2026-11-18 (fourth) — Kyle's decisions: the four licences, stored errors, the yfinance budget, likely_gone, two IDEAs

Written the turn they were given.

1. **Licences: all four approved, each in the narrowest form** (IDEA-027 addendum, `backend/tools/license_audit.py`): `MIT-0` globally (cffi);
   `3-Clause BSD License` as an alias of `BSD-3-Clause` (protobuf); peewee by a per-package exception keyed to its exact version 4.5.3, citing its
   MIT licence text (an upgrade must re-verify); certifi by a per-package MPL-2.0 exception, on condition it ships unmodified with its source public
   on PyPI (a commercial distribution warrants a proper licence review).
2. **Stored errors: nothing the library says is ever stored.** `providers_health.last_error` stays strictly `<kind>:<Class>`. `ingestion_runs.error`
   may carry FlowDesk's own fixed text after it (the dead symbols D4 names). HEALTH.md did NOT say exactly that: it described `error` as
   `<kind>:<Class>: <text>` with credentials removed, and the code matched it: `run_error` stored `str(exc)` for ANY exception, so a library
   exception that escaped a client's mapping would have had its text stored. **Fixed in code and document**: `run_error` keeps text only from
   FlowDesk's own `ProviderError`s (whose clients build fixed text); anything else is stored as `<kind>:<Class>` alone.
3. **yfinance rate budget: one 24-ticker batch per minute** (`RateBudget(60.0, 24)`). This corrects the earlier instruction of 900 s: step 1(b)
   MEASURED 10 batches 2 s apart with no throttling (2026-11-16), so 15 minutes was far stricter than the evidence and would make the daily and
   intraday feeds collide. **One per minute is 30x slower than measured; that safety factor is ASSUMED.** The VM's 8% fast clock is irrelevant at
   that spacing.
4. **D4 `likely_gone`: APPROVED as proposed.** A symbol whose last stored bar is 5 or more sessions behind the newest session any symbol stored. It
   prompts the operator and never retires a symbol on its own.
5. **Logged as IDEAs, not fixed:** IDEA-047 (`last_attempt_failed` can misorder two attempts under about 2.5 s apart on this machine) and IDEA-048
   (the VM clock: 8% fast, stepping back every 30 s; a dev-machine quirk, absent on a real server). Both in `docs/IDEAS.md`.

Then: restore the yfinance dependency, re-lock, run the licence gate and audit, and continue step 3 as specified.

### 2026-11-18 — M2 slice 6 step 3 built: the yfinance client

Built to the recorded decisions; nothing writes bars yet (the backfill is step 4, the poll step 6).

- **Dependency:** `yfinance==1.8.0`, hash-pinned (`requirements.lock`, curl-cffi 0.17.0, pandas 3.1.1, numpy 2.5.4). Licence gate 73 packages,
  0 not allowed (after the IDEA-027 addendum); vulnerability audit clean; **`ci-checks.sh arm64` passes** under QEMU, and its explicit import list
  now loads `_cffi_backend`, `curl_cffi.curl` (the compiled dependency), `yfinance` and the two new modules on every push.
- **`app/ingest/yfinance_client.py`:** one batch per call, `auto_adjust=False` and `prepost=False` always, grouped by ticker, actions for daily only;
  at most `max_batch` (24) distinct tickers; exactly one of `start` (poll) or `period` (backfill); a 15m `start` beyond 59 days is refused before
  calling. Library exceptions become ProviderErrors with fixed text (`from None`); one the client does not know passes through and is stored as
  `<kind>:<Class>` only.
  **Finding, MEASURED 2026-11-18 by reading yfinance 1.8.0: `yf.download` swallows every per-ticker exception, a rate limit and a network error
  included**, and returns an all-NaN group, so in the frame a rate-limited symbol looks dead. The client calls the private
  `yfinance.multi._download_impl` with its own `_DownloadCtx` to read those errors (to classify; never stored). A test pins that function's
  parameters against the installed version, so a yfinance bump that changes them fails in the gate.
- **`app/ingest/bars.py` (pure: no DB, HTTP or clock):** columns by name (six required; Dividends, Stock Splits, Capital Gains allowed; anything
  else is `schema_mismatch`); a naive daily index read as the session date and matched against the calendar, an aware one read in New York, a naive
  intraday index rejected; intraday bars only inside the session window (D5 iii); **unsettled bars excluded by the clock** (09:00 New York on D+2
  daily, D+1 15m); splits read from every row, settled or not, checked against stored splits (a disagreement fails the symbol, never overwrites);
  prices as the float's shortest repr × later split ratios, volume ÷ those ratios, a non-whole result failing the symbol; identical duplicates
  deduplicated, differing ones failing the symbol; a partly missing bar failing the symbol; dead symbols as all-NaN groups, classified by D4 as
  `EmptyToday` or `LikelyGone` (5 or more sessions behind the newest stored session); one run failure naming every failed symbol in FlowDesk's words.
- **Seed:** 24 `provider_mappings` (yfinance, `ticker`, the ticker itself), insert-only; a disagreeing active mapping is reported as drift, never
  rewritten.
- **Budget:** `RATE_BUDGETS["yfinance"] = RateBudget(60.0, 24)`.

**Fixtures recorded 2026-11-18 16:56 ET with 1.8.0** (`backend/tests/fixtures/yfinance/`, recorder `record.py.txt`): daily 3 months for the 24 plus a
dead ticker; the five 2:1 splits of 2025-12-05; NVDA's 10:1 of 2024-06-10; 15m 5 days for three plus the dead one.
**MEASURED from them:** volume divides exactly on all six splits (Q6 holds on every case available); Capital Gains is present on the 24 ETFs and
absent on NVDA (a stock), so it is allowed per ticker, not required; the dead ticker's group carries only the six price columns, all NaN, and
yfinance's soft error `No data found, symbol may be delisted`; the prices are float32 values widened to float64. **A consequence of Q7 (repr,
never rounded), recorded so it is not mistaken for a bug:** XLK 2025-12-04's adjusted Close is the float whose exact value is 145.535003662109375
and whose shortest repr is 145.53500366210938, so its rebuilt as-traded Close is 291.07000732421876, not 291.07000732421875 (D3: the rebuilt value
inherits the provider's rounding, here the repr's too). NVDA 2024-06-07 rebuilds to 1208.8800048828125 ("about 1,208.88", the D3 reference).

**Tests:** `test_yfinance_bars.py` (pure, against the fixtures), `test_yfinance_client.py` (the request, the call shape, the exception mapping, and
the two sinks read back from a real database through `run_feed`), seed mapping tests in `test_reference_tables.py`, the stored-error rule in
`test_ingest_errors.py`, the licence entries in `test_license_audit.py`. **Rule 9:** a second ticker's stored split must not reach the first; a
second ticker's older last bar must not decide the first's likely_gone; one symbol's broken data must leave the others' bars intact; a second
symbol's mappings (another provider) are untouched by the seed.
**Mutation check: 32/32 caught** (`bash infra/mutation-check.sh m2-slice6-step3`; `docs/evidence/2026-11-18-step3-mutation-check.txt`). One selector
first matched no test (pytest exit 5); the tool counted that as SURVIVED, as designed, and the test's cases were given explicit ids.

**Gate (2026-11-18):** `ci-checks.sh lint` passes (ruff, format, mypy over 125 files); `ci-checks.sh test` **872 passed, 0 failed**; `license` 73/0;
`audit` clean; `arm64` passes under QEMU. The dev stack was rebuilt and re-seeded: 24 yfinance mappings, each equal to its ticker; `/health/ready` 200.

**For step 4 and later, not done here:** writing `bars_daily`/`bars_intraday`/`bar_total_return`/`splits` (step 4's backfill, step 6's poll); the
periodic history re-fetch (step 3 or 4, decided); reading `provider_mappings` into the batch (the client takes yfinance symbols); the 15m feed must
run after the daily one, because intraday rows carry no `Stock Splits` column and rebuild only from stored splits (a split not yet stored would
leave a 15m bar labelled `live` but split-adjusted). That ordering is step 6's to enforce.

### Addendum 2026-11-18 (fifth) — Kyle: the private-API live check, and the 15m feed is self-contained

Written the turn they were given.

1. **A live check on `_download_impl`'s BEHAVIOUR, not just its signature** (`backend/tests/test_yfinance_live.py`). The signature test cannot prove
   `_DownloadCtx` still captures per-ticker errors, and the replayed fixtures would not notice if it stopped (they hold errors recorded when it
   worked). The live test calls Yahoo once with SPY and the known-dead `ZZZQXFAKE` and asserts that the dead ticker's error was captured in the
   context and classified as "no data" (parse does not raise; it is dead), and that SPY's rows came back and settle. **It runs only on a seeded
   development stack** (the database has active yfinance mappings; `tests/livedb.py::require_dev_stack_provider`) **and skips LOUDLY elsewhere**:
   CI's test job starts Postgres only and never seeds, so no live call is made from GitHub. MEASURED 2026-11-18: passes on the dev stack; on an
   unseeded, migrated database it skips with the live-data banner and `tools/junit_skips.py` allows and prints it.
   **This is THE CHECK TO RUN AFTER ANY yfinance UPGRADE:** `python -m pytest tests/test_yfinance_live.py -rs` on the dev stack (it also runs in
   `ci-checks.sh test` there).
2. **DECIDED (Kyle): the 15m feed is self-contained, not ordering-dependent. A STEP 6 REQUIREMENT.** The tables are insert-only, so a 15m bar stored
   split-adjusted but labelled `live` can never be corrected, and that cannot rest on a schedule convention. **Every 15m run fetches its own split
   check: a daily `actions=True` batch for the same symbols over the same window plus the next session, in the same run, before parsing any 15m bar.**
   Any split found and not yet stored is checked against stored splits under the existing rules (a disagreement fails the symbol, never
   overwrites) before a 15m bar is accepted. One extra batch per run, well inside the budget (one 24-ticker batch a minute). **This replaces the
   step 3 note "the 15m feed must run after the daily one"** (CLAUDE.md updated).

### 2026-11-18 — M2 slice 6 step 4 built and run: the 2-year daily backfill

`python -m app.bars_backfill [--symbols A,B]` (`app/bars_backfill.py`, storage in `app/services/bars_store.py`), the counterpart to
`python -m app.backfill`: an entry point, through `run_recorded` (task name `ingest.bars_backfill`) and `run_feed` (provider `yfinance`, feed
`bars_daily`), with a `backfill_runs` progress row (`yfinance.bars_daily`).

- **Writes** `bars_daily` (`feed = 'backfill'`, `available_at` = the settle point, the recorded exception), `bar_total_return` revision 0 (its
  `available_at` = the bar's settle point) and `splits` (`available_at` = the effective session's open), one transaction per batch, every insert
  ON CONFLICT DO NOTHING.
- **D3, a re-fetch never overwrites:** before inserting, each symbol's re-fetched bars are compared with the stored ones; if any raw price or
  volume differs, none of that symbol's rows are written and it fails (`RefetchMismatch`, kind `schema_mismatch`: DECISION, there is no validation
  kind until slice 7). A differing total return is counted, not failed (dividends rewrite Adj Close; later revisions are the re-fetch job's).
- **Batches of at most `max_batch` (24)**, each its own `run_feed` and ingestion run, so each takes its own rate-budget slot (several fetches in one
  body would go round the limiter). Found by the tests: 25 mapped symbols were refused as one batch. A failed batch does not stop the others; the run
  fails at the end naming every failed symbol. D4's `likely_gone` is judged against the newest session ANY mapped symbol stored, across batches.
- **Coverage per symbol** over the window: bars, first and last session, "younger than the window (first bar X), not a gap", or "MISSING n sessions
  inside its span". Nothing writes `bar_gaps` (that record is the poll's, for unrecoverable intraday gaps).
- Tests: `tests/test_bars_backfill.py` (8), on a migrated, seeded, session-synced scratch database with the recorded batches; rule 9 on the re-fetch
  comparison (XLE contradicted, XLK re-fetches cleanly in the same run and its new rows are written). **Mutation check: 11/11 caught**
  (`bash infra/mutation-check.sh m2-slice6-step4`, `docs/evidence/2026-11-18-step4-mutation-check.txt`).
- **A test-data mistake found and fixed on the way:** the step 3 recorder's universe was typed from memory (XLC and IBB instead of IWM and ARKK). The
  seeded universe is `settings.UNIVERSES`; `daily_3mo_universe_plus_dead.json` was re-recorded (2026-11-18 18:37 ET) with the right 24, and the bar
  tests use the same list. The other fixtures are unchanged.

**The real run, on the dev stack (MEASURED 2026-11-18, 18:43 ET):** one batch of 24, 2 years, about 10 s. **bars_daily +11,976, bar_total_return
+11,976, splits +5 (rows written 23,957); 48 unsettled rows skipped** (Tue 11-17 and Wed 11-18 for each symbol). **Every symbol: 499 bars,
2024-11-19 to 2026-11-16; none younger than the window, no session missing.** Exit 0.

**Verified against the stored data (SQL on the dev database, 2026-11-18):**
1. **XLK 2025-12-04 in `bars_daily`: `c_raw` 291.070007324218760, `v_raw` 4,997,600, `reconstructed`, `feed = backfill`, `available_at`
   2025-12-08 09:00 ET** (D+2). 2025-12-05: 146.60000610351562, `live`.
2. **The five 2025-12-05 splits are in `splits`** (XLB, XLE, XLK, XLU, XLY; ratio 2.0; `available_at` 2025-12-05 09:30 ET). **For each, all 261
   sessions before the split are rebuilt, every rebuilt volume whole and positive; no other symbol has a rebuilt row.**
3. **As of 2026-01-15 08:59 ET the newest visible session is 2026-01-12; at 09:00 ET it is 2026-01-13.** Every one of the 11,976 bars has
   `available_at` exactly 09:00 ET on the second session after its own (0 off), and none is in the future.
4. **A second run wrote 0 rows** (`ingestion_runs` 283: read 11,976, written 0; table counts unchanged).

**Findings from the run (MEASURED 2026-11-18; reported, not acted on):**
- **Yahoo's Adj Close is not deterministic between requests.** Two fetches a minute apart, no dividend between them: 2,387 and then 2,679 stored
  total returns differ, across 15 of 24 symbols, every difference about 1e-7 relative (the last float32 digit; e.g. QQQ 2025-01-29 516.443115234375
  to 516.4429321289062). Raw OHLCV were identical (no false D3 mismatch). Evidence: `docs/evidence/2026-11-18-total-return-drift.txt` (probe
  `tr-drift-probe.py.txt`). **Consequence for the periodic history re-fetch: compared exactly, Adj Close would create a spurious revision on almost
  every run; it needs a tolerance.** That is the re-fetch job's design, not decided here.
- **yfinance cannot create its timezone and cookie caches** in the worker image (`Permission denied: '/home/flowdesk'`), so it runs without them and
  makes extra requests per batch. Step 1(b) measured with the caches working (a root container). Not changed; a writable cache path (e.g. under
  `/tmp`) is a small client-side fix, for Kyle.
- `providers_health` row (`yfinance`, `bars_daily`) has no stale threshold yet (`no_threshold`); the poll (step 6) gives the feed its threshold.

**Gate (2026-11-18):** `ci-checks.sh lint` passes (mypy over 129 files); `ci-checks.sh test` **881 passed, 0 failed** (the live yfinance check ran on
the dev stack and passed); `m2-slice6-step3` still 32/32 after the fixture correction.

### Addendum 2026-11-18 (sixth) — Kyle's corrections to step 4, and six things done before step 5

Written the turn they were given.

1. **The re-fetch comparison separates prices from volume** (`app/services/bars_store.py`). As first built, any difference failed the symbol and
   blocked its new rows; but daily volume is MEASURED to revise after its settle point (night 2, 2026-11-18), and the first such revision would have
   frozen the symbol for good, because a stored value never changes: a permanently red signal again. Now:
   - **a raw PRICE difference (o/h/l/c) is a symbol failure**, nothing written for that symbol, named in the run (`RefetchMismatch`): most likely a
     missed split, an operator must look;
   - **a VOLUME-only difference is a post-settle revision, not a failure**: counted per symbol in the report and in the run's log line
     (`bars_volume_revised_after_settle`, with the ingestion run id), the stored value kept, the symbol's new rows written normally. Its handling
     (dated versions or a validation flag) is still the two-week tail's.
   Rule 9 test: one run, XLK volume-only (still writes its new rows, counted, stored volume kept) and XLE price (fails, rows untouched). Mutation-
   checked on both branches (`m2-slice6-step4`).
2. **REQUIREMENT for the periodic history re-fetch job: a total-return tolerance in float32 units.** MEASURED 2026-11-18 (`tr-ulp-probe.py.txt`,
   three re-fetches a minute apart against the stored backfill, 11,976 bars each, 35,928 comparisons; `docs/evidence/2026-11-18-total-return-ulp.txt`):
   **Adj Close differs by at most 4 float32 ULP** (histogram per fetch: 0 ULP about 9,400, 1 about 2,200, 2 about 330, 3 about 27, 4 at most 2). A
   real dividend rewrite is 0.1 to 1 percent, about 8,000 to 80,000 ULP at these prices. **The tolerance: a difference of more than 16 float32 ULP is
   a revision; 16 or fewer is jitter and is not stored.** The 4 ULP maximum is MEASURED; the 4x margin is ASSUMED. (The ULP: two positive float32
   values are N ULP apart when their IEEE-754 bit patterns, read as integers, differ by N.) **Raw o/h/l/c and volume were identical in all three
   re-fetches** (0 differing). If the tail ever shows Close jitter at that scale, the price comparison above needs the same treatment, with its own
   decision.
3. **The yfinance caches are fixed.** `backend/Dockerfile` creates `/var/cache/yfinance` owned by the app user (the `/var/lib/beat` pattern);
   `settings.yfinance_cache_dir()` (env `YFINANCE_CACHE_DIR`); the client points yfinance there once per process before the first fetch
   (`yf.set_tz_cache_location`, which in 1.8.0 sets the timezone, cookie and ISIN caches). **Verified, MEASURED 2026-11-18**
   (`yf-cache-probe.py.txt`, curl_cffi requests counted, two consecutive 24-ticker batches in one process in the worker image;
   `docs/evidence/2026-11-18-yfinance-cache.txt`): **cached, 50 requests then 24; uncached, 98 then 48.** Uncached, every batch made one extra request
   per ticker. The cache files (`tkr-tz.db`, `cookies.db`) appear. The cache lives in the container (not a volume): a fresh `docker compose run --rm`
   backfill starts cold (50 on its first batch), the long-lived worker stays warm. That matches step 1(b), which also ran in fresh containers with a
   writable cache. The probe also caught my first version calling `yf.set_cache_location`, which the package does not export.
4. **A test that the recorded fixture's universe, and the recorder's own list, equal `settings.UNIVERSES`** (`tests/test_fixture_universe.py`).
5. **Scripts that write files stop on the first failure: the pattern, not the instance.** Twice in one day a step ran after the one before it failed
   (the lint push; a doc script that applied half its edits, then the commit). Fixed:
   - `backend/tools/edits.py`: edits are applied ALL OR NOTHING. Every file's new text is built in memory, every `old` must occur exactly once, every
     miss is reported together, and nothing is written unless all apply (`tests/test_edits.py`). It refused a stale anchor in this very turn and wrote
     nothing.
   - Shell: `set -euo pipefail` with ONE COMMAND PER LINE. Found in this turn: bash suspends `set -e` for every command of an `&&` list except the
     last, so `a && b && c` with a failing `a` lets the NEXT line run. Gates are judged by their exit code, never by piped output.
   - The rule is CLAUDE.md "How to work on this repo", rule 11.
6. **`RefetchMismatch` is `schema_mismatch` until slice 7, and MOVES to the validation kind then** (recorded on the class and here).

### 2026-11-18 — M2 slice 6 step 5 built: the point-in-time read of bars (`app/services/bars_read.py`)

Mirrors `app.services.macro_read`. Three functions, no route, no clock: `bars_as_of` (a snapshot, `start`/`end` bounding session dates),
`latest_bar_as_of`, `bar_as_of` (one daily session). `interval` is `1d` (bars_daily) or `15m` (bars_intraday).

- **`as_of` and `include_backfill` are REQUIRED keywords with no default**, on every function (a test pins the signatures).
  `include_backfill=False` is the STRICT mode: only rows a live poll stored; backfill rows carry the settle point by the recorded exception and
  may include later corrections. The choice is written out at every call site, for the same reason as `revisions_of(..., as_of=None)`.
- **Visible iff `available_at <= as_of`**, never by `effective_at` (a test: a bar that traded and closed is still absent until 09:00 ET on D+2).
  Explicit column lists (a test pins the bars query's columns; no `SELECT *`).
- **Adjusted on read (D3 b):** `split_factor` = the product of the ratios of splits effective AFTER the bar's session AND with
  `available_at <= as_of`; `*_adj = raw / factor`, `v_adj = raw volume x factor`. Raw values are never rewritten.
- **Total return:** the latest `bar_total_return` revision with `available_at <= as_of` (daily only); None when none, never a borrowed value.
- **Absence reasons**, in decision order: `UNKNOWN_SYMBOL`, `NOT_A_SESSION`, `BEFORE_RECORD`, `BACKFILL_EXCLUDED`, `PREDATES_RECORD`,
  `NOT_SETTLED_AS_OF`, `NOT_STORED`. DECISION: `BACKFILL_EXCLUDED` is decided before `PREDATES_RECORD`, because in strict mode the record starts at
  the first POLL row, and a session older than that may still be stored as backfill ("never stored" would be false). In strict mode a symbol with
  only backfill rows is `BACKFILL_EXCLUDED`, not `BEFORE_RECORD`.

**Tests: `tests/test_bars_read.py`, 26.** Rule 9: a second symbol (XLE) carries rows that would WIN every ordering the read applies (later
sessions, a higher total-return revision on the same instant, its own 10:1 split, larger values); every test reads XLK and asserts none of it
arrived. **Mutation check: 16/16 caught** (`bash infra/mutation-check.sh m2-slice6-step5`; `docs/evidence/2026-11-18-step5-mutation-check.txt`):
each keyed read losing its symbol filter (bars, splits, total return), `effective_at` for `available_at`, splits and revisions visible before
knowable, the revision order, the newest-bar order, strict mode ignored, strict mode's record start, a split adjusting its own session, the
adjustment's direction (price and volume), and each reason's branch. **One gap, as for step 2:** the intraday read's `interval = '15m'` filter
cannot be mutation-tested while only `15m` exists; whoever widens `ck_bars_intraday_interval` adds that test too.

**Timings on the real rows (MEASURED 2026-11-18, dev stack: bars_daily 11,976, bar_total_return 11,976, splits 5, trading_sessions 6,403;
`docs/evidence/bars-read-timing.py.txt`, 30 runs each, median / max, each call opening its own connection):**

| Read | Median | Max | Rows |
|---|---|---|---|
| `bars_as_of` SPY, all 2 years, now | 23.5 ms | 54.3 ms | 499 |
| `bars_as_of` XLK (with a split), all 2 years | 23.6 ms | 28.1 ms | 499 |
| `bars_as_of` SPY, as of 2025-12-10 | 13.8 ms | 15.7 ms | 262 |
| `bars_as_of` SPY, strict (no poll rows yet) | 2.5 ms | 5.7 ms | 0 |
| `bars_as_of` SPY, one month | 3.8 ms | 6.5 ms | 22 |
| `latest_bar_as_of` SPY | 4.4 ms | 6.0 ms | 1 |
| `latest_bar_as_of` SPY, strict (a Missing) | 4.9 ms | 11.1 ms | Missing |
| `bar_as_of` XLK 2025-12-04 | 3.0 ms | 4.9 ms | 1 |
| `bar_as_of` a Saturday (NOT_A_SESSION) | 2.2 ms | 3.5 ms | Missing |
| `bar_as_of` strict (BACKFILL_EXCLUDED) | 4.2 ms | 6.6 ms | Missing |

`EXPLAIN ANALYZE` of the bars query (SPY, all): **1.4 ms**, the primary key's index per chunk (ChunkAppend in `effective_at` order, 3 chunks)
and a hash join to `trading_sessions`. The rest of the 2-year read is the total-return lookup for 499 instants, the splits query and building 499
objects in Python. **No index added; none is needed at this size.** Not re-measured: a cross-section across symbols (not part of this API) and
any size beyond the 24 symbols.

### 2026-11-18 — total return leaks hindsight: MEASURED; proposal for dividends as dated events (PROPOSAL, NOT BUILT; the poll waits)

Kyle's suspicion: `bar_total_return` stores Yahoo's Adj Close, which Yahoo rescales after every later split and dividend; the backfill's
revision 0 carries the November 2026 basis but is dated at each bar's 2024-2025 settle point, so a replay at a past T reads a level built
from events that had not happened. Measured read-only on the dev stack (`docs/evidence/tr-hindsight-probe.py.txt`, output
`docs/evidence/2026-11-18-total-return-hindsight.txt`; one 24-ticker 2-year batch, fetched 2026-11-19 01:03 UTC).

#### What the measurement shows (MEASURED 2026-11-18)

1. **CONFIRMED. `bar_as_of(XLK, 2025-06-02, as_of=2025-07-01, include_backfill=True)`: `c_adj` 232.950, `total_return` 115.540, ratio 2.0162.**
   It decomposes exactly: **2.0000** is the 2025-12-05 2:1 split (stored `c_raw` / today's split-adjusted Close = 2.0000), correctly NOT
   applied to `c_adj` because the split was not knowable on 2025-07-01, but already in the stored Adj Close; and **1/0.991976 = 1.0081** is six
   dividends after the bar (ex 2025-06-23, -09-22, -12-22, 2026-03-23, -06-22, -09-21). Of those six, ONE (2025-06-23) was knowable at
   2025-07-01; five were not.
2. **CONFIRMED. A bar with dividends after it: SPY 2025-03-03.** Its stored total return / Close = **0.980733**, and the product of
   `(1 - dividend_E / Close_{E-1})` over its **seven later ex-dates** up to the fetch (2025-03-21 ... 2026-09-18) = **0.980733** (difference
   1.65e-7). XLK 2025-06-02 likewise: 0.991976 against 0.991976 (difference 2.3e-8). **`bar_as_of(SPY, 2025-03-03, as_of=2025-03-06 12:00 ET)`
   returns that level, though none of the seven ex-dates had happened by then: a 2025 replay reads a 2026 level, 1.93% lower than anything
   knowable at T.** This also MEASURES Yahoo's convention: the Adj Close factor is `1 - D / Close_{E-1}` on the split-adjusted basis.
3. **One refinement of the framing (derived, not measured): the leak is in the LEVEL.** For two bars t0 < t1 both known at T and stored from
   ONE fetch, the ratio Adj(t1)/Adj(t0) is hindsight-free: the factors of events after t1 multiply both and cancel, and events in (t0, t1] were
   knowable. **But it breaks across fetches:** a bar stored before a dividend (the backfill) and a bar stored after it (a later poll) are on
   different bases, so their ratio silently omits that dividend. Every comparison with as-traded or split-adjusted-at-T prices (`c_adj`, as in
   point 1) is also a level comparison. D2's revision machinery existed to chase exactly this, one rescaled history per dividend.
4. **yfinance's `Dividends` are on the SPLIT-ADJUSTED basis** (the current share count), like its Close. At all 20 ex-dates of XLK, XLE, XLY, XLU,
   XLB before their 2025-12-05 2:1 split, the factor implied by the Adj Close series equals `1 - div / Close_prev` on the split-adjusted Close to
   6 decimals (e.g. XLK 2024-12-23: 0.998364 and 0.998364), and not the as-traded basis (0.999182). So an as-paid amount is the provider's amount
   multiplied by the ratios of splits effective after the ex-date, exactly as prices are rebuilt.
5. **Capital Gains: none.** 0 nonzero values across the 24 ETFs in 2 years. How Yahoo treats one is therefore UNMEASURED.

#### Proposal: dividends treated like splits (D3 b applied to dividends). NOT BUILT; for Kyle

**A. Store distributions as dated events, total return computed on read.** A minimal `distributions` table, the `splits` pattern:
`symbol_id`, `effective_at` DATE (the ex-date session), `kind` TEXT CHECK IN (`dividend`, `capital_gain`), `amount` NUMERIC (as paid per share
at the time), `raw_basis` (`live` | `reconstructed`), `available_at` (the ex-date session's open: the declaration date is unknown from yfinance,
and a distribution is certainly known by its ex-date; late, never early: ASSUMED adequate), `ingested_at`, `source`, `ingestion_run_id`.
PRIMARY KEY (`symbol_id`, `effective_at`, `kind`). Insert-only (the 0010 trigger). A re-fetch reporting a different amount for a stored date is
a validation failure, never an overwrite (as splits). Rows come from the `Dividends` and `Capital Gains` columns the daily `actions=True` batch
already returns (the backfill, the poll, and the 15m run's own split-check batch), read from every row settled or not (as splits).

**B. Correct by construction, and what that needs.** Total return between two bars both visible at T is computed from (i) as-traded closes
visible at T, (ii) splits with `available_at <= T`, (iii) distributions with `available_at <= T`. Nothing from after T enters, so no replay can
see a later event. It needs:
- **The split-adjustment of amounts** (MEASURED necessary, point 4): stored amounts are as paid (provider amount x later split ratios, the
  volume and price rule); on read, put the close and the amount on one share basis across a split effective on the same session.
- **A reinvestment convention**, a definition (ASSUMED, Kyle's choice). Two candidates, which differ at second order, (D/P)^2 per ex-date (about
  7e-5 for XLE's 0.84% quarterly dividend, arithmetic):
  - **Yahoo's, MEASURED in point 2:** gross return across ex-date E is `P_E / (P_{E-1} - D_E)`. **Recommended:** slice 7 can then validate our
    computed returns against Yahoo's own Adj Close ratios between two dates of one fetch (hindsight-free, point 3) EXACTLY, to float32 rounding.
  - CRSP's, reinvested at the ex-date close: `(P_E + D_E) / P_{E-1}`.
- **Completeness of the provider's distributions.** A dividend yfinance never reports understates the return; it does not leak hindsight.
  Slice 7's validation (computed against Yahoo ratios) is what would catch it.
- **The read returns RETURNS, not a Yahoo-like level:** a cumulative factor series from the first bar of the caller's window, or the return
  between two sessions. A level has no meaning without a base date, and the base is what leaked.

**C. What it does to `bar_total_return`, the 16-ULP requirement and D2.**
- **Recommended: drop `bar_total_return`** (a migration; DROP is not blocked by the row triggers). Nothing reads it yet. Kept even as an unread
  archive it is a queryable hindsight-leaking number, and keeping it current would need a revision on roughly every bar of a symbol at each of
  its dividends (about 24 symbols x 4 a year x 500 bars, 48,000 rows a year, ASSUMED) plus the re-fetch job's 16-ULP machinery.
  The alternative: freeze it as an unread archive of provider values (no further writes, documented "never read"), or keep writing it for
  provider comparison. Its validation role does not need it stored: Yahoo's ratios can be fetched and compared on the fly (B).
- **D2 is superseded:** total return is no longer stored anywhere; "current total return" is the computed series with T = now.
  `bars_read.Bar.total_return` and `total_return_revision` go; a `total_return_as_of` read (as_of and include_backfill required) replaces them.
- **The 16-ULP requirement becomes moot** for the re-fetch job (no Adj Close is stored). The MEASURED jitter (at most 4 ULP) stays recorded;
  it reapplies if slice 7 compares computed returns against Yahoo's ratios.
- **The periodic history re-fetch job shrinks** to: new or changed distributions, new splits, post-settle volume revisions.

**D. Slice 8, pulled forward like splits.** Yes, in part. D3 recorded "dividends ... stay slice 8"; this would change it (a recorded decision,
Kyle's). Pulled forward: the minimal `distributions` table and its use on read. Left in slice 8: the confirmation workflow, `corporate_actions`,
the split detector, and classifying special distributions or return of capital (ASSUMED: everything yfinance reports as `Dividends` is a cash
distribution reinvested by the same rule).

**E. Capital Gains distributions on ETFs.** None in the window (MEASURED, point 5), so Yahoo's treatment is UNMEASURED. Proposed: the same
table, `kind = capital_gain`, the same split rule and the same reinvestment rule. Economically a capital-gain distribution lowers the NAV like a
dividend, so a total return that left it out would understate (ASSUMED). Whether Yahoo's Adj Close includes them only affects the slice 7
oracle, and is measured the first time one appears.

**What does not change:** `bars_daily`, the settle points, the backfill exception for prices, `splits`, the price/volume re-fetch rule.

**State: measured and proposed. Not built. The poll (step 6) waits for this decision, because it would extend the pattern.**

**Recorded (Kyle, 2026-11-18, no action): what the measured rate margin assumes about the yfinance cache.** The cache lives in the container's
filesystem (`/var/cache/yfinance`, made in the image), not on a volume. So every fresh `docker compose run` (the backfill) starts COLD and its
first batch costs about double (MEASURED: 50 requests against 24 warm, 2026-11-18); the long-lived worker warms after one batch. Step 1(b)
measured its throttling margin in fresh containers with a writable cache, so the margin (one 24-ticker batch a minute, 30x slower than
measured) assumes exactly this: a cold first batch, then warm ones.

### 2026-11-18 — two bugs in shipped code, found by the live check; and `set -e` does nothing in the tool's shell

The proposal commit above (`e17288a`) went through with the test gate RED: one failure, the live yfinance check. Two causes, both in code
already pushed, and one reason the commit was not stopped.

1. **An unsettled row was judged before the clock dropped it** (step 3, `app/ingest/bars.py`; it breaks F-a: unsettled bars are excluded by
   the clock, never by the frame). MEASURED 2026-11-18 about 20:15 ET: Wednesday's own daily bar came back with **Close and Adj Close blank**
   (Open, High, Low, Volume present); at 18:37 it was complete. The parser raised `IncompleteBar` for it, failing EVERY symbol, on any evening
   run. The 18:43 backfill got through only because the row was not blank yet. **Fixed:** the settle point is checked first; an unsettled row is
   counted and dropped before its contents are judged (splits are still read from it). Test: blank Close on the unsettled 11-18 row fails
   nothing; on a settled row it still fails the symbol. Mutation-checked.
2. **yfinance's SQLite cache locks under threaded downloads on a cold cache** (introduced by `713be70`, the cache fix). MEASURED 2026-11-18,
   fresh containers (`docs/evidence/2026-11-18-yfinance-cache-lock.txt`): **threaded, 1 of 10 cold batches lost a live ticker to
   `database is locked`; unthreaded, 0 of 10**, and 0 of 30 warm batches in any mode. (Ten is a small sample: "not seen", not "cannot".) A locked
   ticker is classified `transient`, so the batch failed and would be retried, not mis-stored. **Fixed: `threads=False`** (DECISION): sequential
   is also gentler on Yahoo, and a cold 24-ticker batch takes about 5.4 s (MEASURED), against a budget of one batch a minute. The call-shape test
   pins it; mutation-checked. Step 1(b)'s throttling margin was measured threaded; sequential sends the same requests more slowly.
3. **`set -e` does not take effect in the Claude Code Bash tool's own shell.** MEASURED 2026-11-18: `set -euo pipefail; false; echo x` prints
   `x` there (`$-` shows `e`); the harness evidently runs the command where bash suspends errexit. In a child `bash` (a script, or `bash -c`) it
   works. So rule 11's "set -euo pipefail, one command per line" never held at the top level, and the test gate's non-zero exit let the commit run.
   **Fixed structurally: `infra/commit-gated.sh <message-file> <paths>`** runs lint and the full test gate in its own bash process, checks each
   exit code explicitly, and commits and pushes only when both pass. Rule 11 in CLAUDE.md now says so.

`e17288a` itself changed documentation and a settings comment only; it is left as it is, and this commit fixes what made its gate red.

### Addendum 2026-11-18 (seventh) — Kyle adopts the proposal: distributions as dated events, total return on read (step 5b, before the poll)

Written the turn it was given.

- **Distributions are dated events, and total return is computed on read** (D3 b applied to dividends). **D2 is SUPERSEDED**: total return is no
  longer stored anywhere.
- **Reinvestment convention: Yahoo's own, as measured** (2026-11-18): across an ex-date E the adjustment factor is `1 - D_E / Close_{E-1}`, on one
  share basis. **Slice 7 requirement:** check computed returns against Yahoo's Adj Close ratios within ONE fetch, with a tolerance MEASURED, not
  assumed.
- **`bar_total_return` is DROPPED by migration.** An unread table of values stamped before they were knowable is a trap for the first direct query,
  and its contents can be re-fetched. **The 16-ULP requirement is moot.** **The periodic re-fetch job shrinks** to new distributions, new splits
  and late volume revisions.
- **Slice 8 is partly pulled forward, as with splits: distribution events only. THIS AMENDS D3's "dividends ... stay in slice 8"** (addendum
  2026-11-16 second). The confirmation workflow and everything else about corporate actions stay in slice 8.
- **`available_at` = the ex-date's session open** (late, never early; ASSUMED adequate). **Backfilled distributions fall under the same recorded
  backfill exception as bars, and carry `feed = 'backfill'`.**
- **Amounts are stored AS PAID**, rebuilt from yfinance's split-adjusted amounts x the ratios of later splits, as prices are. **A non-exact result
  fails the symbol and is never rounded.**
- **Capital gains: the same table, the same rule.** Unmeasured, because none occurred in the window. **The first real one is checked against
  Yahoo's ratio in slice 7 before it is trusted.**

Build (step 5b): the migration (`distributions` with the insert-only triggers, `bar_total_return` dropped), the backfill writing distributions,
`bars_read` without a stored-level total return and with a read of the total return between two sessions as of T (a ratio, never a level), the
tests, the re-run hindsight probe, a check against Yahoo, mutation, commit through `commit-gated.sh`.

### 2026-11-18 — M2 slice 6 step 5b built: distributions as dated events, total return on read, `bar_total_return` dropped

- **Migration 0013** adds `distributions` (PK `symbol_id, effective_at, kind`; `kind` dividend | capital_gain; `amount > 0`; `raw_basis`; `feed`
  poll | backfill; `available_at` = the ex-date session's open; the 0010 insert-only trigger function; comments on every column) and **drops
  `bar_total_return`** (the downgrade recreates it exactly as 0010 made it). Models: `Distribution` in, `BarTotalReturn` out.
- **Parser (`app/ingest/bars.py`):** distributions are read from the `Dividends` and `Capital Gains` columns of EVERY row, settled or not (an
  ex-date is knowable at its open); amounts rebuilt AS PAID x the ratios of later splits, inside a Decimal context that traps `Inexact` (a product
  that would round fails the symbol, `NonExactAmount`); a disagreement with a stored distribution fails the symbol (`DistributionConflict`).
  `SettledBar` has no total return.
- **Store and backfill:** distributions written in the symbol's transaction, ON CONFLICT DO NOTHING, `feed` as the run's, `available_at` the
  ex-date open. The backfill report counts distributions.
- **Read (`app/services/bars_read.py`):** `Bar` has no total return. **`total_return_between(engine, ticker, start, end, *, as_of,
  include_backfill)`** returns a RATIO (never a level) from the two bars' closes, the splits and the distributions with `available_at <= as_of`,
  ex-dates in (start, end], by Yahoo's convention `(C_end / C_start) / product(1 - D_E / C_{E-1})` with every close and amount on the share basis
  knowable at T. Strict mode refuses (`BACKFILL_EXCLUDED`) a window holding a backfill-only distribution rather than silently leaving it out; a
  distribution whose previous session has no visible bar is `NOT_STORED`.

**Dev stack (MEASURED 2026-11-18, about 21:51 ET):** migrated to 0013 (`bar_total_return` gone); the backfill re-run wrote **bars 0** (all 11,976
present) and **distributions 119** across 18 of the 24 symbols (the six without are USO, UNG, GLD, SLV, CPER, ARKK: no distributions in the
window), ex-dates 2024-12-17 to 2026-09-21, **20 reconstructed** (the 20 pre-split ex-dates of XLK, XLE, XLY, XLU, XLB), 0 capital gains, all
`feed = backfill`.

**Verification (MEASURED 2026-11-18; `docs/evidence/tr-computed-probe.py.txt`, output `docs/evidence/2026-11-18-total-return-computed.txt`):**
- **The hindsight probe, re-run through the new read.** SPY 2025-03-03 to 03-04 as of 2025-03-06 12:00 ET: **0 distributions applied**, and the
  ratio is identical as of now (no event in the window; the seven later dividends cannot touch it); `bar_as_of` carries no stored level. XLK
  2025-06-02 to 06-27 as of 2025-07-01 12:00 ET: `split_factor` 1 (**the December split is not applied**), **only the 2025-06-23 dividend
  applied** (0.398 as paid), and the same window as of now gives an identical ratio (a ratio is split-invariant).
- **Against Yahoo: our computed total return from the first to the last stored session (2024-11-19 to 2026-11-16), as of now, against Yahoo's
  Adj Close ratio over the same sessions from ONE fresh fetch: max relative difference 9.58e-8 over the 24 symbols. SPY 5.75e-8 (8
  dividends); XLK across its split 7.32e-8 (8 dividends, 4 of them before the split).** Symbols with no distributions match exactly (0 or 2e-16).
  That is the float32 rounding of Yahoo's Adj Close (the 4-ULP jitter measured earlier), not a convention gap. **Slice 7's tolerance is to be
  measured there, as decided; this is the first measurement it can start from.**

**Tests:** distribution shape, key (rule 9: a second symbol's same ex-date and kind, a later one, larger amounts), checks and triggers
(`test_price_tables.py`); parse (as paid across a split, read from an unsettled row, capital gains, agree / disagree with stored, non-exact)
(`test_yfinance_bars.py`); backfill writes as paid with backfill provenance, a re-run writes 0 (`test_bars_backfill.py`); the read
(`test_bars_read.py`): Yahoo's convention by hand, rule 9 (a second symbol's 999 dividends never reach the first), the ex-date on the split day,
start-exclusive end-inclusive, a split inside the window, a split not knowable at T, a distribution invisible until its `available_at` (with a
deliberately later `available_at`: by the store's rule an in-window ex-date's open always precedes the end bar's settle point, so the filter is
otherwise unobservable), strict mode refusing a backfill-only distribution, a missing previous bar, ratio 1 for one session.
**Mutation: `m2-slice6-step5b` 23/23**; the total-return mutations of steps 2, 4 and 5 removed with the table (step 2 35/35, step 3 34/34,
step 4 13/13, step 5 13/13). One survivor on the way, fixed: the strict-mode test's window started on a backfill BAR, so it was refused before
the distribution check was reached; the test now uses two poll bars with a backfill-only distribution between them.

### Step 6 plan (2026-11-18) — the settled poll. PLAN, NOT BUILT; waiting on Kyle (and IDEA-029)

The 2026-11-14 plan's step 6 ("Beat: 16:30 daily and every 15 minutes in session") predates the settle points and is replaced by this.
Numbers are MEASURED or ASSUMED (rule 10).

**Blocker, recorded, not new: IDEA-029.** Slice 2's restore drill from the real desktop has not run; `docs/SPEC-DEFECTS.md` says it must close
"before slice 6 persists its first scheduled bar", and the slice 6 plan says Beat cannot be enabled until it does. Proposed: build and test the
poll fully, with its Beat entries behind `BARS_POLL_ENABLED` (default false), and switch it on only after the drill. A manual run on the dev stack
would write `feed = 'poll'` rows, the live captures strict mode treats as the record; whether that is acceptable before the drill is Kyle's (Q1).

**Shape.** Two self-contained Celery tasks on the ingest queue, through `run_recorded` and `run_feed`, gap-driven (decided 2026-11-15), never
fetching deep history (`not_backfilled`, decided 2026-11-15):
- **`ingest.bars_daily_poll`**, feed `bars_daily`. Per symbol, `start` = its last stored daily session (inclusive, so the D3 price/volume
  comparison re-checks it); a symbol with no stored bar fails as `NotBackfilled` (a `Permanent`, named). One batch of the 24 (`actions=True`), parse
  with stored splits and distributions, write bars, splits, distributions with `feed = 'poll'`; D4's `likely_gone` as in the backfill.
- **`ingest.bars_15m_poll`**, feed `bars_15m`. **Self-contained (decided 2026-11-18): it first fetches its own daily `actions=True` batch for the
  same symbols over its window plus the next session, and stores and checks any new split under the existing rules BEFORE parsing a 15m bar.**
  Then the 15m batch from each symbol's last stored 15m bar. **Beyond 59 calendar days, the missing range is recorded in `bar_gaps`** and the
  fetch starts at today - 59 (decided 2026-11-15 and 2026-11-16).
- **When:** both at **09:05 America/New_York, Monday to Friday** (ASSUMED): the 15m settle point (09:00 on D+1) and the daily one (09:00 on D+2)
  have passed for the newest settleable sessions; a holiday run finds nothing new and writes 0. Three batches per morning, 60 s apart (the budget).
- **Health:** `FEED_STALE_AFTER` for (`yfinance`, `bars_daily`) and (`yfinance`, `bars_15m`): **4 calendar days** (ASSUMED: three missed runs
  plus a weekend or holiday). Poll health only; per-symbol data age stays slice 7's.
- **Tests:** fake download with the recorded fixtures; rule 9 on every keyed start (a second symbol with an older last bar must not set the
  first's start); `not_backfilled`; the 15m run refusing a 15m bar until its split check stored the split; the 59-day gap record; mutation; a
  smoke through the real worker; HEALTH.md for the two feeds.

**Questions for Kyle (each blocks part of the build; recommendations, not decisions):**
1. **A manual poll on the dev stack before IDEA-029 closes** (it writes `feed = 'poll'` rows). Recommended: allowed, because the dev stack is not
   the deployed instance and its rows can be wiped; the Beat entries stay off until the drill.
2. **15m history has no backfill.** Step 4 was daily only, and the poll never fetches deep history, so the first 15m poll of every symbol would
   be `not_backfilled`. Recommended: `python -m app.bars_backfill --interval 15m` (59 days, the same command, `feed = 'backfill'`).
3. **The schedule (09:05 ET weekdays) and the 4-day stale threshold**, both ASSUMED above.
4. **Whether the daily poll's `start` is inclusive of the last stored session** (re-checking it every morning, cheap; recommended) or the next one.
"""

### Addendum 2026-11-18 (eighth) — Kyle's decisions on the step 6 questions

Written the turn they were given.

1. **A manual poll on the dev stack before IDEA-029 closes: ALLOWED.** The Beat entries stay behind `BARS_POLL_ENABLED=false` until slice 2's
   desktop drill passes. **Wording corrected: the tables are insert-only, so "wiped" means dropping the dev database, not deleting rows.**
2. **15m backfill: `python -m app.bars_backfill --interval 15m`**: 59 calendar days via `start=`, `feed = 'backfill'`, `available_at` = the 15m
   settle point under the same recorded exception. **GENERAL RULE: no 15m bar is accepted until splits for its window are known IN THE SAME
   RUN.** Every 15m write (the backfill as well as the poll) first fetches its own daily `actions=True` batch over its window plus the next
   session, and stores and checks any new split and distribution; then it parses.
3. **Schedule: 09:05 America/New_York, Monday to Friday: APPROVED. Stale after 4 calendar days: APPROVED, DERIVED, not measured**: the longest
   normal gap between weekday runs (Friday to Monday) plus one day of margin. **Holidays produce a successful 0-row run.**
4. **Inclusive start: APPROVED.** Re-checking the last stored bar every morning makes the poll count every late volume revision as it happens.
   **Those counts are reported per run; they feed the revision-policy decision alongside the two-week tail.**
5. **Recorded: 9.6e-8 relative (MEASURED 2026-11-18, computed against Yahoo's Adj Close ratio, 24 symbols over 2 years) is the measured
   baseline for slice 7's computed-vs-Yahoo tolerance.**

Build order: the 15m backfill first, then both polls behind the flag; rule 9 on every keyed start, mutation, a smoke through the real worker,
HEALTH.md for both feeds, `commit-gated.sh`; the 15m backfill and one manual run of each poll on the dev stack. Also: the IDEA-029 restore drill
written as a step-by-step for Kyle in `docs/BACKUP.md` (Kyle holds the age identity key; Claude must not).

### Addendum 2026-11-19 — two findings during step 6, neither decided here (FLAGGED for Kyle)

**F-6a. FALSIFIED: "59 calendar days on `start=`" is not always inside Yahoo's 60-day limit (rule 10's sixth).** MEASURED 2026-11-19 04:08
UTC, the first real `python -m app.bars_backfill --interval 15m` on the dev stack: every one of the 24 symbols was refused, `15m data not
available for startTime=1789876800 and endTime=1795061334. The requested range must be within the last 60 days.` Decoded: start = 2026-09-20
00:00 New York (EDT, 04:00 UTC: yfinance sends the start DATE as New York midnight), end = the request instant, 2026-11-18 23:08 New York
(EST). That is 59 days 23 h 08 min of local time **plus the hour the clocks went back on 2026-11-01: 60.006 days**. The 2026-11-16
measurement (step 1(b) item 4) passed at 12:10 ET, 59.5 days. So the limit is in INSTANTS (end - start <= 60 x 24 h, MEASURED once each
side), and "today - 59 calendar days" exceeds it in the last hour of the New York day whenever the window spans the November DST change.
**The 09:05 polls cannot hit it** (at most about
59 days 10 h). **A late-evening manual backfill can, and did.** Nothing was written (the run failed loudly: `schema_mismatch`, rows 0).
The decided rule (59 calendar days via `start=`, Kyle 2026-11-16 and 2026-11-18) is unchanged in code; the backfill was re-run after New
York midnight inside it. Options for Kyle, not chosen: (a) 58 calendar days, (b) the client checks the instant span itself (start date's
New York midnight >= now - 60 days + a margin) and moves the start a day later when needed. Either changes a recorded decision.
  A second, smaller defect from the same run: the refusal reached the store as `an intraday batch has a timezone-naive index`
  (`schema_mismatch`), because every ticker's soft error left an empty frame. Loud, but it names the wrong cause. Not changed.

**F-6b. Two FRED series have been refused by the daily poll since 2026-11-16 (BAMLC0A0CM and BAMLH0A0HYM2, the ICE BofA spreads).** Seen
2026-11-19 in `/health/providers` while checking step 6's health text: both `stale`, `last_success_at` 2026-11-15 13:00 UTC, every poll
since (2026-11-16, 11-17, 11-18) failing `schema_mismatch`: `rule 3 (a chain does not end at the latest value): 3 to 4 periods, from
['2023-11-14', '2023-11-15', '2023-11-16']; rule 4 (a latest value has no history): 1 period, from ['2026-11-10']; rule 5 (...)`. The other
15 series succeed; the poll task row is `failed` each day because it names them (PollIncomplete). **It fails closed: nothing was stored
for either series.** Probable cause, ASSUMED, not verified: FRED serves ICE BofA data only as a rolling three-year window, so the oldest
periods drop out of the latest vintage as the window moves (2023-11-14 is three years before the failures began). This touches ADR-0003's
six rules and is Kyle's to decide; nothing was changed. Not paged: stale feeds never degrade `/health/ready`.

### 2026-11-19 — M2 slice 6 step 6 built: the 15m backfill and both settled polls, behind `BARS_POLL_ENABLED=false`

Built in the order decided (addendum eighth): the 15m backfill first, then the polls. **Not scheduled: IDEA-029 has not closed.**

- **One run for all four** (`app/ingest/bars_feed.py`, `run_bars(interval, mode)`): backfill or poll, daily or 15m, batches of at most 24,
  each its own `run_feed`. `python -m app.bars_backfill` is now a thin entry point over it (`--interval 15m`: 59 calendar days via
  `start=`, `feed = 'backfill'`, `available_at` = the 15m settle point). The polls are `ingest.bars_daily_poll` and `ingest.bars_15m_poll`
  (`app/tasks/bars_ingest.py`), on the ingest queue, through `run_recorded`, and they count as ingest-worker work for `busy`
  (`INGEST_WORKER_TASKS`; the bars backfill, a separate process, does not).
- **The general rule (Kyle, 2026-11-18), for every 15m write:** the run first fetches its own daily `actions=True` batch over its window, writes
  any new split and distribution under the usual checks, and only then fetches and parses the 15m bars. A symbol whose check fails is held
  back from the 15m batch and named; one with no settled daily bar yet is still fetched. The second request takes its own rate-budget slot.
- **The polls:** each symbol starts at its last stored session, INCLUSIVE (decided), so every morning re-compares that session and counts late
  volume revisions (logged per run as `bars_poll_done`, per symbol). A symbol with no stored bar in that interval fails as `NotBackfilled`
  (`permanent`, named; never fetched deep). A 15m symbol whose last bar is before the 59-day floor gets the unreachable range in `bar_gaps`
  (once: a later run starts from its new last bar) and is fetched from the floor. Holidays: a successful 0-row run.
- **Schedule and health:** 09:05 America/New_York Monday to Friday, only when `BARS_POLL_ENABLED=true` (compose and `.env.example` default
  false); both feeds stale after 4 days (DERIVED); declared and judged with the flag off too (a `# DECISION:`; with the polls off they go stale 4
  days after the last run, which is true and pages nobody). `docs/HEALTH.md`, "Bars feeds".

**Two defects found by the work and fixed:**
- `run_failure` knew three failure kinds; `NotBackfilled` fell through to `empty_result:DeadSymbols` with NO symbol named. It now has its own
  group (`permanent:NotBackfilled: ... SPY`), and a failure of any type it does not know is named and fails the run as broken data.
- **The rate limiter's 60 s wait bound equalled yfinance's 60 s spacing**, so a 15m run's second request (which waits out the slot its own first
  request took) was refused by the real limiter: MEASURED 2026-11-19 05:02 UTC on the dev stack, `budget_unavailable:BudgetUnavailable`, all 24
  symbols, 0 rows (the test limiter never waits, so no test could see it; the run at 04:08 squeezed through the same edge). Redis's TTL and the
  caller's sleep disagree on this machine (about 8%, IDEA-048). `budget.wait_bound`: at least two spacings of the slowest budget (120 s for
  yfinance; FRED's stays 60 s); the bars entry points share `bars_feed.yfinance_limiter`. A test reproduces it with a Redis stand-in whose TTL
  runs 8% slow (refused at 60 s, granted at the bound).

**Dev stack (MEASURED 2026-11-19):**
- **15m backfill** (05:10 UTC, after New York midnight: F-6a): `bars_intraday` +26,208 = 24 symbols x 42 sessions (2026-09-21 to 11-17) x 26;
  624 unsettled skipped (11-18, settling at 09:00 today); splits +0, distributions +0 (the daily check found none new), gaps 0, volume
  revisions none. SQL: 1,092 bars every symbol, first 2026-09-21 09:30 ET, last 11-17 15:45 ET, all `feed = backfill`, `raw_basis = live`,
  and **every `available_at` equal to 09:00 New York on the next session (0 mismatches of 26,208)**.
- **One manual run of each poll, through the real worker** (`infra/smoke-m2-slice6-poll.sh`, 05:11 to 05:14 UTC, 00:11 New York): daily
  `task_runs` 7903 succeeded in 24 s, **rows written 0, volume revisions 0** (the inclusive start re-compared 11-16 for all 24; 11-17 and 11-18
  not yet settled, 48 skipped); 15m `task_runs` 7904 succeeded in 116 s (two slots), **rows written 0, volume revisions 0** (11-17 re-compared,
  624 bars; 11-18's 624 unsettled). Both 0 because nothing new had settled at that hour; the first run with new rows is after 09:00 ET.
  Beat's schedule with the flag unset: `canary canary_ingest fred_poll sweep`. `/health/ready` ok; both bars feeds `fresh`.
- Evidence: `docs/evidence/2026-11-19-bars-15m-backfill.txt`, `-bars-15m-backfill-refused-60d.txt` (F-6a), `-smoke-m2-slice6-poll.txt`,
  `-step6-mutation-check.txt`.

**Tests** (`tests/test_bars_feed.py`, 18 cases; `test_rate_budget.py` +2): the split check before the 15m batch (calls, `actions`, two slots);
a split known only from the same run's daily check rebuilds pre-split 15m bars x2; a failed check holds the symbol back and names it; inclusive
starts (daily and 15m) and their volume-revision counts; a re-run writes 0 with a succeeded 0-row ingestion run; **rule 9:** a symbol with no
stored bar beside one with newer bars is `NotBackfilled` and not fetched, and a recent last bar does not hide another symbol's gap (the gap
record for one symbol only, exact range); daily bars do not count as 15m history; recorded task executions; Beat off for unset, `false`, ``,
`yes`; 09:05 Monday to Friday in winter and summer; stale after 4 days. **Mutation: `m2-slice6-step6` 23/23;** steps 2 to 5b re-run and all
caught (35, 34, 13, 13, 23) after their snippets followed the code into `bars_feed.py`. Full gate before the limiter fix: 957 passed.

**Still open for this step:** F-6a (the 59-day rule across DST) and F-6b (the two ICE BofA FRED series), both flagged above; the misleading
error text when every 15m ticker is refused; IDEA-029, which blocks the flag.

### Addendum 2026-11-20 — Kyle's decisions: machine roles, tonight's order, today's probe, F-6a, F-6b, concurrency

Given 2026-11-20 at about 01:35 EST (the earlier block never reached the session; this one replaces it). Recorded the turn they were given.

1. **Machine roles (MEASURED 2026-11-20, recorded):** `DESKTOP-GHDCBPQ` (no battery, `Win32_ComputerSystem.PCSystemType` = 1, Desktop; no
   `sshd` service, no `C:\FlowdeskBackups`, no backup account) **runs the stack and is not a backup destination.** Every earlier entry that
   calls the stack machine "the laptop" and this desktop the off-box destination is wrong about which machine is which. **Off-box backup is
   currently impossible:** no second machine is set up to receive it. IDEA-029 and `docs/BACKUP.md` carry the correction. **Every drill-guide
   fix is held until Kyle chooses a new destination.** The likely choice is an Oracle Cloud Always Free VM (a Linux SFTP target, with the
   restore drill run on the laptop). Nothing is built for it yet.
2. **Tonight, in order:** (a) `docker compose up -d`, `/health/ready` ok, row counts of `bars_daily`, `bars_intraday`, `splits`,
   `distributions`, `bar_gaps`, `BARS_POLL_ENABLED` still false; (b) find why every container stopped at about 19:30 EST 11-19 from Docker
   Desktop's logs and the Windows event log (report, not guess), turn on "Start Docker Desktop when you sign in", check the restart policy
   brings the stack back after Docker restarts; (c) `docs/evidence/settle/run.sh` exits non-zero when Docker is unreachable or no snapshot
   was taken; the 11-18 01:10Z and 11-19 snapshots are recorded as **missed, never filled in afterwards**.
3. **Today's measurement (Fri 11-20, the same-run split-check gap):** three one-time Windows scheduled tasks at 09:05, 09:35 and 10:05 ET,
   WakeToRun, each a read-only daily `actions=True` fetch of all 24 symbols in the **worker image** (the production client), no database
   writes, recording whether a 2026-11-20 row is present with its Open, Close and Stock Splits into
   `docs/evidence/2026-11-20-today-row-probe.txt`; each waits up to 30 minutes for Docker and fails loudly if Docker is down. Also answered
   from the code: (a) does any check require the daily frame to contain the session after the newest accepted bar, or today's row? (c) is
   there evidence of when Yahoo adjusts history relative to when it shows the split row (ASSUMED if none)?
4. **F-6a: 58 calendar days.** DERIVED from the MEASURED instant limit: 58 d + at most 24 h of local day + 1 h DST = about 59.04 d < 60 d.
   One constant for both the backfill start and the `bar_gaps` floor. A test at the worst case: 23:59 New York, the window spanning the
   November change. **A batch where every ticker is refused is classified before the timezone check**, named per symbol, storing
   `<kind>:<Class>` and FlowDesk's own text only. Both mutation-checked. Commit through `commit-gated.sh` and push.
5. **F-6b: day 1 of the measurement.** Fetch the latest vintage of BAMLC0A0CM and BAMLH0A0HYM2 today and record each one's earliest
   observation; repeat on Monday's run. **The rolling-window cause is shown only if that earliest date moves forward.** Explain rule 4's
   2026-11-10 period. Secondary sources say FRED has limited the ICE BofA series to a rolling three-year window since April 2026:
   **SUPPORTED, not MEASURED.** No rule changes.
6. **Concurrency:** with the stack up, call both polls back-to-back as Beat would, and report each request's wait against the 120 s bound.

### 2026-11-20 — the night's work on Kyle's six items: what was done and MEASURED

Order as given. Evidence files are in `docs/evidence/` with the prefix `2026-11-20-`.

**1. Machine roles.** Recorded above (addendum 2026-11-20) and as corrections in IDEA-029 and `docs/BACKUP.md`. The drill guide's
fixes are held. Nothing was built for a new destination.

**2(a). Stack up.** `docker compose up -d` at 01:34 EST; `/health/ready` `ok` within about 10 s (postgres, redis, migrations, worker,
ingest_worker all ok). Rows before tonight's poll calls: `bars_daily` 11,976, `bars_intraday` 26,208, `splits` 5, `distributions` 119,
`bar_gaps` 0 (the same as recorded on 11-19). `BARS_POLL_ENABLED` is unset in `.env`. Inside the worker and Beat containers it is `false`,
which is the compose default.

**2(b). Why everything was down.** Evidence: `2026-11-20-docker-stop.txt`. **The stack did not stop "at about 19:30" (the status
check's reading of `Exited 6 hours ago`, which was wrong).** It went down at **03:19:06 EST on 11-19**. Docker Desktop's backend was
terminated then, with exit status `0x40010004` (DBG_TERMINATE_PROCESS). Two seconds later the machine went to sleep at a user-mode
process's request (Kernel-Power 187, then 42). It slept until **18:20:27 EST** (Power-Troubleshooter 1, wake source Unknown). Docker
Desktop stayed down until it was opened from the tray at 19:12:54 EST. The containers' `FinishedAt` of 19:13:09 EST is the relaunched
engine recording them. **Not determined, and not guessed:**
- why the `unless-stopped` containers did not start after that relaunch (the engine log rotates about every 10 minutes and had lost
  19:13);
- which process requested sleep;
- why WakeToRun did not wake the machine for the 09:00 settle task (wake timers are enabled in the plan; `powercfg /waketimers` needs
  elevation).

**The 08:00 FRED poll and the 09:00 settle snapshot of 11-19 were missed because of this.**
**Changed:** "Start Docker Desktop when you sign in" is ON. `settings-store.json` `AutoStart` went from false to true, with a backup
kept, and the Startup-apps entry went from disabled to enabled.
**Checked:** after a clean `docker desktop stop` and `start`, all eight `unless-stopped` services came back by themselves and ready was
`ok`.
**Not checked:** the 11-19 case, where the backend is terminated before sleep and relaunched after wake.

**2(c). `docs/evidence/settle/run.sh`** exits non-zero and logs a `MISSED:` line in these cases:
- exit 2: Docker unreachable after 30 minutes;
- exit 3: the probe image could not be built;
- exit 4: the probe exited non-zero;
- exit 5: the probe exited 0 but wrote no snapshot file.

Before this, both failures exited 0: a `| tail -5` pipe hid the probe's code, and the wait loop fell through. All three paths were
checked against a stub `docker` in a scratch copy (exit 2 with MISSED, exit 5 with MISSED, exit 0).
**Recorded as missed, never filled in** (`docs/evidence/settle/missed.txt`):
- 2026-11-18T01:10:24Z;
- the 2026-11-19 09:00 slot. It ran late by catch-up, at 18:26 EST, and failed at 23:56:58Z with Docker unreachable.

**3. Today's measurement (the same-run split-check gap).** Three one-time tasks are registered: `FlowDesk-today-row-0905`, `-0935` and
`-1005`. Each is 2026-11-20 ET, WakeToRun, StartWhenAvailable, the same Interactive principal as the settle task, and a 50-minute limit.
Each runs `docs/evidence/today-row-probe/run.sh`, which:
- waits up to 30 minutes for Docker, and otherwise writes a FAILED line and exits non-zero;
- runs `probe.py` in the **worker image** (`docker compose run --rm --no-deps`), calling the production `YFinanceClient.fetch(24
  symbols, "1d", start=today-7)` with `actions=True`;
- opens no database connection and takes no rate-budget slot (the polls are off, so nothing shares the minute);
- appends, per symbol, whether a 2026-11-20 row is present and its Open, Close and Stock Splits, to
  `docs/evidence/2026-11-20-today-row-probe.txt`.

**Setup check at 01:44 EST (not one of the three):** a 2026-11-20 row was absent for 24 of 24, and the last row was 11-19 for all. (The
first setup attempt failed on `PYTHONPATH` and is in the file as FAILED.)
**Risk, MEASURED 11-19:** WakeToRun did not wake this machine, and the tasks run only while Kyle is signed in.

Answers from the code:
- **(a) No.** No check requires the daily frame to contain the session after the newest accepted bar, or today's row. The 15m run's
  split check (`bars_feed.run_bars`) fetches daily `actions=True` from its start to now. `parse_batch` takes `Stock Splits` from
  whatever rows come back, settled or not. A missing row is silent: nothing counts or expects rows. At 09:05 on day D, the accepted 15m
  bars are D-1's (settled 09:00 D). A split effective at D's open is learned only if D's row is already in the frame, and that is what
  the probe measures.
  A second code fact: `_parse_symbol` skips a row whose price columns are all NaN BEFORE it reads `Stock Splits` (`bars.py`, the
  `if all(pd.isna(v) for v in prices): continue` line). So a split row with no prices would also be missed. The probe prints such a row
  (its filter keeps a row with a non-zero split), so the measurement will show whether that case occurs.
- **(c) ASSUMED; there is no evidence.** MEASURED: history comes back split-adjusted after a split (NVDA 2024-06-10 and XLK, step 1(b),
  2026-11-16, read long after the fact). Never measured: when Yahoo adjusts earlier bars relative to when it first shows the split row,
  for daily or 15m. That 15m bars are split-adjusted at all is itself ASSUMED (step 2 proposal, item 9).

**4. F-6a: 58 calendar days, built.**
- `INTRADAY_START_LIMIT_DAYS = 58` stays the ONE constant, now read only through
  `yfinance_client.intraday_floor(today)`: the client's guard, the 15m backfill's start and the 15m poll's `bar_gaps` floor.
- DERIVED from the MEASURED instant limit: 58 d + at most 24 h of local day + 1 h of DST is about 59.04 d, which is under 60 d.
- New test `test_the_15m_window_is_inside_yahoos_60_x_24_h_at_the_worst_case`: 23:59 New York on 2026-11-18, window from 2026-09-21
  across the November change. The span is exactly 59 d 0 h 59 min. The measured refusal is reproduced as 60.006 d, and the guard
  accepts the floor and refuses the day before.
- **An all-refused batch is classified before the timezone check** (`bars.parse_batch`): if every requested ticker's group is absent or
  all-NaN, each ticker is a dead symbol, named. D4's `classify_dead` decides empty-today or likely-gone against every symbol's stored
  history.
  `# DECISION`: the soft message (library text) is not read to choose the kind, consistent with `_check_ctx_errors`. Stored:
  `ingestion_runs.error` = `empty_result:DeadSymbols: no rows in this batch for: QQQ, SPY, XLK`, and `providers_health.last_error` =
  `empty_result:DeadSymbols`. The test checks that neither holds `startTime`, `60 days`, `timezone-naive` or `$`.
  **Kyle may prefer a `permanent` kind for a whole-request refusal; the dead-symbol kind was the simpler reading.**
- Tests: `FLOOR` moved to 2026-09-22. The 58/59 boundary test was renamed. 94 passed in the four affected files.
- **Mutation:** `m2-slice6-step6` 27/27 (four new: back to 59 days; the run computing its own floor; the early classification removed;
  only the first symbol named). `m2-slice6-step3` 34/34 (its limit mutation follows the code). Evidence:
  `2026-11-20-f6a-mutation-check.txt`.

**5. F-6b, day 1 (MEASURED 2026-11-20 06:54 UTC, read-only, production `FredClient`).** Evidence: `2026-11-20-f6b-ice-bofa-window.txt`;
the scripts are `docs/evidence/f6b/probe.py` (rerun it Monday) and `rule4_check.py`.
- **Earliest observation in the latest vintage: 2023-11-20, for both BAMLC0A0CM and BAMLH0A0HYM2.** The latest observation is
  2026-11-18, and there are 794 observations each. `output_type=4`'s earliest first print is 2023-11-21.
- The stored history (captured 2026-11-13 to 11-15) begins at 2023-11-14 for both. Rule 3's refusals since 11-16 named 2023-11-14 to
  11-16, which are stored periods now absent from the latest vintage. That fits a rolling window, but it compares a capture with today.
  **By Kyle's criterion, the cause is shown only if Monday's earliest is later than 2023-11-20.** Secondary sources' "rolling three-year
  window since April 2026": SUPPORTED, not MEASURED.
- **Rule 4's 2026-11-10 period, MEASURED:**
  - The stored history has no period 2026-11-10 for either series (stored: 11-09, 11-11, 11-12).
  - Today, FRED's latest vintage, `output_type=4` and `output_type=3` all hold it: 0.9 and 3.3, first printed at vintage 2026-11-10.
  - That vintage is earlier than `captured_through` (2026-11-12), and the poll asks only for vintages on or after `captured_through`.
    So the period is in `latest`, with no stored chain and no window row, and rule 4 refuses ("a latest value has no history").
  - The backfill passed rule 4 against that day's latest vintage. So (DERIVED) FRED's record then held no 2026-11-10: **FRED added a
    period to a past vintage after it was captured.**
  - **This is a second, separate cause.** Even if the rolling window were accommodated, rule 4 would still refuse these series.
- No rule changed.

**6. Concurrency (MEASURED 2026-11-20 06:55 to 06:58 UTC).** `celery call ingest.bars_daily_poll`, then `ingest.bars_15m_poll` 1.2 s
later. The ingest worker runs `--concurrency=2`, so they ran at once, as Beat's 09:05 pair would. Waits were taken from
`redis-cli MONITOR` on `ratelimit:yfinance` (Redis's clock, about 8% fast):

| Request | Wait |
|---|---|
| daily poll's batch | **0.00 s** |
| 15m poll's daily split check | **58.62 s** |
| 15m poll's bars | **57.00 s** |

The bound is 120 s, so the largest wait leaves a 61.4 s margin. Both task runs succeeded: daily in 3.3 s, 15m in 121.9 s (task_runs
8460 and 8461).
**These calls wrote rows:** `bars_daily` +24 (11-17 settled) and `bars_intraday` +624 (11-18 settled), all `feed = 'poll'`, with 0
volume revisions, 0 splits and 0 gaps. These are the first poll rows with data. They were written by hand, not by schedule; the flag is
still false. Evidence: `2026-11-20-poll-concurrency.txt`.

### Addendum 2026-11-20 (second) — correction to 2(b), and Kyle's decisions on the split-check gap, the all-refused batch, F-6b and Docker

**Correction to 2(b) above (MEASURED 2026-11-20, `task_runs` 8401).** The entry above says the `unless-stopped` containers did not come back
after Docker Desktop's 19:12 EST relaunch. **That is wrong.** `ingest.fred_poll` row 8401 started at 2026-11-20 00:13:08Z (19:13:08 EST),
so Beat and the worker were running. Every container then stopped cleanly (exit 0) at 00:13:09 to 00:13:12Z, 1 to 4 s later. **The cause
is not determined.** Row 8401 stayed `running` until the sweep failed it as `Orphaned` after the stack was started at 01:34 EST.
`docs/evidence/2026-11-20-docker-stop.txt` carries the same correction.

**Today-row measurement (MEASURED 2026-11-20, `docs/evidence/2026-11-20-today-row-probe.txt`):**
- The 11-20 daily row was present for 0 of 24 symbols at 09:05 ET, and for 24 of 24 at 09:35 and 10:05.
- Stock Splits was 0.0 everywhere, and no price-less row carried a split.
- Observation, recorded and not interpreted: today's row's Open moved between 09:35 and 10:05 for 22 of 24 symbols (SMH and QQQ
  unchanged), e.g. SPY 737.46 to 713.56 and XLK 167.42 to 158.71.

**1. The split-check gap: decided (Kyle, 2026-11-20).**
- **Both polls move to 10:05 America/New_York, Monday to Friday,** 30 minutes after the first row appeared. DERIVED: one day measured,
  one day of margin. The 4-day stale threshold is unchanged.
- **The rule: on a session day, no bar is accepted for a symbol unless the same run's daily `actions=True` frame contains TODAY's row for
  that symbol.** Otherwise the symbol is **held**: nothing is written for it, the run succeeds, and a held count is reported per symbol.
  - It applies to the polls and to both backfills.
  - A backfill run before the open holds everything and says to re-run after 09:35 ET.
- **The second gap is fixed with it:** Stock Splits and the distribution values are read from EVERY row, including a row with no prices,
  before that row is skipped as price-less. It is tested with a price-less row carrying a split.
- **Today's row is used only for its split and distribution values, never for its prices.** The Open measurement above is why; prices
  are never stored before settle anyway.
- **Residual risk, ASSUMED, accepted, not engineered further:** Yahoo may adjust history over a weekend or holiday for a split dated
  the next session, and nothing can see that before the open. It is detected the next morning, when the inclusive re-check fails that
  symbol loudly.
- Rule 9 tests, mutation-checked, `commit-gated.sh`, push. HEALTH.md (held counts) and the Beat entries are updated. Monday probe tasks
  are not needed.

**2. An all-refused batch stays dead symbols (`empty_result`). DECIDED.** Without reading Yahoo's text, a batch in which every symbol
comes back empty could be an outage or a refusal, and "empty, all named" is the honest reading. The 58-day guard prevents the refusal case.

**3. F-6b has two causes, recorded separately.**
- **(i) The rolling window (rule 3):** rerun `docs/evidence/f6b/probe.py` on Monday's run.
- **(ii) A FRED availability date earlier than FlowDesk could observe (rule 4).** MEASURED: FRED dates period 2026-11-10 to vintage
  2026-11-10, but FlowDesk's capture, made after 11-10, did not contain it.
  - This is a point-in-time finding of the same kind as ADR-0003 F1. **Rule 4 refusing was correct.**
  - An ADR-0003 addendum is drafted for Kyle's approval: a period that arrives after FlowDesk has captured past it takes
    `available_at` = when FlowDesk first observed it, never FRED's earlier date.
  - Also to be explained, read-only: why the latest vintage gives `realtime_start` 11-19 or 11-20 for that period while
    `output_type=4` says 11-10.
- **Nothing is built for F-6b.**

**4. Docker:** until 2026-12-03 the PC does not sleep (Kyle), so no workaround is built.

### 2026-11-20 — built: today's row before any bar, actions read from price-less rows, polls at 10:05; the F3 draft; F-6b realtime_start explained

**Built (Kyle's item 1, addendum 2026-11-20 second).**
- `bars.parse_batch` now reads Stock Splits and the distribution columns from EVERY row **before** skipping a row as price-less. Daily
  only, it also records `BatchResult.today_rows`: the symbols whose group has a row for `now`'s New York date with prices or a non-zero
  split or distribution value.
- `bars_feed.without_today` and `hold` implement the rule. On a session day (`calendar.get(today)`), a symbol that is not in the run's
  daily `actions=True` frame's `today_rows` is **held**. Its bars, splits and distributions are dropped from the batch before anything is
  written, and `Report.held[symbol]` counts the settled bars not accepted.
  - The daily batch is its own daily frame. In a 15m run the frame is the split check: its events for a held symbol are dropped, and
    so are its 15m bars, with only those counted.
  - A dead or failed symbol is not held. It is already named as what it is, and holding it would hide that.
  - No session today (a weekend or holiday): the rule does not apply.
- **Reported:** the poll's `bars_poll_done` log line has `held` (per symbol) and `held_symbols`. `python -m app.bars_backfill` prints
  `HELD, nothing written for these symbols: ... Re-run after 09:35 ET`.
- `settings.BARS_POLL_HOUR, BARS_POLL_MINUTE = 10, 5`, so both polls run at 10:05 America/New_York, Monday to Friday. The stale threshold
  is unchanged at 4 days.
- Docs: `docs/HEALTH.md` ("A held symbol is not a failure"), `.env.example` and `CLAUDE.md`.

**Tests.**
- `test_bars_feed.py`:
  - a symbol without today's row is held while two with it are written. Rule 9: SPY and XLK both carry a split, SPY's is written and
    XLK's is not;
  - the 15m run holds a symbol whose split check lacks today's row, writing no XLK 15m bars and no XLK split, with SPY's split written;
  - before the open, a backfill holds every symbol, succeeds, and prints the re-run line;
  - on a Saturday no row is needed;
  - Beat runs at 10:05 and not at 09:05.
- `test_yfinance_bars.py`: a split on a row with no prices is read and counts as today's row. A price-less row without a split does not
  count, and only XLK's split is new.
- The fixtures end before most tests' "now", so `tests/yfixtures.with_today_row` adds a today row (prices copied, action values 0) in
  the two test downloads. `Download(today=None)` turns it off.
- Lint is clean, and the four affected test files pass (99 tests).
- **Mutation:** step 6 37/37 (re-run on the final code); steps 3 34/34, 4 13/13, 5 13/13, 5b 23/23, 2 35/35 (evidence `2026-11-20-today-row-mutation-check.txt`). The step 6 suite has ten new mutations:
  - no symbol is held;
  - one symbol without the row holds the whole batch;
  - the rule applies on a day with no session;
  - the daily batch is not checked;
  - a held symbol's bars are written;
  - the 15m check writes a held symbol's split;
  - the backfill does not say when to re-run;
  - the polls run at 09:05;
  - a price-less row is skipped before its split is read;
  - a price-less split row does not count as today's row.

**One limit, recorded and not built:** a symbol held every day (if Yahoo never returns its row for today) fails no run, so its feed
never goes `stale`. It shows only in the log until slice 7's per-symbol data age.

**F-6b (ii), explained read-only (MEASURED 2026-11-20 afternoon, `docs/evidence/2026-11-20-f6b-ice-bofa-window.txt`).** With no
real-time window, the latest values carry `realtime_start = realtime_end = 2026-11-20` on **all 794 observations** of each series. FRED
stamps every row with the request's real-time date. It is not a publication date, and it says nothing about when 2026-11-10 appeared.
The early-morning read's 11-19 on one series is ASSUMED to be a cached response or FRED's date boundary; not measured.
- The gap is narrowed by FlowDesk's own runs. The rules passed against FRED's latest values at 2026-11-12 07:00Z, 11-13 08:06Z and
  23:22Z, 11-14 18:34Z and **11-15 13:00Z**; rule 4 would have refused a latest 2026-11-10 with no chain. The first refusal naming it
  was **2026-11-16 15:51Z**. So FRED back-dated that period by 5 to 6 days (DERIVED).
- **The ADR-0003 addendum (F3) is drafted for Kyle's approval:** `docs/adr/0003-addendum-2026-11-20-F3-DRAFT.md`. The ADR itself is
  unchanged. Five open questions:
  - an instant or a day for "first observed";
  - how such a row is marked;
  - **a re-capture (`--force` or a rule-version bump) would erase the evidence**, re-dating 11-10 to FRED's date;
  - how rule 4 would recognise the case;
  - F3 alone does not unblock the two series.
- Nothing is built.

### Addendum 2026-11-20 (third) — Kyle approves 6ac96f4; F3 approved in principle; evidence protection; repeated holds; the pre-flag checklist

1. **Commit `6ac96f4` approved.** Rebuild now (`docker compose up -d --build`). Confirm `/health/ready` ok, that the worker and Beat show
   the 10:05 schedule and `BARS_POLL_ENABLED` is still false, and that CI is green on `6ac96f4`.
2. **F3 (ADR-0003 addendum draft): approved in principle**, with these answers (the draft is revised to carry them):
   - (a) **"First observed" is an instant:** the `ingested_at` time of the first FlowDesk run whose response contained the period.
   - (b) **The row keeps FRED's claimed date in a separate column, for audit only.** `available_at` is the first-observed instant.
     Reads never use the claimed date.
   - (c) **Rule 4:** a new period whose `effective_at` is on or before the series' `captured_through`, with no stored history, is a
     **late arrival**. It is accepted only if every vintage in the poll's window agrees on its single value; otherwise it is refused, as
     now. Periods after `captured_through` are unchanged.
   - **Build F3 together with the rolling-window fix (F-6b cause (i)), after Monday's F-6b rerun.** Neither alone unblocks the two
     series. Nothing is built now.
3. **Evidence protection (recorded in CLAUDE.md):** no `--force` re-capture and no `FRED_RULE_VERSION` bump touching BAMLC0A0CM or
   BAMLH0A0HYM2 without Kyle's approval. Both would re-date 2026-11-10 to FRED's claimed date and erase the measurement.
4. **Repeated holds. Required before `BARS_POLL_ENABLED` flips; not built now.**
   - A symbol held on two consecutive scheduled poll runs fails the run, named, as `empty_result`.
   - DERIVED: one hold can be Yahoo running late; two in a row is a problem.
   - This closes the limit recorded with the build: a symbol held every day otherwise never fails a run and never makes its feed `stale`.

#### Pre-flag checklist: everything that must be true before `BARS_POLL_ENABLED=true` (started 2026-11-20)

Each item names where it was decided. **The flag flips only when every box is checked, and only on Kyle's word.**

- [ ] **IDEA-029 closed:** a real unattended backup lands off-box and restores from there. Destination decided 2026-11-25: Backblaze B2
  (addenda 2026-11-25 second and third); built in `97dd30e`; closes on the drill in `docs/BACKUP.md` (Parts A to C).
- [ ] **The database image bumped and the backup image's scan failing again** (Kyle, 2026-11-26): after the drill passes and a fresh
  verified backup, Timescale/Postgres 16.15 to 16.16 per `docs/RUNBOOK-IMAGE-CVE.md` (with any TimescaleDB extension update), gate,
  CI; then the backup image's scan back to `fail-build: true`. Report-only until then.
- [ ] **Repeated holds fail the run:** a symbol held on two consecutive scheduled poll runs fails it, named, `empty_result`
  (item 4 above). Not built.
- [x] **The polls run at 10:05 ET, after today's daily row exists** (addendum 2026-11-20 second, built in `6ac96f4`). On the dev stack
  once the rebuild of this addendum's item 1 is confirmed.

### Addendum 2026-11-20 (fourth) — Kyle approves dbf86c2; F3 rule (c) corrected

**`dbf86c2` approved. F3's rule (c) as recorded in the third addendum was wrong (Kyle):** it accepted a late period if "every vintage in
the poll's window agrees". When no vintage in the window holds the period, that reads as agreement. **Absence never counts as agreement:**
a late period that appears in no vintage of the poll's window has no evidence there. (MEASURED 2026-11-20: the window from 11-12 held no
11-10 row with values, so the wrong rule would have accepted 2026-11-10 on no evidence at all.)

**Revised (c):**
- A **late arrival** is a new period whose `effective_at` is on or before `captured_through`, with no stored history. It triggers **its
  own fetch**: that period's values across every vintage from its claimed vintage date to today. That is one extra request per late
  period, and it takes its rate-budget slot.
- It is **accepted only if** that fetch returns at least one vintage, every returned vintage agrees on a single value, and that value
  equals the latest vintage's. Otherwise it is **refused as now, named.**
- `available_at` = the first-observed instant (a). FRED's claimed date goes in the audit column (b).

The audit column needs a migration on `macro_metrics` and is built with F3. **Still built together with the rolling-window fix, after
Monday's F-6b rerun. Nothing is built now.** The draft `docs/adr/0003-addendum-2026-11-20-F3-DRAFT.md` carries the corrected rule.

### 2026-11-24 — image scan red (libc): base digest bumped, the zlib1g patch block removed (runbook step 3a)

- **Image scan red (CI `security` job, schedule runs 2026-11-22 and 2026-11-23, on `8ddeb23`).** Two HIGH findings in `libc6` and
  `libc-bin` 2.41-12+deb13u4 (CVE-2026-19499, CVE-2026-5435), fixed in `2.41-12+deb13u5`. **Step 3a applied:** the published
  `python:3.12-slim` (index digest `sha256:191083cd...`, pulled 2026-11-24) already carries `2.41-12+deb13u5` (`Installed` and `Candidate`),
  so the pin in `backend/Dockerfile` moved to it. Python stays 3.12.16; `infra/lock-deps.sh` left every `*.lock` unchanged.
- **Step 5:** the new base also ships `zlib1g 1:1.3.dfsg+really1.3.1-1+deb13u1`. With the block's install removed, its assertion passed on a
  `--no-cache` build, so the whole 2026-11-08 zlib1g block and its comment came out in the same change.
- **Verified (MEASURED 2026-11-24):** amd64 and arm64 (QEMU) images both show `libc6`/`libc-bin 2.41-12+deb13u5` and `zlib1g ...+deb13u1`;
  Grype with CI's flags (`--only-fixed --fail-on high`) on the new image: exit 0, no High or Critical rows (Medium and Low remain in the
  Python binary and pip, as before); `bash infra/smoke-slice2.sh` passed. No threshold change, no ignore entry.

### Addendum 2026-11-24 — Kyle's decisions: commit, the libc re-pin, F-6b cause (i) MEASURED, build F3 with the rolling-window fix

1. **Commit** the three settle snapshots (11-22, 11-23, 11-24) and the two evidence appends (F-6b day 2; 11-21 in `missed.txt`) through
   `commit-gated.sh` and push. Done: `b0ae797`.
2. **CI (libc CVE-2026-19499, CVE-2026-5435):** follow `docs/RUNBOOK-IMAGE-CVE.md` exactly. Done: `b238bd7` (entry above); CI green.
3. **F-6b cause (i): MEASURED 2026-11-24.** The earliest observation in the latest vintage moved forward from 2023-11-20 to 2023-11-24 in both
   series between two probes (2026-11-20 06:54Z and 2026-11-24 16:25Z). "Exactly three years by calendar date" stays ASSUMED and is not used.
4. **Build F3 and the rolling-window fix together**, as decided 2026-11-20 (the draft and the fourth addendum):
   - **Rolling window, independent of window length:** for a series declared `rolling_window` (BAMLC0A0CM and BAMLH0A0HYM2 only), periods
     missing from the latest vintage as an unbroken run at the old end, all older than its earliest observation, count as rolled off. That is
     not a rule 3 failure, and the stored rows are untouched. A gap anywhere else still fails rule 3. No window length in code.
   - **Rule 5 (Kyle, 2026-11-24, asked during the build).** MEASURED read-only (`docs/evidence/f6b/judge_check.py`): the 8 rolled-off periods
     fail rule 5 too, because their vintages have left `series/vintagedates` (earliest listed now 2023-11-24). Decided: for a rolling-window
     series, a stored column whose vintage FRED no longer lists is not a rule 5 failure only when its period is rolled off (the same test as
     rule 3) and the vintage is older than FRED's earliest listed vintage. Any other unknown vintage still fails rule 5.
   - **F3 as approved**, with rule (c)'s own per-period fetch, and the audit column migration on `macro_metrics`.
   - **"First observed" for 2026-11-10 = the accepting run's start instant.** FlowDesk's refusals show it saw the value from
     2026-11-16 15:51Z. The later instant is more cautious and needs no parsing of error text. Record both here (below).
   - **No re-capture.** No `FRED_RULE_VERSION` bump that re-fetches these series; a version change, if needed, must leave stored history
     untouched. Rule 9 tests, mutation-checked, a smoke through the real worker. Then run the FRED poll by hand.
5. **Evidence protection tightened (CLAUDE.md):** stored BAMLC0A0CM and BAMLH0A0HYM2 history before FRED's current earliest observation exists
   only in FlowDesk. No re-capture of either series, ever, without Kyle's explicit approval.

### 2026-11-24 — built: F3 (late arrivals) and the rolled-off exemption; the FRED poll accepts both ICE BofA series

**Built.** The final rule text is ADR-0003's Addendum 2026-11-24; the draft file is deleted.
- `app/ingest/macro.py`: `FredSeries.rolling_window` (declared, never inferred) and `check_history(rolling_window=, late_since=,
  late_evidence=)`.
  - **Rolled off** = stored, older than the latest vintage's earliest observation, and the merged chain exactly the stored one. Exempt from
    rule 3, and from rule 5 for vintages older than FRED's earliest listed date.
  - **Late arrival** = a numbered latest value on or before `captured_through`, inside the record, with no chain. Accepted only on its own
    evidence (at least one column, all known vintages, one value, equal to the latest); otherwise rule 4, named.
  - New verdict fields: `HistoryVerdict.rolled_off` and `.late_arrivals`.
- `app/ingest/fred.py`: `FredClient.period_history` (`output_type=3`, `observation_start = observation_end` = the period, vintages from the
  period's date on; windowed and 504-halved like the history fetch).
- `app/ingest/fred_feed.py`: the poll finds late candidates (`late_candidates`, from a read-only read of the stored chains), fetches each one
  after the latest values, judges with the series' `rolling_window`, and passes `observed_at = ctx.started_at`.
  - `LATE_FETCH_MAX = 10` (ASSUMED): over it nothing is fetched and all refuse.
  - Logs `fred_late_arrival_accepted`, and `rolled_off` / `late_arrivals` on `fred_poll_series`.
- `app/ingest/runner.py`: `FeedContext.started_at` (= `ingestion_runs.started_at`).
- `app/services/macro_store.py`: a late row's `available_at` = `observed_at` and `provider_claimed_available_at` = `available_at_for(claimed
  vintage)`; every other row is written as before. `read_chains` recovers a late row's vintage from the audit column (DECISION in the code:
  these chains are compared with FRED's record; `macro_read.py` still reads only `available_at`).
- Migration **0014**:
  - `macro_metrics.provider_claimed_available_at` (nullable, commented);
  - CHECK `ck_macro_metrics_provider_claimed_before_available` (claimed < `available_at`);
  - the immutability trigger function replaced so the new column is covered. The old function compared an explicit column list, so the new
    column would otherwise have been updatable. The downgrade restores 0005's function.
- `settings.FRED_SERIES`: `rolling_window=True` on the two ICE BofA series only.
- **`FRED_RULE_VERSION` stays 1.** Counted from data: both changes relax what refused, and no stored row of any series was written as a late
  arrival (rule 4 always refused them), so nothing stored would store differently. A bump would re-capture every series.

**Tests.**
- `tests/test_macro_f3_rolling.py` (new, 20 tests): the pure rules, `late_candidates`, and the client's request shape.
- `tests/test_fred_poll.py`: 5 new tests on a real Postgres.
- `tests/test_macro_metrics.py`: the column list, the trigger over the new column, the CHECK, and the downgrade to 0013.
- **Rule 9:** each exemption sits next to a key whose data would win:
  - a stored period missing in the middle;
  - a rolled-off period the fetch would extend;
  - a second late period whose evidence disagrees, or is filed under the wrong period;
  - a second new period in the same run, after `captured_through`, that must keep FRED's date;
  - an undeclared series with the same data.
- **Mutation:** new suite `bash infra/mutation-check.sh f3-rolling`, **27/27 caught** (`docs/evidence/2026-11-24-f3-rolling-mutation-check.txt`).
- **Smoke through the real worker:** `bash infra/smoke-m2-f3-rolling.sh` (new). It pipes a probe into the worker container (the real image,
  the Redis limiter, `run_recorded` and the task's `poll_all`) against a scratch database it migrates and then drops, with FRED stubbed in
  F-6b's measured shape. PASS (`docs/evidence/2026-11-24-smoke-m2-f3-rolling.txt`).

**The FRED poll by hand (2026-11-24 23:55Z, `celery -A app.worker call ingest.fred_poll`, after rebuilding the stack to migration 0014).**
Task row 15070 **succeeded**, and all 17 series succeeded: the first fully successful poll since 2026-11-15.
- **BAMLC0A0CM** (ingestion run 383) and **BAMLH0A0HYM2** (run 382) were accepted, with **8 rows each**: the late period 2026-11-10 and the seven
  new periods 2026-11-13 to 2026-11-23 (dated by FRED, F1).
  - `rolled_off = 9` on each, where the 16:47Z judge probe found 8. DERIVED: FRED's earliest observation moved again during the day (not
    measured directly).
  - `captured_through` is now 2026-11-23 for both, and both feeds are `fresh`.
- **The 2026-11-10 rows:**

  | Series | value | `available_at` (= run start) | `provider_claimed_available_at` (FRED's vintage 2026-11-10) |
  |---|---|---|---|
  | BAMLC0A0CM | 0.9 | 2026-11-24 23:55:48.260729Z | 2026-11-11 05:00Z |
  | BAMLH0A0HYM2 | 3.3 | 2026-11-24 23:55:43.359017Z | 2026-11-11 05:00Z |

- **Both instants, as decided:**
  - FlowDesk first saw the value at the latest by **2026-11-16 15:51Z** (the first refusal naming the period).
  - The stored `available_at` is the accepting run's start, **2026-11-24 23:55Z**: about 8 days later, the cautious choice.
  - FRED's own claim, the end of 2026-11-10 New York, is 5 to 6 days earlier than anyone could have read the value there.
- Every earlier row is untouched: 794 and 793 rows ingested before today, as before, and the history still starts 2023-11-14.
- Rows written by the poll: 48 in all. BAMLC0A0CM 8, BAMLH0A0HYM2 8, CSUSHPINSA 24, and 1 each for DGS10, DGS2, T10Y2Y, VIXCLS, DFII10,
  T10YIE and IORB; the rest 0.

**F-6b is closed** by this build. Beat's 08:00 firing on an awake machine is still unobserved: every poll from 11-21 to 11-24 was a catch-up.

### Addendum 2026-11-25 — Kyle approves b7d3a5b and 8ddeb23; where the 2026-11-20 Docker restart came from; the F3 point-in-time check

- **`b7d3a5b` approved**, including the `read_chains` DECISION (a late row's vintage is read back from `provider_claimed_available_at` for the
  comparison with FRED; point-in-time reads use only `available_at`). **`8ddeb23` (CLAUDE.md, shared Docker host rule) approved as written.**
- **Correction of record (Kyle, 2026-11-25): the `docker desktop stop` / `start` of 2026-11-20 01:37 ET came from Kyle's instruction.** Item
  2(b) of the addendum of 2026-11-20 asked to "check the restart policy brings the stack back after Docker restarts" (recorded under
  "Checked" in the night's work above). The fault was the method: it stopped every project's containers, other projects' containers were
  restarted with `docker start`, and the report did not say so. That is what the shared Docker host rule in CLAUDE.md (`8ddeb23`) addresses:
  `docker desktop stop/restart` now needs Kyle's go-ahead each time, naming the other projects that are running.
- **F3 point-in-time check (MEASURED 2026-11-25 05:5xZ, read-only, `docs/evidence/f6b/pit_check.py` through `app/services/macro_read.py`;
  evidence `docs/evidence/2026-11-25-f3-point-in-time-check.txt`).** Period 2026-11-10, read at the end of each New York day:
  - as of 2026-11-20: absent from `series_as_of` for both series; `value_as_of` returns `Missing(NOT_PUBLISHED_AS_OF)`.
  - as of 2026-11-25: BAMLH0A0HYM2 3.3 and BAMLC0A0CM 0.9, revision 0, `available_at` 2026-11-24 23:55:43Z and 23:55:48Z.
  - The neighbouring periods (11-06, 11-09, 11-11 to 11-13) read the same at both dates, dated by FRED.

### Addendum 2026-11-25 (second) — Kyle's decision: the off-box backup destination is Backblaze B2. PLAN, NOT BUILT

**Decided (Kyle, 2026-11-25), fixed, not open for the plan to change:**
- **Encryption stays on the stack machine.** Each backup is `age`-encrypted before upload; B2 only ever holds ciphertext.
- **No mandatory recurring cost.** Kyle's reasoning: FlowDesk's dump grows about 1 GB a year, inside B2's always-free 10 GB. A check keeps the
  bucket under 10 GB; if B2 offers a spending cap, it is set to $0 above the free tier (verified from Backblaze's own docs).
- **Credentials:** the B2 key ID and application key are secrets: `.env` only, never in chat, logs or stored errors (the `HEARTBEAT_URL`
  rule). Kyle creates them himself.
- **Write-once equivalent:** the key on the stack machine cannot delete or overwrite a backup: a bucket-scoped application key without delete
  capability, plus server-side protection (B2 Object Lock), so even a stolen key cannot erase history inside the retention period. Proved by a
  probe like `verify-destination.sh`: an upload succeeds, a delete or overwrite is refused.
- **The restore drill runs on the laptop**, downloading with a separate read-only key, with the same fingerprint comparison as before.

**What Backblaze's documentation says (read 2026-11-25; the pages are listed at the end of this entry).**

| Fact | Status |
|---|---|
| "First 10GB storage is always free"; storage is billed "per byte-hour over the last month" | Documented (pricing) |
| Sign-up: "No credit card required" | Documented (sign-up page) |
| Egress free "up to 3x their average monthly storage" | Documented (pricing) |
| Transaction classes A, B, C: "Cost: Free". Class D: first 2,500 a day free | Documented (transaction pricing). **Which of our calls, if any, are class D: not established (ASSUMED none)** |
| Caps: daily dollar limits on storage and on Class A, B and C; reset 00:00 GMT; alerts at 75% and 100% | Documented (caps pages) |
| **Whether a cap can be $0, and what happens when one is reached** (refused requests? which error?) | **Not documented.** Kyle reports what the web UI accepts; the behaviour at the cap is ASSUMED to be refusals and is not tested |
| Whether hidden and old versions are billed | **Not documented.** `b2 bucket get --show-size` counts every version. **ASSUMED billed**; the budget counts every version |
| Object Lock: compliance retention "cannot be removed by any user"; locked versions cannot be deleted (`401 access_denied`); a lifecycle rule "does not" delete a locked version | Documented (Object Lock, lifecycle, `b2_delete_file_version`) |
| Default bucket retention (mode + period, 1 to 3,000 days) applies to every new upload | Documented. The web UI guide shows no mode selector, so the default is set with the CLI. The docs conflict on whether Object Lock must be on at bucket creation; the CLI says `--file-lock-enabled` "cannot be changed after bucket creation". **Plan: enable it at creation** |
| "Setting file retention mode to 'compliance' is irreversible"; "If you locked your file for longer than you intended, you need to close your Backblaze B2 account" | Documented. **Pick the period once, carefully** |
| `writeFiles` covers uploads **and `b2_hide_file`** (an S3 delete without `versionId` = a delete marker). Deleting a version needs `deleteFiles` (+ `bypassGovernance` for governance locks) | Documented. **A key that can upload can also hide.** Hiding leaves the locked version stored. Whether a hide of a locked version is refused: not documented |
| Same-name upload = a new version; "Previous versions of the file are still stored"; buckets "are versioned by default" | Documented. **B2 cannot refuse a same-name upload; it keeps the old version.** "Overwrite refused" therefore means: the old version is still there, byte for byte |
| Web UI key dialog: Read and Write / Read Only / Write Only. **Which capabilities "Write Only" grants (deleteFiles or not): not documented** | Hence: keys are made with the CLI's explicit capability list |
| S3-compatible API: `https://s3.<region>.backblazeb2.com`; access key = key ID; the master key "is not supported"; a bucket-restricted key needs `listAllBucketNames` "for compatibility with SDKs" | Documented (S3 app-keys page). That capabilities are *enforced* on S3 calls is inferred from the page's mapping (ASSUMED; the real-bucket probe proves it) |

**What this changes in Kyle's cost reasoning (MEASURED 2026-11-25 and DERIVED; recorded, not a change to the decision).** The free tier holds
when **(copies kept) × (dump size) < 10 GB**, not when one year's growth is under 10 GB. MEASURED today: the compressed dump is **1.72 MB**
(`pg_dump -Fc | wc -c`, 2026-11-25; the database is 30 MB). With 32 copies on B2 (30 days locked plus up to 2 days hidden, below), the bucket holds about **55 MB**.
If the dump grew 1 GB a year (Kyle's figure; the growth rate is not measured), 32 copies would cross 10 GB when one dump passes about
**310 MB**, roughly four months in (DERIVED). The bucket-size check is the tripwire. The answer when it nears is fewer copies, not a
higher bill: weekly instead of daily uploads, or a shorter lock.

#### The plan (nothing is built; each part says what it replaces)

**1. Client: rclone, its S3 backend, pointed at B2's S3-compatible endpoint.**
- **Why rclone:** one static binary in the backup image, which is shell plus Postgres tools and has no Python. The b2 CLI (MIT) and an S3
  library (boto3, Apache-2.0) would both bring a Python runtime into that image.
- **Why its S3 backend and not its native `b2` backend:** CI needs a stand-in, and stand-ins speak S3. The native B2 API has none. The
  native backend also has no Object Lock options; the S3 backend has them, though we rely on the bucket's default retention and do not need them.
  - Rclone's docs do not list Backblaze among the S3 providers. The generic "Other" provider is **ASSUMED** to work against B2's S3
    endpoint; the real-bucket probe is the test.
- **Licence: MIT** (rclone's README and GitHub; Alpine lists MIT).
  - `license_audit.py` audits pip packages only, so rclone is not covered by it. It gets its own entry in IDEA-027's record, plus a lint
    check that the pinned version line in `infra/backup/Dockerfile` is the one definition.
- **Pinning:** the release zip for linux amd64 and arm64 at an exact version (v1.76.0 today), checked in the Dockerfile against SHA256 values
  written there.
  - Those values are taken once from the release's `SHA256SUMS` after checking its PGP signature against rclone's published key
    (fingerprint `FBF737ECE9F8AB18604BD2AC93935E02FF3B54FA`, `rclone.org/release_signing`).
  - Not Alpine's package: it is only in `edge` (1.75.2, MEASURED on pkgs.alpinelinux.org 2026-11-25), not in the stable branch the
    Timescale base uses (ASSUMED, check at build).
- **Image size:** Alpine's package installs at 112.3 MiB (documented). The release binary's size was not found in the docs and is
  **ASSUMED 60 to 110 MB**, to be measured at build.
- **Kept up to date:** this slice also **adds the backup image to CI's `security` job** (Grype scans Go binaries), which closes the hole
  `docs/RUNBOOK-IMAGE-CVE.md` records. A bump follows that runbook, with a new section for rclone: new version, new hashes from the signed
  `SHA256SUMS`, then re-run the stand-in smoke and the real-bucket probe.
- **Secrets:** the remote is configured entirely by environment variables (`RCLONE_CONFIG_B2_*`), with no config file.
  - Rclone's docs say env-set backend config is visible at `-vv`, and `--dump` "may still contain sensitive information". So the scripts
    never pass `-vv` or `--dump`.
  - As with ssh today, failures are classified from rclone's output, and only the class is stored. A test greps every stored and served
    text for a canary key (as `smoke-m2-slice5-fred-failures.sh` does for FRED).
- The capability check (part 4) uses `curl` against `b2_authorize_account`. The response's token is never printed.

**2. SFTP: remove it (recommended).**
- **Reasons:**
  - **No SFTP destination exists.** The desktop is the stack machine (2026-11-20 correction).
  - The SFTP path was built for Windows OpenSSH and NTFS (`acl-experiment.ps1`, `acl-survey.ps1`, the `sshd_config`), and **none of that
    has ever run against a real server**.
  - Its account is not chrooted (a known gap).
  - A second transport would double the smoke and retry matrix for a path nobody uses.
- **What changes:**
  - Removed: `run-copy.sh`'s SFTP body, `verify-destination.sh` (rewritten for B2), the ssh error classes, `smoke-m2-slice2.sh`'s sshd
    stand-ins, and BACKUP.md's Windows-destination sections.
  - Kept: the git history, and a paragraph in BACKUP.md naming the commit that removed SFTP.
  - **IDEA-039** (Tailscale for the backup copy) has no transport left to serve, and is marked obsolete.
- **Alternative, not recommended:** keep SFTP behind a flag. It costs a second set of tests for a path that would rot untested.

**3. Retention.**
- **Local:** unchanged, 14 dailies plus 8 weeklies (`prune.sh`).
- **Off-box:**
  - Every successful daily backup is uploaded once, under a unique name (`flowdesk/<db>_<UTC>.tar.age`). It is never re-uploaded under the
    same name; rclone also runs with `--immutable`, which refuses client-side to change an existing object.
  - **Bucket default retention: compliance, R days.**
  - **Lifecycle rule:** prefix `flowdesk/`, `daysFromUploadingToHiding` = R+1, `daysFromHidingToDeleting` = 1. A second rule for the probe
    prefix `probe/` is the same.
  - **How the two interact (documented):** the lock expires at day R; lifecycle hides the version at day R+1 and deletes it a day later,
    and it never deletes a locked version, so a misconfigured rule cannot cut history short. Storage is about (R+2) × dump size.
- **R: proposed 30 days (ASSUMED adequate; Kyle decides before the bucket is made, because compliance cannot be shortened).** The longer
  history (8 weeklies) stays local.
- **Prune is server-side only.** The machine's key cannot delete, so nothing on the machine prunes B2. This replaces "Retention on the
  destination: not enforced yet".

**4. What a stolen write key can still do, and how each is caught.**

| Attack | Effect | Caught by |
|---|---|---|
| Delete a version | Refused (no `deleteFiles`; compliance lock in any case) | Probe step 4 proves it |
| Overwrite | Creates a new version; the original stays | Probe step 5 proves it |
| Hide (delete marker), allowed by `writeFiles` | The locked version stays for R days, then lifecycle deletes it. **So a stolen key can shorten history to R days and no shorter** | Each copy run lists versions. Any delete marker under `flowdesk/` it did not create sets `tampered` and pings `/fail` at once |
| Upload junk to run up the bill | Storage grows | The budget check and B2's caps |

- **The write key's capabilities:** `listBuckets, listAllBucketNames, listFiles, writeFiles, readFileRetentions`.
  - It has **no** `readFiles`: a stolen key cannot download the ciphertext either.
  - It has no `deleteFiles`, `bypassGovernance`, `writeFileRetentions`, `writeBucketRetentions`, `writeBuckets`, `writeFileLegalHolds`,
    `shareFiles` or `writeKeys`.
- **The read key's capabilities (laptop, restore only):** `listBuckets, listAllBucketNames, listFiles, readFiles, readFileRetentions`.
- **Checked by the machine.** Every copy run calls `b2_authorize_account` and refuses (`CapabilityTooBroad`, paged at once) if the key holds
  any capability outside its list, or is not restricted to the bucket. So a key that gained `deleteFiles` cannot pass unnoticed.
- **After every upload, the object is verified:** its listed size equals the local file, and its retention is `COMPLIANCE` with
  retain-until at least now + R − 1 days. Otherwise `NotLocked`, paged at once. This proves Object Lock on every backup, not once.

**5. Health and paging.**
- **`/health/data`, `backups.copy`:** the same states as today (`ok` / `stale` / `never_succeeded` / `not_configured` / `no_runs`; stale
  after 36 h). New fields:
  - `destination: "b2"`, `bucket`, `last_success_at`, `last_object`;
  - `bucket_bytes` (every version, hidden included), `budget_bytes` (10 GB);
  - `budget_state`: `ok`, or `warn` at 8 GB, or `over` at 9.5 GB, where new uploads are refused and paged (the thresholds are ASSUMED);
  - `tampered` (true/false).
- **Never degrades `/health/ready`** (unchanged rule).
- **Paging (unchanged mechanism):** `BACKUP_PING_URL` is pinged only after an upload is verified (size, lock), the bucket is under budget
  and nothing is tampered.
  - `/fail` is sent at once on `AuthRefused`, `CapabilityTooBroad`, `NotLocked`, `tampered` and `over`.
  - Otherwise the monitor alerts when pings stop: period 1 day, grace 24 h, kept (ASSUMED still right; it was sized for a LAN that is
    no longer involved, and may shorten later).
- **Retry classes:**
  - network failure: `Unreachable` (75), up to 30 min;
  - configuration: `AuthRefused`, `CapabilityTooBroad`, `NotLocked`, `NotConfigured` (78), not before the next slot;
  - the rest (1): up to 6 h.

**6. Tests and smokes.**
- **In CI, no B2:**
  - `infra/backup/selftest.sh`: the output classifier, the capability-check parser (fed recorded `b2_authorize_account` JSON, with the
    secrets stripped), the budget arithmetic, and tamper detection.
  - `smoke-m2-slice2.sh`, rewritten: the stack plus a **stand-in S3 container** with versioning, Object Lock and a policy that denies
    version deletes. It runs fail closed (no recipient, no bucket), upload, verify, never-overwrite, `--immutable`, the retry classes, the
    health states, the budget states, a planted delete marker (→ `tampered`), and a restore with the private key only.
  - **The stand-in is chosen at build:**
    - versitygw (Apache-2.0; Object Lock and per-user policy ASSUMED, verify);
    - MinIO (AGPL-3.0, used only as a test container and never shipped; its community image distribution changed in 2025, ASSUMED, verify).
  - The stand-in proves FlowDesk's logic, never B2's semantics.
- **Once against the real bucket** (then quarterly, and after any rclone bump): `infra/backup/verify-destination.sh`, rewritten for B2. Run
  with the write key from `.env`, it checks:
  1. the key's capabilities are exactly the list in part 4, and it is restricted to the bucket;
  2. a probe upload to `probe/` succeeds;
  3. its retention is COMPLIANCE for R days;
  4. a delete of that **version** is refused;
  5. a same-name upload leaves the original version listed at its size, and `--immutable` refuses it client-side;
  6. a hide (delete without `versionId`) is recorded as **allowed** (expected, documented), and the locked version is still listed;
  7. the bucket is under budget.

  Then `RESULT: OK`. A second mode, run with the read key on the laptop, checks that a download works and that an upload is refused. Probe
  objects are tiny and stay locked for R days; that is expected.
- **Rule 9:** the copy keys on object names. A test with two backups whose names share a prefix shows that verifying one never counts as the
  other, checked by mutation.

**7. For Kyle: creating the account, bucket, keys and caps.** This is the guide's Part A, written out when built. Everything runs in **Git
Bash** unless it says browser or PowerShell. One command per step; no `&&`. Never paste a key ID or key into chat.

1. **Browser:** sign up at `https://www.backblaze.com/sign-up/cloud-storage` (documented: "No credit card required"). Choose a region.
   Success: the B2 web console shows "Buckets".
2. **Browser:** download `b2-windows.exe` (v5.0.3, MIT) and `b2-windows.exe_hashes.txt` from
   `https://github.com/Backblaze/B2_Command_Line_Tool/releases` into `C:\Tools\b2\`.
3. **PowerShell:** `Get-FileHash C:\Tools\b2\b2-windows.exe -Algorithm SHA256`. Success: the hash equals the SHA256 line in the hashes file.
4. **Browser:** Application Keys → master application key. Store the key ID and key in the password manager (the key is shown once).
5. **Git Bash:** `cd /c/Tools/b2`, then `./b2-windows.exe account authorize`. It prompts for the key ID and key; paste the master key there,
   never on the command line. Success: account details print, with no error.
6. **Git Bash:** `./b2-windows.exe bucket create --file-lock-enabled flowdesk-backups-<something-random> allPrivate`. Bucket names are
   global. Success: a bucket ID prints.
7. **Git Bash** (irreversible; R as decided):
   `./b2-windows.exe bucket update --default-retention-mode compliance --default-retention-period "30 days" flowdesk-backups-<...>`.
   Success: the bucket's JSON prints, with a default retention of mode compliance and 30 days.
8. **Git Bash:**
   `./b2-windows.exe bucket update --lifecycle-rule '{"fileNamePrefix": "flowdesk/", "daysFromUploadingToHiding": 31, "daysFromHidingToDeleting": 1}' --lifecycle-rule '{"fileNamePrefix": "probe/", "daysFromUploadingToHiding": 31, "daysFromHidingToDeleting": 1}' flowdesk-backups-<...>`.
   Both rules go in one command: "All bucket lifecycle rules are set at once". Success: the JSON lists both rules.
9. **Git Bash:** `./b2-windows.exe bucket get flowdesk-backups-<...>`. Success: file lock enabled, compliance 30 days, the two lifecycle rules.
10. **Git Bash** (the write key):
    `./b2-windows.exe key create --bucket flowdesk-backups-<...> flowdesk-backup-write listBuckets,listAllBucketNames,listFiles,writeFiles,readFileRetentions`.
    It prints the key ID and key **once**. Put them straight into `.env` on DESKTOP-GHDCBPQ (`B2_KEY_ID=`, `B2_APPLICATION_KEY=`), and into
    the password manager.
11. **Git Bash** (the read key):
    `./b2-windows.exe key create --bucket flowdesk-backups-<...> flowdesk-backup-read listBuckets,listAllBucketNames,listFiles,readFiles,readFileRetentions`.
    Put it in the password manager only. It goes into the laptop's `.env` at the drill.
12. **Git Bash:** `./b2-windows.exe key list -l`. Success: both keys, each restricted to the bucket, with exactly those capabilities.
13. **Browser:** Caps & Alerts. For Storage, Class A, Class B and Class C, clear "No Cap" and enter **0**. If the UI refuses 0, enter the
    smallest amount it accepts and note it. Add your email for the alerts.
14. **Git Bash:** remove the master key from the CLI's local credential store. The command is **ASSUMED** to be
    `./b2-windows.exe account clear`, checked at build before this guide is final.
15. **Send back:** the region (the endpoint's `us-west-004`-style part); the bucket name; step 9's file-lock and lifecycle section; step
    12's output **with every key ID deleted**; what step 13 accepted per cap; and whether step 3's hash matched. **Never a key or key ID.**

Then: **a real `age` key, made on the laptop** (the restore machine; the stack machine must never hold the private half), kept in the password
manager, with its public half committed in `infra/backup/recipients.txt`. Today every scheduled backup fails closed with `NoRecipient` (task
runs 2026-11-22 to 11-24).

**8. The rewritten drill guide (outline, replacing "The restore drill, step by step").**
- **Part A, setup:**
  - section 7 above;
  - the `.env` entries on the stack machine (`B2_BUCKET`, `B2_ENDPOINT`, `B2_KEY_ID`, `B2_APPLICATION_KEY`, `BACKUP_PING_URL`);
  - the age key;
  - `docker compose -p flowdesk up -d --build backup`;
  - `verify-destination.sh` (write-key mode) ending `RESULT: OK`;
  - a second monitor check for `BACKUP_PING_URL`.
- **Part B, one unattended backup (run nothing by hand):** leave the stack machine on, or let catch-up run it on wake. The next morning:
  - `ops.backup` and `ops.backup_copy` succeeded, started at or after 03:00 ET by the scheduler;
  - `/health/data` `backups.copy` is `ok`, `budget_state` is `ok`, `tampered` is false;
  - the monitor check is green.
- **Part C, the restore, on the laptop:**
  - clone the repo; put the read key in the laptop's `.env`; run `verify-destination.sh` in read-key mode;
  - download the newest `flowdesk/` object through the backup image (a new `--from-b2` option on `infra/restore-backup.sh`, version-aware,
    so a hidden object is still found);
  - restore into a fresh database with the age private key from the password manager;
  - run `infra/drill-fingerprint.sql` on both sides with the same cutoff, and compare;
  - send back what is listed there. No keys.
- **What closes IDEA-029:** Part C's fingerprints match, on a backup the scheduler took and uploaded unattended.

**Order of work when approved:**
1. Kyle's Part A steps 1 to 15.
2. Build: client, copy, checks, health, the stand-in smoke, the CI scan of the backup image, the SFTP removal.
3. Commit through the gate.
4. Run `verify-destination.sh` against the real bucket.
5. Kyle's Parts B and C.

**Pages read 2026-11-25** (all Backblaze, rclone or Alpine official):
- Backblaze: pricing; transaction pricing; data-caps-and-alerts; create-and-manage-caps-and-alerts; sign-up; object-lock; enable Object Lock
  (web UI, native API, S3); application-keys; application-key-capabilities; create-and-manage-app-keys; S3-compatible app keys;
  lifecycle-rules; file-versions; `b2_create_key`; `b2_hide_file`; `b2_delete_file_version`; the S3 DeleteObject page (marked stale, 2023).
- The B2 CLI README, releases and subcommand pages (account authorize, key create and list, bucket create, update and get).
- rclone: b2; s3; docs; downloads; release_signing; commands/rclone_size; GitHub.
- Alpine: pkgs.alpinelinux.org (rclone).

### Addendum 2026-11-25 (third) — Kyle approves the B2 plan, with decisions

1. **Object Lock: GOVERNANCE mode, not compliance.** This supersedes "compliance" everywhere in the plan above.
   - DERIVED (Kyle): the realistic threat is the stack machine's write key being stolen. That key never has `bypassGovernance`, so
     governance protects against it exactly as compliance would, while a wrong setting stays recoverable with the master key.
   - The master key lives only in Kyle's password manager and is cleared from the tool after setup.
   - The probe checks that the write key lacks `bypassGovernance`, and that every upload is locked in governance mode for R days.
   - The copy's own per-upload check reads `GOVERNANCE`, not `COMPLIANCE`.
2. **R = 30 days.** DERIVED: one month of protection. The budget check covers growth.
   - **Kyle's "1 GB a year" was a projection for 500 symbols, and is ASSUMED, not measured.**
   - Record the real dump size weekly in health. MEASURED so far: 1.72 MB on 2026-11-25.
3. **Remove SFTP**, and mark IDEA-039 obsolete. Git history keeps both.
4. **Test stand-in: versitygw (Apache-2.0) first.** MinIO (AGPL) only if versitygw cannot do Object Lock, and Kyle is told before it is
   adopted, even for tests only.
5. **Order:**
   1. Build first: code, CI with the stand-in, the gate commit.
   2. Kyle's setup steps, run once with the final, tested commands.
   3. The real-bucket probe.
   4. The drill.
6. **The age key is generated on the laptop.** The private key is stored in the password manager, and is on the laptop's disk only during a
   restore. Kyle commits the public key to `recipients.txt`. The stack machine never holds the private key.
7. **Dead-man monitor.** If no monitor account exists yet for `BACKUP_PING_URL` and `HEARTBEAT_URL`, Kyle's steps include creating it.
   **This PC (DESKTOP-GHDCBPQ) is now the deployed instance**, so both URLs get set here, in `.env` only.
   - MEASURED 2026-11-25: both are blank in this machine's `.env` (checked without printing values).
   - The heartbeat drill of 2026-11-05 used a healthchecks.io account. Kyle's steps create the two checks, and the account only if it is gone.
   - This replaces CLAUDE.md's "`HEARTBEAT_URL` stays blank on development machines" for this machine. Re-run the heartbeat drill here
     once it is set (`docs/HEARTBEAT.md`).
8. **Kyle's steps** apply decision 1: the governance retention command, and an irreversibility warning reworded to match. **Every step that
   is still irreversible is marked.** Still irreversible:
   - enabling Object Lock on the bucket (it cannot be disabled);
   - the bucket name;
   - a key's capabilities (a key cannot be edited, only deleted and replaced).

   No longer irreversible: governance retention, which the master key can shorten or remove.

### 2026-11-25 — built: the off-box copy to Backblaze B2 (SFTP removed); tested against a stand-in, not yet against Backblaze

**Built** (plan: addendum 2026-11-25 second; Kyle's decisions: third). `docs/BACKUP.md` "Scheduled backups" is rewritten and is
the reference.
- **`infra/backup/`:**
  - `run-copy.sh` rewritten for B2;
  - `verify-destination.sh` rewritten as the real-bucket probe (write mode, and `--read`);
  - `fetch-b2.sh`, new (the laptop's download, version-aware);
  - `lib.sh`: the ssh classifier and the bare-IP rule are out. In: `s3_region`, `s3_request` (curl `--aws-sigv4`, credentials on
    stdin), `classify_http`, `classify_rclone`, `parse_versions`, `list_all_versions` (paged), `bucket_bytes`, `delete_markers`,
    `budget_state`, `retention_ok`, `judge_capabilities` / `check_key` (`b2_authorize_account`, v2), `upload_wanted`;
  - `EX_HOSTKEY` became `EX_ALERT` (76), for `AuthRefused`, `CapabilityTooBroad`, `NotLocked`, `Tampered` and `OverBudget`;
  - `task_finish` writes `output_bytes` and `output_watermark`;
  - `backup-loop.sh` signals the monitor once per occurrence, with the class;
  - removed: `acl-experiment.ps1`, `acl-survey.ps1`, `prune.sh`, `unset`; `entrypoint.sh` is simplified (no key files).
- **`infra/backup/Dockerfile`:** rclone 1.76.0 pinned (release zip plus SHA256 per architecture); `jq` added; `openssh-client` removed.
- **`infra/restore-backup.sh --from-b2 [name]`**, with the read key from `.env`, handed to the container by name.
- **Compose:** `B2_BUCKET`, `B2_ENDPOINT`, `B2_KEY_ID`, `B2_APPLICATION_KEY`, `B2_LOCK_DAYS` replace the `BACKUP_SSH_*` settings and the
  key-file binds. `.env.example` is rewritten to match.
- **Migration 0015:** `task_runs.output_bytes` (commented).
  - The probe's `data_state()` adds `output_bytes` / `output_watermark` per task, and `backup_sizes`: the newest successful backup of
    each of the last 8 weeks.
  - `/health/data` `backups` adds `backup.sizes_weekly`, and on the copy `destination`, `bucket_bytes`, `budget_bytes`,
    `budget_state`, `copied_through` and `tampered`.
  - `settings.BACKUP_BUDGET_*`: 10 GB, 80%, 95%.
- **CI:**
  - a new `backup-offbox` job runs `infra/smoke-m2-slice2.sh`;
  - `security` also builds and scans the backup image, **report-only** (below).
- **Docs:** `docs/BACKUP.md` (the section, the drill Parts A to C, Kyle's steps); `docs/HEALTH.md` (the fields and error classes);
  `docs/RUNBOOK-IMAGE-CVE.md` (the backup image's scan, the rclone bump); IDEA-027 addendum (licences outside the pip gate);
  `CLAUDE.md`.

**MEASURED 2026-11-25:**
- **rclone 1.76.0:** "Good signature" on `SHA256SUMS` from the key with fingerprint `FBF737EC...54FA`. The zips are 32.2 MB (amd64) and
  29.2 MB (arm64); the binary is 85.8 MB (amd64), which replaces the plan's ASSUMED 60 to 110 MB. The backup image grew from 2.57 GB to
  2.68 GB.
- **versitygw v1.11.0 (Apache-2.0) can do it all**, so MinIO was not needed:
  - a bucket with Object Lock and a GOVERNANCE 30-day default;
  - version delete refused to the writer, with or without bypass; root's delete refused "because object protected by object lock";
  - a same-name upload keeps the old version;
  - per-user policies (the writer cannot read objects or change the lock).
- **rclone** uploads into the locked bucket only when told not to HEAD (`--no-check-dest --s3-no-head`): a HEAD needs read, which the
  write key does not have. Multipart (210 MB) works, and every object got GOVERNANCE for 30 days.
- **curl's `--aws-sigv4`** reads retention and the version listing (with delete markers), with credentials on stdin.
- **S3 error bodies echo the access key ID** (`<AWSAccessKeyId>`). That is why only class names are stored.
- **rclone reads every `RCLONE_*` environment variable as a flag:** the build argument `RCLONE_VERSION=1.76.0` became `--version` and
  failed the build. The build arguments are `PIN_*`, pinned by a test.
- **versitygw requires `Content-MD5` on the lock configuration**, as AWS does. The smoke computes it with `md5sum` and `base64`.
- **The backup image's first Grype scan** (CI's flags) exits 2. Its fixable HIGH and CRITICAL findings:
  - in the Timescale base: `postgresql16` 16.15 (38, fixed in 16.16), `libpq`, `krb5-libs`, `libssl3` / `libcrypto3`, `libexpat`,
    `libxslt`, `musl`, `python3`, `zlib`, and the base's own `timescaledb-parallel-copy`;
  - in Alpine's `age` (`golang.org/x/crypto` v0.24.0, go1.25.10);
  - **none in rclone.**
- **arm64** (QEMU): the backup image builds with the pinned arm64 hash, and rclone, jq and age run there.

**Tests:**
- `infra/backup/selftest.sh`: 124 assertions, in the image.
- `infra/smoke-m2-slice2.sh`, rewritten against the stand-in: PASS on the first full run (2026-11-25 07:31Z).
  - Uploaded once, locked, and restored with the read key through `--from-b2`. The write key cannot download.
  - The probe passes with both keys and fails an open bucket ("the version was DELETED").
  - Each alert class (capabilities, unrestricted key, 401, no lock, wrong secret, budget, tampering) exits as documented.
  - The scheduler's catch-up and ping work. An alert signals the monitor exactly once in 11 failures; a transient failure never does.
  - The retry classes hold: 1, 9 and 4 attempts in 16 s.
  - `not_configured` is reported, and no key or key ID appears in `task_runs` or `/health/data`.
- Python tests: `test_backup_health.py` (6 new; rule 9: the backup row carries larger numbers than the copy's, and the backup row says
  `Tampered`); `test_backup_sizes_db.py` (new, real Postgres; rule 9: a copy row, a failed backup and a size-less backup in the same
  week would each win if the query lost a filter); `test_backup_budget.py` (new: the shell and the API share the budget lines; the
  rclone pin is one definition; no `RCLONE_*` build argument; the capability lists).
- **Mutation:** new suite `bash infra/mutation-check.sh b2-backup`, **10/10 caught** (`docs/evidence/2026-11-25-b2-backup-mutation-check.txt`).
  The shell scripts' keyed lookups are covered by the smoke and the self-test, not by a mutation harness (`tools/mutate.py` mutates
  `backend/` only). That is a recorded limit.

**Changed from the plan, recorded:**
1. **rclone's `--immutable` is not used.** It needs a HEAD, and the key has no read. "Never upload a name twice" comes from the version
   listing; B2 keeps the old version in any case.
2. **`AuthRefused`, `CapabilityTooBroad` and `NotLocked` page and retry at the long cap (exit 76).** The plan had them under
   configuration (78, not before the next slot). That way a key fixed in Backblaze's console is picked up within hours without a restart.
3. **The backup image's scan is report-only** (`fail-build: false`), not failing. **FLAGGED FOR KYLE:**
   - Its fixable HIGH and CRITICAL findings are in the Timescale base, which is the stack's own Postgres (16.15, fixed in 16.16), and
     in Alpine's `age`.
   - A failing scan would keep CI red until the Timescale image is bumped, a version decision with restore consequences.
   - Set `fail-build: true` when they are cleared.
4. **The same-name probe (step 6) records the upload and checks the original survives.** B2 cannot refuse the upload. This was
   already stated in the plan; noted here because Kyle's wording was "an overwrite is refused".

**ASSUMED until `verify-destination.sh` runs against the real bucket:**
- the v2 `b2_authorize_account` shape;
- capabilities enforced on S3 calls;
- path-style requests to `https://s3.<region>.backblazeb2.com/<bucket>`;
- the bucket's default retention applying to S3 uploads (rclone sends `Content-MD5`; whether B2 requires it is not known);
- what a $0 cap does;
- that hidden versions are billed;
- the b2 tool's `account clear` (Kyle's step A10).

Kyle's steps use the b2 tool's documented syntax and **were not run by Claude**: the first real run is their test.

**FLAGGED FOR KYLE: the heartbeat on this PC.** This PC sleeps or is off for 10 to 13 hours most nights (MEASURED from its event log,
2026-11-21 to 11-24). With `HEARTBEAT_URL` armed (5-minute period, 40-minute grace) every such night pages. The steps say so (A12).

**Not done:** Kyle's steps (Part A), the real-bucket probe, the drill (Parts B and C). In that order, after this commit.

**One ledger row closed by hand (2026-11-25, after `97dd30e`).** The stand-in smoke's `docker compose up -d --build` (07:31Z) restarted
this PC's `backup` service on the new image before migration 0015 existed. Its run failed `NoRecipient` as usual, but its final write
(`output_bytes`) failed, leaving `task_runs` row 15663 at `running`. Backup rows are not swept, so nothing would have closed it. It was set
to `failed` / `NoRecipient` with an `error_message` saying why: one `UPDATE ... WHERE id = 15663 AND status = 'running'`. The stack is now
at 0015, and the 08:00Z run wrote its row normally. Lesson: a smoke that rebuilds the stack runs new code against the dev database's
current schema. Run the migration first when a build adds one.

### Addendum 2026-11-26 — Kyle approves adbdd75, 97dd30e, 5222520 and the three plan changes; the heartbeat; the database image bump

**Approved:** `adbdd75`, `97dd30e`, `5222520`, and all three changes from the plan (no `--immutable`; the alert classes exit 76 and retry at
the long cap; the backup image's scan report-only).

1. **The heartbeat is NOT armed on this PC.** MEASURED: it is off or asleep 10 to 13 hours most nights (event log, 2026-11-21 to 11-24), so a
   5-minute heartbeat would page nightly, and an alert that fires every night teaches ignoring it.
   - **Armed:** `BACKUP_PING_URL` only. The healthchecks.io check has period 1 day and grace 12 hours. DERIVED: a page means no verified
     backup in 36 hours, and a night off fits inside that window.
   - Worked through from the event log: after a wake-time catch-up near 09:00 and a next day off until about 16:15, the gap between
     pings is about 31 hours, inside 36.
   - The same 36 hours as `BACKUP_STALE_AFTER_HOURS`, so the page and `/health/data`'s `stale` agree.
   - **`HEARTBEAT_URL` waits until FlowDesk runs on an always-on host. Known gap, recorded** (CLAUDE.md, `docs/HEARTBEAT.md`,
     `docs/BACKUP.md` Limits): until then, an outage on an awake PC shows on `/health/*` but does not page. A dead stack still stops the
     backup pings, so it pages within 36 hours that way, and only that way.
   - This replaces addendum 2026-11-25 (third) item 7's "both get set here".
2. **The Timescale/Postgres image bump (16.15 to 16.16): approved, scheduled after IDEA-029's drill passes.** Never change the database
   image before an off-box backup has been proven to restore. **Order:**
   1. the drill passes;
   2. a fresh verified backup;
   3. the bump per `docs/RUNBOOK-IMAGE-CVE.md`, including any TimescaleDB extension update;
   4. the gate;
   5. CI.

   The backup image's scan stays report-only until then. Added to the pre-flag checklist.
3. **Kyle's steps** in `docs/BACKUP.md` are updated for item 1: step A12 makes one check, `flowdesk-backup`, and `HEARTBEAT_URL` stays blank.

### Addendum 2026-11-27 — OPEN slice-2 items: the tamper check treats B2's lifecycle hides as tampering; a spending-cap refusal pages as a key problem; the test gate shows the DB password in a process listing. Fixes decided, NOT BUILT

**Found** (2026-11-27, reading the code during drill step A7, before any real upload). The check fails `Tampered` on **any**
delete marker under `flowdesk/`, with no notion of age:

- `infra/backup/lib.sh:223`: `delete_markers() { awk -v p="$1" '$1 == "D" && index($2, p) == 1 { print $2 }'; }`
- `infra/backup/run-copy.sh:82` counts them; `:149`: `[ "$tampered" -eq 0 ] || fail Tampered ...`

Its premise, "FlowDesk never makes one there" (`lib.sh:221`), is false once step A7's lifecycle rule exists: the rule FlowDesk configures hides
each object at 31 days. B2's S3 API lists a hide as a delete marker (ASSUMED from Backblaze's docs; a lifecycle hide has never been observed, and
`verify-destination.sh` step 7 only makes a manual hide under `probe/`). **Consequence:** from 31 days after the first real upload, every nightly
copy fails `Tampered`, exits 76 and pages; a real hide would then look the same as the noise. CI cannot see it: the versitygw stand-in has no
lifecycle rules, and `selftest.sh:124-129` tests the parser only.

**Fix (Kyle, 2026-11-27; build after drill Part A, not before):** classify each delete marker by the upload stamp in the object's own name
(`flowdesk_<UTC stamp>.tar.age`), with R = the 30-day retention:

1. marker on a key whose stamp is **less than R+1 = 31 days** old: `Tampered` (pages, as now);
2. marker on a key **31 days or older**: an expected lifecycle hide. Counted in `/health/data` (for example `lifecycle_hidden`), no page;
3. marker on a key that **does not match the name pattern**: `Tampered`.

No dependence on `LastModified`, and none on whether B2 removes the marker at day 32 (ASSUMED either way until observed on the real bucket).

**Tests:** the stand-in with a lifecycle-style marker on an old key (passes) and an early hide on a recent key (fails `Tampered`); a mutation
check of the age boundary.

**Deadline:** before the first real upload to B2 turns 31 days old. None has happened yet (backups fail closed with `NoRecipient` until drill
step A13). **Added as a condition for closing IDEA-029** (`docs/SPEC-DEFECTS.md`, `docs/BACKUP.md` "Closing the slice").

**Second open item, same post-Part-A fix: a B2 spending-cap refusal pages as a key problem** (found 2026-11-27 at drill step A11).
Both paths classify by HTTP status alone:

- `infra/backup/lib.sh:148` (`classify_http`, used by `check_key` and the version listing): `401 | 403) echo AuthRefused ;;`
- `infra/backup/lib.sh:160` (`classify_rclone`, the upload): `StatusCode: 40[13]|...|AccessDenied|...` gives `AuthRefused`

B2 answers a reached cap with 403 (ASSUMED from Backblaze's docs, which list `transaction_cap_exceeded` and its storage and download variants for
the native API; the S3 API's wording is undocumented; never measured). The first call of every run, `b2_authorize_account` in `check_key`, is
Class C, so a reached Class C cap would fail the run `AuthRefused`, exit 76, and page "the B2 key was refused". Likelihood today is low (a run
makes a handful of Class B/C calls against 2,500 a day each; the call count is ASSUMED, not counted), and the storage cap sits at the free
10 GB, above `OverBudget`'s 95% line, which should fire first (not measured).

**Fix (Kyle, 2026-11-27; built with the tamper fix, after drill Part A):**

1. A new class **`CapExceeded`**. It pages (exit 76, `/fail` once per occurrence) with the message **"B2 spending cap reached, backups stopped"**.
2. It is decided from the **response body**, matching B2's documented cap codes: the native JSON `code` (`check_key`), the S3 XML `<Code>` (the
   listing), and rclone's stderr (the upload). **The codes are ASSUMED until one real cap refusal is captured**, and say so in the code.
3. **A 401/403 that matches no known cap code stays `AuthRefused`**, so an unknown refusal never gets quieter.
4. Tests as for the tamper fix (rule 9): each path with a cap body gives `CapExceeded`, a plain 401/403 and an unknown body give
   `AuthRefused`; mutation checks on each match.

**Added as a condition for closing IDEA-029** (Kyle, 2026-11-27), like the tamper fix: `docs/SPEC-DEFECTS.md`, `docs/BACKUP.md`
"Closing the slice" (item 5), `CLAUDE.md`.

Caps found at A11, already set when the account was opened (Kyle edited nothing): Storage $0 (10 GB), Download $0 (1 GB/day), Class B and Class C
at the free 2,500/day; Class A is not listed (Backblaze does not charge for it). Email alerts on, all.

**Third open item, small: `ci-checks.sh` puts the dev database password on a command line** (found 2026-11-27, MEASURED: a `ps -ef`
during the test gate printed it). `infra/ci-checks.sh:77` passes
`-e "DATABASE_URL=postgresql+asyncpg://${POSTGRES_USER}:${POSTGRES_PASSWORD}@postgres:5432/${POSTGRES_DB}"` to `docker run`, so the value
is an argument of the `docker` process and any process listing on the machine shows it. It is the local stack's `POSTGRES_PASSWORD`, not a
B2 credential; it is now also in one Claude Code session transcript.

**Fix (Kyle, 2026-11-27):**

1. Pass it through the environment, never as an argument value: export the variable and use `-e DATABASE_URL` (the name only), or
   `--env-file` on a private temp file.
2. A test that the command line contains no secret (the `docker run` argument list holds no `POSTGRES_PASSWORD` value).
3. **Rotate `POSTGRES_PASSWORD` in the post-drill maintenance window, with the Timescale/Postgres image bump** (addendum 2026-11-26 item
   2), not now.

Not a condition for closing IDEA-029.

**Also recorded (2026-11-27, the gate runs around this addendum):** the first `commit-gated.sh` call was refused by auto mode and did not
run, and the session reported it as running; the retry did run. Stopping a background task stopped its wrapper shell but **not**
`commit-gated.sh` under it, which would have committed `docs/BUILD-LOG.md` alone with a message for four files. It was found with `ps`
and stopped with its test run and test container before any commit. The killed run left one scratch database (`flowdesk_macro_<hex>`,
made by `test_macro_metrics.py`'s fixture, whose `finally` never ran); it was dropped by hand. Check with `ps` that a stopped gate is
gone before starting the next.

**Drill progress, recorded here (Part A, 2026-11-26 to 11-27):** A1 (region CA East), A2 (`b2-windows.exe` v5.0.3; SHA256 matched the release's
`sha256` line, checked 2026-11-27 on this PC), A3, A4, A5 (bucket `flowdesk-backups-<random>`, Object Lock on, `allPrivate`; the name is kept in `.env` and Bitwarden, not here) A6 (governance,
30 days, checked), A7 (both lifecycle rules, checked), A8 (bucket re-read: lock, retention, rules, `allPrivate`), A9 (write key in `.env` on this
PC and Bitwarden, read key in Bitwarden only; `key list -l` checked: two keys, bucket-restricted, exactly the listed capabilities), A10 (signed
out) and A11 (caps, above) are done. **A3 was done twice:** the first master key was pasted into a Claude Code session before it was saved anywhere, so it
was regenerated (which revokes the first) before any use, and the new one lives only in Bitwarden. Steps A4 onwards ran in **Windows PowerShell,
not Git Bash**: A7's JSON needs `--%` and backslash-escaped quotes there (PowerShell 5.1 strips embedded double quotes). `docs/BACKUP.md` still
gives the Git Bash forms; correct it when the drill is written up.

### 2026-12-01 — A15 failed at step 1: B2 refuses `b2_authorize_account` v2 (and v3) for this key. Fixed: v4, a fixture from the real service, a named 400, https:// required

**What happened.** Drill step A15 (`verify-destination.sh`, write key) printed `FAIL the key: S3Failed`. Step 1 is `check_key`
(`infra/backup/lib.sh`): one GET to `b2_authorize_account`, the code passed to `classify_http`, which gives `S3Failed` to any code outside
2xx, 000, 429, 5xx, 401, 403 and 404.

**MEASURED 2026-12-01** (in the backup container, one request per version, values never printed):

| Version | Answer |
|---|---|
| v2 (what the code called) | 400 `bad_request`, "This request is not currently supported on API version number 2" |
| v3 (the version in the approved fix) | 400 `bad_request`, "... version number 3" |
| v4 | 200; `apiInfo.storageApi.allowed.{buckets:[{id,name}], capabilities[], namePrefix:null}`; one bucket, equal to `B2_BUCKET`; exactly the five write capabilities |

Why B2 serves this key on v4 only is not known (an ASSUMED reading was "newer keys need v3"; v3 refused too). The capability ORDER differed
between calls; the judge reads them as a set.

**Also MEASURED: `B2_ENDPOINT` in `.env` had no scheme** (`s3.<region>.backblazeb2.com`). `s3_region` stripped any scheme and accepted it,
so the preflight passed; curl sends a schemeless URL over plain http. Kyle is fixing `.env`.

**Approved (Kyle, 2026-12-01) and built.** Kyle approved v3; the measurement showed v3 refused, and Kyle chose v4 when asked.
1. `check_key` calls `b2api/v4` (`B2_AUTHORIZE_DEFAULT`). `judge_capabilities` reads v4's shape: exactly one bucket, equal to `B2_BUCKET`,
   passes; the list null, missing, empty (DECISION: read as unrestricted; ASSUMED meaning) or longer than one, even with ours in it, is
   `CapabilityTooBroad` (pages); one other bucket is `ConfigInvalid`; any shape not known (the old v2 shape, a list where an object belongs,
   a nameless entry, no capabilities, an error body) is `CapabilityUnknown` (fails closed).
2. A 400 from authorize is `ApiRefused` (`classify_authorize`), never `S3Failed`. Exit 1, the long cap; it does not page at once (the
   missing daily ping pages within 36 hours). `run-copy.sh` names it.
3. `s3_region` requires `https://s3.<region>.backblazeb2.com` unless `B2_REGION` is set (the stand-in). `run-copy.sh` and
   `verify-destination.sh` already refused through it; `fetch-b2.sh` now has the same preflight. All give `ConfigInvalid` or a FAIL line.
4. **The fixture:** `infra/backup/fixtures/b2-authorize-v4-write.json`, the real v4 answer with `accountId`, `authorizationToken`, the bucket
   id and name replaced by placeholders, everything else as B2 sent it, and a `_fixture` note saying where and when. The redaction ran in the
   container and refused to print if any original value survived. `selftest.sh` and the smoke's stand-in build every case from it by one jq
   filter; the hand-made v2 answers are gone (the v2 shape stays as an "unknown shape" case).

**After the fix, against the real service (MEASURED 2026-12-01, classes only):** `check_key` gives `ok` on v4 (restricted to `B2_BUCKET`,
the five write capabilities), and `ApiRefused` when pointed at v2 or v3.

**Tests.** `selftest.sh` 153 assertions. Rule 9: two-bucket answers with ours first and ours second (a lookup that stopped at the first or
the last match would pass), ours listed twice, and one other bucket. `check_key` end to end with curl replaced by a function (asks v4;
200 / 400 / 401). Smoke (`smoke-m2-slice2.sh`, CI `backup-offbox`): new cases for two buckets, the v2 shape, a 400 (`ApiRefused`, in the copy
and the probe), and an endpoint without `https://` (copy and probe).
**Mutation:** new `bash infra/mutation-check.sh b2-shell` (`infra/backup/mutations.sh`): lib.sh mutated in a copy, the self-test run against
it in the backup image. **17/17 caught** (`docs/evidence/2026-12-01-b2-shell-mutation-check.txt`). This closes part of the recorded limit
"the shell scripts are not mutation-checked" (`docs/BACKUP.md`).

**Lesson.** The stand-in passed because it was built from the same assumption as the code: the smoke's `b2_authorize_account` answers were
hand-written in the v2 shape the parser expected, so the two agreed with each other and neither was checked against Backblaze. The
assumption was labelled ASSUMED in the code and the docs, and that did not stop it reaching the drill. **A fixture from the real service is
what catches that:** the stub must be built from a captured answer, not from the parser's idea of one. Apply it to every stand-in that
answers in a provider's shape: capture once from the real service, redact, keep the capture note in the file.

Not counted under CLAUDE.md rule 10 (numbers written as fact and falsified): the v2 shape was written as ASSUMED, and so was my "v3 serves
newer keys" in the plan. Kyle may rule otherwise. Next: Kyle fixes `https://` in `.env` and re-runs A15.

### Addendum 2026-12-02 — Kyle's decision: `ApiRefused` pages at once. Post-Part-A batch, NOT BUILT

**Decision (Kyle, 2026-12-02):** `ApiRefused` (a 400 from `b2_authorize_account`, added 2026-12-01) becomes an alert class like
`AuthRefused`: **exit 76, and `/fail` POSTed once per occurrence** by `backup-loop.sh`. **Why:** a refused API version never recovers by
retrying; it needs a code change, so waiting up to 36 hours for the missing daily ping to page is waiting for nothing.

**Today (as built in `a2aad83`):** `exit_code_for_class` gives it the default, 1 (the 6-hour cap, no page). The comment at
`classify_authorize` in `infra/backup/lib.sh` and the retry table in `docs/BACKUP.md` say so; both change when this is built.

**Build with the post-Part-A batch** (the tamper fix and `CapExceeded`, addendum 2026-11-27), not before:

1. `lib.sh`: add `ApiRefused` to the exit-76 list in `exit_code_for_class`, and to the alert list in its comments; `backup-loop.sh`'s
   DECISION comment that names the alert classes; `docs/BACKUP.md` (the "alert classes page at once" list and the retry table).
2. **Tests, as for the rest of the batch:** `selftest.sh` moves `ApiRefused` from the long-cap list to the "pages at once (76)" list; the
   smoke's `expect_copy` case for `cgi-bin/badreq` expects exit 76, and a scheduler-loop case like the `toobroad.json` one shows `/fail`
   reached exactly once for a 400.
3. **Mutation:** `infra/backup/mutations.sh` gains "ApiRefused is not an alert class" (drop it from the 76 list); it must be caught.

**Interaction with `CapExceeded`:** none expected. A cap refusal is a 403 (ASSUMED, addendum 2026-11-27) and `ApiRefused` is a 400 only, so
the two are decided by different status codes; the batch's tests keep a 400 with a cap-like body as `ApiRefused`, so the order of the
checks cannot silently change a class.

Not a condition for closing IDEA-029 (Kyle named it part of the batch, not a closing item).

### 2026-12-03 — A15 passed (2026-12-02, transcribed); settle snapshots 11-25 to 12-01, 11-28 and 11-29 missed

**A15: `RESULT: OK (write key)`, 2026-12-02 01:28 ET.** Kyle ran `verify-destination.sh` (write mode, write key) on this PC, after the
`https://` endpoint fix in `.env` and the move to `b2api/v4` (`a2aad83`). **The raw terminal output was not kept.** What follows is
transcribed from Kyle's run as reviewed in the planning chat, not copied from a saved file:

| Step | Result |
|---|---|
| 1. key check | OK |
| 2. upload | OK |
| 3. governance lock | OK, retention >= 29 days remaining |
| 4. plain delete | refused (403) |
| 5. delete with bypass-governance | refused (403) |
| 6. same-name upload | the original version survives |
| 7. hide | allowed; the locked version is retained |
| 8. bucket usage | 1,916,712 bytes |

Final line: `RESULT: OK (write key)`. **Rule from now on (Kyle, 2026-12-03): every A15 run saves its output to `docs/evidence/`.**

A cross-check from stored numbers, which agrees with step 8: the 00:14 ET catch-up copy (`task_runs` 20653) measured the bucket at
1,916,568 bytes (one backup); A15's probe added 144 bytes (1,916,712); the 03:00 ET copy (21073) measured 3,849,664 = 1,916,568 +
1,932,952 (the 03:00 dump) + 144. The `--read` half of A15 (the laptop, read key) is not part of this entry.

**Settle snapshots committed** (`docs/evidence/settle/`, the two-week tail; slot 09:00 ET = 14:00Z daily, `FlowDesk-settle-daily`):

| Slot | Snapshot | Recorded as |
|---|---|---|
| 11-25 | `snap-20261125T140009Z.json` | on time |
| 11-26 | `snap-20261126T232721Z.json` (18:27 ET) | **late**, about 9.5 h |
| 11-27 | `snap-20261127T140005Z.json` | on time |
| 11-28 | none | **missed** (`missed.txt`) |
| 11-29 | none | **missed** (`missed.txt`) |
| 11-30 | `snap-20261130T175423Z.json` (12:54 ET) | **late**, about 3.9 h |
| 12-01 | `snap-20261201T140008Z.json` | on time |

A late snapshot is that day's own observation, taken at its own time; per the rule of 2026-11-20 a missed slot is never filled in
afterwards, and no later snapshot stands in for 11-28 or 11-29. `run.log` has no entry for either day (as on 11-21): the task did not
run at all. The cause was not investigated (this PC is off or asleep 10 to 13 h most nights, CLAUDE.md; whether it was off for the whole
days is not known). The tail's comparison across these snapshots, and the D+3 question (addendum 2026-11-18 second), are not done here.

### 2026-12-05 — Settle tail reviewed (snapshots 11-25 to 12-03): no change certainly after S, none at D+3 or later. Slots 12-02 and 12-03 missed. Startup-ordering defect logged

**Read-only review.** Nothing was fetched, and no code or policy changed. Output: `docs/evidence/2026-12-05-settle-tail-review.txt`.
Script: `docs/evidence/settle/tail_review.py.txt`. It reads only the snapshot files.

**Slots.** 12-03 09:00 is recorded as **missed**: no run.log entry, and the PC was asleep 02:37 to 10:41 EST, past the trigger's 09:30 end
boundary. **12-02 09:00 was also missed and had not been recorded** (the 12-03 entry above covers 11-25 to 12-01). The PC was asleep 03:06
to 17:13 EST, and StartWhenAvailable did not run the task after the wake. Both slots are now in `missed.txt`. The scheduled task reports
`NumberOfMissedRuns` 2. **The tail window (11-19 to 12-03) is over.** Its five snapshots are 11-25, 11-26 (late), 11-27, 11-30 (late,
12:54 ET, in session) and 12-01.

**Result** (MEASURED 2026-12-05 from those five snapshots; SPY, QQQ, XLK; S = 15m D+1 09:00, daily D+2 09:00, counted in sessions;
the 11-27 early close is taken from the 15m bars):
- **669 bars compared** (471 15m, 198 daily), each with two or more completed observations. Six observations of bars still forming
  at 11-30 12:54 were dropped.
- **23 bars changed.** None changed certainly after S, and none certainly before it except two daily bars. Changes by field:
  - 15m: 21 bars changed volume and 2 changed price (Close, and Adj Close with it). All 21 are 11-30 bars. The change lies between
    the in-session look (11-30 12:54, S-20.1 h) and the 12-01 09:00:06 look, which is **6.8 s after S**. So it straddles S by rule,
    though in practice it came before S.
  - Daily: 2 bars changed volume (11-24 QQQ +1.03 %, SPY +0.18 %), certainly before S. **Daily OHLC and Adj Close did not change.**
- **Largest change after S: none observed.** The largest change straddling S is QQQ 15m 11-30 11:30 volume, 74,035,839 to 1,732,112
  (-72,303,727, -97.66 %). The largest relative change is QQQ 12:30 (-98.32 %). The largest price change is SPY 12:30 Close, 732.89 to
  732.91 (+0.0027 %), with XLK 12:30 at -0.0031 %. **New observation, not a decision:** completed 15m bars seen in session carried
  volume far above their next-morning value. Ten of the 11 QQQ bars that changed were 6 to 59 times higher, and three SPY bars were
  8 to 12 times higher. The rest moved by under 0.11 %, except the bar that had just closed (12:30, which ended 9 minutes before the
  look): it went up 9 % (SPY) and 16 % (XLK).
- **D+3 or later: no change**, neither certainly after D+3 09:00 nor straddling it. Coverage: 312 15m and 192 daily compared bars had
  two or more looks at or after D+3 09:00. Only these could have shown such a change.

**Limits.** The window has three symbols and five snapshots, with gaps of up to three days between looks (11-28, 11-29, 12-02 and 12-03
missed). A change that came and went between two looks is invisible. The earlier snapshots (11-16 to 11-24) are outside this review's
window. **No revision policy is proposed here** (Kyle, 2026-12-05). The D+3 question of the 2026-11-18 (second) addendum now has this
evidence and waits for Kyle.

**Startup-ordering defect, logged for the post-Part-A fix batch. NOT BUILT, fix not decided.** When the stack starts, the backup
container's catch-up runs before Postgres accepts connections. `task_start` fails, and `run-copy.sh` / `run-backup.sh` log
`*_bookkeeping_failed` and exit `EX_TRANSIENT`. The loop retries in 900 s. **The failed attempt leaves no `task_runs` row, so it shows
only in the container log**, and `/health/data` never sees it. The backup service has no `depends_on` on purpose (`docker-compose.yml`,
the comment above `backup:`). That comment calls Postgres being down "a failed attempt that is retried", but the attempt is never
recorded. Occurrences (MEASURED 2026-12-05 from `docker logs flowdesk-backup-1` and `task_runs`):

| Start (UTC) | Attempt | Retry that wrote a row |
|---|---|---|
| 2026-12-03 06:14:07 | copy | 06:29:33, `task_runs` 21127, uploaded 0 |
| 2026-12-05 02:31:01 | backup and copy | 02:46:20, rows 23566 / 23567 |
| 2026-12-05 20:04:56 | copy | 20:20:00, row 23817, uploaded 0 |

Nothing paged and no backup was lost: each retry succeeded 15 minutes later.


### 2026-12-12 — Part C on the laptop: read-key probe OK, restore from B2 OK, laptop fingerprint taken. Desktop fingerprint PENDING. The age key was not in Bitwarden until today. Five items for the post-Part-A batch, NOT BUILT

**Part C, 2026-12-12, laptop `Wazza`** (Kyle ran every step; transcribed):
- **Read-key probe: `RESULT: OK (read key)`, exit 0** (`docs/evidence/2026-12-12-verify-destination-read.txt`; the bucket name is
  replaced with `<bucket>`, since it appears in no tracked file). Exactly the read capabilities, restricted to the bucket; the newest
  backup downloads at its listed size; an upload is refused (403).
- **Restore: `flowdesk_20261210T152502Z.tar.age` from B2 into `flowdesk_drill`, OK** (TimescaleDB 2.31.0, alembic 0015).
- **The age key** was checked against the public key on line 8 of `infra/backup/recipients.txt` by a round trip through Bitwarden.
- **Laptop fingerprint at cutoff `2026-12-10T15:25:02Z`** (`docs/evidence/2026-12-12-fingerprint-laptop.txt`). The cutoff is the backup's
  **name stamp**, not the manifest's `created_utc`; see item (c) below.
- **The desktop fingerprint is still PENDING.** Part C step 6 is open until it is taken at the same cutoff and the two match; IDEA-029 does
  not close before that.

**The age private key was not in Bitwarden until 2026-12-12.** A13 step 2 says to put the key file in the password manager and then
delete it from the laptop's disk. That did not happen: until today the only copy was a file left on the laptop, so losing the laptop
would have made every backup unreadable. It is now saved in Bitwarden and verified (the round trip above), and both key files on the
laptop are deleted.

**Logged for the post-Part-A batch. NOT BUILT, each fix still to be decided:**
- **(a) `docker compose run backup` with no command starts the backup scheduler.** That happened on the laptop today. Its copy was refused as
  `CapabilityTooBroad` and nothing was uploaded. **The laptop should not be able to start the scheduler.** Why the refusal named a key
  that is too broad is ASSUMED, not checked: probably the read key, which the shell still exported as `B2_KEY_ID` from the probe step and
  compose passed in through `B2_KEY_ID: ${B2_KEY_ID:-}`. Whether a local dump was also made on the laptop, and whether anything was posted
  to a ping URL, were not checked. After the run, no FlowDesk backup container was left on the laptop (`docker ps -a`, 2026-12-12).
- **(b) BACKUP.md needs Git Bash forms of its commands.** Container paths need `MSYS_NO_PATHCONV=1`, and long command lines can be cut
  when pasted.
- **(c) Part C step 6 should use the name-stamp cutoff, not `created_utc`.** `run-backup.sh` takes the name stamp before `pg_dump` starts
  and writes `created_utc` after it ends, so a row stored during the dump would count on the desktop and be missing from the restore. The
  manifest is also unreadable at step 6: it is inside the encrypted file, which the desktop cannot open, and `restore-backup.sh` deletes
  its work directory on exit. `drill-fingerprint.sql`'s header already describes the name stamp ("taken just before pg_dump starts").
- **(d) `drill-fingerprint.sql`'s header has the laptop and the PC swapped.** The live database is on the PC; the restored one is on the
  laptop.
- **(e) Optional:** set an explicit compose project name to silence the warning "project has been loaded without an explicit name from a
  symlink" (first line of the probe's evidence file).


### 2026-12-13 — Backup fix batch built (spec `docs/specs/2026-12-13-backup-fix-batch.md`, amended at plan approval). Not deployed

The first slice under the spec-driven review rhythm (CLAUDE.md, "Review rhythm"). Kyle approved the plan with six amendments, recorded in
the spec under "Amendments"; where they differ from the spec, they govern. **Built, tested, committed; NOT deployed** (deploying is Kyle's
step: the commands are in the batch's report and below).

**What was built, by spec item:**
1. **Lifecycle hide vs tampering** (amendment 1). Each delete marker under `flowdesk/` is judged by **its own** `LastModified`, never by
   now: `age_at_hide = marker time - the upload stamp in the object's name`. `lifecycle_hidden` iff the name is exactly
   `flowdesk_<YYYYMMDDTHHMMSSZ>[.r<N>].tar.age` directly under the prefix, the stamp survives a round trip through `date`, and
   `age_at_hide >= 30d00h00m` (`LIFECYCLE_HIDE_MIN_DAYS=30`); everything else `Tampered`. A key with both kinds counts as tampered. `probe/`
   is ignored. The count is `task_runs.output_count` (migration 0016) and `/health/data` `copy.lifecycle_hidden`.
2. **`CapExceeded` from the response body**, on all three paths (`b2_authorize_account`, S3 listing/retention, rclone), exit 76 and `/fail`.
   Pattern `cap_exceeded|cap exceeded`, any case, read only on a refusal (401/403). Fixture labels (`infra/backup/fixtures/README.md`):
   authorize body "documented, not captured"; S3 and rclone bodies "ASSUMED: neither documented nor captured" (amendment 2: B2's S3 API
   documents no cap error at all). A refusal matching no cap words still pages, as `AuthRefused`: tested in the self-test and the smoke.
3. **`ApiRefused` pages** (exit 76, `/fail` once), as decided 2026-12-02.
4. **Startup ordering.** Compose: `backup` `depends_on: postgres: service_healthy`. In the scripts: `wait_for_postgres` (up to
   `BACKUP_PG_WAIT_SECONDS`, default 300) before writing the row; exit **73** (`EX_NOBOOK`, retried on the short cap) if it never answers.
   The scheduler counts 73s per step; the third in a row POSTs `BookkeepingFailed` to `/fail` once; the next row records the count
   (`task_runs.bookkeeping_misses`, `/health/data` per step).
5. **No password on the gate's command lines.** `ci-checks.sh test` and `mutation-check.sh` pass `-e PGPASSWORD` by name and a DSN
   without the password (asyncpg falls back to `PGPASSWORD`); lint's `check_no_password_argument` keeps it so. **Not in scope, still
   true:** the smokes (`smoke-slice3/4/9`, `smoke-m2-slice2/3`) and compose's `migrate` service still put the password in a DSN.
6. **The scheduler needs `BACKUP_SCHEDULER_ENABLED=true`** in that machine's `.env`; otherwise one `skipped` row (`SchedulerDisabled`,
   shown as `not_configured`) and it idles (exiting would only be restarted). Fixes 2026-12-12 item (a).
7. **A scheduled CI failure reaches Kyle:** ci.yml's `report` job (schedule only, `needs` every job, lint checks the list) pings
   `CI_SCHEDULED_PING_URL` on success and `/fail` on any failed or cancelled job; a missing secret turns it red (amendment 5).
8. **BACKUP.md:** Git Bash forms (`MSYS_NO_PATHCONV=1`, split lines), Part C step 6's cutoff is the name stamp, the retry table and alert
   list, the opt-in, lifecycle hides. `drill-fingerprint.sql`'s header: PC live, laptop restored, name stamp. Items (b), (c), (d) of
   2026-12-12. Item (e), the compose project-name warning, was optional and is not done.

**Evidence:**
- Self-test in the backup image (busybox): 220 assertions pass, including every amended boundary (29d23h59m Tampered, 30d00h00m hidden,
  malformed Tampered, made at 5d and checked at 40d still Tampered, the rule-9 two-key cases in both orders).
- `bash infra/mutation-check.sh b2-shell`: **55/55 caught** (`docs/evidence/2026-12-13-b2-shell-mutation-check.txt`), among them "the
  marker is judged by NOW" and the threshold (`-gt`, 29, 31, hours). One equivalent mutant was removed, not counted: "the stamp's Z
  optional" survives because the round trip already requires the Z (measured: it survived; reason in `mutations.sh`).
- `bash infra/mutation-check.sh b2-backup`: **16/16 caught** (`docs/evidence/2026-12-13-b2-backup-mutation-check.txt`), six new: each count
  read from its own task's newest row, and 0016's downgrade.
- **Where this was built and run: the LAPTOP (`Wazza`), not the desktop that runs the stack.** Its `flowdesk` database is a bare
  development one (alembic 0002, no captured series; `flowdesk_drill` is Part C's restore), so the test gate's five live-data checks
  skipped there, as allowed (`1008 passed, 5 skipped`: each "unreachable or not migrated (ProgrammingError)", the missing
  `series_history_state`). Not new skips from this batch: they skip on any database without captured series, with or without it.
- **A6:** `bash infra/smoke-backup-startup.sh` passed on the laptop, 2026-12-13, in its own compose project `flowdesk-a6smoke` (its own
  Postgres, env file and ports; amendment 4). A run started with that Postgres stopped waited, then wrote exactly one succeeded row
  once Postgres was up (0 misses); with it down, five misses in a row gave one `BookkeepingFailed` signal, and the next row recorded
  `bookkeeping_misses=5`; `up -d backup` started Postgres first. Cleanup left no container, volume, network or image of that project;
  the `flowdesk` stack ran throughout, untouched. Also runs in CI (`backup-offbox`).
- **versitygw lists a delete marker's `LastModified`** (MEASURED 2026-12-13, a throwaway container: `<LastModified>...Z</LastModified>`,
  no milliseconds), so the stand-in exercises the lifecycle path: `smoke-m2-slice2.sh` hides an object named 31 days old (lifecycle,
  exit 0, counted 1) and a fresh one beside it (Tampered, exit 76, still counted 1).
- **`smoke-m2-slice2.sh` was NOT run locally:** it starts with `docker compose up -d --build`, which would recreate the running stack
  and apply 0016 to its database, which amendment 3 forbids. It runs in CI.

**The first real hide is a measurement (amendment 1).** Around 2027-01-01..03 B2 hides the first backup uploaded under `flowdesk/`.
Record its `age_at_hide` here (marker time from the B2 console or the read key's listing, minus the name stamp). **If it is under 30
days, the assumption is falsified:** stop, flag it, and count it (CLAUDE.md rule 10). Do not lower the threshold to silence the page.
Until then "a lifecycle hide is listed as a delete marker, at day 31" is ASSUMED.

**The falsified count stays six.** Nothing measured in this batch contradicted a plan number.

**Deploy (Kyle), on the DESKTOP:** first `BACKUP_SCHEDULER_ENABLED=true` in the desktop's `.env` (never the laptop's) (without it the rebuilt `backup` idles and the 36-hour
monitor pages); then rebuild and start the stack (the `migrate` service applies 0016); then make the CI check on healthchecks.io and
`gh secret set CI_SCHEDULED_PING_URL`.

### 2026-12-16 — IDEA-029 CLOSED: the desktop fingerprint at cutoff `2026-12-10T15:25:02Z` is identical to the laptop's. Backup fix batch deployed on the desktop

**Part C step 6, desktop `DESKTOP-GHDCBPQ`, 2026-12-16** (Kyle took the fingerprint; checked and committed by Claude):
- **Desktop fingerprint at the name-stamp cutoff `2026-12-10T15:25:02Z`** (`docs/evidence/2026-12-16-fingerprint-desktop.txt`), against
  the live database. **Identical to the laptop's** (`docs/evidence/2026-12-12-fingerprint-laptop.txt`, taken on the restore from B2):
  `diff` after normalising line endings shows no difference on any of the 11 lines (alembic 0015, both hypertables, 30 insert-only
  triggers, 24 symbols and mappings, 5,936 sessions, and the row counts and md5s of `macro_metrics` 57,103, `bars_daily` 12,000,
  `bars_intraday` 26,832, `splits` 5, `distributions` 119). "alembic 0015" on both sides is the version the backup carries; the live
  database is now at 0016 (below), and the fingerprint is taken at the cutoff, not at today.
- With Part A (A15, 2026-12-02), Part B (unattended backups) and Part C on the laptop (2026-12-12), the drill in `docs/BACKUP.md` has
  passed end to end. **IDEA-029 is CLOSED 2026-12-16** (`docs/SPEC-DEFECTS.md`). It no longer blocks M2 slice 6. `BARS_POLL_ENABLED`
  stays false until its pre-flag checklist (addendum 2026-11-20, third) is worked through; closing IDEA-029 does not turn it on.

**The backup fix batch of 2026-12-13 is deployed on the desktop** (Kyle rebuilt the stack). Post-deploy check, 2026-12-16 ~23:37Z, read-only:
- `/health/ready`: `ok`; postgres, redis, worker, ingest_worker `ok`; migrations `current 0016 = head 0016`. `alembic_version` in the
  database: `0016`.
- `/health/data` `backups`: backup `state ok` (last success 2026-12-16T14:54:52Z, `bookkeeping_misses: null`); copy `state ok` (last
  success 23:34:10Z, `destination b2`, `copied_through` 14:54:48Z, `budget_state ok`, `tampered false`, `lifecycle_hidden 0`,
  `bookkeeping_misses 0`). The backup's `null` is ASSUMED to be that row predating 0016 (written by the old image at 14:54, before the
  rebuild); the next nightly row should carry a number. Not checked.
- The `backup` container's log has exactly one `backup_scheduler_started` (23:34:08Z, `at 03:00`, `tz America/New_York`, `offbox b2`): the
  opt-in `BACKUP_SCHEDULER_ENABLED=true` is in effect on this machine (inferred from the log; `.env` not read).

**The healthchecks.io ping URL was rotated** (Kyle). The old checks are deleted once the new one has pinged for the first time. Which
variable(s) changed and whether the new check has pinged were not checked here (`.env` not read).

**Loose end from the laptop session: the filelock bump never reached main.** Redone on the desktop: `requirements-audit.lock`
filelock 4.2.9 -> 4.6.1 (pip-audit listed 25 CVEs against 4.2.9, fixed in 4.3.0 or 4.2.12), commit `ff878b4`, nothing else moved;
audit and licence gates exit 0. The laptop's own lock change, if it still sits there uncommitted, should be discarded, not pushed.

**Still open after closing (unchanged):** the first real lifecycle hide (about 2027-01-01..03) is a measurement (entry of 2026-12-13);
the Postgres 16.16 bump, approved for after the drill, comes next: a fresh verified backup, then the runbook.

### 2026-12-16 (second) — M2 slice 2 CLOSED (Kyle). A defect in the copy alert's class, found while chasing a flaky smoke step: NOT FIXED, waiting for Kyle

**M2 slice 2 is CLOSED, 2026-12-16 (Kyle's call).** Its three closing conditions were met: the restore drill (IDEA-029, closed
earlier today), the tamper check that ignores lifecycle hides, and `CapExceeded` paging as itself (both built 2026-12-13, deployed
today). Still open from the slice, unchanged: the first real lifecycle hide (about 2027-01-01..03) is a measurement; the backup image's
scan stays report-only until the Postgres 16.16 bump.

**The flaky step: `smoke-m2-slice2.sh`, "an alert class tells the monitor ONCE", failed once in CI** (run 49934849927, commit
ff878b4, 2026-12-16: `FAIL: the signal should name CapExceeded`; passed on re-run and on 909db88). The two checks before it passed:
the CapExceeded loop failed at least twice, and the stub saw exactly one `/cgi-bin/hb/cap/fail`. So the monitor WAS told, once. What
was missing was a `copy_fail_signalled` line naming `CapExceeded`.

**Cause (from the code, not reproduced): the class the loop signals is read from a row that need not be its own.**
`backup-loop.sh` takes it with `SELECT error_class FROM task_runs WHERE task_name = 'ops.backup_copy' ORDER BY id DESC LIMIT 1`,
the newest copy row in the database, with nothing tying it to the copy that just exited 76. `task_start` inserts a `running` row
(no class) when a copy begins, and `task_finish` fills in the class when it ends. In this step four loops (`al`, `tr`, `ar`, `cap`) start
together against ONE scratch database, so the cap loop can read another loop's row (`ApiRefused`, `CapabilityTooBroad`,
`Unreachable`) or a row still running (NULL, which becomes `Alert`). It then signals once, with that class. The test was right to fail.

**What it means in production (ASSUMED, by reading the code):** the page is not lost. The POST to `/fail` happens whatever the class is,
and `alert_signalled` is set either way. **It can name the wrong class** if another `ops.backup_copy` row is written to the same database
between this copy's insert and that SELECT. The desktop runs one scheduler, so that needs a second copy at the same time (a manual
`run-copy.sh` during a scheduled run). It is the CLAUDE.md rule 9 hole, a keyed read without its key, which every test missed
because the loop tests ran one loop per database until this step.

**Not fixed, by instruction:** a cause in the alert code is stopped and reported, not fixed. The obvious fix is for `run-copy.sh` to hand
its own class to the loop (or the loop reads `WHERE id = <the row this copy started>`), with a rule 9 test in which a second copy's row
is newer. That changes alert code and needs Kyle's go-ahead. No retries or sleeps were added to the smoke, and the 20-run proof was not
done: it would prove a test fix, and there is none to prove. The smoke cannot run on this PC anyway (`docker compose up -d --build` would
recreate the running stack).

### 2026-12-16 (third) — Base image: seven Debian packages patched on top for the scan's HIGH findings (runbook step 3b, not a re-pin)

The `security` job had been red on every run since at least 2026-12-07 with fixable HIGH findings in the backend image: `libc6` and
`libc-bin` (CVE-2026-136270, CVE-2026-84243; fixed in 2.41-12+deb13u6); `openssl`, `libssl3t64` and `openssl-provider-legacy`
(CVE-2026-107493, -107494, -107496, -121482, -124709, -84786, -88823, -95691, -95692; fixed in 3.5.10-1~deb13u1); `passwd` and `login.defs`
(CVE-2026-150246; fixed in 1:4.17.5-0+deb13u1).
- **Step 2 (MEASURED 2026-12-16):** the newest published `python:3.12-slim` (index `sha256:5b5fe805d367...`) still carries every old
  version; `apt-cache policy` shows each fix as the Candidate in `trixie-security`. So **3b, not 3a**: a newer digest would not help.
  The pin is unchanged (`sha256:191083cd...`).
- **Fix:** a patch block in `backend/Dockerfile`: `--only-upgrade` of those seven packages, one `dpkg --compare-versions ... ge` check per
  package.
- **Verified locally (step 4):** amd64 and arm64 (QEMU) build with `--no-cache`, and all seven are at the fixed versions on both.
  Grype with CI's flags (`--only-fixed --fail-on high`) exits 0 on amd64.
- **Not run locally:** `smoke-slice2.sh`. It does `docker compose up -d --build api`, which would replace the running API, a deploy.
  CI runs it.
- **Remove the block** at the first pin bump whose base ships all seven fixed versions (step 5).

### 2026-12-16 (fourth) — The copy alert's class comes from the run itself (FIXED, Kyle approved); smoke-m2-slice2.sh runs in its own compose project

**The fix (the defect of 2026-12-16, second).** The class sent to `BACKUP_PING_URL/fail` now comes from the copy that failed, never
from a database lookup. `backup-loop.sh` makes a fresh, empty file for each copy run (`mktemp`) and passes it as `COPY_CLASS_FILE`.
`run-copy.sh`'s `fail()` writes its class there (`lib.sh` `record_run_class`), and the loop reads it back (`copy_run_class`). An empty,
missing or non-class file gives `Alert`, and the page still goes out. `task_runs` stays the record and is no longer the source: the
`ORDER BY id DESC LIMIT 1` lookup is gone.

**Tests:**
- **Rule 9, in the self-test:** with a stubbed `psqlc` answering a second copy's newer row (`Unreachable`), two runs' files of different
  classes, written in both orders, each give back their own class. Also covered: empty file, missing file, no file named, and provider
  text read back as `Alert`. A copy run by hand (no file named) writes nothing.
- **Rule 9, in the smoke, deterministic:** a wrapper runs the real `run-copy.sh` and then writes a newer `ops.backup_copy` row of another
  class (`Unreachable`) BEFORE the scheduler reads the class. The page must name `CapExceeded`, exactly once.
- **Mutants (`mutations.sh`): `bash infra/mutation-check.sh b2-shell` caught 59, survived 0, broken 0** (baseline 229 assertions;
  `docs/evidence/2026-12-16-b2-shell-mutation-check.txt`). Four mutants are new:
  - "lookup without the own-run filter (the newest ops.backup_copy row, as before 2026-12-16)": caught, it got `Unreachable`;
  - the class is not written;
  - anything read back passes as a class;
  - nothing recorded pages with no class.

**`smoke-m2-slice2.sh` is safe on any machine** (the pattern of `smoke-backup-startup.sh`):
- **Its own project:** compose project `flowdesk-s2smoke`, with its own env file in a temp directory (the repo's `.env` is never read),
  its own Postgres (database `flowdesk_smoke_s2`, loopback port 55434), images, volumes and network. Its API runs on 58001.
- **Names and guards:** containers are named `flowdesk-s2smoke-*`, and the script refuses to run as `flowdesk`. The final
  `/health/data` check reads the smoke's own API, not the live stack's.
- **Cleanup** is `docker compose -p flowdesk-s2smoke down -v --remove-orphans --rmi local` plus its own named containers.
- **The restore scripts:** `restore.sh` and `restore-backup.sh` take `FLOWDESK_ENV_FILE` (default `./.env`, so production is unchanged).
  The smoke's env file names its project, so their compose calls go there.
- **`SIGNAL_ONCE_RUNS=N`** repeats the four-loop "tells the monitor ONCE" step, with per-run monitor paths.
- **Verified on the desktop, with the stack running:** after each run, nothing of `flowdesk-s2smoke` was left (0 containers, volumes,
  networks, images), and the `flowdesk` services' uptimes show no restart.

**The proof, MEASURED 2026-12-16 on DESKTOP-GHDCBPQ:**
- **Fixed code, `SIGNAL_ONCE_RUNS=20`: the CapExceeded signal-once check passed 20 times out of 20, 0 failures.** ApiRefused and
  CapabilityTooBroad also passed every run. The deterministic rule-9 step passed, and the whole smoke exited 0
  (`docs/evidence/2026-12-16-smoke-m2-slice2-signal-once-x20.txt`). An earlier run of the same code, without the rule-9 step, was also
  20 of 20.
- **Negative control: the pre-fix loop, same harness, a throwaway worktree** (`docs/evidence/2026-12-16-smoke-m2-slice2-negative-control.txt`):
  - **It also passed the four-loop step 20 of 20.** On this PC that step does not tell the old code from the new: the window it needs
    (between a copy's row and the read) is milliseconds wide, and it opened once in CI.
  - **So "20 runs without a failure" alone proves only that the fix does not break the step.** What proves the fix is the deterministic
    step, which **the pre-fix loop FAILED** (it paged `Unreachable`, the second copy's class) and the fixed loop passes, plus the self-test's
    rule-9 cases and the killed mutant.

**The Dockerfile package patches are TEMPORARY** (the 2026-12-16 third entry, runbook step 3b). Remove the block once `python:3.12-slim`
ships the fixed versions. Check that at EVERY image bump: build with the block's install commented out and `--no-cache`; if every
`dpkg --compare-versions` check still passes, delete the block in the same change (runbook step 5). CLAUDE.md's base-image bullet says
so too.

**The falsified count stays six.** No plan number was contradicted. The four-loop step being unable to show the race locally is a
finding about a test, not a number in a plan.

**CI's first run of the rule-9 step failed on a test defect** (run 49966416032, `3e7564a`: `run-copy.real.sh: Permission denied`). The
wrapper executed the bind-mounted real script directly, and the repo keeps it 100644. Docker Desktop on Windows shows every mounted file as
executable, so it passed on the desktop. The wrapper now runs it through `bash`. Nothing in the fix changed.

### 2026-12-17 — M2 close (spec `docs/specs/2026-12-17-m2-close.md`): repeated holds fail the poll, 16.16 prepared and rehearsed (not deployed), no password in any URL or argument, rotation runbook; the backup scan stays report-only

Level 2 slice (no plan review), built end to end. Nothing was deployed. No B2 command was run, and `.env` was not read
(scripts source it as before; its values were never printed).

**1. Repeated holds (B1).** A poll holds a symbol when its daily frame has no row for today on a session day
(`bars_feed`, unchanged). A first hold is still a warning: the run succeeds and `Report.held` counts the bars.
- **What is new:** each poll run records its holds in `bar_holds` (migration 0017: `task_run_id`, `symbol_id`,
  `held_bars`; insert-only by trigger). §8 has no such table, as with `series_history_state`.
- **The rule:** a run fails when **the previous run of the same poll task** held the same symbol. The failure is
  `HeldTwice`, raised as `HeldTwiceSymbols`. It is an empty_result kind: the good symbols are still written (D4), and
  the run fails like any other bars failure (`task_runs`, `ingestion_runs`, `providers_health`).
- **DECISION (comment in `bars_feed`):** "consecutive" means two runs of the same poll task in a row, whether Beat or
  `celery call` started them. A run of the other poll never counts, and neither does a backfill. A previous run that
  recorded no hold, failed or otherwise, breaks the chain. A poll outside a recorded task is refused (`NotRecorded`),
  because it has no previous run to compare with.
- **`run_failure` precedence:** broken or other first, then NotBackfilled, LikelyGone, HeldTwice, Dead.
- **Tests (`test_bars_feed.py`, `-k repeated_hold`):**
  - hold, ok, hold: never fails;
  - hold, hold: fails the second run only, naming only the twice-held symbol, and still writes a symbol the first run
    alone held;
  - different symbols held in two runs: no failure;
  - rule 9 on the task key: another poll's hold is not "the previous run", and another poll's run in between does not
    break the chain;
  - a backfill is never judged.
- **Mutants:** `bash infra/mutation-check.sh m2-close-holds`, **9/9 caught**. They cover the symbol key, the task key,
  `id <` this run, newest versus oldest, holds never recorded, backfills judged, the failure dropped, and two in
  `run_failure`.

**2. PostgreSQL 16.15 to 16.16 (B2): prepared and rehearsed, NOT deployed.**
- **The pin:** `x-postgres-image` is `timescale/timescaledb:2.31.2-pg16`. MEASURED 2026-12-17: it runs PG 16.16 with
  TimescaleDB default 2.31.2, and it ships `timescaledb-2.31.0.so`. The backup image's `ARG` default follows it, and
  `bench-bars.sh` now reads the tag from compose.
- **Why 2.31.2:** the smallest step to 16.16, a TimescaleDB patch release. `2.32.3-pg16` exists (2026-12-10) and is a
  minor upgrade, not taken.
- **New `infra/pg-extension-update.sh`:** the deploy step. It runs `ALTER EXTENSION timescaledb UPDATE` in every
  database that has the extension, each as a session's first command, and is idempotent.
- **New `infra/drill-pg-bump.sh`:** the rehearsal, on throwaway `flowdesk-pgbump-*` containers. It takes three
  fingerprints of one backup: F1 on the old image; F2 the same volume on the new image plus the update, which is the
  deploy; F3 a fresh new-image container with the extension created at the dump's version, restore.sh, then the update.
- **The backup used:** a fresh plain dump of the live database, `flowdesk_20261217T041803Z.dump` (`infra/backup.sh`,
  read-only). The scheduled backups are age-encrypted, and the identity is not on this PC by design.
- **MEASURED 2026-12-17: F1 = F2 = F3** over 11 lines (alembic 0016, 57,151 macro rows, 12,000 daily bars, 26,832 15m
  bars, 5 splits, 119 distributions). The update moved `flowdesk`, `postgres` and `template1` from 2.31.0 to 2.31.2.
  Evidence: `docs/evidence/2026-12-17-pg-16.16-drill.txt`. No `flowdesk-pgbump` container or volume was left.
- **Kyle's steps** (a backup in B2 newer than the change, the deploy, post-checks including a fingerprint against the
  evidence at the drill's cutoff, and rollback): `docs/RUNBOOK-IMAGE-CVE.md`, "The database image: 16.15 to 16.16".

**3. No password in a URL or an argument (B3).**
- **Compose:** `docker-compose.yml`'s `x-api-env` (api, worker, worker-ops, beat) and `migrate` carry `DATABASE_URL`
  without the password and `PGPASSWORD: ${POSTGRES_PASSWORD}` beside it. asyncpg reads PGPASSWORD when the DSN has
  none, which the test gate has relied on since 2026-12-13. The password's characters therefore no longer need
  URL-encoding.
- **Smokes:** smoke-slice3, -slice4 and -slice9 (two DSNs and a `-e POSTGRES_PASSWORD=value`), smoke-m2-slice2 and
  -m2-slice3, and bench-bars (a literal throwaway) now pass it by name.
- **The lint:** `backend/tools/password_lint.py` (run by `ci-checks.sh lint`) replaces the 2026-12-13 grep, which
  covered two files. It scans every `infra/**/*.sh` and `docker-compose.yml` (44 files) for three things:
  - a URL with a user:password part;
  - `-e/--env NAME=value` for a PASSWORD name;
  - a password variable's value anywhere but a plain assignment.
- **Measured:** before the fixes it named exactly the 11 known sites; after, 0.
- **Negative tests:** `backend/tests/test_password_lint.py` checks each forbidden shape, each allowed one, a password
  planted in a scratch tree making `main` fail, and the real repo clean.

**4. Password rotation:** `docs/RUNBOOK-POSTGRES-PASSWORD.md`. Bitwarden generates the value, letters and digits only,
because `.env` is shell-sourced and Compose-interpolated. Then: stop the clients, psql's `\password` inside the
container (it sends a SCRAM hash, so the value is in no argv, history or log), the `.env` edit in Notepad, `up -d`,
and health checks. MEASURED 2026-12-17 for it: the live `pg_hba` is `local trust` and `host all all all
scram-sha-256`, `password_encryption` is `scram-sha-256` and `log_statement` is `none`.

**5. The backup image scan: NOT flipped to fail-build (blocked).** MEASURED 2026-12-17 (Grype `--only-fixed --fail-on
high`, the backup image built FROM 2.31.2):
- the Postgres findings are gone;
- **35 fixable HIGH remain:**
  - the Timescale base's Alpine packages: busybox and ssl_client, openssl 3.5.9-r1, krb5-libs, python3, sqlite-libs,
    libxml2. Every fix is in Alpine's repository; the image predates them.
  - Go: **our pinned rclone v1.76.0** (go1.27.3, golang.org/x/net v0.62.0; new since 2026-11-25's "none in rclone")
    and the base's `timescaledb-parallel-copy`.
- `2.32.3-pg16` still has 7 (busybox, krb5-libs, Go stdlib).

The options are an `apk upgrade` block in `infra/backup/Dockerfile` (like the backend's 3b), an rclone bump (its runbook,
with gpg verification) or a Timescale rebuild. Each is Kyle's call, so `fail-build: false` stays.

**Smokes:**
- smoke-m2-slice2 and smoke-backup-startup run locally in their own projects. They exercise the new compose env, 16.16
  and the backup image built FROM 2.31.2. Results are in the report.
- **Not run locally, on purpose:** smoke-slice3, -slice4, -slice9 and -m2-slice3. Each runs `docker compose up -d
  --build` on the flowdesk project, which here would recreate the live stack on the new image: a deploy. CI runs
  slice3 and slice9.
- **slice4 and m2-slice3 run nowhere now.** Their edit is the same one-line DSN change as slice3's.

**The falsified count stays six.** No plan number was contradicted. "None in rclone" (2026-11-25) was a scan result
that new CVEs have since overtaken, not a falsified assumption.

**Results (2026-12-17):**
- **Gate** (`commit-gated.sh`, `e306ba6`): lint passed (148 files; password lint 44 files, 0 hits); tests 1043 passed, 0 skipped.
- **Mutations:** `m2-close-holds` 9/9 caught.
- **Smokes, local, own projects:** smoke-m2-slice2 and smoke-backup-startup passed.
- **CI** run 49977718911 on `e306ba6`: success on lint, test, migration-smoke, backup-restore, backup-offbox, arm64, security and
  license (`report` skipped, as on every green push).
