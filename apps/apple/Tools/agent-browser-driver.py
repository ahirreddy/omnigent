"""Plays a session's agent against the Mac app's own Chromium, for the agent browser UI flow.

The driver is the session's runner: it runs Omnigent's runner in this process, connected to the
server through its tunnel, and binds a new session of the mock-model agent to it. The real
``chrome-devtools-mcp`` connects to that runner's scoped CDP proxy, which asks the app through
the owner-only ``browser.devtools_request`` relay (with the runner's tunnel token) and connects
to the app's gated DevTools endpoint, exactly as a runner on the same Mac does. With
``--tunnel`` the runner behaves as if it ran on another machine: nothing answers it on the
gate's loopback port, so the app dials it through the server instead.
``MacAgentBrowserFlowUITests`` starts this script and drives it one command per stdin line;
each answer is one JSON line on stdout. The first is ``ready``, with the session's id.

- ``act``: lists the session's pages, opens a page of a local site in a new tab, fills a
  field, clicks a button, reads the result with a script and takes a screenshot.
- ``click``: clicks the button again; while the user holds the tab it answers ``ok: false``
  and ``user_in_control: true`` with chrome-devtools-mcp's text.
- ``release``: disconnects the agent; its tabs stay open.
- ``quit``: deletes the session, stops the runner and exits.

Usage: agent-browser-driver.py --server http://127.0.0.1:6767 --data-dir DIR
       (where the pinned chrome-devtools-mcp is installed) --work-dir DIR [--tunnel]
"""

from __future__ import annotations

import argparse
import asyncio
import contextlib
import functools
import http.server
import importlib
import json
import logging
import os
import secrets
import subprocess
import sys
import threading
from collections.abc import Iterator
from pathlib import Path
from typing import Any, cast

import httpx
from websockets.asyncio.client import ClientConnection

from omnigent.runner.browser_devtools.server import BrowserDevtoolsService
from omnigent.runner.identity import (
    RUNNER_HOST_OWNS_GLOBAL_CLEANUP_ENV_VAR,
    RUNNER_ID_ENV_VAR,
    RUNNER_TUNNEL_BINDING_TOKEN_ENV_VAR,
    RUNNER_WORKSPACE_ENV_VAR,
    token_bound_runner_id,
)
from omnigent.runner.transports.ws_tunnel.serve import serve_tunnel
from omnigent.runtime.harnesses.paths import HARNESS_TMP_PARENT_ENV_VAR
from omnigent.version import VERSION
from tests._helpers.chrome_devtools_mcp import (
    McpClient,
    page_ids,
    snapshot_uid,
    start_chrome_devtools_mcp,
    tool_text,
)
from tests._helpers.live_server import terminate_process

REPO_ROOT = Path(__file__).resolve().parents[3]
RUNNER_ONLINE_TIMEOUT_S = 60.0
AGENT_NAME = "mock-model"
SESSION_TITLE = "Agent browser flow"
FORM_PAGE = (
    "<!doctype html><title>Agent form</title>"
    '<label for="name">Name</label><input id="name">'
    '<button id="go" onclick="document.getElementById(\'out\').textContent = '
    "'Hello ' + document.getElementById('name').value; document.title = "
    "'Greeted ' + document.getElementById('name').value\">Greet</button>"
    '<p id="out"></p>'
)


@contextlib.contextmanager
def _site(root: Path) -> Iterator[str]:
    (root / "form.html").write_text(FORM_PAGE, encoding="utf-8")
    handler = functools.partial(http.server.SimpleHTTPRequestHandler, directory=str(root))
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    try:
        yield f"http://127.0.0.1:{server.server_address[1]}/form.html"
    finally:
        server.shutdown()
        server.server_close()


def _answer(payload: dict[str, Any]) -> None:
    print(json.dumps(payload), flush=True)


async def _gate_elsewhere(url: str) -> ClientConnection:
    """The loopback connect of a runner on another machine: nothing answers there."""
    del url
    raise ConnectionRefusedError("the Mac app's gate is on another machine")


