"""bar_holds: which symbols each bars poll HELD (the repeated-holds rule, spec 2026-12-17 item 1)

Revision ID: 0017
Revises: 0016
Create Date: 2026-12-17

Kyle's spec docs/specs/2026-12-17-m2-close.md, item 1: two consecutive holds for the same symbol
fail the run; one hold alone stays a warning. A hold (Kyle, 2026-11-20; app/ingest/bars_feed.py)
is a symbol whose daily frame in the run had no row for today, so nothing of it was written. To
know that the PREVIOUS poll held the same symbol, each poll's holds must outlive the run: one row
per (task run, symbol held).

DECISION: keyed by `task_runs.id`, not by a date or an interval. "The previous poll" is the
previous `task_runs` row of the same task (`ingest.bars_daily_poll` or `ingest.bars_15m_poll`),
and a run that held nothing has no rows here, which is what makes hold -> ok -> hold not
consecutive. The primary key (task_run_id, symbol_id) serves that lookup and makes a retried batch
record a hold once.

Insert-only, by trigger, as the other bar tables: a hold is a fact about a past run.
"""

import sqlalchemy as sa
from alembic import op
from sqlalchemy.dialects.postgresql import TIMESTAMP

revision = "0017"
down_revision = "0016"
branch_labels = None
depends_on = None

TZ = TIMESTAMP(timezone=True)

# app/models/prices.py has the same literals; `alembic check` fails if they differ.
COMMENTS = {
    "task_run_id": "The poll's task run (task_runs.id). The previous run of the same task is the "
    "one the repeated-holds rule compares with.",
    "symbol_id": "The symbol held (symbols.id).",
    "held_bars": "Settled bars of the run's own interval not accepted because of the hold.",
    "recorded_at": "TIME COLUMN. When FlowDesk recorded the hold. Set once.",
}
TABLE_COMMENT = (
    "Symbols a bars poll held (no row for today in its daily frame), one row per task run and "
    "symbol. Insert-only. Two runs of the same poll in a row holding a symbol fail the second."
)


def upgrade() -> None:
    op.create_table(
        "bar_holds",
        sa.Column("task_run_id", sa.BigInteger(), nullable=False, comment=COMMENTS["task_run_id"]),
        sa.Column("symbol_id", sa.BigInteger(), nullable=False, comment=COMMENTS["symbol_id"]),
        sa.Column("held_bars", sa.Integer(), nullable=False, comment=COMMENTS["held_bars"]),
        sa.Column(
            "recorded_at",
            TZ,
            nullable=False,
            server_default=sa.text("now()"),
            comment=COMMENTS["recorded_at"],
        ),
        sa.PrimaryKeyConstraint("task_run_id", "symbol_id"),
        sa.ForeignKeyConstraint(["task_run_id"], ["task_runs.id"]),
        sa.ForeignKeyConstraint(["symbol_id"], ["symbols.id"]),
        sa.CheckConstraint("held_bars >= 0", name="held_bars_not_negative"),
        comment=TABLE_COMMENT,
    )
    op.execute("""
        CREATE FUNCTION bar_holds_insert_only() RETURNS trigger LANGUAGE plpgsql AS $$
        BEGIN
            RAISE EXCEPTION
                'bar_holds rows are never changed or deleted (% refused; migration 0017)',
                TG_OP USING ERRCODE = 'integrity_constraint_violation';
        END
        $$
    """)
    for event, scope in (("UPDATE", "ROW"), ("DELETE", "ROW"), ("TRUNCATE", "STATEMENT")):
        op.execute(
            f"CREATE TRIGGER bar_holds_no_{event.lower()} BEFORE {event} ON bar_holds "
            f"FOR EACH {scope} EXECUTE FUNCTION bar_holds_insert_only()"
        )


def downgrade() -> None:
    op.drop_table("bar_holds")
    op.execute("DROP FUNCTION bar_holds_insert_only()")
