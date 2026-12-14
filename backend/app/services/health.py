"""Health-endpoint logic: dependency checks, feed-state classification, response assembly.

Deliberately free of sqlalchemy/redis imports so the /health/live import path stays
dependency-free (tests/test_health_live.py checks this). The real probes live in
app.services.health_probes and are loaded lazily by app.deps; everything here takes a
`HealthProbes` so tests can substitute fakes.

Documented states: docs/HEALTH.md.
"""

import asyncio
from collections.abc import Awaitable, Callable, Sequence
from dataclasses import dataclass
from datetime import datetime, timedelta
from typing import Any, Protocol

import structlog

from app import settings
from app.ingest.macro import vintage_for
from app.tasks.names import (
    BACKUP,
    BACKUP_COPY,
    CANARY,
    INGEST_CANARY,
    INGEST_WORKER_TASKS,
    STATUS_SKIPPED,
)

log = structlog.get_logger(__name__)

CHECK_TIMEOUT_S = 2.0
LAST_ERROR_MAX_CHARS = 500


@dataclass(frozen=True)
class FeedRow:
    """One providers_health row (§8 line 778)."""

    provider: str
    feed: str
    last_success_at: datetime | None
    last_error_at: datetime | None
    last_error: str | None
    # None only for a row built by a test: the column is NOT NULL (migration 0004).
    first_seen_at: datetime | None = None


class HealthProbes(Protocol):
    """What the endpoints need from the outside world. Probes raise on failure."""

    async def ping_postgres(self) -> None: ...
    async def ping_redis(self) -> None: ...
    async def migration_revisions(self) -> tuple[str | None, str]:
        """(revision recorded in the database or None, revision the code expects)."""
        ...

    async def provider_rows(self) -> list[FeedRow]: ...
    async def last_task_success(self, task_name: str) -> datetime | None:
        """completed_at of the newest task_runs row for this task with status 'succeeded'."""
        ...

    async def running_task_fresh(self, task_names: Sequence[str], now: datetime) -> str | None:
        """The name of a task among `task_names` that is `running` with a fresh heartbeat, or None
        (app.tasks.liveness defines fresh)."""
        ...

    async def macro_age(self) -> list[dict[str, Any]]:
        """Per stored macro metric: `newest_available_at` (when its newest first print became
        available) and `newest_effective_at`. First prints only (revision 0): a revision proves the
        source is alive, not that new periods are arriving."""
        ...

    async def data_state(self) -> dict[str, list[dict[str, Any]]]: ...


async def run_check(name: str, probe: Callable[[], Awaitable[Any]]) -> dict[str, Any]:
    """Run one probe; a failure becomes data, never an exception.

    Only the exception *class* is reported. Messages can carry connection strings (and the
    password inside them), and this body may one day be public (slice 7).
    """
    try:
        await asyncio.wait_for(probe(), timeout=CHECK_TIMEOUT_S)
    except Exception as exc:  # the whole point is that nothing escapes
        err = type(exc).__name__
        log.warning("health_check_failed", check=name, error=err)
        return {"status": "down", "error": err}
    return {"status": "ok"}


async def assemble_ready(
    probes: HealthProbes,
    now: datetime,
    started_at: datetime,
    worker_stale_after: timedelta,
    ingest_worker_stale_after: timedelta,
) -> tuple[int, dict[str, Any]]:
    """Readiness: ok (200) | degraded (200) | not_ready (503).

    Degraded means Redis is down or a worker is not completing its canary. Redis is a cache/bus,
    never the source of truth, so losing it degrades; losing Postgres or running against an
    unmigrated schema means the API cannot serve real data. A worker that has stopped completing
    its canary degrades too (M2 slice 1): the API still answers, but nothing is being ingested.
    There are two workers and two canaries (M2 slice 5, step 0): `worker` is the ops worker, which
    only runs the canary and so cannot be starved; `ingest_worker` runs ingest work, and its canary
    is judged against the longest allowed ingest task. A wedged ingest worker is machinery stopping,
    not a source failing, so it degrades here even though every feed it feeds would only read stale.
    `now` and `started_at` are passed in: no clock in the logic.
    """
    pg, redis = await asyncio.gather(
        run_check("postgres", probes.ping_postgres),
        run_check("redis", probes.ping_redis),
    )
    migrations = await _check_migrations(probes, pg_ok=pg["status"] == "ok")
    worker = await _check_worker(
        probes,
        pg_ok=pg["status"] == "ok",
        now=now,
        started_at=started_at,
        stale_after=worker_stale_after,
    )
    ingest_worker = await _check_worker(
        probes,
        pg_ok=pg["status"] == "ok",
        now=now,
        started_at=started_at,
        stale_after=ingest_worker_stale_after,
        task=INGEST_CANARY,
        busy_tasks=INGEST_WORKER_TASKS,
    )
    checks = {
        "postgres": pg,
        "redis": redis,
        "migrations": migrations,
        "worker": worker,
        "ingest_worker": ingest_worker,
    }

    if pg["status"] != "ok" or migrations["status"] != "ok":
        return 503, {"status": "not_ready", "checks": checks}
    # WARNING: anything that returns `degraded` here also stops the external heartbeat, which pages
    # the owner after 45 minutes. A stale worker pages on purpose (Kyle, M2 planning). A stale
    # backup must not, so it lives on /health/data and the missed-run signal. A new condition that
    # shouldn't page doesn't belong here, or the gate in app/heartbeat.py changes in the same
    # commit. See ADR-0008.
    if redis["status"] != "ok" or _worker_degrades(worker) or _worker_degrades(ingest_worker):
        return 200, {"status": "degraded", "checks": checks}
    return 200, {"status": "ok", "checks": checks}