class Agent:
    """The session's agent: one MCP client and the page it works on."""

    def __init__(self, mcp: McpClient, form_url: str) -> None:
        self._mcp = mcp
        self._form_url = form_url
        self._page: int | None = None
        self._button: str | None = None

    async def act(self) -> dict[str, Any]:
        before = tool_text(await self._mcp.call("list_pages", {}))
        opened = tool_text(
            await self._mcp.call("new_page", {"url": self._form_url, "background": True})
        )
        self._page = page_ids(opened)[self._form_url]
        await self._mcp.call("wait_for", {"pageId": self._page, "text": ["Greet"]})
        snapshot = tool_text(await self._mcp.call("take_snapshot", {"pageId": self._page}))
        field = snapshot_uid(snapshot, "textbox", "Name")
        self._button = snapshot_uid(snapshot, "button", "Greet")
        await self._mcp.call("fill", {"pageId": self._page, "uid": field, "value": "Ada"})
        await self._mcp.call("click", {"pageId": self._page, "uid": self._button})
        greeting = tool_text(
            await self._mcp.call(
                "evaluate_script",
                {
                    "pageId": self._page,
                    "function": "() => [document.getElementById('out').textContent, "
                    "document.visibilityState, document.hasFocus()].join('|')",
                },
            )
        )
        screenshot = await self._mcp.call("take_screenshot", {"pageId": self._page})
        images = [item for item in screenshot["content"] if item["type"] == "image"]
        return {
            "ok": True,
            "pages_before": before,
            "opened": opened,
            "greeting": greeting,
            "screenshot_base64_chars": sum(len(item.get("data", "")) for item in images),
        }

    async def click(self) -> dict[str, Any]:
        if self._page is None or self._button is None:
            return {"ok": False, "error": "act first"}
        result = await self._mcp.call_result("click", {"pageId": self._page, "uid": self._button})
        text = tool_text(result)
        # A click under way when the user took over ends on the dialog without an error.
        held = "user_in_control" in text
        return {
            "ok": not result.get("isError") and not held,
            "user_in_control": held,
            "text": text,
        }


async def _mock_agent_id(client: httpx.AsyncClient) -> str:
    response = await client.get("/v1/agents", params={"scope": "user"})
    response.raise_for_status()
    for agent in response.json()["data"]:
        if agent["name"] == AGENT_NAME:
            return str(agent["id"])
    raise RuntimeError(f"Install the {AGENT_NAME} agent first (mock-model.py install-agent).")


async def _bound_session(client: httpx.AsyncClient, runner_id: str) -> str:
    """A new session of the mock agent, bound to this process's runner."""
    created = await client.post("/v1/sessions", json={"agent_id": await _mock_agent_id(client)})
    created.raise_for_status()
    session_id = str(created.json()["id"])
    titled = await client.patch(f"/v1/sessions/{session_id}", json={"title": SESSION_TITLE})
    titled.raise_for_status()
    bound = await client.patch(f"/v1/sessions/{session_id}", json={"runner_id": runner_id})
    bound.raise_for_status()
    return session_id


async def _wait_online(
    client: httpx.AsyncClient, runner_id: str, tunnel_task: asyncio.Task[None]
) -> None:
    """Wait until the server sees this process's runner tunnel."""
    deadline = asyncio.get_running_loop().time() + RUNNER_ONLINE_TIMEOUT_S
    while True:
        response = await client.get(f"/v1/runners/{runner_id}/status")
        response.raise_for_status()
        if response.json()["online"] is True:
            return
        if tunnel_task.done():
            tunnel_task.result()
            raise RuntimeError("the runner tunnel ended before it came online")
        if asyncio.get_running_loop().time() > deadline:
            raise RuntimeError(f"the runner was not online within {RUNNER_ONLINE_TIMEOUT_S:g} s")
        await asyncio.sleep(0.2)


async def run(server: str, data_dir: Path, work: Path, *, tunnel: bool) -> int:
    data_dir = data_dir.resolve()
    work = work.resolve()
    # Session preparation and the MCP process must see the same preinstalled toolchain.
    # Keep the runner's other state private to this test.
    state = work / "data"
    state.mkdir(parents=True, exist_ok=True)
    tools = state / "browser"
    if not tools.exists() and not tools.is_symlink() and state != data_dir:
        tools.symlink_to(data_dir / "browser", target_is_directory=True)
    token = secrets.token_urlsafe(32)
    runner_id = token_bound_runner_id(token)
    workspace = work / "workspace"
    workspace.mkdir(parents=True, exist_ok=True)
    # The UI test runner's sandbox lets this process write only in its container, and harness
    # sockets need a short path: the runner keeps its state in the work folder, the sockets
    # under a relative one.
    os.chdir(work)
    os.environ.update(
        {
            "RUNNER_SERVER_URL": server,
            RUNNER_ID_ENV_VAR: runner_id,
            RUNNER_TUNNEL_BINDING_TOKEN_ENV_VAR: token,
            RUNNER_WORKSPACE_ENV_VAR: str(workspace),
            # The VM's host owns machine-wide cleanup; this runner must not reap its runners.
            RUNNER_HOST_OWNS_GLOBAL_CLEANUP_ENV_VAR: "1",
            HARNESS_TMP_PARENT_ENV_VAR: "h",
            "OMNIGENT_DATA_DIR": str(state),
            "OMNIGENT_CONFIG_HOME": str(work / "config"),
        }
    )
    from omnigent.runner._entry import create_app

    app = create_app(auth_resolved=True)
    async with app.router.lifespan_context(app):
        tunnel_task = asyncio.create_task(
            serve_tunnel(
                app,
                server_url=server,
                runner_id=runner_id,
                runner_version=VERSION,
                tunnel_token=token,
            ),
            name="agent-browser-driver-tunnel",
        )
        try:
            async with httpx.AsyncClient(base_url=server, timeout=60.0) as client:
                await _wait_online(client, runner_id, tunnel_task)
                session_id = await _bound_session(client, runner_id)
                try:
                    service = cast(BrowserDevtoolsService, app.state.browser_devtools)
                    await service.ensure_started()
                    with _site(work) as form_url:
                        return await _drive(service, session_id, form_url, data_dir, work, tunnel)
                finally:
                    deleted = await client.delete(f"/v1/sessions/{session_id}")
                    deleted.raise_for_status()
        finally:
            tunnel_task.cancel()
            with contextlib.suppress(asyncio.CancelledError):
                await tunnel_task


