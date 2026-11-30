"""Deliver changes in the running harness's effort without rewriting the configured selection."""

from __future__ import annotations

import time
from urllib.parse import quote

import httpx

from omnigent.native.effort import EFFORT_REPORT
from omnigent.native.goal_reports import native_report_headers
from omnigent.native.goals import GoalSource


class NativeEffortReports:
    """Remember each scoped observation and retry failed transfers on the next poll."""

    def __init__(self) -> None:
        self._latest: tuple[str, str, str | None] | None = None
        self._stamp = 0
        self._retry_at = 0.0
        self._sent = False

    async def observe(
        self,
        client: httpx.AsyncClient,
        session_id: str,
        native_id: str,
        source: GoalSource,
        runner_id: str | None,
        value: str | None,
    ) -> None:
        observed = (session_id, native_id, value)
        if observed != self._latest:
            self._latest = observed
            self._stamp = max(self._stamp + 1, time.time_ns() // 1000)
            self._retry_at = 0.0
            self._sent = False
        if self._sent or time.monotonic() < self._retry_at:
            return
        stamp = self._stamp
        self._retry_at = time.monotonic() + 2
        try:
            response = await client.post(
                f"/v1/sessions/{quote(session_id, safe='')}/events",
                headers=native_report_headers(client, runner_id),
                timeout=5.0,
                json={
                    "type": EFFORT_REPORT,
                    "data": {
                        "source": source,
                        "runner_id": runner_id,
                        "external_session_id": native_id,
                        "reported_at": stamp,
                        "value": value,
                    },
                },
            )
        except httpx.HTTPError:
            return
        if self._stamp == stamp:
            self._sent = response.is_success
            if response.status_code in (400, 403, 404, 422):
                self._retry_at = time.monotonic() + 60
