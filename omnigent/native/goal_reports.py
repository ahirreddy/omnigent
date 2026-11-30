"""Coalesce native goal observations and retry their delivery independently of chat."""

from __future__ import annotations

import asyncio
import logging
import os
import time
from urllib.parse import quote

import httpx

from omnigent.native.goals import GOAL_REPORT, GoalSource, NativeGoal, NativeGoalSnapshot
from omnigent.runner.identity import (
    RUNNER_ID_ENV_VAR,
    RUNNER_TUNNEL_BINDING_TOKEN_ENV_VAR,
    RUNNER_TUNNEL_TOKEN_HEADER,
    token_bound_runner_id,
)

_logger = logging.getLogger(__name__)


def native_report_headers(client: httpx.AsyncClient, runner_id: str | None) -> dict[str, str]:
    """Send the runner proof only to the configured server that owns its binding."""
    binding = os.environ.get(RUNNER_TUNNEL_BINDING_TOKEN_ENV_VAR)
    headers = {}
    if (
        binding
        and runner_id == token_bound_runner_id(binding)
        and str(client.base_url).rstrip("/") == os.environ.get("RUNNER_SERVER_URL", "").rstrip("/")
    ):
        headers[RUNNER_TUNNEL_TOKEN_HEADER] = binding
    return headers


class NativeGoalReports:
    """Deliver the latest goal for one active session, including confirmed removal."""

    def __init__(self, source: GoalSource, runner_id: str | None = None) -> None:
        self.source = source
        self.runner_id = runner_id or os.environ.get(RUNNER_ID_ENV_VAR)
        self.native_id: str | None = None
        self.latest: NativeGoalSnapshot | None = None
        self._task: asyncio.Task[None] | None = None

    def observe(
        self,
        client: httpx.AsyncClient,
        session_id: str,
        native_id: str,
        goal: NativeGoal | None,
        *,
        reported_at: int | None = None,
    ) -> None:
        """Start delivery only for changed observations; a retry retains the original timestamp."""
        if self.native_id != native_id:
            self.cancel()
            self.latest = None
            self._task = None
            self.native_id = native_id
        previous = self.latest
        if previous is not None and previous.goal == goal:
            return
        stamp = reported_at if reported_at is not None else time.time_ns() // 1000
        if previous is not None:
            stamp = max(stamp, previous.reported_at + 1)
        self.latest = NativeGoalSnapshot(source=self.source, reported_at=stamp, goal=goal)
        if self._task is None or self._task.done():
            self._task = asyncio.create_task(self._send(client, session_id))

    async def _send(self, client: httpx.AsyncClient, session_id: str) -> None:
        delay = 1.0
        headers = native_report_headers(client, self.runner_id)
        while self.latest is not None:
            snapshot = self.latest
            try:
                response = await client.post(
                    f"/v1/sessions/{quote(session_id, safe='')}/events",
                    headers=headers,
                    json={
                        "type": GOAL_REPORT,
                        "data": {
                            **snapshot.model_dump(),
                            "external_session_id": self.native_id,
                            "runner_id": self.runner_id,
                        },
                    },
                    timeout=8.0,
                )
            except (httpx.HTTPError, OSError):
                response = None
            if response is not None and response.is_success:
                if snapshot is self.latest:
                    return
                delay = 1.0
                continue
            if (
                response is not None
                and 400 <= response.status_code < 500
                and response.status_code not in (408, 429)
            ):
                if snapshot is not self.latest:
                    continue
                _logger.debug(
                    "Goal report rejected for session %s (HTTP %s)",
                    session_id,
                    response.status_code,
                )
                return
            await asyncio.sleep(delay)
            delay = min(delay * 2, 30.0)

    def cancel(self) -> None:
        """Stop requests belonging to a closing or superseded native session."""
        if self._task is not None:
            self._task.cancel()