async def _drive(
    service: BrowserDevtoolsService,
    session_id: str,
    form_url: str,
    data_dir: Path,
    work: Path,
    tunnel: bool,
) -> int:
    log_path = work / "chrome-devtools-mcp.log"
    with contextlib.ExitStack() as stack:
        if tunnel:
            # The same-Mac check fails, so the proxy asks the app to dial it through the server.
            backend_module = importlib.import_module(
                "omnigent.runner.browser_devtools.app_backend"
            )
            stack.enter_context(_patched(backend_module, "connect_upstream", _gate_elsewhere))
        log = stack.enter_context(log_path.open("w"))
        process: subprocess.Popen[str] | None = start_chrome_devtools_mcp(
            service.endpoint_for(session_id), repo_root=REPO_ROOT, data_dir=data_dir, stderr=log
        )
        try:
            mcp = McpClient(process, log_path)
            tools = await mcp.initialize()
            # The runner can make stdin nonblocking. Wait for a readable pipe, so an
            # idle UI between commands cannot look like the parent disconnected.
            commands = asyncio.StreamReader()
            transport, _ = await asyncio.get_running_loop().connect_read_pipe(
                lambda: asyncio.StreamReaderProtocol(commands), sys.stdin.buffer
            )
            stack.callback(transport.close)
            _answer({"ok": True, "ready": True, "session": session_id, "tools": len(tools)})
            agent = Agent(mcp, form_url)
            while True:
                line = await commands.readline()
                command = line.decode().strip()
                if not line or command == "quit":
                    return 0
                if command == "release" and process is not None:
                    terminate_process(process, timeout_s=10)
                    process = None
                    _answer({"ok": True})
                    continue
                _answer(await _command(agent, command))
        finally:
            if process is not None:
                terminate_process(process, timeout_s=10)


@contextlib.contextmanager
def _patched(module: object, name: str, value: object) -> Iterator[None]:
    original = getattr(module, name)
    setattr(module, name, value)
    try:
        yield
    finally:
        setattr(module, name, original)


async def _command(agent: Agent, command: str) -> dict[str, Any]:
    try:
        if command == "act":
            return await agent.act()
        if command == "click":
            return await agent.click()
        return {"ok": False, "error": f"unknown command {command!r}"}
    except (AssertionError, KeyError) as exc:
        # The UI flow reports the agent's failure with the MCP server's own words.
        return {"ok": False, "error": f"{type(exc).__name__}: {str(exc)[-2000:]}"}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n", 1)[0])
    parser.add_argument("--server", required=True)
    parser.add_argument("--data-dir", required=True, type=Path)
    parser.add_argument("--work-dir", required=True, type=Path)
    parser.add_argument("--tunnel", action="store_true", help="act as a runner on another machine")
    args = parser.parse_args()
    args.work_dir.mkdir(parents=True, exist_ok=True)
    # The runner's and the proxy's log, on stderr, for the flow's failure report.
    logging.basicConfig(level=logging.INFO, stream=sys.stderr)
    try:
        return asyncio.run(run(args.server, args.data_dir, args.work_dir, tunnel=args.tunnel))
    except Exception as exc:
        # The flow quotes this at once instead of waiting for an answer that never comes.
        _answer({"ok": False, "error": f"{type(exc).__name__}: {str(exc)[-2000:]}"})
        raise


if __name__ == "__main__":
    sys.exit(main())
