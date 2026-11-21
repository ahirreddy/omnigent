"""The real ``chrome-devtools-mcp`` drives the real browser host through the proxy.

Runs the pinned MCP server exactly as the runner configures it
(``browser_devtools_server``), against the runner's scoped CDP proxy in front of
a real ``omnigent-browser-host``. The agent must reach every DevTools tool on
its own session's tab and never see another session's tab.

Needs ``OMNIGENT_TEST_BROWSER_HOST_BIN`` (the built host launcher) and Node
20.19+ with npm able to fetch the package (``~/.npmrc`` or
``npm_config_registry`` name the registry)::

    OMNIGENT_TEST_BROWSER_HOST_BIN=browser-host/build/mac/host/omnigent-browser-host \\
        uv run --no-sync pytest tests/e2e/test_chrome_devtools_mcp_browser_host_e2e.py

The clean-runner test starts from nothing: a fresh data dir and home, a bare
``PATH``, and the bundle from ``browser-host/scripts/build-bundle.sh`` served
over HTTP. Omnigent installs the host, Node.js and chrome-devtools-mcp; system
packages it only names, and the test installs them with ``omnigent browser
install --system-packages`` (Homebrew, or ``sudo -n`` apt). It needs network
access to npm (and nodejs.org when the machine has no Node)::

    OMNIGENT_TEST_BROWSER_BUNDLE_MANIFEST=browser-host/dist/manifest.json \\
        uv run --no-sync pytest tests/e2e/test_chrome_devtools_mcp_browser_host_e2e.py
"""

from __future__ import annotations

import asyncio
import contextlib
import functools
import http.server
import json
import os
import re
import shutil
import subprocess
import sys
import threading
from collections.abc import AsyncIterator, Iterator, Mapping
from pathlib import Path
from typing import Any

import httpx
import pytest

from omnigent.browser_devtools_availability import browser_devtools_server
from omnigent.runner.browser_devtools import mcp_launcher
from omnigent.runner.browser_devtools.resolver import RunnerBrowserResolver
from omnigent.runner.browser_devtools.server import BrowserDevtoolsService
from omnigent.runner.browser_host import (
    BrowserHostManager,
    BrowserHostSettings,
    HostFrameKind,
    encode_text_frame,
    host_request,
    read_host_frame,
)
from omnigent.runner.browser_provisioning.host_bundle import ENV_MANIFEST
from omnigent.runner.browser_provisioning.node import installed_node
from omnigent.runner.browser_provisioning.session_prep import SessionBrowserPreparer
from tests._helpers.live_server import terminate_process
from tests._helpers.stdio_jsonrpc import read_json_line, write_json_line

pytestmark = pytest.mark.skipif(os.name != "posix", reason="browser hosts use Unix sockets")

_REPO_ROOT = Path(__file__).resolve().parents[2]
_FIXTURES = _REPO_ROOT / "client-core" / "fixtures" / "remote_browser"
# The first call waits for npm to fetch the package.
_FIRST_CALL_TIMEOUT_S = 240.0
_CALL_TIMEOUT_S = 90.0

_PAGES = {
    "agent.html": (
        "<!doctype html><title>Agent page</title>"
        '<label for="name">Name</label><input id="name">'
        '<button id="go" onclick="console.log(\'clicked \' + '
        "document.getElementById('name').value); fetch('/data.json')\">Go</button>"
    ),
    "second.html": "<!doctype html><title>Second page</title><p>second</p>",
    "opened.html": "<!doctype html><title>Opened page</title><p>opened</p>",
    "personal.html": "<!doctype html><title>Personal inbox</title><p>private</p>",
    "data.json": '{"ok": true}',
}


@contextlib.contextmanager
def _page_server(root: Path) -> Iterator[str]:
    for name, body in _PAGES.items():
        (root / name).write_text(body, encoding="utf-8")
    handler = functools.partial(http.server.SimpleHTTPRequestHandler, directory=str(root))
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler)
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        yield f"http://127.0.0.1:{server.server_address[1]}"
    finally:
        server.shutdown()
        server.server_close()


