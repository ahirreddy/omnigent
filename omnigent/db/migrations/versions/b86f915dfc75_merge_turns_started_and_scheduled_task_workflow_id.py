"""Merge the session turn-count and scheduled-task saved-workflow schema branches.

Revision ID: b86f915dfc75
Revises: 40c09d23bfbf, 47d3e8fc3e25

Both parent revisions remain unchanged. Upgrade and downgrade only reconcile
Alembic's version rows; the merge itself changes no application schema or data.
"""

from __future__ import annotations

revision: str = "b86f915dfc75"
down_revision: tuple[str, ...] = ("40c09d23bfbf", "47d3e8fc3e25")
branch_labels: tuple[str, ...] | None = None
depends_on: tuple[str, ...] | None = None


def upgrade() -> None:
    """Join the independently applied parent revisions."""


def downgrade() -> None:
    """Restore both parent version markers without undoing either schema."""