async def _check_worker(
    probes: HealthProbes,
    *,
    pg_ok: bool,
    now: datetime,
    started_at: datetime,
    stale_after: timedelta,
    task: str = CANARY,
    busy_tasks: Sequence[str] = (),
) -> dict[str, Any]:
    if not pg_ok:
        return {"status": "unknown", "reason": "postgres_down"}
    last: datetime | None = None
    answered = False

    async def probe() -> None:
        nonlocal last, answered
        last = await probes.last_task_success(task)
        answered = True

    result = await run_check("worker" if task == CANARY else "ingest_worker", probe)
    if result["status"] != "ok" or not answered:
        # Same stance as migrations: not being able to ask is not evidence that the worker is dead,
        # and a Postgres or schema problem already shows in its own check (and as not_ready).
        return {"status": "unknown", "error": result.get("error", "NoResult")}
    state = classify_worker(last, now, started_at, stale_after, task=task)
    if state["status"] != "ok" and busy_tasks:
        # The canary has not completed recently, but this worker may be busy rather than wedged:
        # a task of its own with a fresh heartbeat proves the process is alive and reaches Postgres.
        # `busy` does not degrade. It is asked only when the canary says otherwise, and a failure to
        # ask changes nothing (the canary's verdict stands): not being able to ask is no evidence.
        running: str | None = None
        try:
            running = await asyncio.wait_for(
                probes.running_task_fresh(busy_tasks, now), timeout=CHECK_TIMEOUT_S
            )
        except Exception as exc:
            log.warning("health_check_failed", check="ingest_worker_busy", error=type(exc).__name__)
        if running is not None:
            return {**state, "status": "busy", "running_task": running}
    return state


def classify_worker(
    last_success: datetime | None,
    now: datetime,
    started_at: datetime,
    stale_after: timedelta,
    task: str = CANARY,
) -> dict[str, Any]:
    """The worker's state from the canary's last recorded success. Beat dying and the worker dying
    look identical here, on purpose: both mean completions stop, and one state is easier to act on.
    A dead Redis looks the same too (Beat cannot publish, the worker cannot consume); Redis shows
    its own check beside this one.

    ok               a canary succeeded within `stale_after`
    busy             (ingest worker only, decided by the caller) the canary has not completed
                     recently but a task of this worker is running with a fresh heartbeat: alive,
                     not degraded
    stale            the last success is older than that: something stopped completing
    never_completed  no canary has ever succeeded. `in_grace` is true while the API itself has been
                     up for less than `stale_after`: a fresh stack has not had time to run one yet,
                     and that is not a failure. Past the grace it is.

    DECISION: the grace is measured from the API process's start, because task_runs is empty on a
    fresh install and has no first-seen time to measure from (the same gap as IDEA-026).
    """
    base: dict[str, Any] = {"task": task, "stale_after_seconds": int(stale_after.total_seconds())}
    if last_success is None:
        return {
            **base,
            "status": "never_completed",
            "in_grace": now - started_at <= stale_after,
        }
    age = now - last_success
    return {
        **base,
        "status": "ok" if age <= stale_after else "stale",
        "last_completed_at": _iso(last_success),
        "age_seconds": int(age.total_seconds()),
    }


