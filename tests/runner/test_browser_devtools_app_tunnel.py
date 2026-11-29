"""The Mac app's browser through the server, for a runner on another machine.

The runner's tunnel route runs in a real ASGI server on loopback (the server's
relay is what reaches it in production). The "Mac app" answers the relay through
an ``httpx.MockTransport``: its gate is not on this machine (nothing listens on
the port it reports), so on ``tunnel`` it dials the route with the runner's
ticket and serves a scripted browser over that WebSocket.
"""

from __future__ import annotations

import asyncio
import contextlib
import json
import socket
from collections.abc import AsyncIterator
from typing import Any

import httpx
import pytest
import uvicorn
from fastapi import FastAPI
from websockets.asyncio.client import ClientConnection, connect
from websockets.exceptions import ConnectionClosed

from omnigent.runner.browser_devtools.app_backend import app_backend
from omnigent.runner.browser_devtools.app_tunnel import (
    TUNNEL_PATH,
    WS_CLOSE_UNKNOWN_TICKET,
    AppTunnels,
    register_app_tunnel_route,
)
from omnigent.runner.browser_devtools.resolver import RunnerBrowserResolver
from omnigent.runner.browser_devtools.server import BrowserDevtoolsService, BrowserUnavailableError
from omnigent.runner.browser_host import BrowserHostManager, BrowserHostSettings
from tests._helpers.polling import poll_until_async

SECRET = "c3" * 32
OFFLINE = {"error": "no browser renderer is connected"}


def _free_port() -> int:
    with socket.socket() as probe:
        probe.bind(("127.0.0.1", 0))
        return probe.getsockname()[1]


@contextlib.asynccontextmanager
async def _runner_routes(tunnels: AppTunnels) -> AsyncIterator[int]:
    """Serve the runner's tunnel route on loopback; yields its port."""
    app = FastAPI()
    register_app_tunnel_route(app, tunnels)
    server = uvicorn.Server(
        uvicorn.Config(app, host="127.0.0.1", port=0, log_level="warning", lifespan="off")
    )
    serving = asyncio.create_task(server.serve())
    await poll_until_async(lambda: server.started or serving.done())
    if serving.done():
        serving.result()
    try:
        yield server.servers[0].sockets[0].getsockname()[1]
    finally:
        server.should_exit = True
        await serving


async def _scripted_browser(connection: ClientConnection) -> None:
    """Answer every command; discovery announces this session's tab and a private one."""
    async for frame in connection:
        message = json.loads(frame)
        if message["method"] == "Target.setDiscoverTargets":
            for target in ("MINE", "PERSONAL"):
                info = {"targetId": target, "type": "page", "url": f"https://{target}.test/"}
                await connection.send(
                    json.dumps({"method": "Target.targetCreated", "params": {"targetInfo": info}})
                )
        await connection.send(json.dumps({"id": message["id"], "result": {}}))


class _MacApp:
    """The owner's app on another machine, as the relay reaches it."""

    def __init__(self, route_port: int, *, dials: bool = True) -> None:
        self.route_port = route_port
        self.dials = dials
        self.online = True
        self.ops: list[str] = []
        self.dial_in: ClientConnection | None = None
        self._tasks: set[asyncio.Task[None]] = set()

    async def answer(self, request: httpx.Request) -> httpx.Response:
        if request.url.path == "/v1/sessions/conv_a/labels":
            return httpx.Response(200, json={"labels": {}})
        assert request.url.path == "/v1/sessions/conv_a/browser/devtools_request"
        body = json.loads(request.content)
        self.ops.append(body["op"])
        if not self.online:
            return httpx.Response(200, json=OFFLINE)
        if body["op"] == "attach":
            data: dict[str, Any] = {"port": _free_port(), "path": f"/devtools/browser/{SECRET}"}
        elif body["op"] == "tunnel":
            data = {}
            if self.dials:
                task = asyncio.create_task(self._dial(body["args"]["ticket"]))
                self._tasks.add(task)
        elif body["op"] == "tabs.list":
            data = {"tabs": [{"tab_id": "T1", "target_id": "MINE", "owner": "agent"}]}
        else:
            data = {}
        return httpx.Response(200, json={"ok": True, "data": data})

    async def _dial(self, ticket: str) -> None:
        path = TUNNEL_PATH.format(session_id="conv_a")
        async with connect(f"ws://127.0.0.1:{self.route_port}{path}?ticket={ticket}") as dial_in:
            self.dial_in = dial_in
            with contextlib.suppress(ConnectionClosed):
                await _scripted_browser(dial_in)

    async def go_offline(self) -> None:
        self.online = False
        assert self.dial_in is not None
        await self.dial_in.close()
        await asyncio.gather(*self._tasks)