class _McpClient:
    """Newline-delimited JSON-RPC to the MCP server's stdio, off the event loop."""

    def __init__(self, process: subprocess.Popen[str], stderr_path: Path) -> None:
        self._process = process
        self._stderr_path = stderr_path
        self._next_id = 1

    async def request(
        self, method: str, params: Mapping[str, object], *, timeout_s: float = _CALL_TIMEOUT_S
    ) -> dict[str, Any]:
        request_id = self._next_id
        self._next_id += 1
        assert self._process.stdin is not None and self._process.stdout is not None
        write_json_line(
            self._process.stdin,
            {"jsonrpc": "2.0", "id": request_id, "method": method, "params": dict(params)},
        )
        while True:
            try:
                message = await asyncio.to_thread(
                    read_json_line, self._process.stdout, timeout_s=timeout_s
                )
            except (EOFError, TimeoutError) as exc:
                stderr = self._stderr_path.read_text(errors="replace")[-4000:]
                raise AssertionError(
                    f"chrome_devtools stopped answering {method}:\n{stderr}"
                ) from exc
            if message.get("id") == request_id:
                assert "error" not in message, message
                result = message["result"]
                assert isinstance(result, dict)
                return result

    def notify(self, method: str) -> None:
        assert self._process.stdin is not None
        write_json_line(self._process.stdin, {"jsonrpc": "2.0", "method": method})

    async def call(self, tool: str, arguments: Mapping[str, object]) -> dict[str, Any]:
        result = await self.request("tools/call", {"name": tool, "arguments": dict(arguments)})
        assert not result.get("isError"), (tool, result)
        return result


def _text(result: Mapping[str, Any]) -> str:
    return "\n".join(item.get("text", "") for item in result["content"] if item["type"] == "text")


def _page_ids(listing: str) -> dict[str, int]:
    """Map each listed page's URL to its pageId (``"<id>: <title> (<url>)"`` lines)."""
    pages: dict[str, int] = {}
    for page_id, label in re.findall(r"^(\d+): (.*)$", listing, flags=re.MULTILINE):
        url = label.removesuffix(" [selected]").rsplit(" ", 1)[-1].strip("()")
        pages[url] = int(page_id)
    return pages


def _uid(snapshot: str, role: str, name: str) -> str:
    match = re.search(rf'uid=(\S+) {role} "{re.escape(name)}"', snapshot)
    assert match, snapshot
    return match.group(1)


@pytest.fixture
async def host_manager(tmp_path: Path) -> AsyncIterator[BrowserHostManager]:
    host_bin = os.environ.get("OMNIGENT_TEST_BROWSER_HOST_BIN")
    if not host_bin:
        pytest.skip("set OMNIGENT_TEST_BROWSER_HOST_BIN to the real omnigent-browser-host")
    if shutil.which("npm") is None:
        pytest.skip("chrome-devtools-mcp needs Node 20.19+ with npm on PATH")
    # Nothing attaches a viewer, so the encoder only has to answer --version.
    encoder = tmp_path / "bin" / "x264"
    encoder.parent.mkdir()
    encoder.write_text("#!/bin/sh\necho 'x264 0.164 stub for CDP-only tests'\n")
    encoder.chmod(0o755)
    manager = BrowserHostManager(
        BrowserHostSettings(
            enabled=True,
            data_dir=tmp_path / "data",
            binary=Path(host_bin),
            encoder=encoder,
            start_timeout_s=60,
        )
    )
    try:
        yield manager
    finally:
        for state in await manager.running_hosts():
            await host_request(state.socket, "host.shutdown")
            async with asyncio.timeout(20):
                while _alive(state.pid):
                    await asyncio.sleep(0.1)


def _alive(pid: int) -> bool:
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    return True


