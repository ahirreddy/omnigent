"""Capability and acknowledgement checks for persistent Codex follow-ups."""

from __future__ import annotations

import asyncio

from omnigent.harnesses.codex_native.app_server import CodexAppServerClient, client_for_transport
from omnigent.harnesses.codex_native.bridge import CodexNativeBridgeState
from omnigent.inner.executor import InjectionDeliveryAmbiguous


async def supports_native_queue(state: CodexNativeBridgeState) -> bool:
    """Probe the bound thread on the live app-server without writing a submission."""
    client = client_for_transport(state.socket_path, client_name="omnigent-codex-native-runner")
    try:
        async with asyncio.timeout(3):
            await client.connect()
            response = await client.request(
                "thread/queue/list", {"threadId": state.thread_id, "limit": 1}
            )
        result = response.get("result")
        return isinstance(result, dict) and isinstance(result.get("data"), list)
    finally:
        await client.close()


async def queue_input(
    client: CodexAppServerClient, thread_id: str, message_id: str, items: list[dict[str, object]]
) -> None:
    """Transfer ownership once; never replay a queue write with an unknown outcome."""
    from omnigent.harnesses.codex_native.app_server import CodexAppServerResponseError

    try:
        async with asyncio.timeout(15):
            response = await client.request(
                "thread/queue/add",
                {
                    "threadId": thread_id,
                    "input": items,
                    "clientUserMessageId": message_id,
                },
            )
    except CodexAppServerResponseError:
        raise
    except Exception as exc:
        raise InjectionDeliveryAmbiguous("Codex may have queued this message.") from exc
    result = response.get("result")
    queued = result.get("queuedSubmission") if isinstance(result, dict) else None
    if (
        not isinstance(queued, dict)
        or not queued.get("id")
        or queued.get("clientUserMessageId") != message_id
    ):
        raise InjectionDeliveryAmbiguous("Codex did not confirm this queued message.")


async def native_queue(state: CodexNativeBridgeState, action: str | None) -> dict[str, object]:
    """Read the thread-owned queue. Starting the first item may interrupt its preceding turn."""
    import hashlib

    from omnigent.harnesses.codex_native.app_server import (
        CodexAppServerResponseError,
        is_no_active_turn_error,
    )

    client = client_for_transport(state.socket_path, client_name="omnigent-codex-native-runner")
    try:
        async with asyncio.timeout(4):
            await client.connect()
            thread = {"threadId": state.thread_id}

            async def list_items() -> list[dict]:
                rows = []
                params: dict[str, object] = {**thread, "limit": 100}
                cursors: set[str] = set()
                while True:
                    page = (await client.request("thread/queue/list", params)).get("result")
                    if not isinstance(page, dict) or not isinstance(page.get("data"), list):
                        raise ValueError("The native queue returned an invalid page.")
                    rows.extend(page["data"])
                    cursor = page.get("nextCursor")
                    if cursor is None or cursor == "":
                        return rows
                    if not isinstance(cursor, str) or cursor in cursors:
                        raise ValueError("The native queue returned an invalid cursor.")
                    cursors.add(cursor)
                    params["cursor"] = cursor

            data = await list_items()
            items = []
            for index, row in enumerate(data):
                parts = [part.get("text") or part.get("name") for part in row["input"]]
                text = " ".join(part for part in parts if isinstance(part, str))
                token = hashlib.sha256(
                    f"{state.thread_id}/{state.active_turn_id}/{row['id']}".encode()
                ).hexdigest()
                items.append(
                    {
                        "id": row["id"],
                        "text": text or "Attachment",
                        "action": token if index == 0 or not state.active_turn_id else None,
                    }
                )
            if action is not None:
                selected = next((row for row in items if row["action"] == action), None)
                if selected is None:
                    raise ValueError("The queued input or active turn changed.")
                start = {**thread, "queuedSubmissionId": selected["id"]}
                try:
                    await client.request("thread/queue/start", start)
                except CodexAppServerResponseError as exc:
                    if (
                        exc.message != "thread already has an active or pending turn"
                        or not state.active_turn_id
                    ):
                        raise
                    try:
                        await client.request(
                            "turn/interrupt", {**thread, "turnId": state.active_turn_id}
                        )
                    except CodexAppServerResponseError as interrupt_error:
                        if not is_no_active_turn_error(interrupt_error):
                            raise
                    # The harness may drain the item by itself as the interrupted turn ends.
                    while True:
                        remaining = await list_items()
                        if not any(row["id"] == selected["id"] for row in remaining):
                            break
                        try:
                            await client.request("thread/queue/start", start)
                            break
                        except CodexAppServerResponseError as retry:
                            if retry.message != "thread already has an active or pending turn":
                                raise
                        await asyncio.sleep(0.1)
            return {"scope": "first" if state.active_turn_id else "one", "items": items}
    finally:
        await client.close()