async def _request(connection: ClientConnection, request_id: int, method: str) -> dict[str, Any]:
    await connection.send(json.dumps({"id": request_id, "method": method, "params": {}}))
    while True:
        message = json.loads(await connection.recv())
        if message.get("id") == request_id:
            return message


async def test_an_agent_elsewhere_drives_the_mac_browser_until_the_app_goes_offline(
    tmp_path,
) -> None:
    tunnels = AppTunnels()
    manager = BrowserHostManager(BrowserHostSettings(enabled=False, data_dir=tmp_path))
    async with _runner_routes(tunnels) as route_port:
        mac = _MacApp(route_port)
        transport = httpx.MockTransport(mac.answer)
        async with httpx.AsyncClient(transport=transport, base_url="http://server.test") as client:
            resolver = RunnerBrowserResolver(manager, lambda _s, _e: None, client, tunnels)
            service = BrowserDevtoolsService(resolver)
            await service.ensure_started()
            try:
                async with connect(service.endpoint_for("conv_a")) as agent:
                    listed = await _request(agent, 1, "Target.getTargets")
                    await mac.go_offline()
                    with pytest.raises(ConnectionClosed) as closed:
                        await agent.recv()
                # The agent's next call reconnects; with the app gone the resolver moves on.
                async with connect(service.endpoint_for("conv_a")) as agent:
                    unavailable = await _request(agent, 2, "Target.getTargets")
            finally:
                await service.stop()

    # The commands crossed the tunnel to the app's browser; only this session's tab shows.
    assert [info["targetId"] for info in listed["result"]["targetInfos"]] == ["MINE"]
    assert mac.ops[:2] == ["attach", "tunnel"]
    assert closed.value.rcvd is not None and closed.value.rcvd.code == 1011
    assert "tunnel closed" in closed.value.rcvd.reason
    message = unavailable["error"]["message"]
    assert "This Mac's browser" in message and "no browser renderer" in message
    assert "agent machine's browser" in message
    assert SECRET not in message


async def test_an_app_that_never_dials_in_gives_up_with_both_reasons(tmp_path) -> None:
    tunnels = AppTunnels()
    async with _runner_routes(tunnels) as route_port:
        mac = _MacApp(route_port, dials=False)
        transport = httpx.MockTransport(mac.answer)
        async with httpx.AsyncClient(transport=transport, base_url="http://server.test") as client:
            with pytest.raises(BrowserUnavailableError) as raised:
                await app_backend(client, "conv_a", tunnels, tunnel_wait_s=0.2)

    message = str(raised.value)
    assert "nothing here answered" in message and "did not dial this runner" in message
    assert SECRET not in message


async def test_a_dial_in_without_a_waiting_ticket_is_refused() -> None:
    tunnels = AppTunnels()
    path = TUNNEL_PATH.format(session_id="conv_a")
    async with _runner_routes(tunnels) as route_port:
        with tunnels.expect("conv_a") as (ticket, arrived):
            async with connect(f"ws://127.0.0.1:{route_port}{path}?ticket=forged") as forged:
                with pytest.raises(ConnectionClosed) as refused:
                    await forged.recv()
            # Another session's dial-in cannot use this session's ticket.
            other = TUNNEL_PATH.format(session_id="conv_b")
            async with connect(f"ws://127.0.0.1:{route_port}{other}?ticket={ticket}") as stolen:
                with pytest.raises(ConnectionClosed) as misrouted:
                    await stolen.recv()

    assert refused.value.rcvd is not None and refused.value.rcvd.code == WS_CLOSE_UNKNOWN_TICKET
    assert misrouted.value.rcvd is not None
    assert misrouted.value.rcvd.code == WS_CLOSE_UNKNOWN_TICKET
    assert not arrived.done()
