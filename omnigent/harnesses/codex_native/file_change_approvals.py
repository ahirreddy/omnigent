"""Proposed files for Codex approvals, scoped to the routed session and live item."""

from __future__ import annotations

import asyncio

from websockets.exceptions import ConnectionClosed

from omnigent.approval_edit_files import approval_edit_files
from omnigent.harnesses.codex_native.app_server import CodexAppServerClient
from omnigent.util.json_types import JsonObject

_MAX_ACTIVE_ITEMS = 64


def _identity(value: object) -> str | None:
    return value if isinstance(value, str) and value else None


class FileChangeApprovals:
    def __init__(self) -> None:
        self._files: dict[tuple[str, str, str, str], list[JsonObject]] = {}

    def observe(self, session: str, method: str, params: JsonObject) -> None:
        """Retain only summaries from a live file-change item or its replacement patch."""
        thread = _identity(params.get("threadId"))
        turn = _identity(params.get("turnId"))
        if method == "turn/completed":
            completed = params.get("turn")
            if isinstance(completed, dict):
                turn = _identity(completed.get("id")) or turn
            for key in self._files:
                if key[:3] == (session, thread, turn):
                    self._files[key] = []
            return
        if not thread or not turn:
            return
        item = params.get("item")
        if method == "item/fileChange/patchUpdated":
            item_id = _identity(params.get("itemId"))
            changes = params.get("changes")
        elif isinstance(item, dict) and item.get("type") == "fileChange":
            item_id = _identity(item.get("id"))
            changes = (
                item.get("changes")
                if method == "item/started" and item.get("status") in (None, "inProgress")
                else None
            )
        else:
            return
        if not item_id:
            return
        key = (session, thread, turn, item_id)
        self._files.pop(key, None)
        if len(self._files) >= _MAX_ACTIVE_ITEMS:
            del self._files[next(iter(self._files))]
        self._files[key] = approval_edit_files("apply_patch", {"changes": changes})

    async def for_request(
        self, session: str, params: JsonObject, client: CodexAppServerClient
    ) -> list[JsonObject]:
        """A replayed request can precede item notifications on a new connection."""
        thread = _identity(params.get("threadId"))
        turn = _identity(params.get("turnId"))
        item_id = _identity(params.get("itemId"))
        if not thread or not turn or not item_id:
            return []
        key = (session, thread, turn, item_id)
        if key in self._files:
            return self._files[key]
        try:
            # Codex merges the live turn into this page. An older or busy server may lack it.
            async with asyncio.timeout(1):
                response = await client.request(
                    "thread/turns/list",
                    {"threadId": thread, "limit": 1, "sortDirection": "desc", "itemsView": "full"},
                )
        except (OSError, RuntimeError, ConnectionClosed):
            response = {}
        if key in self._files:
            return self._files[key]
        result = response.get("result")
        turns = result.get("data") if isinstance(result, dict) else None
        for row in turns if isinstance(turns, list) else ():
            if (
                not isinstance(row, dict)
                or row.get("id") != turn
                or row.get("status") != "inProgress"
            ):
                continue
            items = row.get("items")
            for item in items if isinstance(items, list) else ():
                if (
                    isinstance(item, dict)
                    and item.get("type") == "fileChange"
                    and item.get("id") == item_id
                    and item.get("status") == "inProgress"
                ):
                    return approval_edit_files("apply_patch", {"changes": item.get("changes")})
        return []
