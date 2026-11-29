"""Deduplicate regular user-message forwarding across server replicas and restarts."""

from __future__ import annotations

import asyncio
import hashlib
import json
from collections.abc import Awaitable, Callable

import httpx

from omnigent.entities import ConversationItem, NewConversationItem
from omnigent.errors import ErrorCode, OmnigentError
from omnigent.stores.conversation_store import ConversationStore


def edited_message_id(session_id: str, item: NewConversationItem) -> str:
    """Derive a distinct, repeatable ID for an edit that reuses the original message ID."""
    payload = item.data.model_dump(mode="json", by_alias=True)
    identity = [
        "edited-message-v1",
        session_id,
        item.stable_id,
        item.created_by,
        item.type,
        payload,
    ]
    canonical = json.dumps(identity, sort_keys=True, separators=(",", ":")).encode()
    return hashlib.sha256(canonical).hexdigest()[:32]


def _unconfirmed_delivery() -> OmnigentError:
    return OmnigentError(
        "The runner has not confirmed this send. Check the session before sending again.",
        code=ErrorCode.RUNNER_UNAVAILABLE,
    )


async def forward_message_once(
    store: ConversationStore,
    session_id: str,
    item: ConversationItem,
    forward: Callable[[], Awaitable[httpx.Response]],
) -> httpx.Response | None:
    """Forward once, or return None for a duplicate with a durable acceptance receipt."""

    async def transition(expected: str | None, state: str | None) -> str | None:
        return await asyncio.to_thread(
            store.transition_message_dispatch, session_id, item, expected=expected, state=state
        )

    # Join a simultaneous send long enough for the runner's immediate acceptance to arrive.
    deadline = asyncio.get_running_loop().time() + 5
    while True:
        previous = await transition("ready", "forwarding")
        if previous == "ready":
            break
        if previous == "accepted":
            return None
        if previous != "forwarding" or asyncio.get_running_loop().time() >= deadline:
            raise _unconfirmed_delivery()
        await asyncio.sleep(0.1)

    try:
        response = await forward()
    except (httpx.ConnectError, httpx.ConnectTimeout, httpx.PoolTimeout, ConnectionRefusedError):
        await transition("forwarding", "ready")
        raise
    except (httpx.HTTPError, ConnectionError, asyncio.CancelledError) as exc:
        # A lost reply might follow acceptance. Replaying this request could start a second turn.
        await transition("forwarding", "uncertain")
        if isinstance(exc, asyncio.CancelledError):
            raise
        raise _unconfirmed_delivery() from exc
    await transition("forwarding", "accepted" if 200 <= response.status_code < 300 else "ready")
    return response