def _worker_degrades(worker: dict[str, Any]) -> bool:
    if worker["status"] == "stale":
        return True
    return bool(worker["status"] == "never_completed" and not worker["in_grace"])


async def _check_migrations(probes: HealthProbes, *, pg_ok: bool) -> dict[str, Any]:
    if not pg_ok:
        return {"status": "unknown", "reason": "postgres_down"}
    revisions: tuple[str | None, str] | None = None

    async def probe() -> None:
        nonlocal revisions
        revisions = await probes.migration_revisions()

    result = await run_check("migrations", probe)
    if result["status"] != "ok" or revisions is None:
        return {"status": "unknown", "error": result.get("error", "NoResult")}
    current, head = revisions
    return {"status": "ok" if current == head else "behind", "current": current, "head": head}


def classify_feed(row: FeedRow, now: datetime, threshold: timedelta | None) -> dict[str, Any]:
    """One feed's state. `now` is passed in: no clock in the logic.

    fresh            succeeded within its threshold
    stale            succeeded, but longer ago than its threshold -> something broke
    never_succeeded  registered, no success yet, and not yet overdue. `last_error_at` set means
                     it has been failing since the start.
    stale            ... also when it has NEVER succeeded but `first_seen_at` is older than its
                     threshold (`never_succeeded: true` marks that case). A feed that has missed
                     its whole staleness window is broken by the same standard as one that
                     succeeded once and stopped (IDEA-026, approved 2026-11-11).
    no_threshold     has succeeded but no threshold is configured, so it cannot be judged
                     (stale is null; we do not invent a number, §6.11)

    DECISION: the escalation threshold is the feed's own stale threshold, not a second per-feed
    "grace" number. A feed with no threshold cannot be judged and stays never_succeeded.
    """
    last_error = row.last_error[:LAST_ERROR_MAX_CHARS] if row.last_error else None
    out: dict[str, Any] = {
        "provider": row.provider,
        "feed": row.feed,
        "last_success_at": _iso(row.last_success_at),
        "last_error_at": _iso(row.last_error_at),
        "first_seen_at": _iso(row.first_seen_at),
        # Raw provider text: private profile only. redact_providers removes it (IDEA-019).
        "last_error": last_error,
        "threshold_seconds": int(threshold.total_seconds()) if threshold else None,
        "last_attempt_failed": bool(
            row.last_error_at
            and (row.last_success_at is None or row.last_error_at > row.last_success_at)
        ),
    }
    if row.last_success_at is None:
        if threshold is not None and row.first_seen_at and now - row.first_seen_at > threshold:
            out.update(status="stale", stale=True, never_succeeded=True)
        else:
            out.update(status="never_succeeded", stale=False)
    elif threshold is None:
        out.update(status="no_threshold", stale=None)
    elif now - row.last_success_at > threshold:
        out.update(status="stale", stale=True)
    else:
        out.update(status="fresh", stale=False)
    return out


def assemble_providers(
    rows: list[FeedRow], now: datetime, thresholds: dict[tuple[str, str], timedelta]
) -> dict[str, Any]:
    """Top-level status, in precedence order. Only `stale` means something broke:

    no_feeds   nothing registered (fresh install, pre-M2)  -> expected
    stale      at least one feed succeeded before and is now overdue  -> broken
    pending    no stale feed, but some have never succeeded  -> not broken, not done
    unjudged   no stale feed, but some have no threshold configured
    ok         every feed is fresh
    """
    feeds = [classify_feed(r, now, thresholds.get((r.provider, r.feed))) for r in rows]
    states = {f["status"] for f in feeds}
    if not feeds:
        status = "no_feeds"
    elif "stale" in states:
        status = "stale"
    elif "never_succeeded" in states:
        status = "pending"
    elif "no_threshold" in states:
        status = "unjudged"
    else:
        status = "ok"
    return {"status": status, "feeds": feeds}