async def test_chrome_devtools_mcp_drives_only_the_sessions_tabs(
    host_manager: BrowserHostManager, tmp_path: Path
) -> None:
    site_root = tmp_path / "site"
    site_root.mkdir()
    published: list[dict[str, object]] = []
    with _page_server(site_root) as base:
        personal = await host_manager.create_tab("conv_personal", url=f"{base}/personal.html")
        await host_manager.create_tab("conv_agent", url=f"{base}/agent.html")
        service = BrowserDevtoolsService(
            # No server client: the browser host is the only backend.
            RunnerBrowserResolver(
                host_manager, lambda _session, event: published.append(dict(event)), None
            )
        )
        await service.ensure_started()
        config = browser_devtools_server(service.endpoint_for("conv_agent"))
        assert config.command is not None
        stderr_log = (tmp_path / "chrome-devtools-mcp.log").open("w")
        # A test venv may install another omnigent copy, so the launcher runs from this
        # checkout: without -I, ``-m`` puts the working directory first on the path.
        process = subprocess.Popen(
            [config.command, *(arg for arg in config.args if arg != "-I")],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=stderr_log,
            text=True,
            cwd=_REPO_ROOT,
            # The launcher installs the pinned release into this test's own data dir.
            env={**os.environ, **config.env, "OMNIGENT_DATA_DIR": str(tmp_path / "mcp-data")},
        )
        try:
            mcp = _McpClient(process, tmp_path / "chrome-devtools-mcp.log")
            await mcp.request(
                "initialize",
                {
                    "protocolVersion": "2025-06-18",
                    "capabilities": {},
                    "clientInfo": {"name": "omnigent-e2e", "version": "0"},
                },
                timeout_s=_FIRST_CALL_TIMEOUT_S,
            )
            mcp.notify("notifications/initialized")
            tools = {tool["name"] for tool in (await mcp.request("tools/list", {}))["tools"]}
            assert {
                "list_pages",
                "new_page",
                "navigate_page",
                "take_snapshot",
                "click",
                "fill",
                "press_key",
                "evaluate_script",
                "list_console_messages",
                "list_network_requests",
                "take_screenshot",
                "performance_start_trace",
                "emulate",
                "resize_page",
                "wait_for",
            } <= tools, sorted(tools)

            listing = _text(await mcp.call("list_pages", {}))
            pages = _page_ids(listing)
            assert f"{base}/agent.html" in pages, listing
            assert "personal" not in listing
            page = pages[f"{base}/agent.html"]

            snapshot = _text(await mcp.call("take_snapshot", {"pageId": page}))
            await mcp.call(
                "fill", {"pageId": page, "uid": _uid(snapshot, "textbox", "Name"), "value": "Ada"}
            )
            await mcp.call("click", {"pageId": page, "uid": _uid(snapshot, "button", "Go")})
            value = await mcp.call(
                "evaluate_script",
                {"pageId": page, "function": "() => document.getElementById('name').value"},
            )
            assert "Ada" in _text(value)
            console = _text(await mcp.call("list_console_messages", {"pageId": page}))
            assert "clicked Ada" in console
            await mcp.call("wait_for", {"pageId": page, "text": ["Go"]})
            network = _text(await mcp.call("list_network_requests", {"pageId": page}))
            assert "data.json" in network
            screenshot = await mcp.call("take_screenshot", {"pageId": page})
            assert any(item["type"] == "image" for item in screenshot["content"]), screenshot

            await mcp.call(
                "navigate_page", {"pageId": page, "type": "url", "url": f"{base}/second.html"}
            )
            title = await mcp.call(
                "evaluate_script", {"pageId": page, "function": "() => document.title"}
            )
            assert "Second page" in _text(title)

            opened = _text(
                await mcp.call("new_page", {"url": f"{base}/opened.html", "background": True})
            )
            assert f"{base}/opened.html" in opened and "personal" not in opened
            agent_tabs = await host_manager.list_tabs("conv_agent")
            assert sorted(str(tab["url"]) for tab in agent_tabs) == [
                f"{base}/opened.html",
                f"{base}/second.html",
            ]
            assert [tab["created_by"] for tab in agent_tabs if "opened" in str(tab["url"])] == [
                "agent"
            ]
            # The proxy badged the tab it clicked, filled and navigated on the host.
            acted = [tab for tab in agent_tabs if "second" in str(tab["url"])]
            assert [tab.get("agent_state") for tab in acted] == ["active"]
            assert [event["type"] for event in published] == ["session.resource.created"]
            personal_tabs = await host_manager.list_tabs("conv_personal")
            assert [(tab["id"], tab["url"]) for tab in personal_tabs] == [
                (personal["id"], f"{base}/personal.html")
            ]
        finally:
            terminate_process(process, timeout_s=10)
            stderr_log.close()
            await service.stop()


