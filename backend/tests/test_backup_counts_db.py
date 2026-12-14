"""Migration 0016's columns, read from a real Postgres by the real probe (the backup fix batch,
2026-12-13).

Rule 9: each task's newest row is the one reported. Rows that would WIN if the read lost its key:
the BACKUP's newest row carries larger numbers than the copy's, and the copy's OLDER row carries
larger numbers than its newest.
"""

import asyncio
from datetime import datetime
from pathlib import Path
from typing import Any

from alembic import command
from alembic.config import Config
from sqlalchemy import text
from sqlalchemy.ext.asyncio import create_async_engine

from app.services.health_probes import SqlRedisProbes


def tasks(scratch_url: str, rows: list[tuple[str, str, int | None, int | None]]) -> dict[str, Any]:
    async def go() -> dict[str, Any]:
        engine = create_async_engine(scratch_url)
        try:
            async with engine.begin() as conn:
                for name, at, count, misses in rows:
                    started = datetime.fromisoformat(at)
                    await conn.execute(
                        text(
                            "INSERT INTO task_runs (task_name, started_at, completed_at, status, "
                            "output_count, bookkeeping_misses) "
                            "VALUES (:n, :at, :at, 'succeeded', :c, :m)"
                        ),
                        {"n": name, "at": started, "c": count, "m": misses},
                    )
            state = await SqlRedisProbes(engine, None).data_state()
            return {t["task_name"]: t for t in state["tasks"]}
        finally:
            await engine.dispose()

    return asyncio.run(go())


def test_each_task_reports_its_newest_rows_counts(scratch_url: str) -> None:
    got = tasks(
        scratch_url,
        [
            ("ops.backup_copy", "2026-12-01T08:00:00+00:00", 40, 9),  # older, larger
            ("ops.backup_copy", "2026-12-02T08:00:00+00:00", 2, 1),  # the copy's newest
            ("ops.backup", "2026-12-03T08:00:00+00:00", 77, 6),  # another task, newest of all
        ],
    )
    copy = got["ops.backup_copy"]
    assert (copy["output_count"], copy["bookkeeping_misses"]) == (2, 1)
    assert (got["ops.backup"]["output_count"], got["ops.backup"]["bookkeeping_misses"]) == (77, 6)


def test_the_columns_are_nullable(scratch_url: str) -> None:
    got = tasks(scratch_url, [("ops.heartbeat", "2026-12-02T08:00:00+00:00", None, None)])
    assert (got["ops.heartbeat"]["output_count"], got["ops.heartbeat"]["bookkeeping_misses"]) == (
        None,
        None,
    )


ALEMBIC_INI = Path(__file__).resolve().parent.parent / "alembic.ini"


def _columns_and_rows(url: str) -> tuple[list[str], int]:
    async def go() -> tuple[list[str], int]:
        engine = create_async_engine(url)
        try:
            async with engine.connect() as conn:
                cols = (
                    await conn.execute(
                        text(
                            "SELECT column_name FROM information_schema.columns "
                            "WHERE table_name = 'task_runs' "
                            "AND column_name IN ('output_count', 'bookkeeping_misses') "
                            "ORDER BY column_name"
                        )
                    )
                ).scalars()
                names = list(cols)
                n = (await conn.execute(text("SELECT count(*) FROM task_runs"))).scalar_one()
                return names, n
        finally:
            await engine.dispose()

    return asyncio.run(go())


def test_0016_downgrades_to_0015_and_back_keeping_the_rows(scratch_url: str) -> None:
    """The downgrade works (Kyle's amendment 3): it drops exactly the two columns, keeps every row,
    and the upgrade puts them back. scratch_url's fixture points alembic's env.py at this
    database."""
    tasks(scratch_url, [("ops.backup_copy", "2026-12-02T08:00:00+00:00", 2, 1)])
    cfg = Config(str(ALEMBIC_INI))
    assert _columns_and_rows(scratch_url) == (["bookkeeping_misses", "output_count"], 1)
    command.downgrade(cfg, "0015")
    assert _columns_and_rows(scratch_url) == ([], 1)
    command.upgrade(cfg, "0016")
    assert _columns_and_rows(scratch_url) == (["bookkeeping_misses", "output_count"], 1)
