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