def classify_backup_task(
    latest: dict[str, Any] | None,
    last_success: datetime | None,
    now: datetime,
    stale_after: timedelta,
) -> dict[str, Any]:
    """One backup step's state, from its newest task_runs row and its newest success.

    `now` is passed in: no clock in the logic.

    ok               a run succeeded within `stale_after`
    stale            it did, but longer ago than that: runs stopped working or stopped happening
    never_succeeded  it has run and failed, and has never once succeeded
    not_configured   the newest run was `skipped`: the step is switched off (no destination set)
    no_runs          no row at all: the container has not tried yet

    `last_attempt_failed` is separate from the state on purpose: an off-box copy that failed last
    night is `ok` for as long as an earlier copy is recent enough, and still worth seeing.
    """
    out: dict[str, Any] = {
        "last_success_at": _iso(last_success),
        "stale_after_seconds": int(stale_after.total_seconds()),
        "last_attempt_failed": bool(latest and latest.get("status") == "failed"),
        "last_error_class": latest.get("error_class") if latest else None,
    }
    if latest is None and last_success is None:
        out["state"] = "no_runs"
    elif latest is not None and latest.get("status") == STATUS_SKIPPED:
        out["state"] = "not_configured"
    elif last_success is None:
        out["state"] = "never_succeeded"
    else:
        age = now - last_success
        out["age_seconds"] = int(age.total_seconds())
        out["state"] = "ok" if age <= stale_after else "stale"
    return out


def budget_state(bucket_bytes: int | None) -> str | None:
    """The B2 bucket against the free tier (Kyle, 2026-11-25): `ok`, `warn` from 80%, `over` from
    95% (where the copy refuses new uploads). None when nothing has been measured. The thresholds
    are the copy's own (`infra/backup/lib.sh`, `budget_state`); a test pins that they agree.
    """
    if bucket_bytes is None:
        return None
    if bucket_bytes * 100 >= settings.BACKUP_BUDGET_BYTES * settings.BACKUP_BUDGET_OVER_PERCENT:
        return "over"
    if bucket_bytes * 100 >= settings.BACKUP_BUDGET_BYTES * settings.BACKUP_BUDGET_WARN_PERCENT:
        return "warn"
    return "ok"


def assemble_backups(
    tasks: list[dict[str, Any]],
    successes: dict[str, datetime | None],
    now: datetime,
    stale_after: timedelta,
    backup_sizes: list[dict[str, Any]] | None = None,
) -> dict[str, Any]:
    """The two backup steps side by side: `backup` (dump, encrypt, keep locally), `copy` (off-box,
    to Backblaze B2).

    They are separate so a failing destination reads as a failed copy and not as a failed backup.
    This reports states; it never changes the HTTP status, and it is not in /health/ready, because a
    stale backup can wait until morning and must not page (docs/BACKUP.md). The copy's own alerts
    (a refused key, a key with capabilities it must not have, an object not locked, a delete marker
    nobody made, the bucket over budget) page through the backup monitor's /fail, not through here.

    `backup.sizes_weekly`: the newest successful backup's size in each of the last 8 weeks, newest
    first (Kyle, 2026-11-25: the dump's growth is ASSUMED until this shows it). `copy.bucket_bytes`
    is every version in the bucket as the latest copy run measured it, hidden ones included;
    `copied_through` the newest backup the bucket held then; `tampered` whether that run found a
    delete marker under the backup prefix that is not B2's lifecycle hide; `lifecycle_hidden` how
    many backups that run found hidden by the lifecycle rule (judged by each marker's own time; the
    copy's `task_runs.output_count`, migration 0016). Each step's `bookkeeping_misses`: how many of
    its attempts in a row, before its newest row, could not write a row at all (Postgres down);
    three in a row page through the monitor's /fail (backup-loop.sh), never through here.
    """
    by_name = {t["task_name"]: t for t in tasks}
    out = {
        key: classify_backup_task(by_name.get(name), successes.get(name), now, stale_after)
        | {"bookkeeping_misses": (by_name.get(name) or {}).get("bookkeeping_misses")}
        for key, name in (("backup", BACKUP), ("copy", BACKUP_COPY))
    }
    out["backup"]["sizes_weekly"] = [
        {"week_start": s["week_start"], "bytes": s["bytes"]} for s in (backup_sizes or [])
    ]
    latest_copy = by_name.get(BACKUP_COPY) or {}
    bucket_bytes = latest_copy.get("output_bytes")
    out["copy"] |= {
        "destination": "b2",
        "bucket_bytes": bucket_bytes,
        "budget_bytes": settings.BACKUP_BUDGET_BYTES,
        "budget_state": budget_state(bucket_bytes),
        "copied_through": latest_copy.get("output_watermark"),
        "tampered": latest_copy.get("error_class") == "Tampered",
        "lifecycle_hidden": latest_copy.get("output_count"),
    }
    return out