# The clean runner fetches Node.js and chrome-devtools-mcp before its first answer.
_INSTALL_TIMEOUT_S = 600.0
_CLEAN_PATH = "/usr/bin:/bin:/usr/sbin:/sbin"


@contextlib.contextmanager
def _served_manifest(manifest: Path, tmp_path: Path) -> Iterator[Path]:
    """Serve the bundle's directory over HTTP; yield a local manifest that points at it."""
    handler = functools.partial(
        http.server.SimpleHTTPRequestHandler, directory=str(manifest.parent)
    )
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler)
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    raw = json.loads(manifest.read_text(encoding="utf-8"))
    raw["release_url"] = f"http://127.0.0.1:{server.server_address[1]}"
    local = tmp_path / "manifest.json"
    local.write_text(json.dumps(raw), encoding="utf-8")
    try:
        yield local
    finally:
        server.shutdown()
        server.server_close()


def _startup_states(posted: list[dict[str, Any]]) -> list[dict[str, Any]]:
    return [body["data"]["servers"]["chrome_devtools"] for body in posted]


async def _first_stream_frame(manager: BrowserHostManager, session_id: str, tab_id: str) -> bytes:
    """Attach to *tab_id* as a viewer and return the first media frame."""
    resolved = await manager.resolve_tab(session_id, tab_id)
    assert resolved is not None
    reader, writer = await manager.open_attach(resolved[0], tab_id, "view")
    hello = json.loads((_FIXTURES / "messages/client_to_host/hello.json").read_text("utf-8"))
    writer.write(encode_text_frame({**hello, "mode": "view"}))
    await writer.drain()
    try:
        async with asyncio.timeout(60):
            while True:
                frame = await read_host_frame(reader)
                assert frame is not None and frame.kind is not HostFrameKind.CLOSE, frame
                if frame.kind is HostFrameKind.BINARY:
                    return frame.payload
    finally:
        writer.close()


def _is_idr(frame: bytes) -> bool:
    """An RB media frame flagged keyframe whose Annex-B payload carries an SPS."""
    flags = int.from_bytes(frame[4:6], "little")
    payload = frame[int.from_bytes(frame[6:8], "little") :].replace(b"\0\0\0\1", b"\0\0\1")
    return frame[:2] == b"RB" and flags & 3 == 3 and b"\0\0\1\x67" in payload


