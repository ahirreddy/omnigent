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