def assemble_data_age(
    rows: list[dict[str, Any]], now: datetime, thresholds: dict[str, timedelta]
) -> dict[str, Any]:
    """How old each macro series' newest NEW period is, against its own threshold (step 5).

    This is DATA freshness, which `/health/providers` is not: `providers_health` moves whenever a
    poll succeeds, changed data or not. A series is `stale` when the age of its newest first print
    exceeds its threshold (`settings.FRED_DATA_STALE_AFTER`, measured from the series' own
    publication gaps: app/ingest/cadence.py). It never degrades `/health/ready`: a source going
    quiet is not the machinery stopping (the readiness rule), and a government shutdown reads
    `stale` here, truthfully.

    Per series: `fresh`, `stale`, `unjudged` (stored, no threshold), `no_data` (configured, nothing
    stored: not captured yet). Boundary inclusive, like every health check: age == stale_after is
    fresh. The age is clamped at zero: `available_at` is the END of the publication day in New York
    (ADR-0003 addendum), so a value published today is "available" at tonight's midnight, in the
    future, until then. `period_lag_days` (publication day minus period) is information, never
    judged.
    """
    by_metric = {r["metric"]: r for r in rows}
    series: list[dict[str, Any]] = []
    for metric in sorted(set(by_metric) | set(thresholds)):
        stale_after = thresholds.get(metric)
        entry: dict[str, Any] = {
            "metric": metric,
            "stale_after_seconds": None
            if stale_after is None
            else int(stale_after.total_seconds()),
        }
        row = by_metric.get(metric)
        if row is None:
            series.append({**entry, "status": "no_data", "stale": None})
            continue
        available: datetime = row["newest_available_at"]
        effective = row["newest_effective_at"]
        age = max(timedelta(0), now - available)
        entry |= {
            "newest_effective_at": effective.isoformat(),
            "newest_available_at": _iso(available),
            "age_seconds": int(age.total_seconds()),
            "period_lag_days": (vintage_for(available) - effective).days,
        }
        if stale_after is None:
            series.append({**entry, "status": "unjudged", "stale": None})
        else:
            stale = age > stale_after
            series.append({**entry, "status": "stale" if stale else "fresh", "stale": stale})
    statuses = {e["status"] for e in series}
    for status in ("stale", "no_data", "unjudged", "fresh"):
        if status in statuses:
            return {"status": status, "series": series}
    return {"status": "no_series", "series": series}


def assemble_data(
    state: dict[str, list[dict[str, Any]]],
    now: datetime,
    successes: dict[str, datetime | None],
    backup_stale_after: timedelta,
    macro_age: list[dict[str, Any]] | None = None,
    data_stale_after: dict[str, timedelta] | None = None,
) -> dict[str, Any]:
    """Pipeline state as recorded. The runs are reported without a verdict; `backups` has states.

    # DECISION: this reports and does not judge. §8 gives ingestion_runs/task_runs/backfill_runs
    # no status vocabulary (IDEA-022), so any "failed" test here would be invented.
    #
    # ASSUMPTION (IDEA-024, unresolved): backfill progress is read from backfill_runs, which is
    # §16's reading (line 1109). §10 line 1003 says it comes from providers_health instead. If
    # IDEA-024 is resolved the other way, the `backfills` key here and its probe move.
    """
    empty = not any(state.get(k) for k in ("ingestion", "backfills", "tasks"))
    backups = assemble_backups(
        state.get("tasks", []), successes, now, backup_stale_after, state.get("backup_sizes", [])
    )
    data_age = assemble_data_age(macro_age or [], now, data_stale_after or {})
    return {
        "status": "no_runs" if empty else "reported",
        **state,
        "backups": backups,
        "data_age": data_age,
    }


def redact_providers(body: dict[str, Any]) -> dict[str, Any]:
    """Public view of assemble_providers (IDEA-019 rider).

    DECISION: the key is removed, not nulled. `last_error: null` would read as "no error";
    `last_error_at` and `last_attempt_failed` stay, so the failure itself is still visible.
    """
    return {**body, "feeds": [_without(f, "last_error") for f in body["feeds"]]}


def redact_data(body: dict[str, Any]) -> dict[str, Any]:
    """Public view of assemble_data (IDEA-019 addendum); same removal as redact_providers.

    `tasks[].error_class` stays: it is a class name, the detail every /health/* body already
    reports. task_runs.error_message is raw text but is not selected into this body at all.
    """
    return {**body, "ingestion": [_without(r, "error") for r in body["ingestion"]]}


def _without(row: dict[str, Any], key: str) -> dict[str, Any]:
    return {k: v for k, v in row.items() if k != key}


def _iso(ts: datetime | None) -> str | None:
    return ts.isoformat() if ts else None
