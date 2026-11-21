"""The owner's Mac app browser through the server, for a runner on another machine.

When the app's loopback gate is not on this machine, the runner asks the app (relay op
``tunnel``, with a one-time ticket) to dial
``/v1/sessions/{id}/resources/browser-devtools/attach?ticket=...`` on the server. The server
admits only the owner of an unshared session and relays the WebSocket through this runner's
tunnel to the route here, which hands it to the waiting agent connection as its upstream. The
app splices its end to its own gate, so the proxy's scoping and policy stay on the runner and
the app's on the Mac. The Mac needs no inbound port.
"""

from __future__ import annotations

import asyncio
import contextlib
import logging
import secrets
from collections.abc import Iterator
from types import TracebackType
from typing import Final

from fastapi import FastAPI, Query, WebSocket
from starlette.websockets import WebSocketDisconnect, WebSocketState

from omnigent.runner.browser_devtools.server import BrowserUnavailableError

_logger = logging.getLogger(__name__)

TUNNEL_PATH: Final[str] = "/v1/sessions/{session_id}/resources/browser-devtools/attach"
# Close code for a dial-in whose ticket this runner is not waiting for.
WS_CLOSE_UNKNOWN_TICKET: Final[int] = 4404
_TICKET_BYTES: Final[int] = 32


class AppTunnelChannel:
    """The app's tunneled WebSocket, as an agent connection's upstream CDP channel.

    :param websocket: The accepted runner-side WebSocket.
    """

    def __init__(self, websocket: WebSocket) -> None:
        self._websocket = websocket
        self._send_lock = asyncio.Lock()
        self._closing = False
        # Set once either end closed; the route holding the WebSocket waits for it.
        self.closed = asyncio.Event()

    async def recv(self) -> str | bytes:
        """Return the app's next frame.

        :raises BrowserUnavailableError: Once the app's end closes.
        """
        message = await self._websocket.receive()
        if message["type"] == "websocket.disconnect":
            self.closed.set()
            raise BrowserUnavailableError(
                "The Mac app's browser tunnel closed (code "
                f"{message.get('code', 1005)}): the app went offline, quit, or turned agent "
                "browsing off."
            )
        text = message.get("text")
        return text if text is not None else message.get("bytes") or b""

    async def send(self, message: str) -> None:
        """Send one frame to the app.

        :raises BrowserUnavailableError: When the tunnel is gone.
        """
        async with self._send_lock:
            try:
                await self._websocket.send_text(message)
            except (WebSocketDisconnect, RuntimeError, OSError) as exc:
                self.closed.set()
                raise BrowserUnavailableError(
                    f"The Mac app's browser tunnel closed while sending: {exc!r}"
                ) from exc

    async def close(self) -> None:
        """Close the tunnel, once; the route that holds it then returns."""
        if self._closing:
            return
        self._closing = True
        try:
            if (
                not self.closed.is_set()
                and self._websocket.application_state is WebSocketState.CONNECTED
                and self._websocket.client_state is WebSocketState.CONNECTED
            ):
                await self._websocket.close(code=1000)
        finally:
            self.closed.set()

    async def __aenter__(self) -> AppTunnelChannel:
        return self

    async def __aexit__(
        self,
        exc_type: type[BaseException] | None,
        exc: BaseException | None,
        traceback: TracebackType | None,
    ) -> None:
        await self.close()


class AppTunnels:
    """The app's dial-ins this runner waits for, by one-time ticket."""

    def __init__(self) -> None:
        self._waiting: dict[str, tuple[str, asyncio.Future[AppTunnelChannel]]] = {}

    @contextlib.contextmanager
    def expect(self, session_id: str) -> Iterator[tuple[str, asyncio.Future[AppTunnelChannel]]]:
        """Wait for one dial-in for *session_id*; the ticket expires when the block ends.

        :returns: The ticket to hand the app and the future its channel arrives on.
        """
        ticket = secrets.token_hex(_TICKET_BYTES)
        future: asyncio.Future[AppTunnelChannel] = asyncio.get_running_loop().create_future()
        self._waiting[ticket] = (session_id, future)
        try:
            yield ticket, future
        finally:
            self._waiting.pop(ticket, None)

    def deliver(self, session_id: str, ticket: str, channel: AppTunnelChannel) -> bool:
        """Hand *channel* to the connection waiting for *ticket*.

        :returns: ``False`` for an unknown, used or expired ticket, or another session's.
        """
        waiting = self._waiting.pop(ticket, None)
        if waiting is None:
            return False
        expected_session, future = waiting
        if expected_session != session_id or future.done():
            return False
        future.set_result(channel)
        return True


def register_app_tunnel_route(app: FastAPI, tunnels: AppTunnels) -> None:
    """Serve the app's dial-ins, which reach this runner only through the server's relay.

    :param app: The runner FastAPI app.
    :param tunnels: The dial-ins agent connections wait for.
    """

    @app.websocket(TUNNEL_PATH)
    async def browser_devtools_tunnel(
        websocket: WebSocket, session_id: str, ticket: str = Query(default="")
    ) -> None:
        await websocket.accept()
        channel = AppTunnelChannel(websocket)
        if not tunnels.deliver(session_id, ticket, channel):
            _logger.info(
                "refused a browser tunnel nobody waits for", extra={"session_id": session_id}
            )
            await websocket.close(
                code=WS_CLOSE_UNKNOWN_TICKET, reason="unknown or expired tunnel ticket"
            )
            return
        # The agent connection owns the channel; the route lives as long as it does.
        await channel.closed.wait()
