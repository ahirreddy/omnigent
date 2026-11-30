"""Ownership of explicit queue and steer submissions across runner restarts."""

from __future__ import annotations

import sqlite3
from contextlib import closing
from pathlib import Path


def claim(directory: Path, session: str, identity: str, mode: str) -> str:
    """Claim before writing to the terminal. A crash leaves the outcome unconfirmed."""
    with closing(sqlite3.connect(directory / "submission-receipts.sqlite3")) as db, db:
        db.execute(
            "CREATE TABLE IF NOT EXISTS receipts "
            "(session TEXT, identity TEXT, mode TEXT, accepted INTEGER, "
            "PRIMARY KEY(session, identity))"
        )
        inserted = db.execute(
            "INSERT OR IGNORE INTO receipts VALUES (?, ?, ?, 0)", (session, identity, mode)
        )
        if inserted.rowcount:
            return "new"
        confirmed_mode, accepted = db.execute(
            "SELECT mode, accepted FROM receipts WHERE session=? AND identity=?",
            (session, identity),
        ).fetchone()
        return "accepted" if accepted and confirmed_mode == mode else "unconfirmed"


def settle(directory: Path, session: str, identity: str, *, accepted: bool) -> None:
    """A confirmed refusal releases the claim. Unknown outcomes retain their claim."""
    with closing(sqlite3.connect(directory / "submission-receipts.sqlite3")) as db, db:
        db.execute(
            "UPDATE receipts SET accepted=1 WHERE session=? AND identity=?"
            if accepted
            else "DELETE FROM receipts WHERE session=? AND identity=? AND accepted=0",
            (session, identity),
        )
