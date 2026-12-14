# Spec: backup fix batch (2026-12-13)

Written by Kyle, 2026-12-13; transcribed unchanged. Under CLAUDE.md "Review rhythm", the acceptance criteria below are
FROZEN: if one is wrong or impossible, stop and flag; never reinterpret it.

**Deadline:** built before 2027-01-01 (first B2 upload turns 31 days old).

## In scope

1. Lifecycle vs tamper: a delete marker on an object whose name has a valid upload stamp
   (flowdesk_YYYYMMDDTHHMMSSZ[.rN].tar.age) >=31 days old = lifecycle_hidden (counted in
   /health/data). Anything else (stamp <31 days, malformed name) = Tampered. Say how
   probe/ is handled.
2. CapExceeded: spending-cap refusal is its own class, decided from the response body;
   exit 76 + /fail.
3. ApiRefused pages at once: exit 76 + /fail.
4. Startup ordering: backup waits for Postgres healthy (depends_on service_healthy + an
   in-script wait). 3 consecutive bookkeeping failures -> /fail, counter in /health/data.
5. ci-checks.sh: no DB password on the command line (PGPASSWORD or pgpass).
6. The backup scheduler must not start without an explicit opt-in (so `docker compose run
   backup` with no command can't start backups on the laptop).
7. Scheduled-CI failure must reach Kyle (a ping to a healthchecks /fail URL from the
   workflow via a repo secret, or documented GitHub notification setup if a secret would
   need Kyle). If it needs a new secret, list it in the report for Kyle.
8. BACKUP.md: Git Bash forms (MSYS_NO_PATHCONV=1), name-stamp cutoff in Part C step 6;
   fix drill-fingerprint.sql header.

## Out of scope

Commands against B2; reading .env; Postgres 16.16 bump; repeated-holds rule; ADR/policy changes; deploying (give Kyle the
exact command instead).

## Acceptance criteria (FROZEN)

- **A1** Each new or changed class has fixture-driven selftest assertions. Fixtures not captured
  from the real service are labelled 'documented, not captured' and listed in the report.
- **A2** 31-day boundary tested at 30d23h59m (Tampered), 31d00h00m (lifecycle_hidden),
  malformed name (Tampered).
- **A3** Rule 9 for keyed lookups.
- **A4** b2-shell mutation suite extended to every new branch; all killed; evidence file.
- **A5** Full gate passes; no new skips; CI green on all jobs.
- **A6** A test or smoke shows the backup started before Postgres is ready loses no run and
  writes its row once Postgres is up.
- **A7** grep shows no password argument in ci-checks.sh.
- **A8** Docs: BACKUP.md, HEALTH.md, SPEC-DEFECTS (IDEA-029 conditions marked built), BUILD-LOG.
- **A9** Falsified-count stays six; commits only via commit-gated.sh.

## Amendments (reviewer: Kyle, 2026-12-13, at plan approval)

The criteria above are kept as written; where an amendment below differs, **the amendment governs**.

1. **A2 and in-scope item 1 amended.** Each delete marker is classified by **its own** timestamp, not by NOW:
   `age_at_hide = marker LastModified - name stamp`. `lifecycle_hidden` iff the exact name pattern and the date round trip
   pass **and** `age_at_hide >= 30d00h00m` (`LIFECYCLE_HIDE_MIN_DAYS=30`); otherwise `Tampered`. Why: judged by NOW, an early
   tamper would be reclassified as a lifecycle hide once 31 days had passed. 30 days leaves B2's daily lifecycle batch about
   16 h of margin and still catches any hide inside the 30-day lock.
   Tests (replacing A2's): 29d23h59m -> Tampered; 30d00h00m -> lifecycle_hidden; malformed name -> Tampered; a marker made at
   age 5d, checked when the stamp is 40d old -> still Tampered; and the rule-9 two-marker case. Mutations for "NOW used instead
   of the marker's time" and for the threshold.
   The first real lifecycle hide (expected about 2027-01-01 to 01-03) is a measurement: its `age_at_hide` is recorded in
   `docs/BUILD-LOG.md`. **If it is under 30 days, the assumption is falsified: stop and flag.**
2. **A1, a third fixture label approved:** "ASSUMED: neither documented nor captured", listed as a deviation in the report.
   Condition: any refusal that matches no cap pattern still pages under its existing class, and that is tested. A wrong guess
   may only mislabel, never silence.
3. **Migration 0016 approved:** nullable columns, a working downgrade, tested. The gate uses its own test database. The running
   stack is NOT migrated by the build; that happens at deploy, which is Kyle's step. If the gate truly needs the running
   database at head, stop and ask.
4. **A6 smoke:** "stop Postgres" means the smoke's OWN Postgres, under its own compose project name. Nothing in the `flowdesk`
   project is stopped, restarted or pruned (CLAUDE.md, shared Docker host). Only the smoke's own containers and volumes are
   cleaned up.
5. **Item 7:** the CI report job goes red when the secret is missing (accepted: loud beats silent). It depends on EVERY job that
   runs on schedule, and never echoes the URL.
6. **Approved:** `BACKUP_SCHEDULER_ENABLED=true` in the desktop's `.env` (Kyle adds it before deploy; first in the report's
   deploy steps); the repo secret `CI_SCHEDULED_PING_URL` (Kyle creates it); the same password fix in `infra/mutation-check.sh`
   (a deviation, approved).
