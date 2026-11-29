"""Install the agent browser's pieces as soon as a session gets Chrome DevTools, and say so.

When the runner gives a session the ``chrome_devtools`` MCP server, it installs
whatever is missing in the background (Node.js and chrome-devtools-mcp, and the
browser host when the session may use the remote browser), so the agent's
first browser call rarely waits. Progress and failures reach the app as the
``chrome_devtools`` entry of the session's MCP startup status.
"""

from __future__ import annotations

import asyncio
import logging
import time
from collections.abc import Awaitable, Callable, Mapping
from typing import Final, Literal

import httpx

from omnigent.browser_devtools_availability import BROWSER_DEVTOOLS_SERVER_NAME
from omnigent.runner.browser_devtools.mcp_launcher import (
    LaunchError,
    ensure_toolchain,
    toolchain_ready,
)
from omnigent.runner.browser_devtools.resolver import backend_order
from omnigent.runner.browser_host import BrowserHostError, BrowserHostManager
from omnigent.runner.browser_provisioning.installs import Progress

_logger = logging.getLogger(__name__)

StartupStatus = Literal["starting", "ready", "failed"]
LabelReader = Callable[[str], Awaitable[Mapping[str, str]]]
# A session whose browser could not be prepared is not retried on every turn.
_RETRY_AFTER_FAILURE_S: Final[float] = 300.0
_REPORT_TIMEOUT_S: Final[float] = 30.0


class SessionBrowserPreparer:
    """Prepares the agent browser for sessions, one background task per session.

    :param manager: The runner's browser host manager.
    :param server_client: The runner's server client, for status; ``None`` reports nothing.
    :param labels: Reads a session's labels, to skip the host for ``local``-only sessions.
    """

    def __init__(
        self,
        manager: BrowserHostManager,
        server_client: httpx.AsyncClient | None,
        labels: LabelReader | None = None,
    ) -> None:
        self._manager = manager
        self._server_client = server_client
        self._labels = labels
        self._tasks: dict[str, asyncio.Task[None]] = {}
        self._failed_at: dict[str, float] = {}
        self._reported: dict[str, tuple[StartupStatus, str | None]] = {}
        self._toolchain: asyncio.Task[None] | None = None

    def prepare(self, session_id: str) -> None:
        """Start preparing *session_id*'s browser unless that is running or recently failed."""
        running = self._tasks.get(session_id)
        if running is not None and not running.done():
            return
        failed_at = self._failed_at.get(session_id)
        if failed_at is not None and time.monotonic() - failed_at < _RETRY_AFTER_FAILURE_S:
            return
        task = asyncio.create_task(self._prepare(session_id))
        self._tasks[session_id] = task
        task.add_done_callback(lambda done: self._finished(session_id, done))

    def _finished(self, session_id: str, task: asyncio.Task[None]) -> None:
        if self._tasks.get(session_id) is task:
            del self._tasks[session_id]
        if not task.cancelled() and task.exception() is not None:
            _logger.error(
                "preparing the agent browser failed unexpectedly",
                exc_info=task.exception(),
                extra={"session_id": session_id},
            )

    async def wait(self, session_id: str) -> None:
        """Wait for *session_id*'s preparation, if one is running (for tests and the CLI)."""
        task = self._tasks.get(session_id)
        if task is not None:
            await asyncio.shield(task)

    async def _prepare(self, session_id: str) -> None:
        toolchain_needed = not await asyncio.to_thread(toolchain_ready)
        host_needed = False
        host_blocked = ""
        if await self._may_use_remote(session_id):
            availability = await self._manager.availability()
            if availability.status != "available":
                if availability.provisionable or availability.installable:
                    host_needed = True
                else:
                    host_blocked = availability.message
        if not (toolchain_needed or host_needed or host_blocked):
            return
        errors: list[str] = []
        if toolchain_needed or host_needed:
            await self._report(session_id, "starting", None)
        if toolchain_needed:
            try:
                await self._ensure_toolchain()
            except (LaunchError, OSError) as exc:
                errors.append(str(exc))
        if host_needed:
            try:
                await self._manager.ensure_available(wait_s=None)
            except BrowserHostError as exc:
                errors.append(exc.message)
        if host_blocked:
            errors.append(host_blocked)
        if errors:
            self._failed_at[session_id] = time.monotonic()
            await self._report(session_id, "failed", " ".join(errors))
        else:
            self._failed_at.pop(session_id, None)
            await self._report(session_id, "ready", None)

    async def _may_use_remote(self, session_id: str) -> bool:
        labels = await self._labels(session_id) if self._labels is not None else {}
        return "remote" in backend_order(labels)

    async def _ensure_toolchain(self) -> None:
        if self._toolchain is None or self._toolchain.done():
            self._toolchain = asyncio.create_task(asyncio.to_thread(self._toolchain_install))
        await asyncio.shield(self._toolchain)

    @staticmethod
    def _toolchain_install() -> None:
        def note(progress: Progress) -> None:
            _logger.info("agent browser toolchain: %s", progress.describe())

        ensure_toolchain(note)

    async def _report(self, session_id: str, status: StartupStatus, error: str | None) -> None:
        """Post the ``chrome_devtools`` startup state, merged into the session's MCP map."""
        if self._server_client is None or self._reported.get(session_id) == (status, error):
            return
        self._reported[session_id] = (status, error)
        record: dict[str, str] = {"status": status}
        if error:
            record["error"] = error
        body = {
            "type": "external_mcp_startup",
            "data": {"servers": {BROWSER_DEVTOOLS_SERVER_NAME: record}, "merge": True},
        }
        try:
            response = await self._server_client.post(
                f"/v1/sessions/{session_id}/events", json=body, timeout=_REPORT_TIMEOUT_S
            )
            response.raise_for_status()
        except httpx.HTTPError as exc:
            _logger.warning(
                "could not report the agent browser's %s status: %s",
                status,
                exc,
                extra={"session_id": session_id},
            )
