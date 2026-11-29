"""Track runner acceptance independently of a persisted user message.

Revision ID: 3f2e4b7c901d
Revises: b86f915dfc75
"""

from __future__ import annotations

import sqlalchemy as sa
from alembic import op

revision = "3f2e4b7c901d"
down_revision = "b86f915dfc75"
branch_labels = None
depends_on = None


def upgrade() -> None:
    """Existing messages have no recorded acceptance."""
    op.add_column("conversation_items", sa.Column("dispatch_state", sa.String(12), nullable=True))


def downgrade() -> None:
    """Drop the per-item dispatch receipt."""
    with op.batch_alter_table("conversation_items") as batch:
        batch.drop_column("dispatch_state")