async def test_a_clean_runner_installs_the_browser_and_the_agent_browses_and_streams(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    built = os.environ.get("OMNIGENT_TEST_BROWSER_BUNDLE_MANIFEST")
    if not built:
        pytest.skip("set OMNIGENT_TEST_BROWSER_BUNDLE_MANIFEST to build-bundle.sh's manifest.json")
    home = tmp_path / "home"
    home.mkdir()
    # Nothing of the machine's but its npm configuration (a registry mirror, say).
    npmrc = Path.home() / ".npmrc"
    if npmrc.is_file():
        shutil.copy(npmrc, home / ".npmrc")
    for key in [key for key in os.environ if key.startswith("OMNIGENT_BROWSER")]:
        monkeypatch.delenv(key)
    monkeypatch.delenv(mcp_launcher.NODE_PATH_ENV, raising=False)
    clean = {"HOME": str(home), "PATH": _CLEAN_PATH, "OMNIGENT_DATA_DIR": str(tmp_path / "data")}
    for key, value in clean.items():
        monkeypatch.setenv(key, value)
    site_root = tmp_path / "site"
    site_root.mkdir()
    published: list[dict[str, object]] = []
    posted: list[dict[str, Any]] = []

    def record(request: httpx.Request) -> httpx.Response:
        posted.append(json.loads(request.content))
        return httpx.Response(202, json={"queued": False})

    with _served_manifest(Path(built), tmp_path) as manifest, _page_server(site_root) as base:
        monkeypatch.setenv(ENV_MANIFEST, str(manifest))
        host_args = os.environ.get("OMNIGENT_TEST_BROWSER_HOST_ARGS", "--idle-exit-seconds 120")
        manager = BrowserHostManager(
            BrowserHostSettings(
                enabled=True,
                data_dir=tmp_path / "data",
                extra_args=tuple(host_args.split()),
                start_timeout_s=60,
            )
        )
        before = await manager.availability()
        assert before.status == "not_installed" and before.installable, before
        try:
            mcp_launcher.resolve_node()
            node_was_missing = False
        except mcp_launcher.LaunchError:
            node_was_missing = True

        # The session gets Chrome DevTools: Omnigent installs what it may and says so.
        async with httpx.AsyncClient(
            transport=httpx.MockTransport(record), base_url="http://server.example.com"
        ) as server:
            preparer = SessionBrowserPreparer(manager, server)
            preparer.prepare("conv_agent")
            await preparer.wait("conv_agent")
        states = _startup_states(posted)
        assert states[0] == {"status": "starting"}, states
        after = await manager.availability()
        assert after.binary is not None, after
        assert installed_node(tmp_path / "data") is not None or not node_was_missing
        if after.status != "available":
            # System packages: the runner names the command and never runs it.
            assert states[-1]["status"] == "failed", states
            assert "omnigent browser install --system-packages" in states[-1]["error"]
            print(f"runner reported: {states[-1]['error']}")
            completed = subprocess.run(
                [sys.executable, "-m", "omnigent", "browser", "install", "--system-packages"],
                env={**os.environ, **clean, ENV_MANIFEST: str(manifest)},
                cwd=_REPO_ROOT,
                capture_output=True,
                text=True,
                timeout=_INSTALL_TIMEOUT_S,
                check=False,
            )
            assert completed.returncode == 0, completed.stdout + completed.stderr
            print(completed.stdout)
            async with asyncio.timeout(15):  # the manager rechecks a missing piece every 5 s
                while (await manager.availability()).status != "available":
                    await asyncio.sleep(0.5)
        else:
            assert states[-1] == {"status": "ready"}, states

        # The agent's real chrome-devtools-mcp, started as the runner starts it.
        service = BrowserDevtoolsService(
            RunnerBrowserResolver(
                manager, lambda _session, event: published.append(dict(event)), None
            )
        )
        await service.ensure_started()
        config = browser_devtools_server(service.endpoint_for("conv_agent"))
        assert config.command is not None
        stderr_log = (tmp_path / "chrome-devtools-mcp.log").open("w")
        process = subprocess.Popen(
            [config.command, *(arg for arg in config.args if arg != "-I")],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=stderr_log,
            text=True,
            cwd=_REPO_ROOT,
            env={**os.environ, **config.env},
        )
        try:
            mcp = _McpClient(process, tmp_path / "chrome-devtools-mcp.log")
            await mcp.request(
                "initialize",
                {
                    "protocolVersion": "2025-06-18",
                    "capabilities": {},
                    "clientInfo": {"name": "omnigent-e2e", "version": "0"},
                },
                timeout_s=_INSTALL_TIMEOUT_S,
            )
            mcp.notify("notifications/initialized")
            await mcp.call("new_page", {"url": f"{base}/agent.html"})
            page = _page_ids(_text(await mcp.call("list_pages", {})))[f"{base}/agent.html"]
            snapshot = _text(await mcp.call("take_snapshot", {"pageId": page}))
            await mcp.call(
                "fill", {"pageId": page, "uid": _uid(snapshot, "textbox", "Name"), "value": "Ada"}
            )
            await mcp.call("click", {"pageId": page, "uid": _uid(snapshot, "button", "Go")})
            console = _text(await mcp.call("list_console_messages", {"pageId": page}))
            assert "clicked Ada" in console

            # The person watches the agent's tab: the stream starts with an H.264 IDR.
            tabs = await manager.list_tabs("conv_agent")
            assert [tab["created_by"] for tab in tabs] == ["agent"]
            frame = await _first_stream_frame(manager, "conv_agent", str(tabs[0]["id"]))
            assert _is_idr(frame), frame[:24].hex()
        finally:
            terminate_process(process, timeout_s=10)
            stderr_log.close()
            await service.stop()
            for state in await manager.running_hosts():
                await host_request(state.socket, "host.shutdown")
                async with asyncio.timeout(20):
                    while _alive(state.pid):
                        await asyncio.sleep(0.1)
