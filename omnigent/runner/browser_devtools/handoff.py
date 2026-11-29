"""Pause the agent on one of its session's pages while a human completes a browser step."""

from __future__ import annotations

import json
import logging
from collections.abc import Mapping

import httpx

from omnigent.diagnostics import redact_url
from omnigent.runner.browser_devtools.choice import (
    SWITCH_APPROVAL_TIMEOUT_S,
    BrowserChoiceError,
    PublishEvent,
    ask_owner,
)
from omnigent.runner.browser_devtools.directory import ScopedTab, TabDirectoryError
from omnigent.runner.browser_devtools.server import BrowserDevtoolsService, BrowserUnavailableError

_logger = logging.getLogger(__name__)


def _select(tabs: list[ScopedTab], requested: str | None) -> ScopedTab:
    candidates = [
        tab
        for tab in tabs
        if tab.target_id
        and tab.tab_id
        and (requested is None or requested in (tab.tab_id, tab.title, tab.url))
    ]
    if len(candidates) == 1:
        return candidates[0]
    available = ", ".join(tab.tab_id for tab in candidates or tabs if tab.target_id)
    if available:
        raise BrowserUnavailableError(
            f"Specify the exact session tab ID in page. Available tabs: {available}."
        )
    raise BrowserUnavailableError("This session has no browser tab. Open a page first.")


async def request_human(
    args: Mapping[str, object],
    *,
    server_client: httpx.AsyncClient | None,
    session_id: str | None,
    publish_event: PublishEvent | None,
    browser: BrowserDevtoolsService | None,
    timeout_s: float = SWITCH_APPROVAL_TIMEOUT_S,
) -> str:
    """Ask the user to act on a scoped page and wait for a verdict from the session."""
    reason = args.get("reason")
    page = args.get("page")
    if not isinstance(reason, str) or not reason.strip() or len(reason) > 1024:
        return json.dumps(
            {"error": "reason must be a nonempty instruction of at most 1024 characters"}
        )
    if page is not None and (not isinstance(page, str) or not page):
        return json.dumps({"error": "page must be a session tab ID, exact URL or title"})
    if browser is None or server_client is None or not session_id or publish_event is None:
        return json.dumps({"error": "Browser handoff needs a connected session and browser."})
    try:
        backend = await browser.connected_backend(session_id)
        tab = _select(await backend.directory.list_tabs(), page)
        metadata = {
            "backend": backend.kind,
            "tab_id": tab.tab_id,
            "url": redact_url(tab.url) or "",
            "title": tab.title,
        }

        async def show(request_id: str, visible: bool) -> None:
            if tab.supports_handoff:
                try:
                    await backend.directory.set_handoff(
                        tab, request_id, reason if visible else None
                    )
                except TabDirectoryError as exc:
                    # The transcript card still works if the tab closes or the app disconnects.
                    _logger.info("Could not update browser handoff banner: %s", exc)

        with browser.handoff(session_id, backend.kind, tab.target_id):
            verdict = await ask_owner(
                server_client,
                session_id,
                publish_event,
                message=(
                    f"{reason.strip()}\n\nOpen the browser tab “{tab.title or tab.tab_id}”. "
                    "Complete the step in the browser, then accept this request. "
                    "Decline if you cannot complete it."
                ),
                timeout_s=timeout_s,
                browser_handoff=metadata,
                show_handoff=show,
            )
        status = (
            "completed" if verdict.approved else "timed_out" if verdict.timed_out else "declined"
        )
        return json.dumps({"status": status, "tab_id": tab.tab_id})
    except (BrowserChoiceError, TabDirectoryError, BrowserUnavailableError) as exc:
        return json.dumps({"error": str(exc)})
