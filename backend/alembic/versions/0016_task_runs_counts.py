"""task_runs.output_count and task_runs.bookkeeping_misses (the backup fix batch, 2026-12-13)

Revision ID: 0016 Revises: 0015 Create Date: 2026-12-13

Kyle's spec docs/specs/2026-12-13-backup-fix-batch.md, items 1 and 4:

- `output_count`: a count the run measured. `ops.backup_copy`: the backup objects under the prefix
  whose delete marker is B2's lifecycle hide (judged by the marker's own time, amendment 1),
  shown in `/health/data` as `lifecycle_hidden`. Set whenever the run listed the bucket, failed
  runs included.
- `bookkeeping_misses`: how many attempts of this step in a row, before this run, could not write
  their own row (Postgres did not answer in time; exit 73). Written by the backup scripts; the
  scheduler holds the count, since a run that cannot reach Postgres cannot record itself.

DECISION: columns on `task_runs`, as 0015 did for `output_bytes`: the backup scripts already write
this table with psql and `/health/data` already reads it. NULLABLE: other tasks measure neither, and
rows already written cannot have them.
"""

import sqlalchemy as sa
from alembic import op

revision = "0016"
down_revision = "0015"
branch_labels = None
depends_on = None

# app/models/ops.py has the same literals; `alembic check` fails if they differ.
COUNT_COMMENT = (
    "A count this run measured, NULL for tasks that count nothing. ops.backup_copy: backup "
    "objects whose delete marker is a lifecycle hide (lifecycle_hidden in /health/data)."
)
MISSES_COMMENT = (
    "Attempts of this step in a row, before this run, that could not write their own row "
    "(Postgres unreachable). Written by the backup scripts; NULL elsewhere."
)


def upgrade() -> None:
    op.add_column(
        "task_runs", sa.Column("output_count", sa.Integer(), nullable=True, comment=COUNT_COMMENT)
    )
    op.add_column(
        "task_runs",
        sa.Column("bookkeeping_misses", sa.Integer(), nullable=True, comment=MISSES_COMMENT),
    )


def downgrade() -> None:
    op.drop_column("task_runs", "bookkeeping_misses")
    op.drop_column("task_runs", "output_count")
